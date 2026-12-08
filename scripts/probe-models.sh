#!/usr/bin/env bash
# Check which Gemini models answer right now on your API key.
# One tiny "Reply with OK" request per model, no retries, no code sent.
# Each probe costs one request of that model's daily quota.
#
#   bash scripts/probe-models.sh                       # default candidates
#   bash scripts/probe-models.sh gemini-3.8-flash gemini-3.5-flash-lite
#   TIMEOUT=60 bash scripts/probe-models.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/gemini-common.sh"
gemini_require_key

if [ "$#" -gt 0 ]; then
  models=("$@")
else
  models=(gemini-3.8-flash gemini-3-flash-preview gemini-3.7-flash gemini-3.5-flash-lite gemini-3.1-flash-lite)
fi

printf '%-28s %-8s %8s  %s\n' MODEL STATUS MS DETAIL
first=1
for m in "${models[@]}"; do
  [ "$first" -eq 1 ] || sleep "${PAUSE:-2}"
  first=0
  read -r status ms detail < <(gemini_test_model "$m" "${TIMEOUT:-30}")
  printf '%-28s %-8s %8s  %s\n' "$m" "$status" "$ms" "$detail"
done
