#!/usr/bin/env bash
# Reads the site deploy's Cloudflare API token from AWS Secrets Manager
# (hushrelay/release/cloudflare-deploy-token, infra/aws/hushrelay-release.yml): a token of
# Cloudflare account 85522117cac12c33f09aaafef7da2190 scoped to Workers scripts, R2 read, and
# Workers routes and DNS on the hushrelay.dev zone only. Run after
# aws-actions/configure-aws-credentials has assumed the job's role
# (arn:aws:iam::640423781781:role/github/hushrelay-<mode>, which can read only this secret),
# with its credentials in this step's env from the action's outputs (output-env-credentials: false).
#
# Step-scoped: the token goes to $GITHUB_OUTPUT and only steps that list
# `CLOUDFLARE_API_TOKEN: ${{ steps.<id>.outputs.token }}` in their env receive it.
set -euo pipefail
set +x

secret=hushrelay/release/cloudflare-deploy-token
account=${CLOUDFLARE_ACCOUNT_ID:-85522117cac12c33f09aaafef7da2190}

case "$account" in
  *[!0-9a-f]*|"")
    echo "::error::CLOUDFLARE_ACCOUNT_ID must be a 32-character lowercase hex id." >&2
    exit 1
    ;;
esac
if [ ${#account} -ne 32 ]; then
  echo "::error::CLOUDFLARE_ACCOUNT_ID must be a 32-character lowercase hex id." >&2
  exit 1
fi
for name in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN; do
  if [ -z "${!name:-}" ]; then
    echo "::error::$name is not set; pass the configure-aws-credentials outputs to this step." >&2
    exit 1
  fi
done

if ! token=$(aws secretsmanager get-secret-value --region us-east-1 --secret-id "$secret" \
  --query SecretString --output text); then
  echo "::error::Could not read $secret with this job's role." >&2
  exit 1
fi
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

# Validate before any output. No error below includes the token value.
case "$token" in
  ""|None|*[[:space:]]*)
    echo "::error::$secret is empty or malformed." >&2
    exit 1
    ;;
esac
if [ ${#token} -lt 8 ] || [ ${#token} -gt 512 ]; then
  echo "::error::$secret has an invalid token length." >&2
  exit 1
fi

# GitHub masks the exact string everywhere after this, including accidental traces and our own
# error messages. This is the first output that contains it.
printf '::add-mask::%s\n' "$token"

# Verify before handing it on, with the token on curl's stdin rather than argv.
verify_url="https://api.cloudflare.com/client/v4/accounts/$account/tokens/verify"
if ! verify=$(printf 'header = "Authorization: Bearer %s"\nurl = "%s"\n' "$token" "$verify_url" |
  curl --config - --proto '=https' --proto-redir '=https' --silent --show-error --fail-with-body --max-time 20); then
  echo "::error::Cloudflare rejected the token in $secret." >&2
  exit 1
fi
if ! printf '%s' "$verify" | jq -e '.success == true and .result.status == "active"' > /dev/null; then
  echo "::error::Cloudflare did not report the token in $secret as active." >&2
  exit 1
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'token=%s\n' "$token" >> "$GITHUB_OUTPUT"
elif [ -n "${GITHUB_ENV:-}" ]; then
  printf 'CLOUDFLARE_API_TOKEN=%s\n' "$token" >> "$GITHUB_ENV"
fi
echo "::notice::Cloudflare token ready."
