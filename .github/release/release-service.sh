#!/bin/sh
# Publishes Hushrelay to the Anomaly release service through its shared client,
# vendored as release-client.sh (anomalyco/release docs/publishing.md), so
# nothing fetched at run time executes here.
# The client trades the job's GitHub OIDC token for a one-hour publish
# session, uploads in parallel (skipping files already stored), retries with
# backoff and checks the published files. Runs only in the Release
# workflow's publish jobs, which have `id-token: write`.
#
#   release-service.sh publish <dist> <notes-url>   # upload every target, then the release
#   release-service.sh distribution <kind> <version>  # a package manager now serves <version>
#
# RELEASE is https://dl.hushrelay.dev/release; HUSHRELAY_VERSION the version; HUSHRELAY_RELEASE_CHANNEL
# the channel (default stable). `publish` writes <dist>/manifest.json. A rerun
# of the channel's current version succeeds when it is exactly these files.
set -eu

: "${RELEASE:?Set RELEASE to the release service origin}"
: "${HUSHRELAY_VERSION:?Set HUSHRELAY_VERSION}"
channel=${HUSHRELAY_RELEASE_CHANNEL:-stable}
case "$RELEASE" in
  https://dl.hushrelay.dev/release) ;;
  *) echo "RELEASE must be https://dl.hushrelay.dev/release." >&2; exit 1 ;;
esac

temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT HUP INT TERM
client() { RELEASE=$RELEASE bash "$(dirname "$0")/release-client.sh" "$@"; }

# The package managers that mirror Hushrelay, each as the service lists it.
distributions='[
  {"kind": "aur", "package": "hushrelay-bin", "command": "yay -Syu hushrelay-bin"},
  {"kind": "deb-x64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.deb https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-x64-deb && sudo apt install /tmp/hushrelay.deb"},
  {"kind": "deb-arm64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.deb https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-arm64-deb && sudo apt install /tmp/hushrelay.deb"},
  {"kind": "rpm-x64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.rpm https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-x64-rpm && sudo dnf install /tmp/hushrelay.rpm"},
  {"kind": "rpm-arm64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.rpm https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-arm64-rpm && sudo dnf install /tmp/hushrelay.rpm"},
  {"kind": "brew", "cask": "anomalyco/tap/hushrelay", "command": "brew upgrade --cask anomalyco/tap/hushrelay"},
  {"kind": "nix", "attribute": "github:Virtus-RT/Hushrelay", "command": "nix profile upgrade hushrelay"}
]'

publish() {
  dist=$1
  notes_url=$2
  version=$HUSHRELAY_VERSION
  # target=local file=published name, as docs/plans/release-service.md pins.
  # Published names carry no version or target: the sha256 in the path tells
  # files apart. A run without a platform's signed build publishes the others.
  set --
  for entry in \
    "macos-arm64=hushrelay-$version-macos-arm64.zip=Hushrelay.zip" \
    "macos-arm64-dmg=hushrelay-$version-macos-arm64.dmg=Hushrelay.dmg" \
    "windows-x64=hushrelay-$version-windows-x64.exe=hushrelay.exe" \
    "windows-x64-cli=hushrelay-$version-windows-x64.com=hushrelay.com" \
    "windows-x64-setup=hushrelay-setup-$version-windows-x64.exe=HushrelaySetup.exe" \
    "windows-arm64=hushrelay-$version-windows-arm64.exe=hushrelay.exe" \
    "windows-arm64-cli=hushrelay-$version-windows-arm64.com=hushrelay.com" \
    "windows-arm64-setup=hushrelay-setup-$version-windows-arm64.exe=HushrelaySetup.exe" \
    "linux-x64=hushrelay-$version-linux-x64=hushrelay" \
    "linux-x64-sig=hushrelay-$version-linux-x64.sig=hushrelay.sig" \
    "linux-x64-deb=hushrelay-$version-linux-x64.deb=hushrelay.deb" \
    "linux-x64-rpm=hushrelay-$version-linux-x64.rpm=hushrelay.rpm" \
    "linux-arm64=hushrelay-$version-linux-arm64=hushrelay" \
    "linux-arm64-sig=hushrelay-$version-linux-arm64.sig=hushrelay.sig" \
    "linux-arm64-deb=hushrelay-$version-linux-arm64.deb=hushrelay.deb" \
    "linux-arm64-rpm=hushrelay-$version-linux-arm64.rpm=hushrelay.rpm"
  do
    target=${entry%%=*}
    rest=${entry#*=}
    local_name=${rest%%=*}
    name=${rest#*=}
    [ -f "$dist/$local_name" ] || continue
    set -- "$@" --target "$target=$dist/$local_name=$name"
  done
  [ $# -gt 0 ] || { echo "No release files in $dist." >&2; exit 1; }
  jq -n --arg channel "$channel" --arg version "$version" --arg notes_url "$notes_url" \
    --argjson distributions "$distributions" \
    '{channel: $channel, version: $version, notes_url: $notes_url,
      distributions: ([{kind: "direct"}] + $distributions)}' > "$temporary/release.json"
  client publish --app hushrelay --artifact desktop --release "$temporary/release.json" \
    --out "$dist/manifest.json" --verify-downloads "$@"
}

distribution() {
  # The whole entry, so recording a version never drops its command.
  entry=$(printf '%s' "$distributions" | jq -ec --arg kind "$1" --arg version "$2" \
    'map(select(.kind == $kind))[0] // error("unknown distribution \($kind)") | . + {version: $version}')
  client distribution --app hushrelay --artifact desktop --channel "$channel" --entry "$entry"
}

case "${1:-}" in
  publish)
    [ $# -eq 3 ] || { echo "Usage: $0 publish <dist> <notes-url>" >&2; exit 1; }
    publish "$2" "$3"
    ;;
  distribution)
    [ $# -eq 3 ] || { echo "Usage: $0 distribution <kind> <version>" >&2; exit 1; }
    distribution "$2" "$3"
    ;;
  *)
    echo "Usage: $0 publish <dist> <notes-url> | distribution <kind> <version>" >&2
    exit 1
    ;;
esac
