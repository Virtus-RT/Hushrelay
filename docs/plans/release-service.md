# Hushrelay on the Anomaly release service

Contract between Hushrelay's release workflow (publishing) and Hushrelay's in-app updater
(client). The service and its rules are `anomalyco/release`
(`docs/protocol.md`, `docs/publishing.md`); this file pins Hushrelay's names.

## Names

```ts
https://virtusrt.ai/release/hushrelay/              the service (its dev stage, dev.virtusrt.ai/release, only tests the service)
├─ index.json                              download page and installers
└─ desktop/<channel>.json                  the manifest the app polls; channels stable, beta, dev
   └─ release.targets
      ├─ macos-arm64          Hushrelay.zip         ditto zip, root Hushrelay.app (updater)
      ├─ macos-arm64-dmg      Hushrelay.dmg         notarized DMG (download page)
      ├─ windows-x64          hushrelay.exe         bare executable (updater)
      ├─ windows-x64-cli      hushrelay.com         console entry point beside hushrelay.exe (updater)
      ├─ windows-x64-setup    HushrelaySetup.exe    Inno Setup installer (download page)
      ├─ windows-arm64        hushrelay.exe
      ├─ windows-arm64-cli    hushrelay.com
      ├─ windows-arm64-setup  HushrelaySetup.exe
      ├─ linux-x64            hushrelay             bare executable (updater, installer, AUR)
      ├─ linux-x64-deb        hushrelay.deb         Debian/Ubuntu package (package manager updates it)
      ├─ linux-x64-rpm        hushrelay.rpm         Fedora/openSUSE package
      ├─ linux-arm64          hushrelay
      ├─ linux-arm64-deb      hushrelay.deb
      └─ linux-arm64-rpm      hushrelay.rpm
```

Published names carry no version or target: each file lives at
`/release/hushrelay/files/<sha256>/<name>`, which tells them apart, and the service
serves it with `Content-Disposition: attachment; filename="<name>"`, so a
download is saved as `hushrelay`, `Hushrelay.dmg`, and so on. The builds and the GitHub
release mirror keep versioned names (`hushrelay-<v>-macos-arm64.dmg`, …), which
must be unique there; `.github/release/release-service.sh` maps them.
(`HushrelaySetup.exe`, not `Hushrelay Setup.exe`: the service's file names allow no
spaces.)

- App `hushrelay`, artifact `desktop`. `stable` is the public channel; every push
  to `dev` publishes `0.0.0-dev-<run number>` on the `dev` channel. `beta` is
  registered for later use.
- Every executable and archive is signed before upload (Developer ID +
  notarization on macOS, Authenticode on Windows); the service stores bytes and
  their size and SHA-256, and manifests are not signed. Linux executables
  carry an ed25519 signature over their SHA-256 as the `linux-<arch>-sig`
  target (`hushrelay.sig`), which the updater and installer require.
- Versions are `X.Y.Z` on stable. The service refuses an equal or lower
  version unless the current one is revoked.

## Distributions

Recorded in every release; package-manager entries gain `version` only after
that job succeeds (the `distribution` action):

| Kind | Fields | Command |
| --- | --- | --- |
| `direct` | | (updates itself) |
| `aur` | `package: hex-bin` | `yay -Syu hex-bin` |
| `brew` | `cask: anomalyco/tap/hex` | `brew upgrade --cask anomalyco/tap/hex` |
| `nix` | `attribute: github:Virtus-RT/Hushrelay` | `nix profile upgrade hushrelay` |

## Direct-install receipt

The installers write `install.json`
(`{"app":"hushrelay","artifact":"desktop","channel":"stable","method":"direct","root":"<root>"}`)
at the root of the user-owned install, and the client self-updates only when
it is present and the root is writable by this user alone:

- Linux: `~/.local/share/hushrelay/install.json` (`install-linux.sh`;
  `scripts/install-linux.sh` source builds write none and keep their
  `source-build` marker).
- Windows: `%APPDATA%\hushrelay\install.json` (`install-windows.ps1` and
  the Setup.exe).
- macOS: the client decides from the bundle's location (a writable,
  non-translocated `Hushrelay.app` is direct).

`HUSHRELAY_RELEASE_BASE_URL` (HTTPS only) points a build at another service origin
for local tests against a fixture service; nothing defaults to another
origin.

## Old clients (2.3.1 and earlier)

`https://virtusrt.ai/hushrelay/files/{linux-update.json,windows-update.json}` stay
frozen at 2.3.1 in the `hushrelay-production-files` bucket. `appcast.xml` is
`packaging/macos/legacy-appcast.xml`, served by the site build: one
informational item pointing at https://virtusrt.ai/hushrelay (see `docs/releasing.md`).

## Client

`src/updater.rs` (all three OSes) polls `<origin>/hushrelay/desktop/<channel>.json`
10 seconds after launch, hourly (the Dev channel every 10 minutes and when the window gains focus, at most once a minute), and on Check now, with `If-None-Match` and
`User-Agent: hushrelay/<channel>/<version>` (the build's own channel and version,
e.g. `hushrelay/dev/0.0.0-dev-171`, `hushrelay/stable/2.3.1`), which the service counts as
a running install; failed checks back off but never past hourly. It
decides with the protocol's client rules (`updater/protocol.rs`, which passes
the service's `test-vectors/` copied to `tests/fixtures/release-protocol`).
Versions are never compared: Hushrelay takes the channel's current release whenever
it is not the running build, identified on Linux and Windows by the
executable's SHA-256 (the target file itself) and on macOS by its exact
version. `required` releases skip the rollout. The checked channel is the
Update channel setting, else the channel the build was published on
(`HUSHRELAY_BUILD_CHANNEL`, stamped by Release; older builds: `dev` for a dev
version, else the receipt's). A setting other than the build's channel is a
switch: Settings, the Windows tray, and the macOS menu offer "Switch to
Stable 2.3.1", and nothing downloads until the user confirms.

```ts
install method              distribution   channel           acts on install
macOS writable Hushrelay.app      direct         stable            unzip beside it, codesign -R app/update-requirement.txt, swap at restart/quit
macOS read-only/translocated direct        stable            Download update → macos-arm64-dmg URL
Linux versions/ + receipt   direct         receipt's         copy into versions/<v>, switch current
Linux pacman / Nix          aur / nix      stable            show the distribution's command
Windows versions/ + receipt direct         receipt's         Authenticode (AUTHENTICODE_SIGNER), versions\<v>, current-version
source and test builds      (never check)
anything else               unknown        stable            Download update → notes_url
```

Target URLs are absolute-path references (`/release/hushrelay/files/<sha256>/<name>`)
resolved against the manifest URL (RFC 3986), so they keep the manifest's
host (`virtusrt.ai` or `dev.virtusrt.ai`). Downloads resume into `<support>/updates/<sha256>/` and are
checked against `size` and `sha256` before any other use. The rollout bucket
is `<support>/update-bucket`.
