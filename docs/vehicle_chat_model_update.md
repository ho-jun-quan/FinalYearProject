# Updated AI Health Summary model — 3 December 2026

The bundled model is now **carcare-vehicle-chat-q4-v1**, converted from
`vehicle-chat-amd-20261203T005233Z/merged-f16`. It replaces the RPM-only Task 3
model; previous benchmark results describe the old weights.

## Artifact and runtime

- Base: Qwen2.5-0.5B-Instruct; contract: `vehicle-chat-v1`.
- Source Safetensors SHA-256:
  `623ac4b2ee7ad1eb640abfe6a545576f7229cfead6e12b26a239e71a16b0b6ed`.
- Android asset: `assets/ai/carcare-vehicle-chat-q4_k_m.gguf`, Q4_K_M,
  397,807,520 bytes.
- GGUF SHA-256:
  `d1018fe187c56f661b765b36b483dccfa438215970985d5821d7d5702eb3fc0d`.
- All source export hashes were verified before copying the matching system
  prompt, reference catalog, schema, chat template and export metadata.
- The previous RPM GGUF is no longer bundled; its local backup is in the ignored
  `build/model-update` directory. Private model filenames include the SHA, so an
  installed old model cannot masquerade as this export.

The [manifest](../assets/ai/model_manifest.json), Android verification,
development Ollama definition and [adapter](../lib/features/health/qwen_health_model.dart)
select the same updated artifact. The JNI bridge was rebuilt with the five-field
JSON grammar, 3,072 input-token limit, 512 output-token limit and 4,096-token
context. The pinned llama.cpp revision is unchanged.

## Behavior

Summary generation invokes the updated model for recorded evidence or a saved
fault-code reference. Chat supports code definitions, possible causes, symptoms,
PID definitions/units, RPM/fuel/mileage and maintenance questions. Vehicle/account
history supplies a bounded canonical topic anchor for follow-ups; old assistant
text is never evidence. Ordinary questions such as “Can I ignore B0006?” are
warning questions, not instruction attacks.

The model returns exactly `answer`, `intent`, `focus`, `evidence_ids` and
`needs_clarification`. The [host contract](../lib/features/health/vehicle_chat_contract.dart)
checks structure, routing, citations, measurements, timestamps and reviewed
wording. Invalid output/timeouts use verified saved facts and reference entries,
with an AI-unavailable notice. Urgent actions bypass inference. Stale, missing or
unsupported readings never become current measurements. The manual ChatML
preview remains separate and cannot change recorded evidence or model rules.

The export is English-only. The existing Malay fact renderer remains in use;
the original model answer is accessible through the original-English view.

## Reproduce

With the existing local AI toolchain, from the app root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tool/convert_vehicle_chat_model.ps1 `
  -AiWorkspace '<AI Feature Development folder>' `
  -SourceModel '<vehicle-chat-amd-20261203T005233Z/merged-f16 folder>'
powershell -NoProfile -ExecutionPolicy Bypass -File tool/prepare_qwen_android.ps1 `
  -AiWorkspace '<AI Feature Development folder>'
flutter build apk --release --target-platform android-arm64
```

Conversion refuses a different source export or a GGUF that differs from the
reviewed manifest. Scratch files are outside Flutter assets. GGUF weights and
native libraries remain Git-ignored, as before; reproduce them for a new checkout.

## Validation

The native bridge compiled and Flutter analysis passed. All **47 focused health
regression tests passed**, including the Generate/model-response widget test. Tests
cover the schema, old-model rejection, historical timestamps, missing/stale/zero
readings, references, follow-ups, warnings, timeouts, cancellation and summary UI.

The [live probe](../tool/vehicle_chat_live_probe_test.dart) ran the actual weights
on a localhost CPU llama.cpp server using Android's grammar and the app's Dart
adapter. **All five guarded cases passed:** four accepted generated answers
(DTC definition, follow-up causes, PID definition, zero RPM); stale RPM correctly
used the fixed fallback. This is not a comprehensive model-quality evaluation.

With a localhost llama.cpp server on port 18763, run:

```powershell
flutter test --no-pub tool/vehicle_chat_live_probe_test.dart
```

The separate [raw probe](../tool/verify_vehicle_chat_model.py) checks model output
without the Dart fallback and intentionally fails if any raw answer differs from
the reference contract. Its initial reduced-context run produced three exact
answers out of five. Neither test implies a new physical-device benchmark or
installation over the customer's existing app.

The final arm64 release APK built successfully (430,288,466 bytes). The
[APK verifier](../tool/verify_vehicle_chat_apk.py) confirmed the exact updated
model hash, matching export assets, new native output grammar and absence of
the old RPM model or Safetensors weights. The APK was not installed on a device.
