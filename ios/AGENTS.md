# Hushrelay iOS agent guide

This file covers `ios/`. The root [`AGENTS.md`](../AGENTS.md) covers the Rust desktop and CLI code.
Area specs live in [`docs/`](docs/); the doc for the area you touch is its spec.

## Dictation engines

Apple Speech and Parakeet are the only dictation engines on the phone. Nothing in `ios/` sends audio to a
server, and no setting turns that on. `scripts/check-ios-no-remote-dictation.py` (part of `scripts/check`) fails
when `ios/` names a relay provider, its endpoint or its host.

## Map

- **Neural context LM:** `HushrelayShared/FullKeyboard/ContextLanguageModel.swift`,
  `HushrelayKeyboard/KeyboardViewController+NeuralLM.swift`, `NeuralLM/README.md`, `scripts/convert-gboard-lm.py`.
- **Key hints:** `HushrelayShared/FullKeyboard/KeyboardHints.swift`, `KeyboardKeyPlaneView.swift`,
  `FullKeyboardPalette.swift`, `HushrelayMobileTests/FullKeyboardEngineTests+Hints.swift`,
  `HushrelayMobileTests/KeyboardHintRenderTests.swift`.
- **Space-bar cursor:** `HushrelayShared/FullKeyboard/SpaceCursor.swift`, `SpaceCursorLines.swift`,
  `Engine/FullKeyboardEngine+Trackpad.swift`, `HushrelayMobileTests/SpaceCursor*Tests.swift`.
- **Protected fields and the Passwords chip:** `HushrelayShared/FullKeyboard/KeyboardClipboard.swift`,
  `Autocorrect/`, `HushrelayMobileTests/PasswordsChipTests.swift`, `HushrelayMobileTests/KeyboardClipboardTests.swift`.
- **Incognito, one-shot keep and pruned Labs:** `HushrelayShared/RetiredLabs.swift`,
  `HushrelayMobile/Settings/ExperimentsSettingsPage.swift`, `HushrelayMobile/Settings/KeyboardSettingsPage.swift`,
  `HushrelayMobileTests/KeyboardIncognitoTests.swift`, `OneShotKeepTests.swift`, `RetiredLabsTests.swift`.
- **Caramel-2 talk back:** `CaramelTTS/` (Swift/MLX engine), `CaramelWeights/README.md` (untracked checkpoint), `HushrelayMobile/CaramelTalkBack.swift`, `HushrelayMobileTests/CaramelTalkBackTests.swift` (`docs/caramel-talkback.md`).

## Invariants

1. **Optional LM fallback:** the app and keyboard compile, pass tests and type cleanly when
   `NeuralLM/hushrelay-lm.bin` is absent or `HUSHRELAY_NEURAL_LM=0`.
2. **No weights in Git:** `NeuralLM/*.bin` is ignored. Never commit `hushrelay-lm.bin`, downloaded APKs or private
   typing fixtures.
3. **Protected fields first:** credential, email, one-time-code and card checks run before any autocorrect, neural LM,
   learning or clipboard-history path.
4. **Deterministic typing benchmarks:** pass `SWIFT_DETERMINISTIC_HASHING=1` and
   `TEST_RUNNER_SWIFT_DETERMINISTIC_HASHING=1` to `scripts/typing-gate.py`; without them scores drift between runs.
5. **Swift 5 test target:** `HushrelayMobileTests` stays on `SWIFT_VERSION: 5.0` in `project.yml` to avoid Swift 6.3.3
   compiler crashes on captured mutable test helpers. The app and keyboard stay on Swift 6.
6. **Docs follow code:** update the area doc in `docs/` (keyboard behaviour: `docs/keyboard.md`) in the same commit.

## Verification

```sh
python3 scripts/check-ios-no-remote-dictation.py   # from the repository root
cd ios && xcodegen generate
xcodebuild build -project HushrelayMobile.xcodeproj -scheme HushrelayMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
SWIFT_DETERMINISTIC_HASHING=1 TEST_RUNNER_SWIFT_DETERMINISTIC_HASHING=1 \
  python3 scripts/typing-gate.py run /tmp/hushrelay-gate en --destination "id=<SIM_UDID>"
```
