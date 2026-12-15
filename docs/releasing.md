# Releasing Hushrelay

One run of the **Release** workflow (`.github/workflows/release.yml`)
builds, signs, and publishes every platform from one commit to the Anomaly
release service (`anomalyco/release`, `https://dl.hushrelay.dev/release`). Hushrelay's
names on the service are in [`plans/release-service.md`](plans/release-service.md).
The service's dev stage, `https://dl-dev.hushrelay.dev/release`, is only for testing
the release service itself: Hushrelay never publishes to it or reads from it. Builds
are tested before stable on the production service's `dev` channel.

Like OpenCode's release, building is split from everything that holds a
secret. `.github/workflows/` (Release, Deploy) and
`.github/release/` are the security boundary:

- **Build jobs** run repository code (cargo, build.rs, bun, makepkg, brew)
  with no environment, no secret, and no id-token, and make unsigned files.
- **Sign and publish jobs** run in the `release` environment, and the site
  deploy in `dev` or `production`. They check out only
  `.github/release/` (sparse checkout), and run only those scripts and
  SHA-pinned actions, on artifacts they treat as data. They never build,
  install dependencies, or run repository code or the artifacts. The one
  installed tool is the cf CLI that deploys the site, pinned with its
  integrity hashes in `.github/release/cf/package-lock.json` and installed
  with `npm ci --ignore-scripts` before the token is in the step's
  environment.
- **Artifacts** each carry a `SHA256SUMS`; the job that made one reports that
  manifest's digest as a job output, and every job that downloads it checks
  the digest and every file (`.github/release/verify-artifacts.sh`), so
  nothing swapped in between jobs is signed or published.

```ts
Release (push to dev: dev channel; workflow_dispatch on dev: channel check | dev | stable)
├─ plan                     .github/release/plan.sh: version, channel, tag, notes
├─ build                    build-desktop.yml: Linux x64 + ARM64 (Ubuntu 24.04) executables, .deb,  [build]
│                           .rpm (installed and run on Ubuntu and Fedora); Windows x64 + ARM64
├─ build-macos              Hushrelay.app as dev.hushrelay.macos, ad-hoc signed (HUSHRELAY_RELEASE_UNSIGNED)             [build]
├─ sign-macos               Developer ID inside-out, notarize + staple, ZIP + DMG (sign-macos.sh)     [release]
├─ verify-macos             validate-app.sh, Gatekeeper, updater requirement, launch                 [build]
├─ sign-windows             Azure Artifact Signing of both hushrelay.exe, Authenticode check                [release]
├─ setup-engine             windows-setup-engine.yml (signed runs): the unsigned setup engine      [build]
│                           ISCC asks to sign
├─ sign-windows-engine      Azure Artifact Signing of that setup engine (Smart App Control)            [release]
├─ installers               windows-installers.yml: Setup.exe around them + the signed engine,        [build]
│                           tested on x64 + ARM64
├─ sign-windows-installers  Azure Artifact Signing of both Setup.exe                                  [release]
├─ check-linux, -macos,     stable, check: the full suites on the candidate (check-<os>.yml, called   [build]
│  -windows                 here; pull requests only compile, dev pushes run no checks)
├─ onboarding               stable, check: scripts/check-onboarding.sh (scene goldens + a first run   [build]
│                           in a clean data folder, Linux). Stable publishes only once these four pass
├─ publish                  OIDC: every signed target, then the release (release-service.sh); Nix     [release]
├─ github                   last: tag v<version> on the released commit (tag-release.sh), then the    [contents: write]
│                           GitHub release mirror (publish-github-release.sh); GITHUB_TOKEN only.
│                           check: pushes and deletes a throwaway v0.0.0-test-<run> tag
├─ aur-stage → aur          stable: makepkg + install from the published files → push-aur.sh          [build → release]
├─ homebrew-stage → homebrew stable: render + brew style/audit → push-homebrew.sh                     [build → release]
├─ record-aur, record-brew  OIDC: the package manager serves the version                              [release]
└─ dev-notes-stage → dev-notes  dev: PR titles since the last dev build (release-dev-notes.sh) →     [build → contents: write]
                            dev-notes.json on the dev-notes branch (publish-dev-notes.sh)
```

Without the macOS signing values, dev and check runs go on without macOS (the
summary says so); stable fails. Windows is the exception: it is unsigned by
policy (below), and every channel, stable included, goes on without Windows
targets. To deploy the site after a stable release, run **Deploy**
(`deploy.yml`) from `production`.

### Signing values (`release` environment)

- macOS: AWS Secrets Manager secrets `hushrelay/release/apple-signing-certificate`
  (base64 `.p12`, no password, with the Developer ID Application identity for
  team `YG8TW2523B`) and `hushrelay/release/apple-notary-key` (the App Store
  Connect API `.p8`), read through `role/github/hushrelay-release` (see
  [Secrets](#secrets)), and environment variables `APPLE_NOTARY_KEY_ID` and
  `APPLE_NOTARY_ISSUER_ID`. `macos-credentials.sh` imports them into a
  throwaway keychain and prints nothing secret.
- Windows: **unsigned by policy.** The archived Azure Artifact Signing path
  (`sign-windows`, `sign-windows-engine`, `sign-windows-installers`) stays in
  `release.yml` but is unconfigured: the `release` environment sets none of
  the `AZURE_*` variables (`AZURE_CLIENT_ID`, `AZURE_TENANT_ID`,
  `AZURE_SUBSCRIPTION_ID`, `AZURE_TRUSTED_SIGNING_ENDPOINT`,
  `AZURE_TRUSTED_SIGNING_ACCOUNT_NAME`,
  `AZURE_TRUSTED_SIGNING_CERTIFICATE_PROFILE`), so each run skips Windows
  signing, publishes no Windows targets, and says "No Windows targets" in its
  summary. Turning it on needs an Azure account and the setup in
  [`windows-signing.md`](windows-signing.md).

### Release tags

`v*` tags are not restricted: tags trigger nothing. The final `github` job
pushes `v<version>` with the built-in `GITHUB_TOKEN` (`contents: write` on
that job only, no environment).

### Who can change the boundary

`.github/CODEOWNERS` names @slashdevcorpse for the whole boundary in `AGENTS.md`:
`/.github/`, `/src/updater*`, `/app/update-requirement.txt`, `*.entitlements`, the
release and signing scripts (`/scripts/release*`, `publish*`, `sign*`, `notarize*`,
`macos-signing*`, `validate-app*`, `check-ca-roots*`), and
`/infra/aws/hushrelay-release.yml`. `.github/agent-policy/check.ts` (`OWNER_PATHS`)
fails agent pull requests that touch the same paths. GitHub has no push rulesets
(file-path restrictions) for public repositories, so the lock is the branch
ruleset "release boundary (.github needs @slashdevcorpse)" on `dev` and `production`:
pull requests only, with code-owner review, and @slashdevcorpse as the one bypass actor.
Repository admins can still change rulesets.

## The release bucket

There is no release service Worker: the `publish`, `record-aur`, and
`record-brew` jobs write R2 bucket `hushrelay-release` (Cloudflare account
`85522117cac12c33f09aaafef7da2190`) directly, and `https://dl.hushrelay.dev`
serves it as the bucket's custom domain (`infra/cloudflare/hushrelay-edge.sh`).
`.github/release/release-service.sh` does the writing, with R2 S3 credentials
of a Cloudflare token that can read and write only that bucket
(`hushrelay/release/r2-publish-credentials`, read through
`role/github/hushrelay-release` like every other secret). Keys under
`release/hushrelay/`:

```ts
files/<sha256>/<name>        each file, immutable, Content-Disposition attachment; <name>
desktop/<channel>.json       the manifest (schema 1; sequence +1 on every write; Cache-Control no-cache)
desktop/<channel>/<target>   a copy of the channel's current <target>, for the site's /download links
```

Like OpenCode, every run uses one environment, `release`, with no required
reviewer. The Release planner sends pushes to the dev channel; stable
requires an explicit dispatch. Beta is reserved for future use.

The site deploy does not use `release`: it runs in the environment of the
site it deploys, so dev pushes never hold a token that can write the
production site.

| Environment | Branches | Reviewers | Used by | AWS role |
| --- | --- | --- | --- | --- |
| `release` | `dev` | none | Release sign and publish jobs, aur-check | `role/github/hushrelay-release` |
| `dev` | `dev` | none | Deploy, from `dev` | `role/github/hushrelay-dev` |
| `production` | `production` | none | Deploy, from `production` | `role/github/hushrelay-production` |

`release` signs and ships builds; `dev` and `production` hold everything the
repo runs in that stage.

`publish` uploads each file under `files/<sha256>/<name>` (skipping a key
already stored; `aws s3 cp` splits large files into parts) and downloads it
back from `https://dl.hushrelay.dev` to compare the bytes, then writes the
manifest naming each target by URL, size and hash, with distributions `direct`, `aur` (`hex-bin`), `deb-x64`,
`deb-arm64`, `rpm-x64`, `rpm-arm64`, `brew` (`anomalyco/tap/hex`), and `nix`.
A rerun of the channel's current version succeeds only when the manifest
already names exactly these files. It then copies each target to the
channel's alias key and deletes aliases of targets this release lacks.
Package-manager entries gain a version only once that package manager serves
it: `nix` and the `deb`/`rpm` kinds at publish (the flake builds the release
commit; the packages are files of the release), `aur` after the push, and
`brew` after the cask push. Manifests are not signed;
clients check HTTPS, each file's size and SHA-256, and the OS code signature
(Developer ID on macOS, Authenticode on Windows), and on Linux the ed25519
signature of each executable (`<target>-sig`, `hushrelay/release/linux-signing-key`,
public key `.github/release/linux-signing.pub`).

## Homebrew

`packaging/homebrew/hushrelay.rb` is the cask `anomalyco/tap/hex`: the `dev.hushrelay.macos`
app from the release's `macos-arm64-dmg` file URL and SHA-256, `auto_updates
true` (Hushrelay updates any writable `Hushrelay.app` itself), a livecheck on the stable
manifest, and zap paths for the new identity and the shared `hushrelay` data folder.
The `homebrew-stage` job renders it on a macOS runner and runs `brew style`
and `brew audit --cask --strict --online` in a local copy of the tap, without
secrets; the `homebrew` job pushes that verified file with the tap deploy key
(`.github/release/push-homebrew.sh`). Stable releases only.

## Channels

- `check` (the dispatch default, run from `dev`) builds, signs, and verifies
  every platform as `0.0.0-dev-<run number>` in `release` and publishes
  nothing anywhere: a dry run of the build and packaging.
- `dev` publishes a build of `dev` to the production service's `dev`
  channel (`https://dl.hushrelay.dev/release/hex/desktop/dev.json`), which installs
  set to the Dev update channel follow and `https://hushrelay.dev/download/dev`
  links. Every push to `dev` runs it, except pushes that change only `docs/`,
  `site/`, or Markdown; a running dev release always finishes, and only the newest push that lands meanwhile waits to run next (GitHub drops the ones between), and
  `gh workflow run release.yml --ref dev -f channel=dev`
  runs it by hand. It runs in `release`, which needs no approval. Each dev
  build's notes are the titles of the PRs merged since the previous dev
  build, without CI fixes and changes outside the app
  (`scripts/release-dev-notes.sh`); once the build is published they replace
  `dev-notes.json` on the one-commit `dev-notes` branch
  (`.github/release/publish-dev-notes.sh`, GITHUB_TOKEN only), which
  `https://hushrelay.dev/files/dev-notes.json`, the changelog at
  `https://hushrelay.dev/dev` (the dev release's `notes_url`), and the app's
  Restart to update read. A one-commit branch, not a bucket: the file changes
  without a credential and the site Worker serves it. The
  version is `0.0.0-dev-<run number>`, as OpenCode numbers its dev builds.
  Versions are display text that nothing compares: each channel has one
  current release and installs follow it, so a dev build below 2.3.1 is fine,
  and a rollback is making an earlier release current (the service's
  `promote` with a history `sequence`, or Make current in its admin panel).
  Every build is stamped with its channel (`HUSHRELAY_BUILD_CHANNEL`); an install
  whose Update channel setting names another channel offers that channel's
  current release ("Switch to Stable 2.3.1") and switches only once the user
  confirms. Source, local (`HUSHRELAY_LOCAL_BUILD=1`) and test builds never check or offer
  a switch. The first build after this change, 2.3.2-dev.<run> on
  2026-10-27, carried the new client to installs whose older client took only
  higher versions; every build since is `0.0.0-dev-<run>`. It publishes only signed builds, because the
  updater checks signatures: until `release` has the Apple secrets it has
  no macOS targets, and while Windows stays unsigned by policy (no `AZURE_*`
  variables) it has no Windows targets (the run summary says so); Linux needs no signing. It
  publishes only the release: no GitHub release, AUR, Homebrew, Nix record,
  or site deploy. Publishing a dev build is not a release: it leaves
  `production` and the stable channel alone. Installs on
  the Dev channel check every 10 minutes and when the window opens or gains
  focus (at most once a minute), so a push reaches them within minutes of its
  run finishing.
- `stable`, dispatched from `dev` (`gh workflow run release.yml
  --ref dev -f channel=stable`), publishes the crate
  version from `Cargo.toml` to `https://dl.hushrelay.dev/release`, the AUR, and
  Homebrew. It needs every platform signed and `docs/releases/<version>.md`,
  and refuses a version already tagged `v<version>` or `app-v<version>`.
  Tags trigger nothing. Only last, once every platform and the release
  service published, the `github` job tags `v<version>` on the released
  commit with `GITHUB_TOKEN` and the GitHub release `v<version>` (GitHub's
  "Latest"; SDK releases never take it) mirrors the files. A failed run leaves no tag. Releases through
  2.3.1 used `app-v<version>` tags, which stay as history. Deploy the
  production site afterwards with Deploy.

To ramp, halt, roll back, or force an update, use the service's actions
(`rollout`, `halt`, `promote` with a history `sequence`, `required`;
`anomalyco/release` docs/publishing.md) from the admin panel or a job with
the same OIDC identity.

## Cutting a release

Publish from `dev`. `production` is for site deploys only and moves by
fast-forward from `dev`.

A stable release is one Release Radar thread in `#abattoir`: the pre-flight
and the draft notes are posted there, Kit or @slashdevcorpse approves there, and the
announcement closes it. Steps 1 and 2 need no one's go-ahead and publish
nothing; nothing after them starts before the approval in step 3.

```ts
Release Radar (one #abattoir thread per stable release)
├─ 1 pre-flight   Release, channel: check, on the tip of dev        publishes nothing
├─ 2 draft        prep PR: version bump + docs/releases/<version>.md
├─ 3 approve      check run, onboarding scenes, and notes in the thread → go from Kit or @slashdevcorpse
├─ 4 release      merge the prep PR → Release, channel: stable → tag v<version>
├─ 5 site         fast-forward production → Deploy → download buttons and /changelog
└─ 6 announce     the thread gets the changelog and GitHub release links
```

1. Pre-flight. Dispatch Release on `dev` with `channel: check`
   (`gh workflow run release.yml --ref dev -f channel=check`). It builds,
   signs, and verifies every platform, runs the full Linux, macOS, and
   Windows suites and the onboarding gate (`scripts/check-onboarding.sh`),
   and publishes nothing. Every push to `dev` has already published its
   dev-channel build (`https://dl.hushrelay.dev/release/hex/desktop/dev.json`), so
   installs on the Dev update channel are running the candidate.
2. Draft. Open the prep pull request: bump `version` in `Cargo.toml` (and
   `Cargo.lock`) and add `docs/releases/<version>.md`. That file is the
   release's notes everywhere: the GitHub release's body and the release's
   entry on `https://hushrelay.dev/changelog`
   (`site/src/changelog.ts`: a `## Hushrelay <version>` title, `###` sections such
   as new, labs, and fixes, bullets, and `>` callouts for upgrade notes).
3. Approve. Post the check run, the onboarding result with its scene images,
   and the prep pull request in the release's `#abattoir` thread. A stable
   release needs an explicit go there from Kit or @slashdevcorpse.
4. Release. Merge the prep pull request, confirm it is the tip of `dev`, and
   dispatch Release on `dev` with `channel: stable`
   (`gh workflow run release.yml --ref dev -f channel=stable`); check the
   run's SHA. It runs the suites and the onboarding gate again on that commit,
   and after publishing tags it `v<version>`.
5. Site. Fast-forward `production` to the released commit. Deploy rebuilds
   the site there: the download buttons read the new stable release from the
   service, and `/changelog` gains the release from its notes file, with
   nothing to edit by hand. `README.md` links the version-less
   `/download/<target>` routes, so it needs no bump. `docs/releases/` is
   not a site deploy path: dispatch Deploy on `production` when the
   fast-forward brought no `site/` change.
6. Announce. Reply in the thread with
   `https://hushrelay.dev/changelog#<version>` and the GitHub release once the
   site shows the release.
7. First release on the service only: set the informational item's version in
   `packaging/macos/legacy-appcast.xml` (a 2.4.0 / build 20400 placeholder) to
   the release, push it, deploy the old hosts' redirect, and publish the
   item for 2.3.1 Macs (both below, "Transition from Kit's hosting").

The Anomaly-signed macOS bundle uses `dev.hushrelay.macos` (SDK helper
`dev.hushrelay.macos.service`, virtual microphone driver `dev.hushrelay.macos.microphone.driver`,
test build `dev.hushrelay.macos.test`). Compared to 2.3.1 (`com.kitlangton.hex2`),
macOS treats `dev.hushrelay.macos` as a new app (fresh Microphone, Accessibility,
Screen & System Audio Recording, Launch at login, and `DisableUpdates`
managed-preference domain), while settings, history, and models live in `hushrelay`
(2.3.1's `voice-control` is not imported).

Versions are display text and never compared: each channel has one current
release, which installs follow.

## Hosting

Hushrelay's site lives at the root of `hushrelay.dev` (`dev.hushrelay.dev` for the dev site),
and the release service is `dl.hushrelay.dev/release` (`dl-dev.hushrelay.dev/release` for its
dev stage). `site/cloudflare.config.ts` defines both environments; `--mode`
picks one:

```ts
cloudflare.config.ts (cf deploy --prebuilt --mode <mode>, from CI only)
├─ production: Worker hushrelay-production-site  route hushrelay.dev/*                 bucket hushrelay-production-files
└─ dev:        Worker hushrelay-dev-site         route dev.hushrelay.dev/*             bucket hushrelay-production-files

https://hushrelay.dev/                      the site; downloads read the service's stable manifest at build time
├─ download/dev                            302 to the dev channel's macos-arm64-dmg, read per request
├─ dev                                     the dev builds' changelog, rendered per request from the dev-notes branch
├─ changelog                               the stable changelog, built with the site from docs/releases/<X.Y.Z>.md
├─ install-linux.sh, install-windows.ps1   the installers, copied from .github/release/ at build time
└─ files/                                  the one owner of every release file (below)
   ├─ install-linux.sh, install-windows.ps1, appcast.xml   built and served with the site
   ├─ dev-notes.json                                        the Release workflow's dev-notes branch
   └─ *-update.json, releases/…                             frozen 2.3.1 history, read-only from the bucket
```

Both Workers bind `hushrelay-production-files` because the frozen 2.3.1 history is
the same for both and is only read; CI holds no R2 credential. The bucket's
old `install-linux.sh`, `install-windows.ps1`, `appcast.xml`, and
`dev-notes.json` objects are no longer read once this is deployed; delete
them after the cutover. The site's
download links come from `site/scripts/release-data.ts`, which reads the
stable manifest of the mode's service when the site builds; until the
service has a stable Hushrelay release they name the frozen 2.3.1 downloads. The
installers fetch the stable manifest, download their target, check its size
and SHA-256, and write the direct-install receipt.

`/download/dev` is the permanent team link to the newest Mac dev build:
the Worker reads its host's service `dev.json` on every request and redirects
to the `macos-arm64-dmg` file, or answers 404 with a plain message when no dev
release (or no Mac build of it) exists. The release service is another Worker
on the hushrelay.dev zone, so the site Worker sets the `global_fetch_strictly_public`
compatibility flag for that fetch to reach it. A DMG install updates itself
from the dev channel because it was built for that channel; installs from
the stable link switch in Settings › General › Update channel, after
confirming the switch.
The route ships with the Worker, so it goes live on each site when Deploy
deploys a commit that contains it.

Deploys run only from CI (`.github/workflows/deploy.yml`, Deploy): a push to
`dev` or `production` that touches a site deploy path deploys that site.
Deploy can also be dispatched from either branch; the mode always
follows the branch. Deploy is split like Release:

```ts
Deploy (mode = branch: dev | production)
├─ build    bun install + site/scripts/build.ts --mode <mode>, no environment or secret;   [build]
│           uploads site/.cloudflare/output (Build Output) with its SHA256SUMS digest
├─ deploy   sparse checkout of .github/release/; npm ci the pinned cf CLI; verify the           [<mode>]
│           artifact's digest; mint a 15-minute Cloudflare token; deploy-site.sh <mode>
└─ verify   the live site answers 200 and bun run check:downloads, no secret               [build]
```

The site's Worker code and assets come from repository code anyone with push
access can merge, so `.github/release/deploy-site.sh` treats the artifact as
untrusted: it deploys only the Build Output files, and only if the root config
is a non-preview build of that mode and the Worker config is exactly that
mode's Worker (`hushrelay-dev-site` or `hushrelay-production-site`), its `hushrelay.dev`
route, `workersDev`/`previewUrls` off, and the bindings `ASSETS`, `FILES`
(`hushrelay-production-files`, read for the frozen history), and `CANONICAL_HOST`.
Any other Worker name, route, binding, key, Worker, or Container is refused: a
binding would give the Worker access to another resource, and the token can
write every Worker. A change to those parts of `site/cloudflare.config.ts`
therefore needs the matching change in `deploy-site.sh` (@slashdevcorpse).

Set once on account `85522117cac12c33f09aaafef7da2190` by
`infra/cloudflare/hushrelay-edge.sh`, because the config only binds them:
the files bucket (`cf deploy` provisions only unnamed bindings; a missing
named bucket fails the deploy) and a hushrelay.dev `http_config_settings` rule that
turns off Browser Integrity Check for `/files/` on both hosts (it returned
403 to Python's default user agent). The site build serves the installers and
the appcast; the bucket only holds the frozen 2.3.1 feeds and artifacts, which
the Worker reads and never writes.

One stored, scoped token:

- `deploy` runs in `<mode>`, assumes `role/github/hushrelay-<mode>`
  (a 15-minute session, only a step output that the token step alone
  receives; cf never sees it), then runs `.github/release/cloudflare-token.sh`, which reads
  `hushrelay/release/cloudflare-deploy-token` from Secrets Manager (the only secret those roles
  can read) and checks it with Cloudflare. That account-owned token has Workers Scripts Write,
  Workers R2 Storage Read and Account Settings Read on the account, and Zone Read, Workers Routes
  Write and DNS Write on zone `hushrelay.dev` only. The script masks it before writing
  `steps.cloudflare-token.outputs.token`, and only the Deploy step receives it
  as `CLOUDFLARE_API_TOKEN`. Workers Scripts Write covers every Worker on the account, so
  `deploy-site.sh`'s Worker-name check is what keeps a deploy to its own Worker.

## Old clients (2.3.1 and earlier)

`https://hushrelay.dev/files/` keeps serving the 2.3.1
`linux-update.json`, `windows-update.json`, `windows-aarch64-update.json`,
and their files from `hushrelay-production-files`, frozen: nothing updates them
anymore, and those installs see no update on their own. The site Worker reads
the bucket binding; no CI job writes it. The new Hushrelay is effectively a new
app (new updater, and on macOS a new bundle ID), so:

- **macOS:** the appcast at `/files/appcast.xml` is
  `packaging/macos/legacy-appcast.xml`, served by the site build: one
  informational item that tells 2.3.1 users to download the new Hushrelay from
  https://hushrelay.dev (no enclosure, so Sparkle installs nothing). Edit that
  file and push; Deploy serves it. Superseded (2026-11-02): the 2.3.1
  (`com.kitlangton.hex2`) and Swift (`com.kitlangton.Hex`) feeds offer the
  released `Hushrelay.app` ZIP signed with their shared EdDSA key
  (`CFBundleVersion` >= 30300, `sparkle:minimumSystemVersion` 15.0, `arm64`),
  so Sparkle's Install Update replaces the old app in place; once setup is
  ready, `dev.hushrelay.macos` asks any running retired Hushrelay bundle to quit without
  importing Swift data. Keep `SUPublicEDKey` in `app/Info.plist`
  (`scripts/validate-app.sh` enforces it).
- **Windows signer:** the updater accepts only a Valid Authenticode signature
  whose signer is `AUTHENTICODE_SIGNER` in `src/updater/windows.rs` (OpenCode's
  Artifact Signing subject). Windows is unsigned by policy today, so no
  Windows build publishes or updates; if Azure signing is ever configured,
  check the first Azure-signed build's subject against it before a stable release.
- **Linux and Windows:** the feeds stay at 2.3.1; the site and README tell
  users to reinstall. Every Linux executable Release publishes is signed with
  Hushrelay's own ed25519 key (`hushrelay/release/linux-signing-key`, generated
  2026-12-15; `.github/release/sign-linux.sh`), not the key 2.3.1's feeds were
  signed with, so Linux builds that trust the older key must reinstall.

### Transition from Kit's hosting

Releases up to 2.3.1 compiled `https://downloads.hex.kitlangton.dev` (Kit's
personal `hex-releases` bucket; the website and installers used the `.com`
alias); later 2.3.x builds compiled `https://hushrelay.dev/files`. Builds on
the release service compile `https://dl.hushrelay.dev/release`.

- `hushrelay-production-files` was seeded with byte copies of every object the old
  bucket served (the 2.3.1 feeds and artifacts, installers, the appcast, DMGs, Sparkle
  ZIPs, and Setup.exe installers).
- Both hosts are custom domains of `hex-releases` in Kit's personal
  Cloudflare account and serve the bucket directly until the redirect is
  deployed. The redirect is the Worker in `packaging/legacy-downloads/`
  (`hex-legacy-downloads`, routes `downloads.hex.kitlangton.dev/*` and
  `downloads.hex.kitlangton.com/*` → `https://hushrelay.dev/files/<path>`,
  302, path and query preserved). Deploy it with Kit's personal Wrangler
  login, before the appcast at `/files/appcast.xml` gains the notice, so
  old installs reach it on either host:

  ```sh
  bunx wrangler@latest deploy --config packaging/legacy-downloads/wrangler.jsonc
  ```

  It changes no bytes old installs get (`hushrelay-production-files` holds copies
  of everything the bucket served), so it may go up before the notice.
  Sparkle and the Linux/Windows updaters (curl `--location`, HTTPS-only
  redirects, since the first updater) follow it, so those installs read the
  frozen 2.3.1 feeds and, once published, the informational appcast item. The
  The same Worker also redirects the legacy website hosts (`hex.kitlangton.dev`
  and `.com`, Custom Domains moved from `hex-voice-site`) with 301s to
  `https://hushrelay.dev/` (`/download` → `macos-arm64-dmg`, installer scripts →
  `/files/<name>`). The redirect must stay up while old installs remain;
  `wrangler delete` with the same config takes it down (reattach the website
  domains to `hex-voice-site` if rolling back).
- Kit's bucket stays as it is, frozen at 2.3.1, with its
  `pub-089d681d41754031a4aefa7017d8c2fb.r2.dev` endpoint: builds 2.0.9–2.1.16
  read that URL directly (no redirect is possible there), update to 2.3.1,
  and reach the new origin from there.
- Without the redirect, 2.3.1 Macs read the bucket's own `appcast.xml` and
  never see the informational item.

## Secrets

Release secrets live in AWS Secrets Manager in account `640423781781`, `us-east-1`. The
CloudFormation stack `hushrelay-release` (`infra/aws/hushrelay-release.yml`) owns them, their
customer managed KMS key (`alias/hushrelay-release`, rotation on, `Retain`), and the OIDC role
`arn:aws:iam::640423781781:role/github/hushrelay-release`. Jobs in the `release` environment
(limited to the `dev` branch, with no required reviewer) assume that role with GitHub OIDC and
fetch only what they use. Its trust policy admits only `repo:Virtus-RT/Hushrelay:environment:release`
on `refs/heads/dev` (repository id `1488941241`, audience `sts.amazonaws.com`); its one inline
policy allows `secretsmanager:GetSecretValue` on the six secrets below and `kms:Decrypt` on the key
through Secrets Manager only. Each secret's resource policy denies every other principal. The
owner puts each value from a file (see [Release secrets (AWS)](#release-secrets-aws)).

| Secret (`hushrelay/release/…`) | Use |
| --- | --- |
| `apple-signing-certificate` | Developer ID Application certificate, base64 `.p12`, no password (team `YG8TW2523B`); `sign-macos`. Empty: the App Store Connect API refuses to create Developer ID certificates for a key that is not the Account Holder's (403 "This operation can only be performed by the Account Holder."), so the Account Holder creates it in the developer portal |
| `apple-notary-key` | App Store Connect API key `.p8` for notarytool and TestFlight uploads; `sign-macos` (with vars `APPLE_NOTARY_KEY_ID`, `APPLE_NOTARY_ISSUER_ID`) |
| `apple-distribution-certificate` | Apple Distribution certificate for iOS and App Store builds: JSON `p12_base64` (3DES/SHA1 `.p12`), `password`, `certificate_id` (`6JL6A4C33R`, created 2026-12-15 through the App Store Connect API, expires 2027-12-15), `type`, `name`, `expires` |
| `google-play-service-account` | Google Play Developer API service account JSON for AAB uploads |
| `google-play-upload-keystore` | Android Play App Signing upload keystore (base64 JKS and key properties JSON) |
| `cloudflare-deploy-token` | scoped Cloudflare API token for the site deploys (Deploy, roles `github/hushrelay-dev` and `github/hushrelay-production` only) |
| `linux-signing-key` | ed25519 PEM; signs each Linux executable (`<target>-sig`), public key `.github/release/linux-signing.pub`, `.github/release/install-linux.sh` and `src/updater/linux.rs`; `publish` |
| `r2-publish-credentials` | R2 S3 credentials (JSON `access_key_id`, `secret_access_key`) of a Cloudflare token that reads and writes only bucket `hushrelay-release`; `publish`, `record-aur`, `record-brew` |

Other values the release reads:

| Value | Use |
| --- | --- |
| vars `AZURE_*` | Authenticode (docs/windows-signing.md); none are set, so Windows is unsigned by policy |
| `shared/AUR_SSH_KEY` | pushes `hex-bin`; one key for every Anomaly AUR package (`github-actions-hex-aur`) |
| `shared/HOMEBREW_TAP_DEPLOY_KEY` | pushes `Casks/hex.rb`; one deploy key on `anomalyco/homebrew-tap` for every app (`anomaly-release`) |
| `SPARKLE_ED_PRIVATE_KEY` | old 2.3.1 appcast key; unused, kept for old clients |

The `shared/*` keys are not in the `hushrelay-release` stack, and the deployed role's policy does
not grant them: the AUR and Homebrew steps (stable only) cannot read them until they move into
`hushrelay/release/*` through the stack.

Credentials are step-scoped. `configure-aws-credentials` runs with
`output-env-credentials: false`, so the 15-minute AWS session is only a step output, passed
to the one step that needs it; that step reads its secrets with
`.github/release/with-secrets.sh`, which masks them, drops the AWS session, and runs the one
script that uses them. Nothing goes to `$GITHUB_ENV`, so no other step of the job (downloads,
notarytool, Azure signing, the release service) holds the AWS session or a secret. The Azure
signing action runs with `cache-dependencies: false`: the Actions cache is shared with build
jobs that run repository code.

`dev` and `production` hold no secrets. Their roles,
`role/github/hushrelay-dev` and `role/github/hushrelay-production` (same stack; each trusts only
its own environment and branch), can read only `hushrelay/release/cloudflare-deploy-token`
(`.github/release/cloudflare-token.sh`).

## Linux packages

- **Direct install** (`curl -fsSL https://hushrelay.dev/files/install-linux.sh | sh`,
  copied from `.github/release/install-linux.sh` at the site build and served
  by the site Worker; stable, or dev until there is a stable release): the
  user-local version layout plus the `install.json` receipt; it updates
  itself from the service's manifest and the window offers "Update" (restart
  into the staged version). Deploy runs the installer test before it
  deploys and compares the served bytes with `.github/release/` afterwards.
- **AUR** `hex-bin` (`packaging/aur`, staged by `scripts/release-aur.sh`, pushed by `.github/release/push-aur.sh`):
  `/usr/bin/hushrelay`, the desktop entry, and the systemd user unit
  `/usr/lib/systemd/user/hushrelay.service`, from the release service's
  `linux-x64` (`x86_64`) or `linux-arm64` (`aarch64`) file. Not a prebuilt of the official `extra/hex` (a hex dump tool
  that installs `/usr/bin/hx`), so it neither provides nor conflicts with it;
  its description says so. Maintained under @slashdevcorpse's AUR account.
- **.deb and .rpm** `hushrelay` (`packaging/linux/nfpm.yaml`, built by
  `scripts/package-linux.sh` with nfpm in the build jobs): the same three
  files as the AUR package, for x64 and arm64, published as
  `linux-<arch>-deb` and `linux-<arch>-rpm` (`hushrelay.deb`, `hushrelay.rpm`). There is no
  apt or dnf repository: the release service's `deb-<arch>`/`rpm-<arch>`
  distributions carry the command that downloads the stable package from its
  alias link and installs it with `apt` or `dnf`. Dependencies name Ubuntu
  24.04 packages (either name across its 64-bit time_t rename) and, for rpm,
  shared libraries, so Fedora and openSUSE both resolve them. Package versions
  turn the first hyphen into a tilde (`0.0.0~dev.42`, `2.5.0~beta.1`).
- **Nix**: `nix/package.nix` builds from source; flake inputs update it.
- **Source** (`scripts/install-linux.sh`): the version layout with a
  `source-build` marker; the checkout updates it.

An executable outside the user-local layout that the user does not own and
pacman, dpkg, or rpm owns (`/usr/bin/hushrelay`), or that lives in the Nix store,
never self-updates; Settings says
"Updated by your package manager". Source installs say "Updated from your
source checkout".

Both Linux architectures build natively on Ubuntu 24.04 runners
(`ubuntu-24.04`, `ubuntu-24.04-arm`) inside a Debian 12 image
(`scripts/build-linux-release.sh`, `packaging/linux/build.Dockerfile`, with
Vulkan headers and glslc from Vulkan SDK 1.4.341), so every Linux file needs
only glibc 2.36 and GCC 12's libstdc++ (Debian 12, Ubuntu 23.04, Fedora 37,
current Arch). `.github/release/check-glibc-floor.sh` fails the build if the
executable needs a newer symbol, and the build installs the `.deb` and runs
the executables on Debian 12. ARM64 keeps the Vulkan backend like x64; ggml's CPU
kernels stay portable (`GGML_NATIVE=OFF`, baseline ARMv8-A). There is no
AppImage: the bare executable already runs without installing, and Hushrelay's
systemd user unit and updater want a stable executable path that an AppImage
does not have.

## Release secrets (AWS)

`infra/aws/hushrelay-release.yml` creates the KMS key, the `hushrelay/release/*` secrets listed in
[Secrets](#secrets), the OIDC role `role/github/hushrelay-release` that only the `release`
environment on `dev` can assume, and the site deploy roles `role/github/hushrelay-dev` and
`role/github/hushrelay-production`. The stack is deployed (`CREATE_COMPLETE`). To change it, deploy with
the owner's root `aws login` session, then put each value from a file (never on the command line or in chat):

```sh
aws cloudformation deploy --region us-east-1 --stack-name hushrelay-release --template-file infra/aws/hushrelay-release.yml \
  --capabilities CAPABILITY_NAMED_IAM --parameter-overrides GitSha=$(git rev-parse HEAD)
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/apple-signing-certificate --secret-string file://cert.b64
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/apple-notary-key --secret-string file://AuthKey.p8
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/apple-distribution-certificate --secret-string file://dist.b64
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/google-play-service-account --secret-string file://play-service-account.json
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/google-play-upload-keystore --secret-string file://upload-keystore.json
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/cloudflare-deploy-token --secret-string file://cloudflare-token.txt
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/linux-signing-key --secret-string file://linux-signing.pem
aws secretsmanager put-secret-value --region us-east-1 --secret-id hushrelay/release/r2-publish-credentials --secret-string file://r2-publish.json
```

A new Linux signing key also changes `.github/release/linux-signing.pub`, `signing_key` in
`.github/release/install-linux.sh`, and `SIGNING_KEY` in `src/updater/linux.rs` (a test ties
the three); installs that trust the old key refuse executables signed by the new one.

Then set the repository environment variables `APPLE_NOTARY_KEY_ID` and `APPLE_NOTARY_ISSUER_ID` (not secret) on `release`.
