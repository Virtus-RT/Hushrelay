# Upstream history: Hex and Jex

Hushrelay is Hex (`anomalyco/hex`, `dev`) with a rename and its own work, and borrows the iPhone keyboard from
Jex (`joelhooks/jex`, `main`). Two vendor branches hold each upstream as renamed snapshots, and `dev` records them
as merged, so later updates from either side merge normally.

| Branch | Holds | Parent |
|--------|-------|--------|
| `vendor/hex` | `rename(hex@7736c0df)`, one commit per sync after it | none (root) |
| `vendor/jex` | `rename(hex@0866310d)`, then `rename(jex@main)` | the Hex fork point |

`vendor/hex` starts at Hex `7736c0df` (2026-12-08, Cargo version 3.7.0): the Hex commit whose renamed tree differs
least from our `dev`. What still differs is `our-delta.txt`.

## Take a new upstream commit

```sh
git remote add hex https://github.com/anomalyco/hex.git     # once; same for jex
git fetch --filter=blob:none hex dev
scripts/upstream/vendor.sh hex/dev vendor/hex --label hex --parent vendor/hex
git switch -c sync/hex-<date> dev && git merge vendor/hex     # resolve, then PR to dev
```

For Jex use `vendor.sh jex/main vendor/jex --label jex --parent vendor/jex --exclude scripts/upstream/jex-exclude.txt --base 0866310d664a3e23c0c65f3f9e1f6ed928089d17`.
Jex's first adoption is `git cherry-pick vendor/jex` (its one commit is the whole Jex delta), because `dev` already records that commit as merged.

## Scripts

- `rename.py`: the deterministic, idempotent Hex/Jex to Hushrelay rename (paths and text). `--check` lists residual
  hex/jex strings outside `rename-allowlist.txt`; `--keep-allowlisted` runs it on this repo with zero diff.
- `vendor.sh`: exports an upstream ref, drops `jex-exclude.txt` paths, renames, and commits it to a vendor branch
  without touching the working tree. Never pushes.
- `delta.py`: summarises how a renamed upstream tree differs from ours (`our-delta.txt`).

The Linux app id stays `ai.virtus.hushrelay`; the macOS, iOS and Android ids are `dev.hushrelay.macos`, `dev.hushrelay.ios` and `dev.hushrelay.android`. Licence texts and
`THIRD_PARTY_NOTICES.md` are never rewritten.
