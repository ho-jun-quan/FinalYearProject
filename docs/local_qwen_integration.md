# Offline recorded RPM explanations

> **Current model:** See the [3 December vehicle-chat update](vehicle_chat_model_update.md).
> RPM-only model details below describe the previous integration.

The app now exposes an AI Health Summary and vehicle-scoped chat around this
limited model. See [Task 3 integration and current validation](./task3_health_integration.md)
for the new runtime, installation, persistence and hardware acceptance status.
The historical device figures below do not validate the current build.

The application composition root injects `QwenHealthModel` into the existing
`HealthRepository`. Callers can still inject a different `HealthModel`, and a
direct `HealthRepository` keeps its original unconfigured default. No unrelated
scanner, odometer, account, maintenance or booking behavior is replaced.

The default assessment summarizes stored RPM, fuel, speed, fault history and
the vehicle's odometer record. Telemetry retains its original timestamps. The
repository does not store DTC status, scan completeness or an odometer recording
date, so the adapter does not invent them. Historical faults are displayed as
history with unknown current status and block model inference. An active severe
warning always blocks inference. Extra engine signals whose warning context has
not been reviewed also keep the result deterministic.

The explicit **Explain recorded RPM** action replays the latest usable stored
RPM as a hypothetical snapshot after these global checks. It uses the trained
replay convention (`as_of=2000-01-01`, `age_s=0`), preserves the real timestamp in
the result and UI, and keeps other recorded facts outside that projected prompt.
This deliberate user action does not erase fuel or mileage from the general
assessment. It does not assert that an old measurement is currently fresh or
that the vehicle is healthy. Invalid units, future timestamps, missing readings
and non-finite/out-of-range values cannot become fabricated zeros.

`AiContract` owns request validation, conservative policy, scope eligibility,
the exact Qwen ChatML prompt and output guard. The model returns only an
`explanation`; the host owns severity, actions, provenance and degraded status.
Invalid, unsafe or unavailable generation returns fixed guidance. Independent
automotive review remains necessary; no general health score is produced.

`QwenRuntime` is injectable for tests. The real implementation uses MethodChannel
`carcare/qwen`: `status`, `load`, `generate`, `cancel`, `unload`. Generation carries
`prompt`, `requestId` and at most 128 `maxTokens`, and accepts only complete text
with the matching request ID. Dart loads only the small signed-app assets
`assets/ai/model_manifest.json` and `system_prompt.txt`. Kotlin streams/verifies
the GGUF into app-private storage; Dart never loads the weights into a byte array.
The manifest's model ID must match the loaded native model.

Timeouts cancel native work. Cancel, backgrounding, route disposal, changed
account/vehicle context and new warnings invalidate pending answers. Background
and disposal also unload native state; a late native result cannot update the
screen. Refresh/retry is explicit after interruption. Native cancellation must
remain responsive while the inference worker is occupied, and unloading must
join work before freeing native memory.

The included tests cover the scope boundary, historical facts, explicit replay,
warning/fault bypass, unknown units/future timestamps, unsupported runtime,
guard rejection, timeout, cancellation and response-ID matching. Physical phone
latency, memory, thermal behavior, airplane mode and lifecycle tests still need
to be recorded on the actual target device. Building an APK alone does not
establish those results.

## Reproduce the Android model installation

From this Flutter project, run PowerShell:

```powershell
./tool/prepare_qwen_android.ps1 -AiWorkspace 'path/to/AI Feature Development'
flutter pub get
flutter test
flutter build apk --debug --target-platform android-arm64
```

The helper verifies the 397,807,520-byte Q4_K_M model against SHA-256
`b000353794020935c052d3df7bd823e7a2d0f9fe2e1676fca0a54be6fb2cc1f6`.
It verifies runtime files against the AI workspace's runtime lock before copying
the Android libraries and matching headers, then compiles the JNI bridge.
The pinned llama.cpp commit is `cd959bae99ff4bed22bef2604f45241c09bbb8c8`;
NDK r30 is `30.0.16248370`. Optional `-Cmake`, `-Ninja`, and `-Ndk` parameters
override tool locations. CMake and Ninja must already be installed. The helper
does not download or retrain the model. Preserve the AI workspace's prepared
integration package, including its third-party notices.

The weights, generated headers and native binaries are excluded from Git. The
helper recreates them for a fresh checkout. Model/runtime license files and the
third-party notice bundle are included under `assets/ai/licenses/`.
Approximately 400 MB is bundled as an uncompressed GGUF asset; the first load
also needs approximately 400 MB of app-private storage for a verified copy.
Inference is CPU-only, with four threads, a 2,048-token context, at most 896
input tokens and 128 generated tokens. The native feature requires Android 9
or newer and arm64; other platforms retain deterministic explanations.

## Validate on a phone

```powershell
flutter test integration_test/qwen_on_device_test.dart -d DEVICE_ID --no-uninstall
```

Keep the phone unlocked with the validation activity in the foreground. The
test avoids the customer database and uses synthetic RPM replay inputs. It
checks real model output through the host guard, cancellation and reload.
`--no-uninstall` retains existing app data. Never clear or uninstall an existing
customer installation to resolve a signing mismatch.

For a blocked wireless VM-service tunnel, the independent diagnostic entrypoint
runs the same native checks without a debugger connection:

```powershell
flutter build apk --debug --target-platform android-arm64 --target tool/qwen_device_probe.dart
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell am start -W -n com.example.carcare_mobileapp/.MainActivity
adb shell run-as com.example.carcare_mobileapp cat code_cache/carcare-qwen-device-result.json
```

After diagnostics, rebuild and install the ordinary app with `lib/main.dart` as
the target. Diagnostic entrypoints are not the customer app launcher. Release
builds currently use this project's existing debug signing setup; configure the
deployment signing identity before distributing to customers. This integration
is a limited prototype and does not constitute automotive approval.

The Pixel 6 foreground diagnostic successfully loaded the actual bundled model,
generated replay answers and cancelled/unloaded/reloaded it. Its first verified
copy/load took about 12 seconds; cached loads took about 1.1 seconds. Generation
took roughly 8–14 seconds in the debug build. The zero-RPM case exposed a valid
JSON answer that was too short to communicate the evidence limits. The adapter
now rejects model answers shorter than 20 words and keeps the complete fixed
explanation. This conservative completeness check adds to the shared contract
guard. It does not prove semantic correctness. Long-duration thermal testing,
airplane-mode checks and broader device coverage remain separate release work.
