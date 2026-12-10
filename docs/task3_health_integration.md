# Task 3 vehicle-health integration

> **3 December 2026:** The RPM-only model below has been replaced by the
> [updated vehicle-chat model](vehicle_chat_model_update.md). The old scope
> restrictions and benchmark numbers below are historical.

This change extends the existing vehicle, OBD2, maintenance, health and SQLite
repositories. It adds the **AI Health Summary** route and vehicle-focused chat;
the existing recorded-RPM explanation remains accessible from that page.
No database migration or replacement of existing modules is required.

## Sentence-based health response and ChatML preview

The summary now leads with a readable, selectable **CarCare response** in short
paragraphs. It explains recorded DTCs, RPM/fuel, mileage and appropriate next steps;
timestamps remain visible and technical sections are under **Review recorded
details**. Unknown active-code status, old readings, unsupported PIDs and absent
data retain their original limitations.

**ChatML prompt preview** accepts the supplied system/user format with either
`[im_start]` / `[im_end]` shorthand or canonical Qwen `<|im_start|>` /
`<|im_end|>` markers. **Use recorded data** fills it from the selected vehicle.
**Preview response** validates the data and displays a separate explanation of
manually supplied facts. It accepts an optional assistant example but never uses
that example as evidence. It cannot change recorded telemetry or chat history.
Changed system instructions, nested/extra roles, unknown fields, invalid units or
measurements and malformed codes are rejected. Preview state clears on vehicle or
account changes.

The paragraph renderer uses the supplied facts and existing local DTC catalog.
It does not submit a broad diagnostic prompt to the RPM-only model. The existing
native/Ollama inference contract, trained chat template, model guard and optional
RPM explanation remain unchanged. A model capable of generating broader vehicle
analysis still needs a reviewed training/export contract.

Implementation: [paragraphs and prompt validation](../lib/features/health/health_narrative.dart),
[summary UI](../lib/features/health/health_screen.dart),
[unit tests](../test/health_narrative_test.dart) and
[widget tests](../test/health_summary_widget_test.dart).

Validation for this presentation update: `flutter analyze --no-pub` found no
issues and `flutter test --no-pub` passed all 434 tests, including the 13 focused
narrative/screen tests. The earlier Pixel 6 measurements below describe the model
probe; they were not rerun for this presentation-only change.
The updated arm64 release APK also built successfully (428,252,788 bytes,
408.4 MiB). Use `flutter build apk --release --target-platform android-arm64`
after testing so this SDK regenerates release plugin registration; `--no-pub`
can leave a stale test-plugin registrant. This machine completed the build with
a temporary 2 GiB Gradle heap and two workers after the default daemon ran out
of native memory. No project dependency or Gradle settings were changed.

## Model scope and acceptance limits

The supplied Task 3 artifact is `carcare-rpm-q4-v1`, a Qwen2.5-0.5B-derived
Q4_K_M GGUF. Its manifest and the adjacent training workspace identify its scope
as **RPM explanations**, not general fault diagnosis. The app compiles the wider
vehicle context, but only projects eligible recent RPM evidence into this model's
unchanged trained preprocessing contract. The page explicitly identifies this
projection. DTC definitions, maintenance and severity remain deterministic.
Stale RPM is never made fresh in the summary or chat. The separate, explicit
recorded-RPM replay retains its existing hypothetical-replay labeling.

Arbitrary multi-turn LLM dialogue or a generated general mechanical diagnosis
would exceed the supplied model's validated scope. Chat therefore resolves
supported vehicle intents to recorded facts, fixed guidance or a constrained RPM
explanation. Simple follow-ups use the prior vehicle-specific question. Raw user
text, previous model replies, maintenance labels and telemetry labels do not become
model instructions. A broader model requires a new verified export and reviewed
preprocessing/output contract; renaming an arbitrary GGUF is insufficient.

Local RPM inference was **demonstrated on the physical Pixel 6 in profile mode**,
including host output guards, cancellation and unload/reload. The device runs
Android 17 / API 37. The normal release app was subsequently restored without
clearing data. Final release-mode inference acceptance and the broader model
limitations remain separate from this successful profile-mode probe.

## PDF traceability

The supplied Project I PDF was read at its relevant pages:

| Section | Implemented behavior |
| --- | --- |
| 3.4.4, printed p.39 | Compile recent vehicle evidence and show a plain-English overview through the existing repositories. Broader findings are fixed rules because the available trained export is RPM-only. |
| 4.1.3, printed pp.52-53 | Check model presence, offer installation/import/download, load verified weights, generate, permit follow-up questions, unload on interruption/disposal. |
| 4.3.5, printed p.64 | Owner initiates generation from the vehicle dashboard; local mode processes evidence on-device without an internet dependency. Ollama is an explicit development alternative. |
| 4.5, especially 4.5.1.3, printed p.74 | Reuse the existing home module card, vehicle selector, Material theme and navigation; expose AI Health Summary beside live telemetry. |

## Runtime and installation

The default and all release builds use Android's existing JNI/llama.cpp bridge.
Requirements remain Android 9+, arm64, the pinned native libraries and the verified
GGUF asset. Model weights are streamed by Kotlin into app-private, no-backup
storage, never copied through a Dart byte array.

The status panel supports checking presence/free space, installing the bundled
asset, selecting a local file with Android's document picker, HTTPS download,
loading and unloading. Import/download accept **only the supplied Task 3 model**:

```text
bytes: 397807520
sha256: b000353794020935c052d3df7bd823e7a2d0f9fe2e1676fca0a54be6fb2cc1f6
```

Installation requires the model size plus 8 MiB free in private storage. The
bundled asset also occupies approximately 398 MB in the APK. Atomic temporary
files are deleted on cancellation or failure; size and SHA-256 are checked before
rename. Loading verifies the existing private copy again. A presence check is
not a claim of completed integrity verification. HTTPS downloads use bounded
length, connect/read timeouts and no redirects; supply the final model URL.
There is no invented public download URL. Once installed, inference performs no
network request. A conservative free-memory check precedes native load; allocation
failure can still occur and must be tested on hardware.

The embedded GGUF tokenizer metadata was inspected with the stdlib-only
[inspection helper](../tool/inspect_gguf_template.py). Its no-tools template is
Qwen ChatML with system/user/assistant roles and an assistant generation prefix.
The template SHA-256 is recorded in the model manifest. Native loading checks that
the pinned GGUF contains ChatML markers. Output is bounded to 128 tokens / 80 words;
the existing context remains 2048 tokens with an 896-token input cap. The wider
structured host context is not stuffed into that limited trained prompt.

### External Ollama development mode

Ollama is a separate process on a reachable development computer, not a Flutter
or Android embedded runtime. Create an Ollama model from the **same verified GGUF**
using the supplied [Ollama Modelfile](../assets/ai/ollama.Modelfile). Run
`ollama create carcare-rpm-q4-v1 -f ollama.Modelfile` from a directory containing
that file and the verified GGUF. Its explicit no-tools template renders the exact
trained role sequence. Then launch a debug build, for example:

```powershell
flutter run --dart-define=CARCARE_AI_RUNTIME=ollama --dart-define=CARCARE_OLLAMA_HOST=http://10.0.2.2:11434 --dart-define=CARCARE_OLLAMA_MODEL=carcare-rpm-q4-v1
```

`10.0.2.2` is the Android emulator's host gateway; a physical phone needs the
development computer's reachable LAN address. The host must be an HTTP(S) origin
without credentials. Cleartext is enabled only in the Android debug manifest.
Profile/release builds keep the local runtime even if these defines are supplied.

The adapter checks `/api/show` for reachability, Qwen2 architecture, ChatML and
the pinned GGUF blob SHA in its generated Modelfile and an exact template match.
A base Qwen model with the
same name cannot silently substitute for the fine-tuned weights. It sends roles
to `/api/chat`, consumes bounded NDJSON streaming, rejects missing completion,
timeouts and error responses, and uses `keep_alive: 0` on unload. The UI shows
stream reception progress; generated advice is buffered until the complete JSON
passes the safety guard. Unvalidated token fragments are not displayed as advice.
Live Ollama server inference has not been demonstrated in this session; transport
behavior is covered with HTTP test doubles.

## Evidence, safety and persistence

- Context is account/vehicle checked, timestamped and bounded to 120 examined
  samples, 16 historical samples, 12 codes and 12 due/soon maintenance items.
  Limit flags tell the page when records may be omitted.
- RPM/fuel retain units, source timestamps, age, missing/unsupported/stale states
  and `live: false`. Invalid values, future samples and unknown units are excluded.
  Manufacturer PIDs reuse the EMS700 catalog; unspecified units remain explicitly
  missing rather than being guessed.
- Mileage distinguishes manual records from speed-integration estimates. Its
  recording timestamp is explicitly missing because the repository does not store
  one. Maintenance uses saved user thresholds and existing interval calculations.
- Only the latest saved DTC snapshot supplies displayed codes. Historical codes
  are not unioned into a current scan. The existing database does not establish
  active/pending/permanent status or scan completeness: both remain unknown.
- Severe monitoring warnings bypass inference. Saved serious codes prompt timely
  professional confirmation without asserting that an old fault is present now.
  DTC meanings reuse the existing offline catalog, including unknown-code behavior.
- Generated RPM responses must pass the existing schema/numeric/code guard and a
  conservative reviewed-sentence guard. This also rejects invented nonnumeric
  diagnoses and repair instructions. Novel, unreviewed wording uses the complete
  deterministic fallback. Severity and actions are never chosen by the model.
- Chat uses the existing SQLite `records` table (`health_chat` kind), scoped by
  owner and vehicle. It retains at most 100 entries. Clear Chat, individual message
  deletion, vehicle deletion and account deletion remove the relevant records.
  Writes/deletions are serialized per store. Cancellation invalidates pending
  replies before they can repopulate cleared history or appear for another vehicle.
- Missing model/runtime, load/storage/memory failures, timeout, malformed/truncated
  output, unsupported PIDs and scanner disconnection produce explicit status or
  fixed guidance. The last valid telemetry timestamp remains visible.

## Changed files and dependencies

Existing files extended for this task:

- [App composition and lifecycle](../lib/app/app_controller.dart)
- [Home entry](../lib/features/customer/customer_shell.dart)
- [Health result contract](../lib/features/health/health_model.dart)
- [Summary page](../lib/features/health/health_screen.dart)
- [Scoped model adapter](../lib/features/health/qwen_health_model.dart)
- [Native runtime transport](../lib/features/health/qwen_runtime.dart)
- [Android model plugin](../android/app/src/main/kotlin/com/example/carcare_mobileapp/CarCareQwenPlugin.kt)
- [Activity result routing](../android/app/src/main/kotlin/com/example/carcare_mobileapp/MainActivity.kt)
- [JNI template verification](../android/app/src/main/cpp/carcare_qwen.cpp)
- [Debug HTTP policy](../android/app/src/debug/AndroidManifest.xml)
- [Model manifest](../assets/ai/model_manifest.json)
- [Model adapter regression tests](../test/qwen_health_model_test.dart)
- [Instrumented standalone device probe](../tool/qwen_device_probe.dart)
- [Earlier RPM integration notes](./local_qwen_integration.md)

New implementation files:

- [Vehicle context builder](../lib/features/health/vehicle_context.dart)
- [Vehicle assistant and fixed policy](../lib/features/health/vehicle_health_assistant.dart)
- [SQLite chat repository](../lib/features/health/chat_repository.dart)
- [Ollama and role-template adapter](../lib/features/health/ollama_runtime.dart)
- [Preserved recorded-information screen](../lib/features/health/recorded_health_screen.dart)
- [GGUF template inspector](../tool/inspect_gguf_template.py)
- [Exact Ollama model definition](../assets/ai/ollama.Modelfile)
- [Pixel 6 benchmark](../integration_test/pixel6_ai_benchmark_test.dart)
- This report and five new test files described below.

No app dependencies were added. The implementation reuses `http`, `sqflite`,
the existing SQLite record-store abstraction, Flutter platform channels and the
already pinned llama.cpp native libraries. SQLite tests reuse
`sqflite_common_ffi`. `pypdf` was installed only into temporary tooling storage to
read the user-supplied PDF; it is not a project/runtime dependency.
Pre-existing worktree changes were preserved.

## Validation and Pixel 6 performance

| Check | Result |
| --- | --- |
| `flutter analyze --no-pub` | Passed; no issues found |
| `flutter test --no-pub` | Passed; latest run 434 unit/widget tests, 0 failures |
| Android arm64 debug APK | Passed; JNI/C++ and Kotlin bridge compiled |
| Final Android arm64 release APK | Passed; latest narrative update 408.4 MiB, arm64, successful build 93.7 seconds |
| Targeted whitespace/diff check and report links | Passed |
| Physical Pixel 6 | Profile native inference, cancellation, unload/reload passed; complete measurements below |
| Live Ollama | Smoke test not run; transport covered with HTTP doubles |

These results include real SQLite restart/deletion tests, HTTP transport doubles,
widget interactions, template parity and inference/cancellation error handling.
Host-side checks alone do not substitute for physical native runtime acceptance.

The new tests cover [context/missing-data behavior](../test/vehicle_health_context_test.dart),
[SQLite restart/deletion/isolation](../test/health_chat_persistence_test.dart),
[runtime/template/errors](../test/ollama_runtime_test.dart),
[assistant/cancellation/policy](../test/vehicle_health_assistant_test.dart) and
[summary/chat widgets](../test/health_summary_widget_test.dart), in addition to
the existing AI-contract and native-channel regression tests.

| Current physical Pixel 6 measurement | Result |
| --- | --- |
| Initial model load / cached reload | 916 ms / 614 ms; model already installed |
| Process RSS: baseline / loaded / peak | 166.94 / 661.36 / 702.41 MiB |
| Android memory sample during run | 631.48 MiB PSS; 746.24 MiB RSS; 20.61 MiB swap PSS |
| Accepted model response: 917 RPM | 11,537 ms |
| Accepted model response: 2114.75 RPM | 12,564 ms |
| Zero-RPM case | 8,360 ms; model output rejected, complete fixed fallback shown |
| Cancellation and unload/reload | Passed |
| Restored release app cold activity startup | 233 ms; first Android activity frame, not AI inference |
| Airplane-mode inference and thermal endurance | Not demonstrated for this build |

The [complete benchmark record](./pixel6_benchmark_2026-11-09.json) contains the
original probe output and environment metadata. The run completed at
2026-11-08 19:11:26 UTC (2026-11-09 local time). It used CPU-only local inference,
wireless ADB, airplane mode off, battery 100% and AC power. Pre-run thermal status
was 0 and battery temperature 33.9 C. The model was already installed, so a fresh
installation was not timed or forced. These are three synthetic recorded-RPM
replays, not real-car diagnostic validation or a latency distribution. Android
`dumpsys` includes different memory categories from Dart process RSS, so the two
RSS measurements should not be treated as identical accounting.

The adjacent AI workspace contains an older device-validation record dated
2026-11-07: cached load 1148 ms and example response times 8227-14026 ms. It has
no RAM measurement and includes a zero-RPM fragment subsequently rejected by the
host guard. Those are historical prototype observations, not performance or
acceptance results for this change. See the earlier
[recorded-RPM notes](./local_qwen_integration.md) for that context.

To collect fresh measurements on an unlocked physical Pixel 6:

```powershell
flutter devices
flutter test integration_test/pixel6_ai_benchmark_test.dart -d DEVICE_ID --no-uninstall
```

This SDK's `flutter test` does not support `--profile`; that command runs a debug
integration test. For profile measurements without a VM-service tunnel:

```powershell
flutter build apk --profile --target-platform android-arm64 --target tool/qwen_device_probe.dart --no-pub
adb -s DEVICE_ID install -r build/app/outputs/flutter-apk/app-profile.apk
adb -s DEVICE_ID shell am start -W -n com.example.carcare_mobileapp/.MainActivity
```

The probe emits `CARCARE_DEVICE_RESULT` JSON in Flutter logcat and writes it to
its private temporary directory. Filter logcat by the benchmark process PID to
avoid mixing old results with the current run. Long JSON lines may be truncated
by logcat; the complete profile report can be read with
`adb -s DEVICE_ID shell run-as com.example.carcare_mobileapp cat code_cache/carcare-qwen-device-result.json`.
Restore the ordinary release APK
using `adb install -r` after the probe completes.

The benchmark asserts `Build.MODEL == Pixel 6`, uses the actual local native
runtime with synthetic RPM samples, and emits `CARCARE_PIXEL6_BENCHMARK` JSON with
startup, cached reload, per-response latency and baseline/loaded/peak process RSS.
The `installed_before_run` flag distinguishes an installation-inclusive run from
a cached run. It does not delete an existing installed model to manufacture a
cold result. Process RSS includes native memory but is not Android PSS. Record
`adb shell dumpsys meminfo com.example.carcare_mobileapp` alongside it for PSS,
and `adb shell am start -W -n com.example.carcare_mobileapp/.MainActivity` for
activity startup. Repeat with airplane mode enabled and USB debugging, and record
Android version, build mode, battery/thermal state and model hash. Do not clear
customer app data or change signing identities to make the test run.
After testing, rebuild/reinstall the ordinary application with `lib/main.dart` as
its target; the benchmark entrypoint must not remain the customer app launcher.
The repository's existing release build still uses debug signing. Configure the
deployment signing identity before customer distribution.

Remaining acceptance work: final release-mode Pixel 6 inference acceptance,
airplane-mode demonstration, physical import/download/error-path checks,
thermal/background/low-memory testing, a live Ollama smoke test, and independent
automotive review. A broader trained model and richer scan provenance would be
needed for genuinely generated multi-sensor health analysis.
