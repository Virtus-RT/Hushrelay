#!/usr/bin/env bash
# sign-macos.sh <unsigned Hushrelay.app zip> <out dir>: signs Hushrelay.app inside-out
# with the Developer ID identity (hardened runtime, secure timestamp, Hushrelay's
# entitlements), notarizes and staples it, then writes the release service's
# two macOS targets from the stapled app: hushrelay-<version>-macos-arm64.zip (root
# Hushrelay.app, for the updater) and hushrelay-<version>-macos-arm64.dmg (signed,
# notarized, stapled, with an Applications link). The app is data here: it is
# never launched. The DMG's window comes from dmg-background.tiff and
# dmg-DS_Store beside the zip (packaging/macos/dmg), also data: they are
# checked by magic number and size and copied in for Finder to read.
#
# Environment: HUSHRELAY_VERSION, HUSHRELAY_SIGNING_IDENTITY, HUSHRELAY_KEYCHAIN, HUSHRELAY_NOTARY_KEY,
# HUSHRELAY_NOTARY_KEY_ID, HUSHRELAY_NOTARY_ISSUER (macos-credentials.sh).
. "$(dirname "$0")/lib.sh"

input=$1
out=$2
release=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
zip="$out/hushrelay-$HUSHRELAY_VERSION-macos-arm64.zip"
dmg="$out/hushrelay-$HUSHRELAY_VERSION-macos-arm64.dmg"

/usr/bin/ditto -x -k "$input" "$work/unpacked"
app="$work/unpacked/Hushrelay.app"
if [ ! -d "$app" ] || [ "$(find "$work/unpacked" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" != 1 ]; then
  die "The macOS build must hold exactly Hushrelay.app."
fi
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = ai.virtus.hushrelay ] ||
  die "Hushrelay.app has the wrong bundle identifier."
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "$HUSHRELAY_VERSION" ] ||
  die "Hushrelay.app is not version $HUSHRELAY_VERSION."

layout=$(dirname "$input")
background="$layout/dmg-background.tiff"
finder="$layout/dmg-DS_Store"
check_layout() { # <file> <magic numbers in hushrelay>...
  file=$1
  shift
  { [ -f "$file" ] && [ ! -L "$file" ]; } || die "The macOS build lacks $(basename "$file")."
  [ "$(wc -c < "$file")" -le 4194304 ] || die "$(basename "$file") is over 4 MiB."
  for magic in "$@"; do
    [ "$(head -c $((${#magic} / 2)) "$file" | xxd -p)" = "$magic" ] && return
  done
  die "$(basename "$file") is not the file type it should be."
}
check_layout "$background" 4d4d002a 49492a00
check_layout "$finder" 0000000142756431

# Every Mach-O in the bundle must be one this script signs: these always,
# and libonnxruntime only while a build still bundles it.
required=$(printf '%s\n' Contents/MacOS/hushrelay Contents/MacOS/scrawl-helper \
  Contents/Library/HushrelayMicrophone.driver/Contents/MacOS/HushrelayMicrophoneDriver | LC_ALL=C sort)
optional=Contents/Frameworks/libonnxruntime.1.23.2.dylib
found=$(cd "$app" && find . -type f -exec sh -c 'file -b "$1" | grep -q Mach-O && printf "%s\n" "${1#./}"' _ {} \; | LC_ALL=C sort)
expected=$required
if printf '%s\n' "$found" | grep -qxF "$optional"; then
  expected=$(printf '%s\n%s\n' "$required" "$optional" | LC_ALL=C sort)
fi
[ "$found" = "$expected" ] || die "Unexpected code in Hushrelay.app: $(diff <(echo "$expected") <(echo "$found") | grep '^[<>]' | tr '\n' ' ')"

sign() {
  codesign --force --timestamp --options runtime --keychain "$HUSHRELAY_KEYCHAIN" --sign "$HUSHRELAY_SIGNING_IDENTITY" "$@"
}
notarize() {
  xcrun notarytool submit "$1" --key "$HUSHRELAY_NOTARY_KEY" --key-id "$HUSHRELAY_NOTARY_KEY_ID" --issuer "$HUSHRELAY_NOTARY_ISSUER" --wait --timeout 45m
}

if [ -f "$app/$optional" ]; then sign "$app/$optional"; fi
sign "$app/Contents/Library/HushrelayMicrophone.driver"
# The capture experiment's movie decoder; Hushrelay runs it, so it needs no entitlement.
sign --identifier ai.virtus.hushrelay.scrawl-helper "$app/Contents/MacOS/scrawl-helper"
sign --entitlements "$release/hushrelay.entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"

# Notarize the app first so its ticket is stapled inside both targets.
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$work/notarize.zip"
notarize "$work/notarize.zip"
xcrun stapler staple "$app"
xcrun stapler validate "$app"

rm -f "$zip" "$dmg"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

mkdir "$work/staging"
/usr/bin/ditto "$app" "$work/staging/Hushrelay.app"
ln -s /Applications "$work/staging/Applications"
cp "$background" "$work/staging/.background.tiff"
cp "$finder" "$work/staging/.DS_Store"
# hdiutil on the hosted runners intermittently fails (Resource busy).
for attempt in 1 2 3 4 5; do
  hdiutil create -fs APFS -format ULFO -volname Hushrelay -srcfolder "$work/staging" "$dmg" && break
  [ "$attempt" -lt 5 ] || exit 1
  echo "hdiutil create failed (attempt $attempt); retrying" >&2
  rm -f "$dmg"
  sleep 10
done
codesign --force --timestamp --keychain "$HUSHRELAY_KEYCHAIN" --sign "$HUSHRELAY_SIGNING_IDENTITY" "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
ls -l "$out"
