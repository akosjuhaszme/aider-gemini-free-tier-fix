<#
.SYNOPSIS
  Start Aider with the first Gemini model that is answering right now.

.DESCRIPTION
  On the Google AI Studio free tier the bigger flash models often return
  503 "high demand" or hang, and Aider's quick retries then hit the
  5 requests/minute limit (429). This script sends one tiny "Reply with OK"
  request to each candidate model in order, stops at the first HTTP 200,
  and starts aider with --model gemini/<picked>. All other arguments are
  passed through to aider unchanged. The API key is never printed.

.EXAMPLE
  & "$env:USERPROFILE\.aider\aider-gemini.ps1" -DryRun
  & "$env:USERPROFILE\.aider\aider-gemini.ps1" src\main.cpp
  & "$env:USERPROFILE\.aider\aider-gemini.ps1" -Models gemini-3.7-flash,gemini-3.5-flash-lite
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [string[]]$Models = @('gemini-3.8-flash', 'gemini-3-flash-preview', 'gemini-3.7-flash', 'gemini-3.5-flash-lite'),
    # a healthy model answers "OK" in 1-2 s; a busy one hangs, so give up fast
    [int]$TimeoutSec = 12,
    # free-tier RPM limits are per model, and each probe hits a different model,
    # so a long pause is not needed; a short one is just politeness
    [int]$PauseSec = 2,
    [switch]$DryRun,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$AiderArgs
)

$ErrorActionPreference = 'Stop'

$key = $env:GEMINI_API_KEY
if (-not $key) {
    $key = [Environment]::GetEnvironmentVariable('GEMINI_API_KEY', 'User')
    if ($key) { $env:GEMINI_API_KEY = $key }   # so the aider child process sees it too
}
if (-not $key) {
    Write-Host 'GEMINI_API_KEY is not set (neither in this shell nor in the User environment).' -ForegroundColor Red
    exit 1
}

function Hide-Key([string]$s) { if ($s) { $s.Replace($key, '***') } else { $s } }

$base = 'https://generativelanguage.googleapis.com/v1beta/models'
$headers = @{ 'x-goog-api-key' = $key }
$body = '{"contents":[{"parts":[{"text":"Reply with OK"}]}]}'
$picked = $null
$first = $true

foreach ($m in $Models) {
    if (-not $first -and $PauseSec -gt 0) { Start-Sleep -Seconds $PauseSec }
    $first = $false
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $null = Invoke-WebRequest -UseBasicParsing -Method Post -Headers $headers `
            -ContentType 'application/json' -Body $body `
            -Uri "$base/${m}:generateContent" -TimeoutSec $TimeoutSec
        $sw.Stop()
        Write-Host ("[ok]   {0}: HTTP 200 in {1} ms" -f $m, $sw.ElapsedMilliseconds) -ForegroundColor Green
        $picked = $m
        break
    }
    catch {
        $sw.Stop()
        $code = $null; $content = $null
        $resp = $_.Exception.Response
        if ($resp) {
            $code = [int]$resp.StatusCode
            try { $content = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } catch {}
        }
        if (-not $content -and $_.ErrorDetails) { $content = $_.ErrorDetails.Message }
        $err = $null
        if ($content) { try { $err = ($content | ConvertFrom-Json).error } catch {} }

        if (-not $code) {
            $why = "no answer within $TimeoutSec s (" + (Hide-Key $_.Exception.Message) + ')'
        }
        elseif ($code -eq 429) {
            $descs = @()
            if ($err) {
                foreach ($d in $err.details) {
                    foreach ($v in $d.violations) { $descs += "$($v.description) [$($v.quotaId), limit $($v.quotaValue)]" }
                    if ($d.retryDelay) { $descs += "retry in $($d.retryDelay)" }
                }
            }
            if (-not $descs) { $descs = @('quota exceeded') }
            $why = 'HTTP 429 quota: ' + ($descs -join '; ')
        }
        else {
            $msg = if ($err) { "$($err.status): $($err.message)" } else { 'no error body' }
            $why = "HTTP $code " + (Hide-Key $msg)
        }
        Write-Host ("[skip] {0}: {1} ({2} ms)" -f $m, $why, $sw.ElapsedMilliseconds) -ForegroundColor Yellow
    }
}

if (-not $picked) {
    Write-Host 'No candidate model answered. Try again later or pass -Models with other names.' -ForegroundColor Red
    exit 2
}

Write-Host "Picked model: gemini/$picked"
if ($DryRun) {
    Write-Host 'DryRun: aider was not started.'
    exit 0
}

& aider --model "gemini/$picked" @AiderArgs
exit $LASTEXITCODE
