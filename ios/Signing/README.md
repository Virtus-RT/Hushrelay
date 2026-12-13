# Hushrelay iOS signing

This fork of [Virtus-RT/Hushrelay](https://github.com/Virtus-RT/Hushrelay) (MIT, Copyright (c) 2026 Christopher
Langton; see `LICENSE`) is configured for self-signing under your own Apple Developer account.

## Bundle IDs and App Group

By default the repo uses placeholder identifiers (`com.example.hushrelay` and `group.com.example.hushrelay`).
Before building for a physical device, replace them with your own reverse-DNS prefix:

- Bundle IDs: `HUSHRELAY_BUNDLE_ID_PREFIX` in `ios/project.yml` sets `<prefix>`, `<prefix>.keyboard`,
  and `<prefix>.widgets`.
- App Group: `group.<prefix>` in `ios/HushrelayMobile/HushrelayMobile.entitlements`,
  `ios/HushrelayKeyboard/HushrelayKeyboard.entitlements`, and `KeyboardBridge.appGroup` in
  `ios/HushrelayShared/KeyboardBridge.swift`.
- Setup check: `KeyboardSetupMonitor.keyboardBundleID` in `ios/HushrelayMobile/KeyboardSetup.swift`
  should match `<prefix>.keyboard`.

## Automatic signing (default)

`ios/project.yml` defaults to `HUSHRELAY_CODE_SIGN_STYLE: Automatic`. Set `DEVELOPMENT_TEAM` in
`ios/project.yml`, on the `xcodebuild` command line, or in Xcode's **Signing & Capabilities** tab
after running `xcodegen generate`.

## Manual signing & no-App-Group mode

`ios/project.yml` also exposes per-target overrides for scripted or CLI builds:

- `HUSHRELAY_CODE_SIGN_STYLE=Manual`
- `HUSHRELAY_PROFILE_APP`, `HUSHRELAY_PROFILE_KEYBOARD`, `HUSHRELAY_PROFILE_WIDGETS`
- `HUSHRELAY_APP_ENTITLEMENTS`, `HUSHRELAY_KEYBOARD_ENTITLEMENTS`

Two entitlements modes are supported:

- **With App Group (default):** `HushrelayMobile/HushrelayMobile.entitlements` and
  `HushrelayKeyboard/HushrelayKeyboard.entitlements` share settings and Parakeet models between the app and
  keyboard extension.
- **Without App Group:** pass `HUSHRELAY_APP_ENTITLEMENTS=Signing/none.entitlements` and
  `HUSHRELAY_KEYBOARD_ENTITLEMENTS=Signing/none.entitlements`. The keyboard falls back to its own
  container (Apple Speech for dictation, no settings shared with the host app), which lets you
  sign all targets with a wildcard or free personal provisioning profile.
