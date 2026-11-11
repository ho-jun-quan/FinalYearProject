#include <jni.h>
#include "llama.h"

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <limits>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr size_t kMaxInputBytes = 16384;
constexpr size_t kMaxOutputBytes = 4096;
constexpr int32_t kMaxPromptTokens = 1024 - 128;
constexpr int32_t kMaxNewTokens = 128;
constexpr int32_t kBatchSize = 64;

// A single field, no surrounding prose, and at most 600 decoded characters.
// Unicode is emitted directly; omitting \\u escapes also excludes lone surrogates.
constexpr char kExplanationGrammar[] = R"gbnf(root ::= "{\"explanation\":\"" character{1,600} "\"}"
character ::= [^"\\\x00-\x1F\x7F] | "\\" ["\\/bfnrt]
)gbnf";

struct NativeError {
    const char * message;
};

[[noreturn]] void fail(const char * message) {
    throw NativeError{message};
}

// All messages supplied here are constant ASCII, which is safe for ThrowNew.
void throwJavaError(JNIEnv * env, const char * message) noexcept {
    if (env->ExceptionCheck()) {
        return; // Preserve an allocation/error exception already raised by JNI.
    }
    jclass exceptionClass = env->FindClass("java/lang/IllegalStateException");
    if (exceptionClass != nullptr) {
        env->ThrowNew(exceptionClass, message);
        env->DeleteLocalRef(exceptionClass);
    }
}

void translateException(JNIEnv * env) noexcept {
    try {
        throw;
    } catch (const NativeError & error) {
        throwJavaError(env, error.message);
    } catch (const std::bad_alloc &) {
        throwJavaError(env, "native_out_of_memory");
    } catch (...) {
        throwJavaError(env, "native_runtime_failure");
    }
}

class JavaChars {
public:
    JavaChars(JNIEnv * env, jstring value) : env_(env), value_(value) {
        if (value_ == nullptr) {
            fail("null_string");
        }
        length_ = env_->GetStringLength(value_);
        if (env_->ExceptionCheck()) {
            fail("jni_string_access_failed");
        }
        // Every UTF-16 code unit requires at least one byte in standard UTF-8.
        if (length_ > static_cast<jsize>(kMaxInputBytes)) {
            fail("input_byte_limit_exceeded");
        }
        chars_ = env_->GetStringChars(value_, nullptr);
        if (chars_ == nullptr) {
            fail("jni_string_access_failed");
        }
    }

    ~JavaChars() noexcept {
        if (chars_ != nullptr) {
            env_->ReleaseStringChars(value_, chars_);
        }
    }

    JavaChars(const JavaChars &) = delete;
    JavaChars & operator=(const JavaChars &) = delete;
    const jchar * data() const { return chars_; }
    jsize size() const { return length_; }

private:
    JNIEnv * env_;
    jstring value_;
    const jchar * chars_ = nullptr;
    jsize length_ = 0;
};

std::string fromJavaString(JNIEnv * env, jstring value) {
    JavaChars input(env, value);
    std::string output;
    output.reserve(static_cast<size_t>(input.size()));
    for (jsize i = 0; i < input.size(); ++i) {
        uint32_t cp = input.data()[i];
        if (cp >= 0xD800 && cp <= 0xDBFF) {
            if (++i >= input.size()) {
                fail("invalid_utf16");
            }
            const uint32_t low = input.data()[i];
            if (low < 0xDC00 || low > 0xDFFF) {
                fail("invalid_utf16");
            }
            cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
        } else if (cp >= 0xDC00 && cp <= 0xDFFF) {
            fail("invalid_utf16");
        }
        if (cp <= 0x7F) {
            output.push_back(static_cast<char>(cp));
        } else if (cp <= 0x7FF) {
            output.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            output.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp <= 0xFFFF) {
            output.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            output.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            output.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            output.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            output.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            output.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            output.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
        if (output.size() > kMaxInputBytes) {
            fail("input_byte_limit_exceeded");
        }
    }
    return output;
}

uint32_t nextUtf8CodePoint(const std::string & input, size_t & offset) {
    if (offset >= input.size()) {
        fail("invalid_utf8");
    }
    const uint8_t first = static_cast<uint8_t>(input[offset++]);
    if (first <= 0x7F) {
        return first;
    }
    uint32_t cp;
    size_t trailing;
    uint32_t minimum;
    if (first >= 0xC2 && first <= 0xDF) {
        cp = first & 0x1F;
        trailing = 1;
        minimum = 0x80;
    } else if (first >= 0xE0 && first <= 0xEF) {
        cp = first & 0x0F;
        trailing = 2;
        minimum = 0x800;
    } else if (first >= 0xF0 && first <= 0xF4) {
        cp = first & 0x07;
        trailing = 3;
        minimum = 0x10000;
    } else {
        fail("invalid_utf8");
    }
    if (input.size() - offset < trailing) {
        fail("invalid_utf8");
    }
    for (size_t i = 0; i < trailing; ++i) {
        const uint8_t next = static_cast<uint8_t>(input[offset++]);
        if ((next & 0xC0) != 0x80) {
            fail("invalid_utf8");
        }
        cp = (cp << 6) | (next & 0x3F);
    }
    if (cp < minimum || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
        fail("invalid_utf8");
    }
    return cp;
}

void validateExplanationJson(const std::string & output) {
    constexpr char prefix[] = "{\"explanation\":\"";
    constexpr size_t prefixSize = sizeof(prefix) - 1;
    if (output.size() <= prefixSize || output.compare(0, prefixSize, prefix) != 0) {
        fail("invalid_explanation_json");
    }
    size_t offset = prefixSize;
    size_t characters = 0;
    while (offset < output.size()) {
        const uint32_t cp = nextUtf8CodePoint(output, offset);
        if (cp == '"') {
            if (characters == 0 || offset + 1 != output.size() || output[offset] != '}') {
                fail("invalid_explanation_json");
            }
            return;
        }
        if (cp < 0x20 || cp == 0x7F) {
            fail("invalid_explanation_json");
        }
        if (cp == '\\') {
            const uint32_t escaped = nextUtf8CodePoint(output, offset);
            if (escaped != '"' && escaped != '\\' && escaped != '/' && escaped != 'b' &&
                escaped != 'f' && escaped != 'n' && escaped != 'r' && escaped != 't') {
                fail("invalid_explanation_json");
            }
        }
        if (++characters > 600) {
            fail("explanation_character_limit_exceeded");
        }
    }
    fail("invalid_explanation_json");
}

jstring toJavaString(JNIEnv * env, const std::string & input) {
    std::vector<jchar> output;
    output.reserve(input.size());
    size_t offset = 0;
    while (offset < input.size()) {
        const uint32_t cp = nextUtf8CodePoint(input, offset);
        if (cp <= 0xFFFF) {
            output.push_back(static_cast<jchar>(cp));
        } else {
            const uint32_t pair = cp - 0x10000;
            output.push_back(static_cast<jchar>(0xD800 | (pair >> 10)));
            output.push_back(static_cast<jchar>(0xDC00 | (pair & 0x3FF)));
        }
    }
    jstring value = env->NewString(output.data(), static_cast<jsize>(output.size()));
    if (value == nullptr) {
        fail("jni_string_allocation_failed");
    }
    return value;
}

struct Engine {
    llama_model * model = nullptr;
    llama_context * context = nullptr;
    std::mutex generationMutex;
    std::mutex operationMutex;
    jlong activeOperation = 0;
    jlong cancelledOperation = 0;
    jlong lastStartedOperation = 0;
    std::atomic<bool> cancelled{false};
    std::atomic<bool> closing{false};

    ~Engine() noexcept {
        if (context != nullptr) {
            llama_free(context);
        }
        if (model != nullptr) {
            llama_model_free(model);
        }
    }
};

std::once_flag backendOnce;
std::mutex registryMutex;
std::unordered_map<jlong, std::shared_ptr<Engine>> engines;
uint64_t nextHandle = 1;

std::shared_ptr<Engine> findEngine(jlong handle) {
    std::lock_guard<std::mutex> lock(registryMutex);
    const auto found = engines.find(handle);
    if (handle <= 0 || found == engines.end()) {
        fail("invalid_model_handle");
    }
    return found->second;
}

bool abortDecode(void * data) noexcept {
    const auto * engine = static_cast<const Engine *>(data);
    return engine->cancelled.load(std::memory_order_acquire) ||
           engine->closing.load(std::memory_order_acquire);
}

void checkCancelled(const Engine & engine) {
    if (abortDecode(const_cast<Engine *>(&engine))) {
        fail("generation_cancelled");
    }
}

// This guard is created while holding generationMutex, before validating input.
// It also consumes a cancellation that arrived before nativeGenerate entered.
class GenerationScope {
public:
    GenerationScope(Engine & engine, jlong operation) : engine_(engine) {
        {
            std::lock_guard<std::mutex> lock(engine_.operationMutex);
            if (operation <= 0 || operation <= engine_.lastStartedOperation) {
                fail("invalid_operation_id");
            }
            engine_.lastStartedOperation = operation;
            engine_.activeOperation = operation;
            engine_.cancelled.store(engine_.cancelledOperation == operation,
                                    std::memory_order_release);
        }
        llama_synchronize(engine_.context);
        llama_memory_clear(llama_get_memory(engine_.context), true);
    }

    ~GenerationScope() noexcept {
        // The context remains alive because nativeGenerate retains a shared_ptr.
        llama_synchronize(engine_.context);
        llama_memory_clear(llama_get_memory(engine_.context), true);
        std::lock_guard<std::mutex> lock(engine_.operationMutex);
        engine_.activeOperation = 0;
        engine_.cancelled.store(false, std::memory_order_release);
        // closing is permanent and is intentionally never cleared here.
    }

    GenerationScope(const GenerationScope &) = delete;
    GenerationScope & operator=(const GenerationScope &) = delete;

private:
    Engine & engine_;
};

struct SamplerDeleter {
    void operator()(llama_sampler * sampler) const noexcept {
        if (sampler != nullptr) {
            llama_sampler_free(sampler);
        }
    }
};
using Sampler = std::unique_ptr<llama_sampler, SamplerDeleter>;

Sampler makeSampler(const llama_vocab * vocab) {
    Sampler chain(llama_sampler_chain_init(llama_sampler_chain_default_params()));
    Sampler grammar(llama_sampler_init_grammar(vocab, kExplanationGrammar, "root"));
    Sampler greedy(llama_sampler_init_greedy());
    if (!chain || !grammar || !greedy) {
        fail("sampler_initialization_failed");
    }
    llama_sampler_chain_add(chain.get(), grammar.get());
    grammar.release();
    llama_sampler_chain_add(chain.get(), greedy.get());
    greedy.release();
    return chain;
}

void decodeTokens(Engine & engine, llama_token * tokens, int32_t count) {
    checkCancelled(engine);
    const int32_t result = llama_decode(engine.context, llama_batch_get_one(tokens, count));
    checkCancelled(engine);
    if (result != 0) {
        fail("model_decode_failed");
    }
}

std::string generate(Engine & engine, const std::string & prompt, jint maxTokens) {
    checkCancelled(engine);
    if (prompt.empty()) {
        fail("empty_prompt");
    }
    if (maxTokens < 1 || maxTokens > kMaxNewTokens) {
        fail("invalid_max_tokens");
    }
    const llama_vocab * vocab = llama_model_get_vocab(engine.model);
    if (vocab == nullptr) {
        fail("model_vocabulary_unavailable");
    }
    // Use a fixed capacity so a long prompt cannot allocate an unbounded token array.
    std::vector<llama_token> tokens(static_cast<size_t>(kMaxPromptTokens));
    const int32_t count = llama_tokenize(vocab, prompt.data(), static_cast<int32_t>(prompt.size()),
                                       tokens.data(), kMaxPromptTokens, true, true);
    if (count <= 0 || count > kMaxPromptTokens) {
        fail("prompt_token_limit_exceeded");
    }
    for (int32_t offset = 0; offset < count; offset += kBatchSize) {
        decodeTokens(engine, tokens.data() + offset, std::min(kBatchSize, count - offset));
    }

    Sampler sampler = makeSampler(vocab);
    std::string output;
    output.reserve(kMaxOutputBytes);
    char piece[kMaxOutputBytes];
    bool reachedEnd = false;
    for (jint i = 0; i < maxTokens; ++i) {
        checkCancelled(engine);
        const llama_token token = llama_sampler_sample(sampler.get(), engine.context, -1);
        checkCancelled(engine);
        if (llama_vocab_is_eog(vocab, token)) {
            reachedEnd = true;
            break;
        }
        const int32_t bytes = llama_token_to_piece(vocab, token, piece,
                                                  static_cast<int32_t>(sizeof(piece)), 0, false);
        if (bytes < 0 || static_cast<size_t>(bytes) > kMaxOutputBytes - output.size()) {
            fail("output_byte_limit_exceeded");
        }
        output.append(piece, static_cast<size_t>(bytes));
        if (i + 1 < maxTokens) {
            llama_token next = token;
            decodeTokens(engine, &next, 1);
        }
    }
    if (!reachedEnd) {
        fail("generation_token_limit_exceeded");
    }
    validateExplanationJson(output);
    checkCancelled(engine);
    return output;
}

} // namespace

extern "C" JNIEXPORT jlong JNICALL
Java_com_example_carcare_1mobileapp_CarCareQwenPlugin_nativeLoad(
        JNIEnv * env, jobject, jstring path) {
    try {
        const std::string modelPath = fromJavaString(env, path);
        if (modelPath.empty() || modelPath.find('\0') != std::string::npos) {
            fail("invalid_model_path");
        }
        std::call_once(backendOnce, [] { llama_backend_init(); });
        auto engine = std::make_shared<Engine>();
        llama_model_params modelParams = llama_model_default_params();
        static ggml_backend_dev_t cpuOnlyDevices[] = {nullptr};
        modelParams.devices = cpuOnlyDevices;
        modelParams.n_gpu_layers = 0;
        modelParams.split_mode = LLAMA_SPLIT_MODE_NONE;
        modelParams.no_host = false;
        engine->model = llama_model_load_from_file(modelPath.c_str(), modelParams);
        if (engine->model == nullptr) {
            fail("model_load_failed");
        }
        const char * chatTemplate = llama_model_chat_template(engine->model, nullptr);
        if (chatTemplate == nullptr || std::string(chatTemplate).find("<|im_start|>") == std::string::npos ||
            std::string(chatTemplate).find("<|im_end|>") == std::string::npos) {
            fail("unsupported_chat_template");
        }
        if (llama_model_has_encoder(engine->model) || !llama_model_has_decoder(engine->model)) {
            fail("unsupported_model_architecture");
        }
        llama_context_params contextParams = llama_context_default_params();
        contextParams.n_ctx = 2048;
        contextParams.n_batch = kBatchSize;
        contextParams.n_ubatch = kBatchSize;
        contextParams.n_seq_max = 1;
        contextParams.n_threads = 4;
        contextParams.n_threads_batch = 4;
        contextParams.offload_kqv = false;
        contextParams.op_offload = false;
        contextParams.abort_callback = abortDecode;
        contextParams.abort_callback_data = engine.get();
        engine->context = llama_init_from_model(engine->model, contextParams);
        if (engine->context == nullptr) {
            fail("model_context_initialization_failed");
        }
        std::lock_guard<std::mutex> lock(registryMutex);
        if (nextHandle > static_cast<uint64_t>(std::numeric_limits<jlong>::max())) {
            fail("model_handle_space_exhausted");
        }
        const jlong handle = static_cast<jlong>(nextHandle++);
        engines.emplace(handle, std::move(engine));
        return handle;
    } catch (...) {
        translateException(env);
        return 0;
    }
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_example_carcare_1mobileapp_CarCareQwenPlugin_nativeGenerate(
        JNIEnv * env, jobject, jlong handle, jstring prompt, jint maxTokens, jlong operationId) {
    try {
        auto engine = findEngine(handle);
        std::lock_guard<std::mutex> lock(engine->generationMutex);
        GenerationScope scope(*engine, operationId);
        checkCancelled(*engine);
        const std::string promptUtf8 = fromJavaString(env, prompt);
        const std::string output = generate(*engine, promptUtf8, maxTokens);
        jstring result = toJavaString(env, output);
        checkCancelled(*engine);
        return result;
    } catch (...) {
        translateException(env);
        return nullptr;
    }
}

extern "C" JNIEXPORT void JNICALL
Java_com_example_carcare_1mobileapp_CarCareQwenPlugin_nativeCancel(
        JNIEnv * env, jobject, jlong handle, jlong operationId) {
    try {
        if (operationId <= 0) {
            fail("invalid_operation_id");
        }
        // Cancellation runs on the UI thread. Borrow under the registry lock
        // instead of retaining shared ownership: otherwise a concurrent destroy
        // could leave this call as final owner and free the model on the UI thread.
        std::lock_guard<std::mutex> registryLock(registryMutex);
        const auto found = engines.find(handle);
        if (handle <= 0 || found == engines.end()) {
            fail("invalid_model_handle");
        }
        Engine & engine = *found->second;
        std::lock_guard<std::mutex> operationLock(engine.operationMutex);
        engine.cancelledOperation = std::max(engine.cancelledOperation, operationId);
        if (engine.activeOperation == operationId) {
            engine.cancelled.store(true, std::memory_order_release);
        }
    } catch (...) {
        translateException(env);
    }
}

extern "C" JNIEXPORT void JNICALL
Java_com_example_carcare_1mobileapp_CarCareQwenPlugin_nativeDestroy(
        JNIEnv * env, jobject, jlong handle) {
    try {
        std::shared_ptr<Engine> engine;
        {
            std::lock_guard<std::mutex> lock(registryMutex);
            const auto found = engines.find(handle);
            if (handle <= 0 || found == engines.end()) {
                return; // Destruction is idempotent, including a failed-load zero handle.
            }
            engine = std::move(found->second);
            engine->closing.store(true, std::memory_order_release);
            engine->cancelled.store(true, std::memory_order_release);
            engines.erase(found);
        }
        // No generation lock: decode's callback observes closing immediately. The
        // generating thread's shared_ptr postpones both frees until it unwinds.
    } catch (...) {
        translateException(env);
    }
}
