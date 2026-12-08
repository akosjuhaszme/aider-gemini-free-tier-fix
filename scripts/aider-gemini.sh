#!/usr/bin/env bash
# Start Aider with the first Gemini model that actually answers right now.
# Overloaded (503/timeout), missing (404) and out-of-quota (429) models are skipped.
#
#   bash scripts/aider-gemini.sh --dry-run
#   bash scripts/aider-gemini.sh src/foo.cpp src/foo.h
#   GEMINI_MODELS="gemini-3.8-flash gemini-3.5-flash-lite" bash scripts/aider-gemini.sh --message "fix it"
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/gemini-common.sh"
gemini_require_key

dry=0
if [ "${1:-}" = "--dry-run" ]; then dry=1; shift; fi

read -r -a models <<< "${GEMINI_MODELS:-gemini-3.8-flash gemini-3-flash-preview gemini-3.7-flash gemini-3.5-flash-lite}"

picked=""
for m in "${models[@]}"; do
  read -r status ms detail < <(gemini_test_model "$m" "${TIMEOUT:-12}")
  if [ "$status" = "200" ]; then
    echo "[ok]   $m: HTTP 200 in ${ms} ms"
    picked="$m"
    break
  fi
  echo "[skip] $m: $status $detail"
  sleep 2
done

if [ -z "$picked" ]; then
  echo "No candidate model answered. Try again later or add a Flash-Lite model to GEMINI_MODELS." >&2
  exit 1
fi

echo "Picked model: gemini/$picked"
if [ "$dry" -eq 1 ]; then
  echo "Dry run: aider was not started."
  exit 0
fi
exec aider --model "gemini/$picked" "$@"
