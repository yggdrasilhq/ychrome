#!/usr/bin/env bash
# Warn when the npm publish token is close to its expiry date.
#
# npm does not tell a publishing job when its token lapses; the first sign is a
# release that fails with a bare E404 on upload. The date is known when the
# token is created, so it is recorded then as the repository variable
# NPM_TOKEN_EXPIRES (YYYY-MM-DD). It is a date, not a secret.
#
# This only reports. It always exits 0: a wrong or missing date must never be
# what stops a release.
set -u

warn_days=14
expires="${NPM_TOKEN_EXPIRES:-}"

if [[ -z "$expires" ]]; then
  echo "::notice::No expiry date is recorded for NPM_TOKEN. Set the repository variable NPM_TOKEN_EXPIRES (YYYY-MM-DD) when the token is created."
  exit 0
fi

if ! [[ "$expires" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || ! then_s=$(date -u -d "$expires" +%s 2>/dev/null); then
  echo "::warning::NPM_TOKEN_EXPIRES is not a YYYY-MM-DD date, so the token's expiry cannot be checked."
  exit 0
fi

now_s=$(date -u -d "$(date -u +%F)" +%s)
days=$(( (then_s - now_s) / 86400 ))

if (( days < 0 )); then
  echo "::warning::NPM_TOKEN expired on $expires. Publishing will fail until it is replaced (npm usually reports this as E404 on upload)."
elif (( days <= warn_days )); then
  echo "::warning::NPM_TOKEN expires on $expires ($days days left). Replace it before the next release."
else
  echo "NPM_TOKEN expires on $expires ($days days left)."
fi
