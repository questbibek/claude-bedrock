# =============================================================
#  claude-bedrock  (PowerShell / Windows)
#  Switch Claude Code (CLI + VS Code) between Amazon Bedrock and
#  your Claude subscription, and manage the Bedrock key, region
#  and model pins.
#
#  FIRST-TIME SETUP (run once):
#    powershell -ExecutionPolicy Bypass -File .\bedrock-setup.ps1
#
#  It asks for your Bedrock API key (hidden input), checks it,
#  pins the newest Claude models your account can call, merges
#  ~/.claude/settings.json (backed up first), and installs helper
#  commands into your PowerShell profiles (and Git Bash, if present).
#
#  After setup, open a new terminal and type:  bedrockhelp
# =============================================================
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = 'setup',
    [Parameter(Position = 1)][string]$Arg1,
    [Parameter(Position = 2)][string]$Arg2,
    [string]$Region,
    [string]$FromConfig,
    [switch]$KeyOnly,
    [switch]$NonInteractive,
    [switch]$NoTest,
    [switch]$NoHelpers
)

$ErrorActionPreference = 'Stop'
if ($KeyOnly) { $Command = 'key' }

$KeyVar    = 'AWS_BEARER_TOKEN_BEDROCK'
$ConfigDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
$Settings  = Join-Path $ConfigDir 'settings.json'
$ToolDir   = if ($env:CLAUDE_BEDROCK_HOME) { $env:CLAUDE_BEDROCK_HOME } else { Join-Path $HOME '.claude-bedrock' }
$StateFile = Join-Path $ToolDir 'state.json'
$Installed = Join-Path $ToolDir 'bedrock.ps1'
$MarkStart = '# >>> claude-bedrock >>>'
$MarkEnd   = '# <<< claude-bedrock <<<'
$KeepBackups = 5

# Everything in settings.json that belongs to the Bedrock setup. "off" moves
# exactly these out (to state.json) and "on" moves them back.
$BedrockVars = @(
    'CLAUDE_CODE_USE_BEDROCK', 'AWS_REGION', 'ANTHROPIC_BEDROCK_REGION_PREFIX',
    'ANTHROPIC_DEFAULT_OPUS_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'ANTHROPIC_DEFAULT_HAIKU_MODEL'
)
$PinVar  = @{ opus = 'ANTHROPIC_DEFAULT_OPUS_MODEL'; sonnet = 'ANTHROPIC_DEFAULT_SONNET_MODEL'; haiku = 'ANTHROPIC_DEFAULT_HAIKU_MODEL' }
$Aliases = @('default', 'opus', 'sonnet', 'haiku', 'opusplan', 'best')

function Say($m)  { Write-Host "==> $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  OK $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  !  $m" -ForegroundColor Yellow }
function Info($m) { Write-Host "     $m" }
function Fail($m) { Write-Host "  X  $m" -ForegroundColor Red; exit 1 }
function Ask($p, $d = '') {
    if ($NonInteractive) { return $d }
    if ($d) { $a = Read-Host "$p [$d]"; if ([string]::IsNullOrWhiteSpace($a)) { return $d }; return $a.Trim() }
    return (Read-Host $p).Trim()
}
function Confirm($p, [bool]$default = $false) {
    if ($NonInteractive) { return $default }
    $hint = if ($default) { '[Y/n]' } else { '[y/N]' }
    $a = Read-Host "$p $hint"
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return ($a -match '^(y|yes)$')
}
function Mask($k) {
    if (-not $k) { return '(none)' }
    if ($k.Length -lt 10) { return '****' }
    return $k.Substring(0, 4) + '...' + $k.Substring($k.Length - 4)
}
function Has($obj, $name) { return ($null -ne $obj) -and ($null -ne $obj.PSObject.Properties[$name]) }
function Set-Prop($obj, $name, $value) { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }
function Del-Prop($obj, $name) { if (Has $obj $name) { $obj.PSObject.Properties.Remove($name) } }
function Count-Props($obj) { if ($null -eq $obj) { return 0 }; return @($obj.PSObject.Properties).Count }

# ---------- JSON files: read without ever losing what is there ----------
function Read-Json($path, $what) {
    if (-not (Test-Path $path)) { return [pscustomobject]@{} }
    $raw = [IO.File]::ReadAllText($path)
    if ([string]::IsNullOrWhiteSpace($raw)) { return [pscustomobject]@{} }
    try { return ($raw | ConvertFrom-Json) }
    catch { Fail "$path is not valid JSON ($what). Fix or move it first - refusing to overwrite it." }
}
function Write-Json($path, $obj, [switch]$Backup) {
    $dir = Split-Path $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    if ($Backup -and (Test-Path $path)) {
        $bak = "$path.bak-" + (Get-Date -Format 'yyyyMMdd-HHmmss')
        Copy-Item $path $bak -Force
        # Toggling on/off must not leave a trail of hundreds of backups.
        Get-ChildItem "$path.bak-*" | Sort-Object Name -Descending | Select-Object -Skip $KeepBackups | Remove-Item -Force
    }
    $json = $obj | ConvertTo-Json -Depth 50
    [IO.File]::WriteAllText($path, $json + "`n", (New-Object Text.UTF8Encoding($false)))
}
function Ensure-Env($cfg) { if (-not (Has $cfg 'env')) { Set-Prop $cfg 'env' ([pscustomobject]@{}) }; return $cfg.env }

function Is-BedrockOn($cfg) {
    return (Has $cfg 'env') -and (Has $cfg.env 'CLAUDE_CODE_USE_BEDROCK') -and ("$($cfg.env.CLAUDE_CODE_USE_BEDROCK)" -match '^(1|true)$')
}
function Is-BedrockModelId($m) { return ("$m" -match '^([a-z-]+\.)?anthropic\.claude-') -or ("$m" -match '^arn:aws:bedrock:') }

# The Bedrock values live in settings.json while Bedrock is on, and in
# state.json while it is off. These read and write whichever is active, so
# region and pin changes work in either mode.
function Get-Store($cfg, $state) { if (Is-BedrockOn $cfg) { return (Ensure-Env $cfg) }; return (Ensure-Env $state) }
function Get-BVar($cfg, $state, $name) { $s = Get-Store $cfg $state; if (Has $s $name) { return [string]$s.$name }; return $null }
function Save-Store($cfg, $state) {
    if (Is-BedrockOn $cfg) { Write-Json $Settings $cfg -Backup }
    else { Write-Json $StateFile $state; Info '(Bedrock is off - saved for the next bedrockon)' }
}

# ---------- the key ----------
function Get-StoredKey { return [Environment]::GetEnvironmentVariable($KeyVar, 'User') }
function ConvertFrom-Secure($s) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}
function Read-NewKey {
    if ($FromConfig) {
        if (-not (Test-Path $FromConfig)) { Fail "not found: $FromConfig" }
        $j = Get-Content $FromConfig -Raw | ConvertFrom-Json
        $k = @($j.apiKey, $j.$KeyVar, $j.env.$KeyVar) | Where-Object { $_ } | Select-Object -First 1
        if (-not $k) { Fail "no apiKey / $KeyVar field in $FromConfig" }
        Ok "key read from $FromConfig"
        return $k
    }
    # Lets wrappers (Git Bash) read the key themselves and hand it over
    # without it ever appearing on a command line.
    if ($env:BEDROCK_API_KEY) { return $env:BEDROCK_API_KEY }
    $existing = Get-StoredKey
    if ($NonInteractive) {
        if ($existing) { return $existing }
        Fail 'no key: pass -FromConfig, or run without -NonInteractive'
    }
    if ($existing) { Info "A key is stored ($(Mask $existing)). Press Enter to keep it, or paste a new one." }
    else {
        Info 'Paste your Bedrock API key (input is hidden; right-click or Ctrl+V to paste).'
        Info 'Create one: AWS console > Amazon Bedrock > API keys.'
    }
    $k = ConvertFrom-Secure (Read-Host '     Key' -AsSecureString)
    if ([string]::IsNullOrWhiteSpace($k)) {
        if ($existing) { Ok 'keeping the stored key'; return $existing }
        Fail 'no key entered'
    }
    return $k
}
function Clean-Key($k) {
    $k = "$k".Trim().Trim('"').Trim("'")
    if ($k -notmatch '^(ABSK|bedrock-api-key-)') {
        Warn "this doesn't look like a Bedrock API key (they start with ABSK or bedrock-api-key-). Continuing anyway."
    }
    return $k
}

# ---------- Bedrock calls ----------
function Test-Region($r) {
    if ("$r" -notmatch '^[a-z]{2}(-gov)?-[a-z]+-\d$') { Fail "'$r' is not an AWS region name (e.g. us-east-1, ap-southeast-1)" }
}
function Get-ProfileIds($key, $region) {
    $headers = @{ Authorization = "Bearer $key" }
    $ids = @(); $next = $null
    try {
        do {
            $u = "https://bedrock.$region.amazonaws.com/inference-profiles?maxResults=1000&typeEquals=SYSTEM_DEFINED"
            if ($next) { $u += '&nextToken=' + [uri]::EscapeDataString($next) }
            $r = Invoke-RestMethod -Uri $u -Headers $headers -Method Get -TimeoutSec 30
            $ids += @($r.inferenceProfileSummaries | ForEach-Object { $_.inferenceProfileId })
            $next = $r.nextToken
        } while ($next)
    } catch {
        $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
        if ($code -eq 401 -or $code -eq 403) {
            Fail "Bedrock rejected the key in $region ($code). Wrong region, expired key, or missing bedrock:ListInferenceProfiles permission."
        }
        Fail "could not reach Bedrock in ${region}: $($_.Exception.Message)"
    }
    return ,$ids
}
function Geo-Prefix($region) {
    switch -Regex ($region) {
        '^us-gov-' { return 'us-gov' }
        '^us-'     { return 'us' }
        '^eu-'     { return 'eu' }
        '^ap-'     { return 'apac' }
        default    { return 'global' }
    }
}
# Every profile of one family, newest first; global.* ahead of the regional copy.
function Get-Candidates($ids, $family, $region) {
    $geo = Geo-Prefix $region
    $out = @()
    foreach ($id in $ids) {
        $m = [regex]::Match($id, "^(?<pfx>[a-z-]+)\.anthropic\.claude-$family-(?<maj>\d+)(?:-(?<min>\d{1,2}))?(?=$|[-:])")
        if (-not $m.Success) { continue }
        $pfx = $m.Groups['pfx'].Value
        $rank = if ($pfx -eq 'global') { 2 } elseif ($pfx -eq $geo) { 1 } else { 0 }
        $min = if ($m.Groups['min'].Success) { [int]$m.Groups['min'].Value } else { 0 }
        $out += [pscustomobject]@{ id = $id; pfx = $pfx; score = ([int]$m.Groups['maj'].Value) * 10000 + $min * 100 + $rank }
    }
    return ,@($out | Sort-Object score -Descending)
}
function Converse($key, $region, $modelId) {
    $headers = @{ Authorization = "Bearer $key" }
    # Room for models that always think before they answer.
    $body = '{"messages":[{"role":"user","content":[{"text":"Reply with just: OK"}]}],"inferenceConfig":{"maxTokens":300}}'
    $u = "https://bedrock-runtime.$region.amazonaws.com/model/$([uri]::EscapeDataString($modelId))/converse"
    $r = Invoke-RestMethod -Uri $u -Headers $headers -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 90
    $t = @($r.output.message.content | Where-Object { $_.text }) | Select-Object -First 1
    if ($t) { return "$($t.text)".Trim() }
    return '(empty reply)'
}

# ---------- shared steps ----------
function Apply-Pins($store, $picks) {
    $usesGlobal = $false
    foreach ($f in 'opus', 'sonnet', 'haiku') {
        $p = $picks[$f]
        if ($p) { Set-Prop $store $PinVar[$f] $p.id; if ($p.pfx -eq 'global') { $usesGlobal = $true } }
        else { Del-Prop $store $PinVar[$f] }
    }
    if ($usesGlobal) { Set-Prop $store 'ANTHROPIC_BEDROCK_REGION_PREFIX' 'global' }
    else { Del-Prop $store 'ANTHROPIC_BEDROCK_REGION_PREFIX' }
}
function Show-Picks($picks) {
    Say 'Models to pin'
    foreach ($f in 'opus', 'sonnet', 'haiku') {
        if ($picks[$f]) { Ok ("{0,-7} {1}" -f $f, $picks[$f].id) } else { Warn ("{0,-7} not pinned" -f $f) }
    }
}
function Choose-Pins($ids, $region, [bool]$interactive) {
    $picks = @{}
    foreach ($f in 'opus', 'sonnet', 'haiku') {
        $c = Get-Candidates $ids $f $region
        $picks[$f] = if ($c.Count) { $c[0] } else { $null }
    }
    if (-not ($picks.opus -or $picks.sonnet)) {
        Fail "no current Claude models visible in $region. Enable them: Bedrock console > Model catalog > Anthropic > submit the use-case form."
    }
    Show-Picks $picks
    if ($interactive -and -not $NonInteractive -and -not (Confirm '  Use these?' $true)) {
        foreach ($f in 'opus', 'sonnet', 'haiku') {
            $c = Get-Candidates $ids $f $region
            if (-not $c.Count) { continue }
            Write-Host ''; Info "$f models:"
            for ($i = 0; $i -lt $c.Count; $i++) { Info ("  {0,2}) {1}" -f ($i + 1), $c[$i].id) }
            Info '   0) do not pin (Claude Code picks its default)'
            $a = Ask "  Choose $f" '1'
            if ($a -eq '0') { $picks[$f] = $null }
            elseif ($a -match '^\d+$' -and [int]$a -ge 1 -and [int]$a -le $c.Count) { $picks[$f] = $c[[int]$a - 1] }
            else { Warn "not a choice - keeping $($picks[$f].id)" }
        }
        Show-Picks $picks
    }
    return $picks
}
# A bare "model" id skips Claude Code's availability check and gets the wrong
# region prefix (claude-opus-5 -> us.anthropic.claude-opus-5), which fails with
# "The provided model identifier is invalid" when that profile isn't yours.
function Check-ModelSetting($cfg, $ids) {
    if (-not (Has $cfg 'model')) { return }
    $mdl = [string]$cfg.model
    if ($Aliases -contains $mdl) { return }
    if ($ids -and ($ids -contains $mdl)) { return }
    if (-not $ids -and (Is-BedrockModelId $mdl)) { return }
    Warn "settings.json has `"model`": `"$mdl`", which Bedrock may not resolve for this account."
    if (Confirm '  Remove it and use the pinned default?' $false) { Del-Prop $cfg 'model'; Ok 'removed' }
    else { Info 'left as is - if sessions fail with "model identifier is invalid", run /model default' }
}
function Check-OsOverride {
    # A machine-level CLAUDE_CODE_USE_BEDROCK beats settings.json, so "off"
    # would silently do nothing.
    $v = [Environment]::GetEnvironmentVariable('CLAUDE_CODE_USE_BEDROCK', 'User')
    if ($v) {
        Warn "CLAUDE_CODE_USE_BEDROCK=$v is set as a Windows user variable and overrides settings.json."
        if (Confirm '  Remove that variable?' $true) {
            [Environment]::SetEnvironmentVariable('CLAUDE_CODE_USE_BEDROCK', $null, 'User'); Ok 'removed'
        }
    }
}
function Restart-Note([switch]$Full) {
    Write-Host ''
    if ($Full) { Info 'Fully QUIT VS Code (every window) and reopen it - a reload is not enough after a key change.' }
    else { Info 'Start a new Claude Code session to apply it (VS Code: Ctrl+Shift+P > Developer: Reload Window).' }
}

# ---------- helper commands in the shell profiles ----------
$PsBlock = @"
$MarkStart
`$global:ClaudeBedrockScript = Join-Path `$HOME '.claude-bedrock\bedrock.ps1'
function _claudebedrock { & (Get-Process -Id `$PID).Path -NoProfile -ExecutionPolicy Bypass -File `$global:ClaudeBedrockScript @args }
function bedrockhelp      { _claudebedrock help }
function bedrockstatus    { _claudebedrock status }
function bedrockon        { _claudebedrock on }
function bedrockoff       { _claudebedrock off }
function bedrockkey       { _claudebedrock key }
function bedrockregion    { _claudebedrock region @args }
function bedrockmodels    { _claudebedrock models }
function bedrockpin       { _claudebedrock pin @args }
function bedrockuse       { _claudebedrock use @args }
function bedrocktest      { _claudebedrock test @args }
function bedrocksetup     { _claudebedrock setup }
function bedrockuninstall { _claudebedrock uninstall }
$MarkEnd
"@

# Git Bash: prompts from a PowerShell child are unreliable under mintty, so
# the key is read by bash and passed in the environment, and everything else
# runs without prompts.
$BashBlock = @'
# >>> claude-bedrock >>>
_claudebedrock() { powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$HOME/.claude-bedrock/bedrock.ps1")" "$@"; }
bedrockhelp()      { _claudebedrock help; }
bedrockstatus()    { _claudebedrock status; }
bedrockon()        { _claudebedrock on -NonInteractive; }
bedrockoff()       { _claudebedrock off -NonInteractive; }
bedrockkey()       { local k; read -rsp "  Bedrock API key (hidden): " k; echo; BEDROCK_API_KEY="$k" _claudebedrock key -NonInteractive; }
bedrockregion()    { _claudebedrock region "$@" -NonInteractive; }
bedrockmodels()    { _claudebedrock models; }
bedrockpin()       { _claudebedrock pin "$@" -NonInteractive; }
bedrockuse()       { _claudebedrock use "$@" -NonInteractive; }
bedrocktest()      { _claudebedrock test "$@"; }
bedrocksetup()     { echo "  Run setup from PowerShell: bedrocksetup  (its prompts need a real console)"; }
bedrockuninstall() { _claudebedrock uninstall -NonInteractive; }
# <<< claude-bedrock <<<
'@

function Get-ProfileTargets {
    if ($env:CLAUDE_BEDROCK_PROFILE_DIR) {
        return @((Join-Path $env:CLAUDE_BEDROCK_PROFILE_DIR 'PowerShell\profile.ps1'), (Join-Path $env:CLAUDE_BEDROCK_PROFILE_DIR 'WindowsPowerShell\profile.ps1'))
    }
    $docs = [Environment]::GetFolderPath('MyDocuments')
    # CurrentUserAllHosts for both editions: covers the plain console, Windows
    # Terminal and the VS Code terminal alike.
    return @((Join-Path $docs 'PowerShell\profile.ps1'), (Join-Path $docs 'WindowsPowerShell\profile.ps1'))
}
function Get-BashRc {
    if ($env:CLAUDE_BEDROCK_PROFILE_DIR) { return (Join-Path $env:CLAUDE_BEDROCK_PROFILE_DIR '.bashrc') }
    return (Join-Path $HOME '.bashrc')
}
function Write-Block($file, $block, [switch]$Remove) {
    $exists = Test-Path $file
    if ($Remove -and -not $exists) { return }
    $content = ''
    if ($exists) { $content = [IO.File]::ReadAllText($file) }
    if ($content.Contains($MarkStart)) {
        $pattern = "(?s)\r?\n?" + [regex]::Escape($MarkStart) + ".*?" + [regex]::Escape($MarkEnd) + "\r?\n?"
        $content = [regex]::Replace($content, $pattern, "`n")
    }
    $content = $content.TrimEnd()
    if (-not $Remove) { $content = ($content + "`n`n" + $block.Trim()).TrimStart() }
    $dir = Split-Path $file
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $isBash = $file -like '*.bashrc'
    $text = if ($isBash) { ($content -replace "`r`n", "`n") + "`n" } else { $content + "`r`n" }
    # PowerShell 5.1 needs a BOM to read a UTF-8 profile; bash must not get one.
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding(-not $isBash)))
}
function Install-Helpers {
    if (-not (Test-Path $ToolDir)) { New-Item -ItemType Directory -Force $ToolDir | Out-Null }
    if ($PSCommandPath) {
        $src = (Resolve-Path $PSCommandPath).Path
        $dst = if (Test-Path $Installed) { (Resolve-Path $Installed).Path } else { $Installed }
        if ($src -ne $dst) { Copy-Item $src $Installed -Force }
    }
    foreach ($f in Get-ProfileTargets) { Write-Block $f $PsBlock }
    Ok 'helper commands installed in your PowerShell profiles'
    $bashrc = Get-BashRc
    if ((Test-Path $bashrc) -or (Get-Command bash.exe -ErrorAction SilentlyContinue) -or (Test-Path "$env:ProgramFiles\Git\bin\bash.exe")) {
        Write-Block $bashrc $BashBlock
        Ok 'helper commands installed in ~/.bashrc (Git Bash)'
    }
    try {
        $pol = Get-ExecutionPolicy
        if ($pol -eq 'Restricted' -or $pol -eq 'AllSigned') {
            Warn "PowerShell execution policy is $pol, so profiles (and these commands) will not load."
            if (Confirm '  Allow local scripts for your user (Set-ExecutionPolicy -Scope CurrentUser RemoteSigned)?' $false) {
                Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force; Ok 'execution policy set to RemoteSigned for your user'
            } else { Info 'fix later with: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned' }
        }
    } catch { }
}

# =================== commands ===================
function Cmd-Help {
    Write-Host ''
    Write-Host 'claude-bedrock commands' -ForegroundColor Cyan
    Write-Host ''
    $rows = @(
        @('bedrockstatus',            'Which provider Claude Code uses, region, pinned models, key'),
        @('bedrockon',                'Use Amazon Bedrock (restores your saved region and pins)'),
        @('bedrockoff',               'Back to your Claude subscription (Bedrock settings are kept)'),
        @('bedrockkey',               'Replace the Bedrock API key (hidden input; checked before saving)'),
        @('bedrockregion <region>',   'Switch region and re-pin the newest models there'),
        @('bedrockmodels',            'List the Claude models your key can call ( * = pinned )'),
        @('bedrockpin',               'Re-pin the newest Opus / Sonnet / Haiku'),
        @('bedrockpin pick',          'Choose each pinned model from a menu'),
        @('bedrockpin <family> <id>', 'Pin one family, e.g. bedrockpin sonnet global.anthropic.claude-sonnet-4-6'),
        @('bedrockpin <family> none', 'Unpin one family (Claude Code picks its default)'),
        @('bedrockuse <id>',          'Start sessions on any model, e.g. bedrockuse global.anthropic.claude-fable-5-2'),
        @('bedrockuse default',       'Back to the pinned default'),
        @('bedrocktest [family|id]',  'One tiny test call (default: the pinned Haiku)'),
        @('bedrocksetup',             'Run the full setup again'),
        @('bedrockuninstall',         'Remove the Bedrock setup and these commands'),
        @('bedrockhelp',              'This list')
    )
    foreach ($r in $rows) { Write-Host ("  {0,-26} {1}" -f $r[0], $r[1]) }
    Write-Host ''
    Write-Host "  Settings: $Settings"
    Write-Host ''
}

function Cmd-Status {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $on = Is-BedrockOn $cfg
    $apiKeyOs  = [Environment]::GetEnvironmentVariable('ANTHROPIC_API_KEY', 'User')
    $apiKeyCfg = (Has $cfg 'env') -and (Has $cfg.env 'ANTHROPIC_API_KEY')
    Write-Host ''
    if ($on) { Say 'Claude Code provider: Amazon Bedrock' }
    elseif ($apiKeyOs -or $apiKeyCfg) { Say 'Claude Code provider: Anthropic API key (ANTHROPIC_API_KEY)' }
    else { Say 'Claude Code provider: Claude subscription (your /login account)' }
    $store = Get-Store $cfg $state
    if ($on -or (Count-Props $store) -gt 0) {
        $label = if ($on) { 'active' } else { 'saved - bedrockon to use' }
        Info "Bedrock ($label):"
        $reg = if (Has $store 'AWS_REGION') { $store.AWS_REGION } else { '(from AWS profile, else us-east-1)' }
        Info ("  {0,-8} {1}" -f 'region', $reg)
        foreach ($f in 'opus', 'sonnet', 'haiku') {
            $v = if (Has $store $PinVar[$f]) { $store.($PinVar[$f]) } else { '(not pinned)' }
            Info ("  {0,-8} {1}" -f $f, $v)
        }
    } else { Info 'Bedrock: not set up (run bedrocksetup)' }
    Info ("  {0,-8} {1}" -f 'key', "$(Mask (Get-StoredKey))  (Windows user variable $KeyVar)")
    $mdl = if (Has $cfg 'model') { $cfg.model } else { '(default)' }
    Info ("  {0,-8} {1}" -f 'model', $mdl)
    if ($on -and (Has $cfg 'model') -and -not ($Aliases -contains $cfg.model) -and -not (Is-BedrockModelId $cfg.model)) {
        Warn "model `"$($cfg.model)`" is not a Bedrock profile id - it may fail with 'model identifier is invalid'. Fix: /model default"
    }
    if (-not $on -and (Has $cfg 'model') -and (Is-BedrockModelId $cfg.model)) {
        Warn "model `"$($cfg.model)`" is a Bedrock id but Bedrock is off. Fix: /model default"
    }
    if ([Environment]::GetEnvironmentVariable('CLAUDE_CODE_USE_BEDROCK', 'User')) {
        Warn 'CLAUDE_CODE_USE_BEDROCK is set as a Windows user variable - it overrides on/off. bedrockoff offers to remove it.'
    }
    Write-Host ''
}

function Cmd-Setup {
    Say 'Bedrock API key'
    $key = Clean-Key (Read-NewKey)
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $cur = Get-BVar $cfg $state 'AWS_REGION'
    $r = $Region
    if (-not $r) {
        Say 'Region'
        Info 'The region your API key was created in (keys are region-scoped).'
        $def = if ($cur) { $cur } else { 'us-east-1' }
        $r = Ask '     AWS region' $def
    }
    Test-Region $r
    Say "Checking the key against Bedrock in $r"
    $ids = Get-ProfileIds $key $r
    Ok "key accepted - $($ids.Count) inference profiles visible"
    # Persist only after Bedrock accepted it, so a typo never replaces a working key.
    [Environment]::SetEnvironmentVariable($KeyVar, $key, 'User'); $env:AWS_BEARER_TOKEN_BEDROCK = $key
    Ok "key stored in your Windows user environment ($KeyVar)"

    $picks = Choose-Pins $ids $r $true

    # Setup always ends with Bedrock on: bring any values saved by "off" back first.
    $envObj = Ensure-Env $cfg
    if (Has $state 'env') { foreach ($p in @($state.env.PSObject.Properties)) { Set-Prop $envObj $p.Name $p.Value } }
    if ((Has $state 'model') -and -not (Has $cfg 'model')) { Set-Prop $cfg 'model' $state.model }
    Set-Prop $envObj 'CLAUDE_CODE_USE_BEDROCK' '1'
    Set-Prop $envObj 'AWS_REGION' $r
    Apply-Pins $envObj $picks
    # A key in the file would override the environment variable and go stale on the next rotation.
    if (Has $envObj $KeyVar) { Del-Prop $envObj $KeyVar; Warn "removed a $KeyVar from settings.json - the environment variable holds it now" }
    Check-ModelSetting $cfg $ids
    Write-Json $Settings $cfg -Backup
    Ok "wrote $Settings"
    if (Test-Path $StateFile) { Remove-Item $StateFile -Force }

    if (-not $NoTest) {
        $probe = @(@($picks.haiku, $picks.sonnet, $picks.opus) | Where-Object { $_ })[0].id
        Say "Test call to $probe"
        try { Ok "model replied: $(Converse $key $r $probe)" }
        catch {
            Warn "test call failed: $($_.Exception.Message)"
            Info 'listing worked but inference did not - check bedrock:InvokeModel* permissions on the key.'
        }
    }
    if (-not $NoHelpers) { Say 'Helper commands'; Install-Helpers }
    Write-Host ''
    Say 'Done.'
    Info '1. Fully QUIT VS Code (every window) and reopen it - a reload is not enough.'
    Info '2. In Claude Code run /status - the provider should read "Amazon Bedrock".'
    Info '3. In a NEW terminal type  bedrockhelp  for the switch / key / region / model commands.'
    Info 'Note: WebSearch is not available on Bedrock; WebFetch still works.'
}

function Cmd-On {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    if (Is-BedrockOn $cfg) { Ok 'Bedrock is already on'; Cmd-Status; return }
    if (-not (Has $state 'env') -or -not (Has $state.env 'CLAUDE_CODE_USE_BEDROCK')) {
        Warn 'no saved Bedrock setup - running setup'; Cmd-Setup; return
    }
    if (-not (Get-StoredKey)) { Warn 'no Bedrock key stored - run bedrockkey before your next session' }
    $envObj = Ensure-Env $cfg
    foreach ($p in @($state.env.PSObject.Properties)) { Set-Prop $envObj $p.Name $p.Value }
    if ((Has $state 'model') -and -not (Has $cfg 'model')) { Set-Prop $cfg 'model' $state.model; Ok "restored model $($state.model)" }
    Check-ModelSetting $cfg $null
    Write-Json $Settings $cfg -Backup
    Remove-Item $StateFile -Force
    Ok 'Bedrock is ON'
    Restart-Note
}

function Cmd-Off {
    $cfg = Read-Json $Settings 'settings'
    if (-not (Is-BedrockOn $cfg)) { Ok 'Bedrock is already off'; Check-OsOverride; Cmd-Status; return }
    $saved = [pscustomobject]@{ env = [pscustomobject]@{} }
    foreach ($v in $BedrockVars) {
        if (Has $cfg.env $v) { Set-Prop $saved.env $v $cfg.env.$v; Del-Prop $cfg.env $v }
    }
    # A Bedrock profile id as "model" means nothing on the subscription.
    if ((Has $cfg 'model') -and (Is-BedrockModelId $cfg.model)) {
        Set-Prop $saved 'model' $cfg.model; Del-Prop $cfg 'model'; Ok "set aside model $($saved.model)"
    }
    if (Has $cfg.env $KeyVar) { Del-Prop $cfg.env $KeyVar }   # the user variable keeps it
    if ((Count-Props $cfg.env) -eq 0) { Del-Prop $cfg 'env' }
    Write-Json $StateFile $saved
    Write-Json $Settings $cfg -Backup
    Check-OsOverride
    Ok 'Bedrock is OFF - Claude Code uses your Claude subscription again'
    Info 'Your Bedrock region, pins and key are kept. bedrockon switches back.'
    Info 'If Claude Code asks you to sign in, run /login and choose your Claude account.'
    Restart-Note
}

function Cmd-Key {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $r = if ($Region) { $Region } else { Get-BVar $cfg $state 'AWS_REGION' }
    if (-not $r) { $r = Ask '     AWS region for this key' 'us-east-1' }
    Test-Region $r
    Say 'New Bedrock API key'
    $key = Clean-Key (Read-NewKey)
    Say "Checking it against Bedrock in $r"
    $ids = Get-ProfileIds $key $r
    Ok "key accepted - $($ids.Count) inference profiles visible"
    [Environment]::SetEnvironmentVariable($KeyVar, $key, 'User')
    Ok "key stored ($(Mask $key))"
    Restart-Note -Full
}

function Cmd-Region($r) {
    if (-not $r) { $r = $Region }
    if (-not $r) { $r = Ask '     New AWS region' '' }
    Test-Region $r
    $key = Get-StoredKey; if (-not $key) { Fail 'no key stored - run bedrockkey first' }
    Say "Checking Bedrock in $r"
    $ids = Get-ProfileIds $key $r
    Ok "$($ids.Count) inference profiles visible"
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $picks = Choose-Pins $ids $r $false
    $store = Get-Store $cfg $state
    Set-Prop $store 'AWS_REGION' $r
    Apply-Pins $store $picks
    Save-Store $cfg $state
    Ok "region is now $r"
    Restart-Note
}

function Cmd-Models {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $r = Get-BVar $cfg $state 'AWS_REGION'; if (-not $r) { $r = 'us-east-1' }
    $key = Get-StoredKey; if (-not $key) { Fail 'no key stored - run bedrockkey first' }
    $ids = Get-ProfileIds $key $r
    $pinned = @(@('opus', 'sonnet', 'haiku') | ForEach-Object { Get-BVar $cfg $state $PinVar[$_] } | Where-Object { $_ })
    Say "Claude models your key can call in $r   (* = pinned)"
    $claude = @($ids | Where-Object { $_ -match '\.anthropic\.claude-' } | Sort-Object)
    foreach ($id in $claude) {
        $mark = if ($pinned -contains $id) { '*' } else { ' ' }
        Write-Host "   $mark $id"
    }
    if (-not $claude.Count) { Warn 'none - enable them in the Bedrock console (Model catalog > Anthropic)' }
}

function Cmd-Pin($a1, $a2) {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $r = Get-BVar $cfg $state 'AWS_REGION'; if (-not $r) { $r = 'us-east-1' }
    $key = Get-StoredKey; if (-not $key) { Fail 'no key stored - run bedrockkey first' }
    $ids = Get-ProfileIds $key $r
    $store = Get-Store $cfg $state
    if (-not $a1 -or $a1 -eq 'auto' -or $a1 -eq 'latest') {
        Apply-Pins $store (Choose-Pins $ids $r $false)
    } elseif ($a1 -eq 'pick') {
        if ($NonInteractive) { Fail 'bedrockpin pick needs a console - run it from PowerShell' }
        Apply-Pins $store (Choose-Pins $ids $r $true)
    } else {
        $f = $a1.ToLower()
        if (-not $PinVar.ContainsKey($f)) { Fail "family must be opus, sonnet or haiku (got '$a1')" }
        if (-not $a2) { Fail "usage: bedrockpin $f <profile-id>   (see bedrockmodels)" }
        if ($a2 -eq 'none') { Del-Prop $store $PinVar[$f]; Ok "$f unpinned" }
        else {
            if (($ids -notcontains $a2) -and ($a2 -notmatch '^arn:aws:bedrock:')) {
                Fail "'$a2' is not a profile your key can call in $r - see bedrockmodels"
            }
            Set-Prop $store $PinVar[$f] $a2; Ok "$f pinned to $a2"
            if ($a2 -match '^global\.') { Set-Prop $store 'ANTHROPIC_BEDROCK_REGION_PREFIX' 'global' }
        }
    }
    Save-Store $cfg $state
    Restart-Note
}

# The session default ("model" in settings.json). Pins only cover the opus /
# sonnet / haiku aliases; this is how to run on anything else, e.g. Fable.
function Cmd-Use($what) {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $on = Is-BedrockOn $cfg
    if (-not $what) { Fail 'usage: bedrockuse <profile-id | opus | sonnet | haiku | default>   (see bedrockmodels)' }
    $w = $what.Trim()
    if ($w -eq 'default' -or $w -eq 'none') {
        Del-Prop $cfg 'model'; Del-Prop $state 'model'
        Write-Json $Settings $cfg -Backup; if (Test-Path $StateFile) { Write-Json $StateFile $state }
        Ok 'default model cleared - sessions start on the pinned Opus (or Claude Code''s default)'
        Restart-Note; return
    }
    if ($Aliases -contains $w.ToLower()) {
        Set-Prop $cfg 'model' $w.ToLower(); Write-Json $Settings $cfg -Backup
        Ok "sessions start on the '$($w.ToLower())' alias"; Restart-Note; return
    }
    if ($w -notmatch '^arn:aws:bedrock:') {
        $r = Get-BVar $cfg $state 'AWS_REGION'; if (-not $r) { $r = 'us-east-1' }
        $key = Get-StoredKey; if (-not $key) { Fail 'no key stored - run bedrockkey first' }
        $ids = Get-ProfileIds $key $r
        if ($ids -notcontains $w) { Fail "'$w' is not a profile your key can call in $r - see bedrockmodels" }
    }
    if ($on) {
        Set-Prop $cfg 'model' $w; Write-Json $Settings $cfg -Backup
        Ok "sessions start on $w"
    } else {
        # A Bedrock id would break the subscription, so keep it for bedrockon.
        Set-Prop $state 'model' $w; Write-Json $StateFile $state
        Ok "saved $w as the Bedrock default - applied on the next bedrockon"
    }
    Restart-Note
}

function Cmd-Test($what) {
    $cfg = Read-Json $Settings 'settings'; $state = Read-Json $StateFile 'state'
    $r = Get-BVar $cfg $state 'AWS_REGION'; if (-not $r) { $r = 'us-east-1' }
    $key = Get-StoredKey; if (-not $key) { Fail 'no key stored - run bedrockkey first' }
    $id = $null
    if ($what -and $PinVar.ContainsKey($what.ToLower())) { $id = Get-BVar $cfg $state $PinVar[$what.ToLower()] }
    elseif ($what) { $id = $what }
    else { $id = @(@('haiku', 'sonnet', 'opus') | ForEach-Object { Get-BVar $cfg $state $PinVar[$_] } | Where-Object { $_ })[0] }
    if (-not $id) { Fail 'nothing pinned to test - run bedrockpin, or pass a profile id' }
    Say "Test call to $id in $r"
    try { Ok "model replied: $(Converse $key $r $id)" }
    catch {
        $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
        $c = if ($code) { " ($code)" } else { '' }
        Fail "failed${c}: $($_.Exception.Message)"
    }
}

function Cmd-Uninstall {
    Say 'Remove the Bedrock setup'
    $cfg = Read-Json $Settings 'settings'
    if (Has $cfg 'env') {
        foreach ($v in ($BedrockVars + $KeyVar)) { Del-Prop $cfg.env $v }
        if ((Count-Props $cfg.env) -eq 0) { Del-Prop $cfg 'env' }
    }
    if ((Has $cfg 'model') -and (Is-BedrockModelId $cfg.model)) { Del-Prop $cfg 'model' }
    Write-Json $Settings $cfg -Backup
    Ok 'Bedrock settings removed from settings.json (your Claude subscription is used again)'
    foreach ($f in Get-ProfileTargets) { Write-Block $f '' -Remove }
    Write-Block (Get-BashRc) '' -Remove
    Ok 'helper commands removed from your profiles'
    if (Get-StoredKey) {
        # Without a console, keep the key: deleting it is the one step here that
        # cannot be undone by running setup again.
        if ($NonInteractive) { Info "key kept in $KeyVar - delete it with: [Environment]::SetEnvironmentVariable('$KeyVar', `$null, 'User')" }
        elseif (Confirm "  Also delete the stored Bedrock key ($KeyVar)?" $true) {
            [Environment]::SetEnvironmentVariable($KeyVar, $null, 'User'); Ok 'key deleted'
        } else { Info "key kept in $KeyVar" }
    }
    if (Test-Path $ToolDir) { Remove-Item $ToolDir -Recurse -Force; Ok "removed $ToolDir" }
    Info 'This repo folder is untouched - delete it yourself if you no longer need it.'
}

switch ($Command.ToLower()) {
    'setup'     { Cmd-Setup }
    'help'      { Cmd-Help }
    'status'    { Cmd-Status }
    'on'        { Cmd-On }
    'off'       { Cmd-Off }
    'key'       { Cmd-Key }
    'region'    { Cmd-Region $Arg1 }
    'models'    { Cmd-Models }
    'pin'       { Cmd-Pin $Arg1 $Arg2 }
    'test'      { Cmd-Test $Arg1 }
    'use'       { Cmd-Use $Arg1 }
    'install'   { Install-Helpers }
    'uninstall' { Cmd-Uninstall }
    default     { Warn "unknown command '$Command'"; Cmd-Help; exit 2 }
}
