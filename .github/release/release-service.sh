#!/usr/bin/env bash
# Publishes Hushrelay to R2 bucket hushrelay-release, which https://dl.hushrelay.dev
# serves (infra/cloudflare/hushrelay-edge.sh), in the layout and manifest schema
# of docs/plans/release-service.md. Runs only in the Release workflow's publish
# and record jobs, under .github/release/with-secrets.sh, which puts the bucket's
# S3 credentials in HUSHRELAY_R2_CREDENTIALS (JSON {access_key_id,
# secret_access_key}, a Cloudflare API token scoped to this one bucket).
#
#   release-service.sh publish <dist> <notes-url>     # every file, the manifest, then the channel's aliases
#   release-service.sh distribution <kind> <version>  # a package manager now serves <version>
#
# Bucket keys, all under release/hushrelay/:
#   files/<sha256>/<name>        each file, immutable, Content-Disposition attachment; <name>
#   desktop/<channel>.json       the manifest the app, the installers and the site read
#   desktop/<channel>/<target>   a copy of the channel's current <target> for /download links
#
# RELEASE is https://dl.hushrelay.dev/release; HUSHRELAY_VERSION the version;
# HUSHRELAY_RELEASE_CHANNEL the channel (default stable). `publish` writes
# <dist>/manifest.json. A rerun of the channel's current version succeeds when
# it is exactly these files.
. "$(dirname "$0")/lib.sh"

: "${RELEASE:?Set RELEASE to https://dl.hushrelay.dev/release}"
: "${HUSHRELAY_VERSION:?Set HUSHRELAY_VERSION}"
: "${HUSHRELAY_R2_CREDENTIALS:?Run under with-secrets.sh with HUSHRELAY_R2_CREDENTIALS}"
channel=${HUSHRELAY_RELEASE_CHANNEL:-stable}
case "$RELEASE" in
  https://dl.hushrelay.dev/release) ;;
  *) die "RELEASE must be https://dl.hushrelay.dev/release." ;;
esac
case "$channel" in
  stable | beta | dev) ;;
  *) die "Unknown channel $channel." ;;
esac

bucket=hushrelay-release
prefix=release/hushrelay
manifest_key="$prefix/desktop/$channel.json"
# Cloudflare account 85522117cac12c33f09aaafef7da2190 (Virtus), R2's S3 endpoint.
endpoint=https://85522117cac12c33f09aaafef7da2190.r2.cloudflarestorage.com

AWS_ACCESS_KEY_ID=$(printf '%s' "$HUSHRELAY_R2_CREDENTIALS" | jq -er .access_key_id) ||
  die "HUSHRELAY_R2_CREDENTIALS has no access_key_id."
AWS_SECRET_ACCESS_KEY=$(printf '%s' "$HUSHRELAY_R2_CREDENTIALS" | jq -er .secret_access_key) ||
  die "HUSHRELAY_R2_CREDENTIALS has no secret_access_key."
echo "::add-mask::$AWS_SECRET_ACCESS_KEY"
unset HUSHRELAY_R2_CREDENTIALS AWS_SESSION_TOKEN AWS_PROFILE
# R2 takes region auto; checksums only where S3 requires them.
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_REGION=auto AWS_DEFAULT_REGION=auto \
  AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
  AWS_EC2_METADATA_DISABLED=true AWS_CONFIG_FILE=/dev/null AWS_SHARED_CREDENTIALS_FILE=/dev/null

temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT HUP INT TERM
r2() { aws --endpoint-url "$endpoint" --output json "$@"; }

# The package managers that mirror Hushrelay, each as the manifest lists it.
distributions='[
  {"kind": "aur", "package": "hushrelay-bin", "command": "yay -Syu hushrelay-bin"},
  {"kind": "deb-x64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.deb https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-x64-deb && sudo apt install /tmp/hushrelay.deb"},
  {"kind": "deb-arm64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.deb https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-arm64-deb && sudo apt install /tmp/hushrelay.deb"},
  {"kind": "rpm-x64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.rpm https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-x64-rpm && sudo dnf install /tmp/hushrelay.rpm"},
  {"kind": "rpm-arm64", "package": "hushrelay", "command": "curl -fLo /tmp/hushrelay.rpm https://dl.hushrelay.dev/release/hushrelay/desktop/stable/linux-arm64-rpm && sudo dnf install /tmp/hushrelay.rpm"},
  {"kind": "brew", "cask": "anomalyco/tap/hushrelay", "command": "brew upgrade --cask anomalyco/tap/hushrelay"},
  {"kind": "nix", "attribute": "github:Virtus-RT/Hushrelay", "command": "nix profile upgrade hushrelay"}
]'

# current <file>: the channel's manifest from the bucket (not a cache) into
# <file>, and its ETag on stdout; nothing when the channel has none yet.
current() {
  local meta
  if meta=$(r2 s3api get-object --bucket "$bucket" --key "$manifest_key" "$1" 2> "$temporary/get.err"); then
    printf '%s' "$meta" | jq -r .ETag
  elif grep -q 'NoSuchKey\|Not Found\|404' "$temporary/get.err"; then
    rm -f "$1"
  else
    cat "$temporary/get.err" >&2
    die "Could not read $manifest_key."
  fi
}

# put_manifest <file> [<etag>]: writes the channel's manifest, only over <etag> when given.
put_manifest() {
  jq -e --arg channel "$channel" '.schema == 1 and .app == "hushrelay" and .artifact == "desktop"
    and .channel == $channel and (.sequence | type) == "number"' "$1" > /dev/null ||
    die "Refusing to write an invalid manifest."
  r2 s3api put-object --bucket "$bucket" --key "$manifest_key" --body "$1" \
    --content-type application/json --cache-control no-cache ${2:+--if-match "$2"} > /dev/null
}

# served <url> <sha256>: the public host serves exactly these bytes.
served() {
  curl -fsS --proto '=https' --retry 5 --retry-all-errors --speed-limit 1024 --speed-time 60 \
    -o "$temporary/served" "$1?check=${GITHUB_RUN_ID:-local}" || die "Could not download $1."
  [ "$(sha256 "$temporary/served" | cut -c1-64)" = "$2" ] || die "$1 serves different bytes."
}

publish() {
  local dist=$1 notes_url=$2 version=$HUSHRELAY_VERSION targets='{}' entry target rest local_name name path sha size key released
  # target=local file=published name, as docs/plans/release-service.md pins.
  # Published names carry no version or target: the sha256 in the path tells
  # files apart. A run without a platform's signed build publishes the others.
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
    target=${entry%%=*} rest=${entry#*=}
    local_name=${rest%%=*} name=${rest#*=}
    path="$dist/$local_name"
    [ -f "$path" ] || continue
    sha=$(sha256 "$path" | cut -c1-64)
    size=$(wc -c < "$path" | tr -d ' ')
    key="files/$sha/$name"
    targets=$(printf '%s' "$targets" | jq --arg target "$target" --arg url "/$prefix/$key" \
      --arg sha "$sha" --argjson size "$size" '.[$target] = {url: $url, size: $size, sha256: $sha}')
    # Content-addressed: a stored key already holds exactly these bytes.
    if r2 s3api head-object --bucket "$bucket" --key "$prefix/$key" > /dev/null 2>&1; then
      echo "Already stored: $key"
    else
      r2 s3 cp "$path" "s3://$bucket/$prefix/$key" --only-show-errors \
        --content-type application/octet-stream --content-disposition "attachment; filename=\"$name\"" \
        --cache-control 'public, max-age=31536000, immutable'
      echo "Uploaded $key ($size bytes)."
    fi
    served "${RELEASE%/release}/$prefix/$key" "$sha"
  done
  [ "$targets" != '{}' ] || die "No release files in $dist."

  current "$temporary/current.json" > /dev/null
  if [ -f "$temporary/current.json" ] && [ "$(jq -r .release.version "$temporary/current.json")" = "$version" ]; then
    # A rerun: fine only if the channel already has exactly these files.
    jq -e --argjson targets "$targets" '.schema == 1 and .release.targets == $targets' "$temporary/current.json" > /dev/null ||
      die "The $channel channel already has $version with other files."
    echo "The $channel channel already has $version with these files."
    cp "$temporary/current.json" "$dist/manifest.json"
  else
    # On stable the Nix flake (this commit, from source) and the .deb and .rpm
    # (files of this release) serve the version as soon as it publishes.
    released=$(printf '%s' "$distributions" | jq -c --arg channel "$channel" --arg version "$version" \
      --argjson targets "$targets" 'map(
        (.kind | split("-")) as [$format, $arch]
        | if $channel == "stable" and (.kind == "nix" or ($arch and ($targets | has("linux-\($arch)-\($format)"))))
          then . + {version: $version} else . end)')
    # The schema-0 bootstrap placeholder (infra/cloudflare/hushrelay-edge.sh) has no sequence.
    jq -n --arg channel "$channel" --arg version "$version" --arg notes_url "$notes_url" \
      --argjson targets "$targets" --argjson distributions "$released" \
      --argjson sequence "$( [ -f "$temporary/current.json" ] && jq '(.sequence // 0) | numbers' "$temporary/current.json" || echo 0)" \
      --arg published_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '{schema: 1, app: "hushrelay", artifact: "desktop", channel: $channel,
        sequence: ($sequence + 1), published_at: $published_at,
        release: {version: $version, notes_url: $notes_url, rollout_percent: 100, required: false,
          targets: $targets, distributions: ([{kind: "direct"}] + $distributions), revoked_versions: []}}' \
      > "$dist/manifest.json"
    # Release runs of a channel never overlap (the workflow's concurrency group).
    put_manifest "$dist/manifest.json"
    echo "Published $channel $version."
  fi

  # The channel's /download aliases: copies of its current files, and none for a
  # target this release lacks (so a link never serves an older build).
  for target in $(jq -r '.release.targets | keys[]' "$dist/manifest.json"); do
    key=$(jq -r --arg target "$target" '.release.targets[$target].url | ltrimstr("/")' "$dist/manifest.json")
    name=${key##*/}
    r2 s3api copy-object --bucket "$bucket" --copy-source "$bucket/$key" \
      --key "$prefix/desktop/$channel/$target" --metadata-directive REPLACE \
      --content-type application/octet-stream --content-disposition "attachment; filename=\"$name\"" \
      --cache-control no-cache > /dev/null
  done
  r2 s3api list-objects-v2 --bucket "$bucket" --prefix "$prefix/desktop/$channel/" --query 'Contents[].Key' |
    jq -r '.[]? // empty' | while read -r key; do
      jq -e --arg target "${key##*/}" '.release.targets | has($target)' "$dist/manifest.json" > /dev/null ||
        r2 s3api delete-object --bucket "$bucket" --key "$key" > /dev/null
    done

  served "$RELEASE/hushrelay/desktop/$channel.json" "$(sha256 "$dist/manifest.json" | cut -c1-64)"
}

distribution() {
  local kind=$1 version=$2 entry etag attempt
  entry=$(printf '%s' "$distributions" | jq -ec --arg kind "$kind" --arg version "$version" \
    'map(select(.kind == $kind))[0] // error("unknown distribution \($kind)") | . + {version: $version}')
  # Read, change, and write only over what was read: record jobs run in parallel.
  for attempt in 1 2 3 4 5; do
    etag=$(current "$temporary/current.json")
    [ -f "$temporary/current.json" ] || die "The $channel channel has no release."
    jq -e '.schema == 1' "$temporary/current.json" > /dev/null || die "The $channel manifest is not a release."
    jq --argjson entry "$entry" '.sequence += 1
      | .release.distributions |= map(if .kind == $entry.kind then $entry else . end)' \
      "$temporary/current.json" > "$temporary/next.json"
    if put_manifest "$temporary/next.json" "$etag" 2> "$temporary/put.err"; then
      echo "Recorded $kind $version on $channel."
      return
    fi
    grep -q PreconditionFailed "$temporary/put.err" || { cat "$temporary/put.err" >&2; die "Could not write $manifest_key."; }
    sleep $((attempt * 2))
  done
  die "Could not record $kind $version on $channel: the manifest kept changing."
}

case "${1:-}" in
  publish)
    [ $# -eq 3 ] || die "Usage: $0 publish <dist> <notes-url>"
    publish "$(posix "$2")" "$3"
    ;;
  distribution)
    [ $# -eq 3 ] || die "Usage: $0 distribution <kind> <version>"
    distribution "$2" "$3"
    ;;
  *) die "Usage: $0 publish <dist> <notes-url> | distribution <kind> <version>" ;;
esac
