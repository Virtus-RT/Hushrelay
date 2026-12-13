# Test Builds

Every push to `dev` runs the [Test builds](https://github.com/Virtus-RT/Hushrelay/actions/workflows/test-builds.yml)
workflow (`.github/workflows/test-builds.yml`; run it by hand with **Run
workflow**). Open the latest green run: its summary links each download.
Artifacts are kept 14 days, and downloading one requires a GitHub login with
access to the repository.

```ts
hushrelay-test-<commit>-macos-arm64         // hushrelay-test-<commit>-arm64.dmg
hushrelay-test-<commit>-windows-installers  // hushrelay-setup-<version>-windows-<x64|arm64>.exe
hushrelay-test-<commit>-windows-x86_64      // bare hushrelay-<version>-windows-x64.exe
hushrelay-test-<commit>-windows-aarch64     // bare hushrelay-<version>-windows-arm64.exe
hushrelay-test-<commit>-linux-x86_64        // hushrelay-<version>-linux-x64 + .deb + .rpm
hushrelay-test-<commit>-linux-aarch64       // hushrelay-<version>-linux-arm64 + .deb + .rpm
```

None of these are code-signed, notarized, or published. They never update
themselves, so the signed release cannot replace the build you are testing.
GitHub wraps each artifact in a zip; unzip it first.

## macOS (Apple silicon, macOS 15 or later)

The test app is **Hushrelay Test.app** (bundle ID `ai.virtus.hushrelay.test`),
ad-hoc signed and never checks for updates. Its own name and bundle ID let it sit
beside a released `Hushrelay.app` without touching that app's permissions, login
item, or updates. It also keeps its own data: settings, models, History, and
meetings live in `~/Library/Application Support/hushrelay-test`, personal commands in
`~/.config/hushrelay-test`, and meeting Markdown in `~/Documents/Hushrelay Test Meetings`,
so it starts with onboarding and never reads or changes the installed Hushrelay's
data. Both apps listen to the same shortcut and microphone, so run one at a
time.

1. Quit Hushrelay from its menu-bar icon.
2. Open the DMG and drag **Hushrelay Test** to Applications.
3. Clear the download quarantine, which macOS otherwise reports as an app that
   cannot be opened or is damaged:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Hushrelay Test.app"
   ```

   Alternatively, open it once, then choose **Open Anyway** in System Settings →
   Privacy & Security.
4. Open Hushrelay Test and grant Microphone and Accessibility again. Ad-hoc
   signatures change with every build, so each new test build needs these
   grants again: remove the old **Hushrelay Test** entries in System Settings and
   add the new app.

To go back, quit Hushrelay Test, delete it, and open Hushrelay.

## Windows (10 or 11, x64 or ARM64)

The installer and executable are unsigned, so SmartScreen warns: choose **More
info**, then **Run anyway**. Smart App Control is stricter: it blocks an
unsigned setup engine, and turning it off cannot be fully undone without
resetting Windows. Use a VM, or a machine where it is already off; release
installers carry the signed engine and work with it on.

1. Quit Hushrelay from its tray icon.
2. Run `hushrelay-setup-<version>-windows-<x64|arm64>.exe`. It replaces an installed Hushrelay of
   the same or an older version in the usual per-user layout, and refuses to
   replace a newer one: uninstall that first from Apps & Features (settings are
   kept). Or skip the installer and run the bare `hushrelay-<version>-windows-<arch>.exe` from any folder.
3. The test build never self-updates. To return to the release, run the
   release installer from <https://virtusrt.ai/hushrelay>.

## Linux (x86_64 or ARM64)

Each Linux artifact includes the bare executable plus `.deb` and `.rpm` packages.
An installed Hushrelay starts through its systemd user unit, so launching the test
binary normally would just start the installed one. Run the test binary as the
instance directly instead:

```sh
hushrelay quit
chmod +x hushrelay-*-linux-<x64|arm64>
./hushrelay-*-linux-<x64|arm64> service   # runs Hushrelay in the foreground; Ctrl-C quits
./hushrelay-*-linux-<x64|arm64>           # in another terminal: opens the window
```

After Ctrl-C, `hushrelay` starts the installed Hushrelay again.

## Reporting

Include the commit from the artifact name, the OS and architecture, and the
logs: `~/Library/Application Support/hushrelay/logs/` on macOS,
`%LOCALAPPDATA%\hushrelay\logs\` on Windows, and
`~/.local/share/hushrelay/logs/` on Linux.
