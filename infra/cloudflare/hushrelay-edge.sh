#!/usr/bin/env bash
# hushrelay-edge.sh: creates, idempotently, the Cloudflare parts that the
# Release and Deploy workflows read on the hushrelay.dev zone. Every step
# checks first and only adds what is missing; nothing is changed or deleted.
#
# - R2 bucket hushrelay-release, public at https://dl.hushrelay.dev, so
#   https://dl.hushrelay.dev/release/hushrelay/desktop/<channel>.json answers
#   (the object key is release/hushrelay/desktop/<channel>.json). The release
#   service Worker (docs/plans/release-service.md) is not deployed on this
#   account yet; until it is, the bucket is the read side only.
# - R2 bucket hushrelay-production-files, which both site Workers bind as
#   FILES (.github/release/deploy-site.sh); cf deploy fails on a missing
#   named bucket.
# - Proxied placeholder records (AAAA 100::) for hushrelay.dev and
#   dev.hushrelay.dev, so the site Workers' routes receive traffic.
# - A placeholder dev manifest, written only when the bucket has no dev or
#   stable manifest: site/scripts/release-data.ts needs one to build. It has
#   `"schema": 0`, which the app's updater refuses (src/updater/protocol.rs),
#   so no install acts on it. The first real dev release replaces it.
#
#   CLOUDFLARE_API_TOKEN=... bash infra/cloudflare/hushrelay-edge.sh
#
# Needs the cf CLI, jq, and a token with R2 edit and DNS edit on the account.
set -euo pipefail

: "${CLOUDFLARE_API_TOKEN:?Set CLOUDFLARE_API_TOKEN}"
export CLOUDFLARE_ACCOUNT_ID=${CLOUDFLARE_ACCOUNT_ID:-85522117cac12c33f09aaafef7da2190}
zone=hushrelay.dev
zone_id=41ca3230024aa288b79a1e205f349808
release_bucket=hushrelay-release
files_bucket=hushrelay-production-files
release_host=dl.hushrelay.dev
manifests=release/hushrelay/desktop

bucket() {
  if cf r2 buckets list --name-contains "$1" | jq -e --arg name "$1" '.buckets | any(.name == $name)' > /dev/null; then
    echo "Bucket $1 exists."
  else
    cf r2 buckets create --name "$1" --location-hint enam > /dev/null
    echo "Created bucket $1."
  fi
}

proxied_record() {
  if cf dns records list -z "$zone" | jq -e --arg name "$1" 'any(.name == $name)' > /dev/null; then
    echo "DNS record $1 exists."
  else
    cf dns records create -z "$zone" --body "$(jq -cn --arg name "$1" \
      '{type: "AAAA", name: $name, content: "100::", proxied: true, ttl: 1,
        comment: "Placeholder for the site Worker route (infra/cloudflare/hushrelay-edge.sh)"}')" > /dev/null
    echo "Created proxied DNS record $1."
  fi
}

bucket "$release_bucket"
bucket "$files_bucket"

# Attaching the custom domain also creates its proxied DNS record.
if cf r2 buckets domains custom list --bucket-name "$release_bucket" | jq -e --arg host "$release_host" '.domains | any(.domain == $host)' > /dev/null; then
  echo "Custom domain $release_host exists."
else
  cf r2 buckets domains custom create "$release_bucket" --domain "$release_host" --zone-id "$zone_id" \
    --enabled true --min-tls 1.2 > /dev/null
  echo "Attached $release_host to $release_bucket."
fi

proxied_record "$zone"
proxied_record "dev.$zone"

existing=$(cf r2 objects list --bucket-name "$release_bucket" --prefix "$manifests/" | jq -r '[.. | objects | .key? // empty] | .[]')
if grep -qxE "$manifests/(dev|stable)\.json" <<< "$existing"; then
  echo "A manifest exists; no placeholder written."
else
  placeholder=$(mktemp)
  trap 'rm -f "$placeholder"' EXIT
  jq -n '{
    schema: 0,
    placeholder: "Bootstrap only (infra/cloudflare/hushrelay-edge.sh): lets the site build before the first dev release. The app refuses schema 0.",
    app: "hushrelay", artifact: "desktop", channel: "dev",
    release: {version: "0.0.0-placeholder", rollout_percent: 0, targets: {}, distributions: []}
  }' > "$placeholder"
  cf r2 objects put "$manifests/dev.json" --bucket-name "$release_bucket" \
    --content-type application/json --file "$placeholder" > /dev/null
  echo "Wrote the placeholder $manifests/dev.json."
fi
