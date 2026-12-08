# How to fix: Aider + Gemini free tier keeps failing with 503 "high demand" / 429 quota

*[Magyar összefoglaló lent ↓](#magyarul)*

If you use [Aider](https://aider.chat) with a free **Google AI Studio** (Gemini API) key and every request ends in a wall of:

```
litellm.ServiceUnavailableError: GeminiException - {
  "code": 503,
  "message": "This model is currently experiencing high demand. Spikes in demand are usually temporary. Please try again later.",
  "status": "UNAVAILABLE"
}
The API provider's servers are down or overloaded.
Retrying in 8.0 seconds...
litellm.RateLimitError: ... "code": 429, "status": "RESOURCE_EXHAUSTED" ...
  "quotaId": "GenerateRequestsPerMinutePerProjectPerModel-FreeTier", "quotaValue": "5"
```

...this repo explains why and gives you a small launcher that just works.

## What is actually going on

Observed in December 2026 (Aider 0.86.2, Gemini API v1beta, free tier):

1. **The 503 is the root cause.** The bigger flash models (`gemini-3.8-flash`, `gemini-3.7-flash`, `gemini-3.6-flash`, `gemini-3.5-flash`, `gemini-flash-latest`) are often overloaded for free-tier traffic. They either return 503 within 2 s or **don't answer at all** (the request hangs for minutes).
2. **The 429 is mostly a side effect.** Aider (through litellm) retries after 1, 2, 4, 8, 16, 32 s. Those retries burn through the free limit of **5 requests per minute per model**, so you end up with 429 `RESOURCE_EXHAUSTED` on top of the 503s.
3. **Daily caps are tiny on the strong models.** `gemini-3.8-flash` allows about **20 requests per day** on the free tier (`GenerateRequestsPerDayPerProjectPerModel-FreeTier`, limit 20). One Aider task can easily use 10-20 requests. Pro models run out even faster (we saw a ~12 h `retryDelay`).
4. **Input tokens are capped too:** 250,000 input tokens per minute per model (`GenerateContentInputTokensPerModelPerMinute-FreeTier`). A big repo map plus many `/add`-ed files can exceed it.
5. **Aliases hide the real model.** For example `gemini-3.5-flash` was billed as `gemini-3.6-flash`, and `gemini-flash-lite-latest` resolves to `gemini-3.5-flash-lite`. Check `quotaDimensions.model` in the error.
6. **Old models are gone for new users.** `gemini-2.5-flash` and `gemini-2.5-flash-lite` return 404 `NOT_FOUND`: "no longer available to new users".

What answered reliably at the same time: **`gemini-3.5-flash-lite`** (< 1 s), **`gemini-3-flash-preview`** (~1 s) and `gemini-3.1-flash-lite` (slow but OK).

The model line-up changes often. Run the probe below to see what works for *your* key *today*.

## The fix

### 1. Diagnose (optional, sends no code)

```powershell
$env:GEMINI_API_KEY = '<your key>'   # or set it once with: setx GEMINI_API_KEY "<your key>"
.\scripts\probe-models.ps1                 # list flash models + one "Reply with OK" per model
.\scripts\probe-models.ps1 -ListOnly       # just list the models your key can see
```

The same check with curl (macOS/Linux):

```bash
curl -s -H "x-goog-api-key: $GEMINI_API_KEY" -H 'Content-Type: application/json' \
  -d '{"contents":[{"parts":[{"text":"Reply with OK"}]}]}' \
  https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent
```

### 2. Use a model that answers, with a timeout

Copy [`config/.aider.conf.yml.example`](config/.aider.conf.yml.example) to `~/.aider.conf.yml` (Windows: `%USERPROFILE%\.aider.conf.yml`). In short:

```yaml
model: gemini/gemini-3.5-flash-lite
weak-model: gemini/gemini-3.1-flash-lite
edit-format: diff
map-tokens: 1024
timeout: 90
```

### 3. Or let a launcher pick the best model that's up right now (Windows PowerShell)

[`scripts/aider-gemini.ps1`](scripts/aider-gemini.ps1) sends one tiny "Reply with OK" request to each candidate in order (`gemini-3.8-flash`, `gemini-3-flash-preview`, `gemini-3.7-flash`, `gemini-3.5-flash-lite`). It stops at the first HTTP 200 and starts `aider --model gemini/<that model>`, passing all your other arguments through. A model that times out (12 s), returns 503/404, or hits its quota (429, with the quota description printed) is skipped.

```powershell
mkdir $env:USERPROFILE\.aider -Force
copy .\scripts\aider-gemini.ps1 $env:USERPROFILE\.aider\
& "$env:USERPROFILE\.aider\aider-gemini.ps1" -DryRun              # only probe, print the pick
& "$env:USERPROFILE\.aider\aider-gemini.ps1" src\main.cpp          # probe, then start aider
& "$env:USERPROFILE\.aider\aider-gemini.ps1" -Models gemini-3-flash-preview,gemini-3.5-flash-lite
```

Example output:

```
[skip] gemini-3.8-flash: HTTP 429 quota: Generate content requests per day limit exceeded on Free Tier. [GenerateRequestsPerDayPerProjectPerModel-FreeTier, limit 20]; retry in 154s
[skip] gemini-3.7-flash: no answer within 12 s
[ok]   gemini-3.5-flash-lite: HTTP 200 in 818 ms
Picked model: gemini/gemini-3.5-flash-lite
```

The key is read from `GEMINI_API_KEY`: the current shell first, then the Windows *User* environment, because `setx` doesn't reach shells that are already open. It is never printed.

If PowerShell refuses to run scripts: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

### 3a. Switch models in the middle of a session (fallbacks)

The launcher picks a good model at start-up, but a model can become overloaded or run out of its daily
quota halfway through a task. Aider can switch automatically: copy
[`config/.aider.model.settings.yml.example`](config/.aider.model.settings.yml.example) to
`~/.aider.model.settings.yml` and set `stream: false` in `~/.aider.conf.yml`.

```yaml
- name: aider/extra_params        # applies to every model aider uses
  extra_params:
    num_retries: 0                # don't hammer a busy model
    fallbacks:                    # tried in order when a request fails (503, 429, ...)
      - gemini/gemini-3-flash-preview
      - gemini/gemini-3.7-flash
      - gemini/gemini-3.5-flash-lite
      - gemini/gemini-3.1-flash-lite
```

When the current model answers 503 or 429, litellm resends **the same request** to the next model right away,
instead of Aider's 1-2-4-8-16-32 s retries on the same model. Each model has its own free-tier quota, so the
daily limits of the listed models effectively add up.

`stream: false` (or `--no-stream`) is required: with streaming on, fallbacks fail with
`'AsyncStream' object is not an iterator` (litellm, aider 0.86.2). The cost is that the answer appears at once
instead of word by word. We checked the chain with Aider 0.86.2 against a mock server
(503 → 429 → 200): one request went through all three models and Aider got the answer from the third.

### 3b. Same on macOS / Linux (bash + curl)

```bash
bash scripts/probe-models.sh                                   # default candidates
bash scripts/probe-models.sh gemini-3.8-flash gemini-3.5-flash-lite
bash scripts/aider-gemini.sh --dry-run                         # only probe, print the pick
bash scripts/aider-gemini.sh src/main.cpp                      # probe, then start aider
GEMINI_MODELS="gemini-3-flash-preview gemini-3.5-flash-lite" bash scripts/aider-gemini.sh
```

`jq` is optional (nicer quota details). The key is passed to curl on stdin, so it doesn't show up in `ps`.

### 3c. Unattended: let Gemini work on an issue in GitHub Actions (free on public repos)

If you want Gemini to pick up work while you're away, run Aider in GitHub Actions instead of on your PC.
[`examples/aider-gemini-issue.yml`](examples/aider-gemini-issue.yml) runs when **you** (the repo owner) add the
`gemini` label to an issue. It picks a working model with `aider-gemini.sh`, lets Aider work on the issue text,
and opens a **draft** pull request for you to review. Setup is in the comments at the top of the file
(one repository secret `GEMINI_API_KEY`, Actions write permission, a `gemini` label).

Only the owner can trigger it on purpose: the issue text becomes the prompt of an agent that can push
to your repo. Remember the free tier may use prompts for training, so use it on public code only.

### 4. Habits that help on the free tier

- Put big vendored/generated files in `.aiderignore` (see [`config/.aiderignore.example`](config/.aiderignore.example)) and avoid `--yes-always` on your PC: it let the model pull a 100k-token header into the chat for us, which hit the 250k tokens/minute cap in two requests.

- Keep the context small: `/add` only the files you need, `/drop` the rest, and keep `map-tokens` around 1024.
- Save the strong model (3.8-flash, pro) for the hard step. Do the routine edits on the lite model.
- Off-peak hours (European morning, US night) see far fewer 503s.
- If you need it daily, enabling billing on the Google Cloud project raises the limits by orders of magnitude.

## Magyarul

**Hiba:** az Aider a Gemini free tierrel folyamatosan 503-as „high demand” és 429-es kvótahibákat kap.

**Ok:** a nagy flash modellek (3.8, 3.7, 3.6, 3.5, flash-latest) a free tieren gyakran túlterheltek: 503-at adnak vagy nem válaszolnak. Az Aider gyors újrapróbálkozásai ezután kimerítik a percenkénti 5 kérés/modell keretet, ebből jön a 429. A gemini-3.8-flash napi kerete ráadásul csak kb. 20 kérés.

**Megoldás:**
1. Fő modellnek a `gemini/gemini-3.5-flash-lite` való, `timeout: 90`-nel (lásd `config/.aider.conf.yml.example`).
2. Vagy indítsd az Aidert a `scripts/aider-gemini.ps1` szkripttel. Ez sorban kipróbálja a modelleket, és az első működővel indítja az Aidert. Teszteléshez: `-DryRun`.
3. A `scripts/probe-models.ps1` megmutatja, mely modellek mennek ma a te kulcsoddal. Kódot nem küld el.
4. Futás közbeni modellváltás: a `config/.aider.model.settings.yml.example` fájlt másold `~/.aider.model.settings.yml` néven, és a configba írd be: `stream: false`. Ha egy modell 503-at vagy 429-et ad, ugyanaz a kérés azonnal a következő modellhez megy, így a modellek napi keretei összeadódnak.
5. macOS/Linux alatt ugyanez: `scripts/probe-models.sh` és `scripts/aider-gemini.sh`.
6. Felügyelet nélküli munkához: az `examples/aider-gemini-issue.yml` GitHub Actions workflow-ban az Aider egy `gemini` címkés issue-n dolgozik, és draft PR-t nyit. Publikus repón ingyenes.

## License

MIT, see [LICENSE](LICENSE).
