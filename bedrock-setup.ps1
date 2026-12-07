# =============================================================
#  claude-bedrock  (PowerShell / Windows)
#  One-time setup: Claude Code (CLI + VS Code) on Amazon Bedrock
#  with a Bedrock API key.
#
#  RUN:
#    powershell -ExecutionPolicy Bypass -File .\bedrock-setup.ps1
#
#  It asks for your key (hidden input), checks it against Bedrock,
#  finds the newest Claude models your account can call, pins them,
#  and writes ~/.claude/settings.json. Your existing settings are
#  merged, never replaced, and backed up first.
#
#  Rotate the key later:   .\bedrock-setup.ps1 -KeyOnly
#  Import from a file:     .\bedrock-setup.ps1 -FromConfig path\config.json
# =============================================================
[CmdletBinding()]
param(
    [string]$Region,
    [string]$FromConfig,
    [switch]$KeyOnly,
    [switch]$NonInteractive,
    [switch]$NoTest
)

$ErrorActionPreference = 'Stop'
$KeyVar = 'AWS_BEARER_TOKEN_BEDROCK'

function Say($m)  { Write-Host "==> $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  OK $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  !  $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "  X  $m" -ForegroundColor Red; exit 1 }
function Ask($p, $d = '') {
    if ($NonInteractive) { return $d }
    if ($d) { $a = Read-Host "$p [$d]"; if ([string]::IsNullOrWhiteSpace($a)) { return $d }; return $a.Trim() }
    return (Read-Host $p).Trim()
}
function Confirm($p) {
    if ($NonInteractive) { return $false }
    return ((Read-Host "$p [y/N]") -match '^(y|yes)$')
}

$ConfigDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
$Settings  = Join-Path $ConfigDir 'settings.json'

# ---------- settings.json: read without ever losing what is there ----------
function Read-Settings {
    if (-not (Test-Path $Settings)) { return [pscustomobject]@{} }
    $raw = [IO.File]::ReadAllText($Settings)
    if ([string]::IsNullOrWhiteSpace($raw)) { return [pscustomobject]@{} }
    try { return ($raw | ConvertFrom-Json) }
    catch { Fail "$Settings is not valid JSON. Fix or move it first - refusing to overwrite it." }
}
function Write-Settings($cfg) {
    if (-not (Test-Path $ConfigDir)) { New-Item -ItemType Directory -Force $ConfigDir | Out-Null }
    if (Test-Path $Settings) {
        $bak = "$Settings.bak-" + (Get-Date -Format 'yyyyMMdd-HHmmss')
        Copy-Item $Settings $bak
        Ok "backup: $bak"
    }
    $json = $cfg | ConvertTo-Json -Depth 50
    [IO.File]::WriteAllText($Settings, $json + "`n", (New-Object Text.UTF8Encoding($false)))
}
function Set-Prop($obj, $name, $value) {
    $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force
}

# ---------- 1. the key ----------
function ConvertFrom-Secure($s) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}
function Get-Key {
    if ($FromConfig) {
        if (-not (Test-Path $FromConfig)) { Fail "not found: $FromConfig" }
        $j = Get-Content $FromConfig -Raw | ConvertFrom-Json
        $k = @($j.apiKey, $j.$KeyVar, $j.env.$KeyVar) | Where-Object { $_ } | Select-Object -First 1
        if (-not $k) { Fail "no apiKey / $KeyVar field in $FromConfig" }
        Ok "key read from $FromConfig"
        return $k
    }
    $existing = [Environment]::GetEnvironmentVariable($KeyVar, 'User')
    if ($NonInteractive) {
        if ($existing) { return $existing }
        Fail "no key: pass -FromConfig, or run without -NonInteractive"
    }
    if ($existing) {
        Write-Host "  A key is already stored ($($existing.Substring(0,4))...$($existing.Substring($existing.Length-4)))."
        Write-Host "  Press Enter to keep it, or paste a new one."
    } else {
        Write-Host "  Paste your Bedrock API key (input is hidden; right-click or Ctrl+V to paste)."
        Write-Host "  Create one: AWS console > Amazon Bedrock > API keys."
    }
    $k = ConvertFrom-Secure (Read-Host '  Key' -AsSecureString)
    if ([string]::IsNullOrWhiteSpace($k)) {
        if ($existing) { Ok 'keeping the stored key'; return $existing }
        Fail 'no key entered'
    }
    return $k
}

Say 'Bedrock API key'
$Key = (Get-Key).Trim().Trim('"').Trim("'")
if ($Key -notmatch '^(ABSK|bedrock-api-key-)') {
    Warn "this doesn't look like a Bedrock API key (they start with ABSK or bedrock-api-key-). Continuing anyway."
}
$env:AWS_BEARER_TOKEN_BEDROCK = $Key

# ---------- 2. region ----------
$cfg = Read-Settings
$currentRegion = $null
if ($cfg.PSObject.Properties['env'] -and $cfg.env.PSObject.Properties['AWS_REGION']) { $currentRegion = $cfg.env.AWS_REGION }
if (-not $Region) {
    $default = if ($currentRegion) { $currentRegion } else { 'us-east-1' }
    if (-not $KeyOnly) {
        Say 'Region'
        Write-Host '  The region your API key was created in (it is region-scoped).'
    }
    $Region = if ($KeyOnly) { $default } else { Ask '  AWS region' $default }
}
if ($Region -notmatch '^[a-z]{2}(-gov)?-[a-z]+-\d$') { Fail "'$Region' is not an AWS region name (e.g. us-east-1, ap-southeast-1)" }

# ---------- 3. what can this key call? ----------
Say "Checking the key against Bedrock in $Region"
$headers = @{ Authorization = "Bearer $Key" }
$ids = @()
$next = $null
try {
    do {
        $u = "https://bedrock.$Region.amazonaws.com/inference-profiles?maxResults=1000&typeEquals=SYSTEM_DEFINED"
        if ($next) { $u += '&nextToken=' + [uri]::EscapeDataString($next) }
        $r = Invoke-RestMethod -Uri $u -Headers $headers -Method Get -TimeoutSec 30
        $ids += @($r.inferenceProfileSummaries | ForEach-Object { $_.inferenceProfileId })
        $next = $r.nextToken
    } while ($next)
} catch {
    $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
    if ($code -eq 401 -or $code -eq 403) { Fail "Bedrock rejected the key ($code). Wrong region, expired key, or missing bedrock:ListInferenceProfiles permission." }
    Fail "could not reach Bedrock: $($_.Exception.Message)"
}
Ok "key accepted - $($ids.Count) inference profiles visible"

# Persist only after Bedrock accepted it, so a typo never replaces a working key.
[Environment]::SetEnvironmentVariable($KeyVar, $Key, 'User')
Ok "key stored in your Windows user environment ($KeyVar)"

# ---------- 4. pick the newest model per family ----------
$geo = switch -Regex ($Region) { '^us-gov-' { 'us-gov' } '^us-' { 'us' } '^eu-' { 'eu' } '^ap-' { 'apac' } default { 'global' } }
function Pick($family) {
    $best = $null
    foreach ($id in $ids) {
        $m = [regex]::Match($id, "^(?<pfx>[a-z-]+)\.anthropic\.claude-$family-(?<maj>\d+)(?:-(?<min>\d{1,2}))?(?=$|[-:])")
        if (-not $m.Success) { continue }
        $pfx = $m.Groups['pfx'].Value
        $rank = if ($pfx -eq 'global') { 2 } elseif ($pfx -eq $geo) { 1 } else { 0 }
        $min = if ($m.Groups['min'].Success) { [int]$m.Groups['min'].Value } else { 0 }
        $score = ([int]$m.Groups['maj'].Value) * 10000 + $min * 100 + $rank
        if (-not $best -or $score -gt $best.score) { $best = @{ id = $id; score = $score; pfx = $pfx } }
    }
    return $best
}

if ($KeyOnly) {
    Say 'Done - key rotated. Fully quit and reopen VS Code to pick it up.'
    exit 0
}

$opus = Pick 'opus'; $sonnet = Pick 'sonnet'; $haiku = Pick 'haiku'
if (-not ($opus -or $sonnet)) { Fail "no current Claude models visible in $Region. Enable them: Bedrock console > Model catalog > Anthropic > submit the use-case form." }

Say 'Models to pin'
foreach ($p in @(@('Opus', $opus), @('Sonnet', $sonnet), @('Haiku', $haiku))) {
    if ($p[1]) { Ok ("{0,-7} {1}" -f $p[0], $p[1].id) } else { Warn ("{0,-7} none available" -f $p[0]) }
}

# ---------- 5. merge into settings.json ----------
if (-not $cfg.PSObject.Properties['env']) { Set-Prop $cfg 'env' ([pscustomobject]@{}) }
Set-Prop $cfg.env 'CLAUDE_CODE_USE_BEDROCK' '1'
Set-Prop $cfg.env 'AWS_REGION' $Region
$usesGlobal = @($opus, $sonnet, $haiku) | Where-Object { $_ -and $_.pfx -eq 'global' }
if ($usesGlobal) { Set-Prop $cfg.env 'ANTHROPIC_BEDROCK_REGION_PREFIX' 'global' }
if ($opus)   { Set-Prop $cfg.env 'ANTHROPIC_DEFAULT_OPUS_MODEL'   $opus.id }
if ($sonnet) { Set-Prop $cfg.env 'ANTHROPIC_DEFAULT_SONNET_MODEL' $sonnet.id }
if ($haiku)  { Set-Prop $cfg.env 'ANTHROPIC_DEFAULT_HAIKU_MODEL'  $haiku.id }

# A key in the file would override the environment variable and go stale on
# the next rotation, so the file never holds one.
if ($cfg.env.PSObject.Properties[$KeyVar]) {
    $cfg.env.PSObject.Properties.Remove($KeyVar)
    Warn "removed a $KeyVar from settings.json - the environment variable holds it now"
}

# A bare "model" id skips Claude Code's availability check and gets the wrong
# region prefix (e.g. claude-opus-5 -> us.anthropic.claude-opus-5), which fails
# with "The provided model identifier is invalid" when that profile isn't yours.
if ($cfg.PSObject.Properties['model']) {
    $mdl = [string]$cfg.model
    $aliases = @('default', 'opus', 'sonnet', 'haiku', 'opusplan', 'best')
    if (($aliases -notcontains $mdl) -and ($ids -notcontains $mdl)) {
        Warn "settings.json has `"model`": `"$mdl`", which is not a profile this key can call."
        if (Confirm '  Remove it and use the pinned default?') {
            $cfg.PSObject.Properties.Remove('model'); Ok 'removed'
        } else { Warn 'left as is - if sessions fail with "model identifier is invalid", run /model default' }
    }
}

Write-Settings $cfg
Ok "wrote $Settings"

# ---------- 6. prove it end to end ----------
if (-not $NoTest) {
    $probe = if ($haiku) { $haiku.id } elseif ($sonnet) { $sonnet.id } else { $opus.id }
    Say "Test call to $probe"
    try {
        $body = '{"messages":[{"role":"user","content":[{"text":"Reply with just: OK"}]}],"inferenceConfig":{"maxTokens":10}}'
        $u = "https://bedrock-runtime.$Region.amazonaws.com/model/$([uri]::EscapeDataString($probe))/converse"
        $r = Invoke-RestMethod -Uri $u -Headers $headers -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 60
        Ok "model replied: $($r.output.message.content[0].text)"
    } catch {
        Warn "test call failed: $($_.Exception.Message)"
        Warn 'listing worked but inference did not - check bedrock:InvokeModel* permissions on the key.'
    }
}

Write-Host ''
Say 'Done.'
Write-Host '  1. Fully QUIT VS Code (all windows) and reopen it - a reload is not enough.'
Write-Host '  2. In Claude Code run /status - the provider should read "Amazon Bedrock".'
Write-Host '  Note: WebSearch is not available on Bedrock; WebFetch still works.'
