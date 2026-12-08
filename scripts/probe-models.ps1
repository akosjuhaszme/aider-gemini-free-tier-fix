<#
.SYNOPSIS
  Diagnose Gemini API free-tier problems: list flash models and send ONE tiny
  "Reply with OK" request to each model you name. No code is sent.
  The API key is read from GEMINI_API_KEY and is never printed.

.EXAMPLE
  .\probe-models.ps1
  .\probe-models.ps1 -Models gemini-3.8-flash,gemini-3.5-flash-lite -PauseSec 15
#>
param(
    [string[]]$Models = @('gemini-3.8-flash', 'gemini-3-flash-preview', 'gemini-3.7-flash', 'gemini-3.5-flash-lite', 'gemini-3.1-flash-lite'),
    [int]$TimeoutSec = 60,
    [int]$PauseSec = 5,
    [switch]$ListOnly
)

$key = $env:GEMINI_API_KEY
if (-not $key) { $key = [Environment]::GetEnvironmentVariable('GEMINI_API_KEY', 'User') }
if (-not $key) { Write-Host 'GEMINI_API_KEY is not set.' -ForegroundColor Red; exit 1 }
function Hide-Key([string]$s) { if ($s) { $s.Replace($key, '***') } else { $s } }

$h = @{ 'x-goog-api-key' = $key }
$base = 'https://generativelanguage.googleapis.com/v1beta'

$list = (Invoke-WebRequest -UseBasicParsing -Headers $h -Uri "$base/models?pageSize=200").Content | ConvertFrom-Json
$all = $list.models | ForEach-Object { $_.name -replace '^models/', '' }
Write-Host '=== models with "flash" in the name ==='
$all | Where-Object { $_ -match 'flash' } | ForEach-Object { "  $_" }
if ($ListOnly) { exit 0 }

$body = '{"contents":[{"parts":[{"text":"Reply with OK"}]}]}'
$first = $true
foreach ($m in $Models) {
    if ($all -notcontains $m) { Write-Host "--- ${m}: not in your model list, skipped"; continue }
    if (-not $first) { Start-Sleep -Seconds $PauseSec }; $first = $false
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Method Post -Headers $h -ContentType 'application/json' `
            -Body $body -Uri "$base/models/${m}:generateContent" -TimeoutSec $TimeoutSec
        $sw.Stop()
        $j = $r.Content | ConvertFrom-Json
        Write-Host ("--- {0}: HTTP 200 in {1} ms (modelVersion {2})" -f $m, $sw.ElapsedMilliseconds, $j.modelVersion) -ForegroundColor Green
    }
    catch {
        $sw.Stop()
        $code = $null; $content = $null
        if ($_.Exception.Response) {
            $code = [int]$_.Exception.Response.StatusCode
            try { $content = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch {}
        }
        if (-not $content -and $_.ErrorDetails) { $content = $_.ErrorDetails.Message }
        if (-not $code) {
            Write-Host ("--- {0}: no answer in {1} ms ({2})" -f $m, $sw.ElapsedMilliseconds, (Hide-Key $_.Exception.Message)) -ForegroundColor Yellow
            continue
        }
        Write-Host ("--- {0}: HTTP {1} in {2} ms" -f $m, $code, $sw.ElapsedMilliseconds) -ForegroundColor Yellow
        try {
            $e = ($content | ConvertFrom-Json).error
            Write-Host "    status:  $($e.status)"
            Write-Host "    message: $(Hide-Key $e.message)"
            foreach ($d in $e.details) {
                foreach ($v in $d.violations) { Write-Host "    quota:   $($v.quotaId) limit=$($v.quotaValue) ($($v.description))" }
                if ($d.retryDelay) { Write-Host "    retry:   $($d.retryDelay)" }
            }
        }
        catch { Write-Host "    raw: $(Hide-Key $content)" }
    }
}
