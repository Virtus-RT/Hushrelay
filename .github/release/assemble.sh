#!/usr/bin/env bash
# assemble.sh <in> <dist>: gathers the release files from the verified
# artifacts in <in>/<name>/ into <dist>, refusing any file that is not one of
# the release service targets for HUSHRELAY_VERSION (docs/plans/release-service.md)
# or that two artifacts both hold.
. "$(dirname "$0")/lib.sh"

in=$(posix "$1")
dist=$(posix "$2")
v=$HUSHRELAY_VERSION
mkdir -p "$dist"
for file in "$in"/*/*; do
  name=$(basename "$file")
  [ "$name" = SHA256SUMS ] && continue
  case "$name" in
    "hushrelay-$v-linux-x64" | "hushrelay-$v-linux-x64.deb" | "hushrelay-$v-linux-x64.rpm" | \
      "hushrelay-$v-linux-arm64" | "hushrelay-$v-linux-arm64.deb" | "hushrelay-$v-linux-arm64.rpm" | \
      "hushrelay-$v-macos-arm64.zip" | "hushrelay-$v-macos-arm64.dmg" | \
      "hushrelay-$v-windows-x64.exe" | "hushrelay-$v-windows-arm64.exe" | \
      "hushrelay-$v-windows-x64.com" | "hushrelay-$v-windows-arm64.com" | \
      "hushrelay-setup-$v-windows-x64.exe" | "hushrelay-setup-$v-windows-arm64.exe") ;;
    *) die "$name is not a release file of Hushrelay $v." ;;
  esac
  [ ! -e "$dist/$name" ] || die "Two artifacts hold $name."
  cp "$file" "$dist/$name"
done
(cd "$dist" && ls -l && sha256 -- *) | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
