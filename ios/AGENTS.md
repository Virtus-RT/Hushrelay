# Hushrelay iOS Agent Guide

This file covers the Hushrelay iOS keyboard fork in `ios/`. Read [`PRINCIPLES.md`](../PRINCIPLES.md) alongside this guide before making changes. Upstream Hushrelay's root [`AGENTS.md`](../AGENTS.md) covers the shared Rust desktop/CLI codebase.

## Scope & boundaries

- **Hushrelay lives in `ios/`** (plus `scripts/audit-ios-privacy.py`, root `README.md`, `PRINCIPLES.md`, and `skills/hushrelay-*`). Do not make incidental changes to upstream desktop, CLI, or Android files.
- **Canonical upstream:** `Virtus-RT/Hushrelay` on branch `dev` (there is no upstream `main`). Keep upstream commit history intact so `git merge upstream/dev` stays clean.
- **No weights or secrets in Git:** `ios/NeuralLM/*.bin` is gitignored. Never commit `hushrelay-lm.bin`, downloaded APKs/packs, private typing fixtures, Apple Team IDs, provisioning profiles, or personal hostnames/paths.

## Included skills

Load the matching skill in `skills/` before running its workflow:

- [`skills/hushrelay-fork-setup/SKILL.md`](../skills/hushrelay-fork-setup/SKILL.md) — Forking Hushrelay, configuring signing/bundle IDs/App Group (or no-App-Group mode), generating the Xcode project, and installing on an iPhone.
- [`skills/hushrelay-gboard-lm/SKILL.md`](../skills/hushrelay-gboard-lm/SKILL.md) — Pulling a signed Gboard Android APK, verifying its signature and manifest checksums, converting `en-840` to `ios/NeuralLM/hushrelay-lm.bin`, and A/B benchmarking it.
- [`skills/hushrelay-upstream-sync/SKILL.md`](../skills/hushrelay-upstream-sync/SKILL.md) — Monitoring `Virtus-RT/Hushrelay` `dev`, merging upstream commits into a personal Hushrelay fork, resolving Hushrelay conflict hotspots, and running the verification gate.

## Hushrelay-specific map (`ios/`)

- **Remote dictation:** [personal setup](relay/README.md), [providers](relay/providers.md), `HushrelayShared/AstraProvider.swift`, `AstraDictation.swift`, `AstraStream.swift`, `AstraUpload.swift`, `AstraRouting.swift`, `AstraStatus.swift` and `AstraDiagnostics.swift`. Keep the endpoint plist untracked. Run `AstraProviderTests`, `AstraDictationTests`, `AstraRoutingTests`, `AstraStreamTests`, `DictationStateMachineTests` and `node --test ios/relay/*.test.mjs`. On a Mac, `node ios/relay/check-stream.mjs` verifies provider selection, both Swift streaming protocols and a long Work context request against the relay using synthetic samples. Leave the private work profile outside the repository and iOS targets. Keep pre-stop model calls exclusive to **Transcribe during pauses**. Never return a partial transcript.
- **Neural context LM:** `HushrelayShared/FullKeyboard/ContextLanguageModel.swift`, `HushrelayKeyboard/KeyboardViewController+NeuralLM.swift`, `NeuralLM/README.md`, `scripts/convert-gboard-lm.py`.
- **Gboard-style key hints:** `HushrelayShared/FullKeyboard/KeyboardHints.swift`, `HushrelayShared/FullKeyboard/KeyboardKeyPlaneView.swift`, `HushrelayShared/FullKeyboard/FullKeyboardPalette.swift`, `HushrelayMobileTests/FullKeyboardEngineTests+Hints.swift`, `HushrelayMobileTests/KeyboardHintRenderTests.swift`.
- **Space-bar cursor (horizontal + vertical):** `HushrelayShared/FullKeyboard/SpaceCursor.swift`, `HushrelayShared/FullKeyboard/SpaceCursorLines.swift`, `HushrelayShared/FullKeyboard/Engine/FullKeyboardEngine+Trackpad.swift`, `HushrelayMobileTests/SpaceCursor*Tests.swift`.
- **Protected-field fencing & Passwords chip:** `HushrelayShared/FullKeyboard/KeyboardClipboard.swift`, `HushrelayShared/FullKeyboard/Autocorrect/`, `HushrelayMobileTests/PasswordsChipTests.swift`, `HushrelayMobileTests/KeyboardClipboardTests.swift`.
- **Incognito, one-shot keep & pruned Labs:** `HushrelayShared/RetiredLabs.swift`, `HushrelayMobile/Settings/ExperimentsSettingsPage.swift`, `HushrelayMobile/Settings/KeyboardSettingsPage.swift`, `HushrelayMobileTests/KeyboardIncognitoTests.swift`, `HushrelayMobileTests/OneShotKeepTests.swift`, `HushrelayMobileTests/RetiredLabsTests.swift`.
- **Signing & project spec:** `project.yml`, `Signing/README.md`, `Signing/none.entitlements`, `HushrelayMobile/HushrelayMobile.entitlements`, `HushrelayKeyboard/HushrelayKeyboard.entitlements`, `HushrelayShared/KeyboardBridge.swift`, `HushrelayMobile/KeyboardSetup.swift`.

## Invariants

1. **Branding gate:** Every user-facing string must say **Hushrelay**, not **Hushrelay**. Run `python3 ios/scripts/check-hushrelay-name.py source ios` before committing; `project.yml` also runs source and bundle checks during Xcode builds.
2. **Optional LM fallback:** Hushrelay must compile, pass tests, and type cleanly when `ios/NeuralLM/hushrelay-lm.bin` is absent or `HUSHRELAY_NEURAL_LM=0`.
3. **Protected fields first:** Credential, email, OTP, and card checks run before any autocorrect, neural LM, learning, or clipboard-history code path.
4. **Deterministic typing benchmarks:** Always pass `SWIFT_DETERMINISTIC_HASHING=1` and `TEST_RUNNER_SWIFT_DETERMINISTIC_HASHING=1` when running `ios/scripts/typing-gate.py`; without deterministic hashing, scores drift between runs.
5. **Swift 5 test target:** `HushrelayMobileTests` stays on `SWIFT_VERSION: 5.0` in `ios/project.yml` to avoid Swift 6.3.3 compiler crashes on captured mutable test helpers; `HushrelayMobile` and `HushrelayKeyboard` stay on Swift 6.
6. **Docs follow code:** Update the relevant area doc in `ios/docs/` (especially `ios/docs/keyboard.md`) in the same commit when keyboard behavior changes.

## Verification commands

```sh
# 1. Branding check (runs on macOS or Linux)
python3 ios/scripts/check-hushrelay-name.py source ios

# 2. Generate Xcode project and run unit tests (macOS with Xcode 26+ and XcodeGen)
cd ios
xcodegen generate
xcodebuild test -project HushrelayMobile.xcodeproj -scheme HushrelayMobile \
  -destination "id=<SIM_UDID>"

# 3. Deterministic typing gate (Tatoeba set; optional HUSHRELAY_GATE_HELD_OUT for custom sets)
SWIFT_DETERMINISTIC_HASHING=1 TEST_RUNNER_SWIFT_DETERMINISTIC_HASHING=1 \
  python3 scripts/typing-gate.py run /tmp/hushrelay-gate en --destination "id=<SIM_UDID>"

# 4. Compare without hushrelay-lm.bin
SWIFT_DETERMINISTIC_HASHING=1 TEST_RUNNER_SWIFT_DETERMINISTIC_HASHING=1 \
  TEST_RUNNER_HUSHRELAY_NEURAL_LM=0 \
  python3 scripts/typing-gate.py run /tmp/hushrelay-gate-nolm en --destination "id=<SIM_UDID>"
```
