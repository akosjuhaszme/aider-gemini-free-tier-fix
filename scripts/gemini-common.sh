# Shared helpers for probe-models.sh and aider-gemini.sh (source, don't run).
# Needs: bash, curl. jq is optional (nicer error details).

GEMINI_BASE="https://generativelanguage.googleapis.com/v1beta"

gemini_require_key() {
  if [ -z "${GEMINI_API_KEY:-}" ]; then
    echo "GEMINI_API_KEY is not set. Create a key in Google AI Studio and: export GEMINI_API_KEY=..." >&2
    exit 2
  fi
}

# gemini_error_detail <json-file>
gemini_error_detail() {
  if command -v jq >/dev/null 2>&1; then
    jq -r '[.error.status,
            ((.error.message // "") | split("\n")[0] | .[0:160]),
            (.error.details[]?.violations[]? | "quotaId=\(.quotaId // "") limit=\(.quotaValue // "")"),
            (.error.details[]? | select(.retryDelay) | "retryDelay=\(.retryDelay)")]
           | map(select(. != null and . != "")) | join(" | ")' "$1" 2>/dev/null \
      || head -c 160 "$1"
  else
    tr -d '\n' < "$1" | head -c 200
  fi
}

# gemini_test_model <model> <timeout-seconds>
# Prints "<status> <ms> <detail>"; status is the HTTP code, "timeout" or "error".
gemini_test_model() {
  local model="$1" timeout="${2:-30}" tmp out rc code secs ms
  tmp="$(mktemp)"
  # The key goes in a header read from stdin so it never appears in `ps` output.
  out=$(printf 'x-goog-api-key: %s\n' "$GEMINI_API_KEY" | curl -sS -o "$tmp" \
    -w '%{http_code} %{time_total}' \
    --max-time "$timeout" -H @- -H 'Content-Type: application/json' \
    -d '{"contents":[{"parts":[{"text":"Reply with OK"}]}]}' \
    "$GEMINI_BASE/models/${model}:generateContent" 2>/dev/null)
  rc=$?
  code="${out%% *}"
  secs="${out##* }"
  ms=$(awk -v s="${secs:-0}" 'BEGIN { printf "%d", s * 1000 }')
  if [ "$rc" -eq 28 ]; then
    echo "timeout $ms no answer within ${timeout} s (overloaded?)"
  elif [ "$rc" -ne 0 ]; then
    echo "error $ms curl exit code $rc"
  elif [ "$code" = "200" ]; then
    echo "200 $ms OK"
  else
    echo "$code $ms $(gemini_error_detail "$tmp")"
  fi
  rm -f "$tmp"
}
