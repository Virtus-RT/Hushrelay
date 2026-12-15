#!/usr/bin/env sh
# Builds the app's test binary, which holds the tear drivers (src/meeting/tear_driver_tests.rs,
# #[ignore]d tests that only these models start), and links it as bin/hushrelay-tests.
set -eu
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "$HERE/../.." && pwd)"
EXE="$(cd "$ROOT" && cargo test --locked --bin hushrelay --no-run --message-format=json 2>/dev/null |
  bun -e 'for (const line of (await Bun.stdin.text()).split("\n")) {
    if (!line) continue;
    const m = JSON.parse(line);
    if (m.reason === "compiler-artifact" && m.executable && m.target?.name === "hushrelay" && m.profile?.test) console.log(m.executable);
  }' | tail -n 1)"
[ -n "$EXE" ] || { echo "could not find the hushrelay test binary" >&2; exit 3; }
mkdir -p "$HERE/bin"
ln -sf "$EXE" "$HERE/bin/hushrelay-tests"
echo "$HERE/bin/hushrelay-tests -> $EXE"
