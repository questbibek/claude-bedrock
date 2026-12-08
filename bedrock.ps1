# =============================================================
#  bedrock.ps1 - Claude Code on Amazon Bedrock (Windows)
#
#  Lives in  %USERPROFILE%\claude-bedrock  and is on your PATH as
#  "bedrock" (PowerShell, cmd and Git Bash alike).
#  Your settings:  %USERPROFILE%\claude-bedrock\.env
#
#    bedrock              menu: switch, key, region, models, test...
#    bedrock setup        walk through everything (safe to re-run)
#    bedrock help         every command
#
#  First install: see setup.ps1 (one line, from any folder).
# =============================================================
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Command = '',
    [Parameter(Position = 1)][string]$Arg1,
    [Parameter(Position = 2)][string]$Arg2,
    [string]$Region,
    [Alias('y', 'NonInteractive')][switch]$Yes,
    [switch]$NoTest
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$AppDir    = if ($env:CLAUDE_BEDROCK_HOME) { $env:CLAUDE_BEDROCK_HOME } else { Join-Path $env:USERPROFILE 'claude-bedrock' }
$EnvFile   = Join-Path $AppDir '.env'
$BinDir    = Join-Path $AppDir 'bin'
$ConfigDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
$Settings  = Join-Path $ConfigDir 'settings.json'
# Tests set CLAUDE_BEDROCK_SANDBOX: Windows user variables and PATH are left alone.
$Sandbox   = [bool]$env:CLAUDE_BEDROCK_SANDBOX
$VarScope  = if ($Sandbox) { 'Process' } else { 'User' }
$KeepBackups = 5

$KeyVar   = 'AWS_BEARER_TOKEN_BEDROCK'
$OnVar    = 'CLAUDE_CODE_USE_BEDROCK'
$Families = @('opus', 'sonnet', 'haiku')
$PinVar   = @{ opus = 'ANTHROPIC_DEFAULT_OPUS_MODEL'; sonnet = 'ANTHROPIC_DEFAULT_SONNET_MODEL'; haiku = 'ANTHROPIC_DEFAULT_HAIKU_MODEL' }
$Aliases  = @('default', 'opus', 'sonnet', 'haiku', 'opusplan', 'best')
# What this tool owns in the "env" block of settings.json. Nothing else there is touched.
$Managed  = @($OnVar, 'AWS_REGION', 'ANTHROPIC_BEDROCK_REGION_PREFIX', 'ANTHROPIC_DEFAULT_OPUS_MODEL',
              'ANTHROPIC_DEFAULT_SONNET_MODEL', 'ANTHROPIC_DEFAULT_HAIKU_MODEL', 'ANTHROPIC_MODEL', $KeyVar)
$Regions  = 'us-east-1, us-east-2, us-west-2, eu-central-1, eu-west-1, ap-south-1, ap-southeast-1, ap-southeast-2, ap-northeast-1'

# ---------- output and prompts ----------
function Title($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Step($m)  { Write-Host "  > $m" -ForegroundColor Gray }
function Good($m)  { Write-Host "  OK $m" -ForegroundColor Green }
function Warn($m)  { Write-Host "  !  $m" -ForegroundColor Yellow }
function Info($m)  { Write-Host "     $m" }
function Hint($m)  { Write-Host "     $m" -ForegroundColor DarkGray }
function Fail($m)  { throw (New-Object Exception "cb:$m") }

function Confirm-Step([string]$q, [bool]$default = $true) {
    if ($Yes) { Hint "$q -> $(if ($default) { 'yes' } else { 'no' }) (auto)"; return $default }
    $a = Read-Host "$q $(if ($default) { '[Y/n]' } else { '[y/N]' })"
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return $a.Trim().ToLower().StartsWith('y')
}
function Ask([string]$q, [string]$default = '') {
    if ($Yes) { return $default }
    $a = Read-Host $q
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return $a.Trim()
}
function Mask([string]$v) {
    if (-not $v) { return '(not set)' }
    if ($v.Length -le 12) { return ('*' * $v.Length) }
    return $v.Substring(0, 4) + '******' + $v.Substring($v.Length - 4) + " ($($v.Length) chars)"
}
function Restart-Note([switch]$Full) {
    Write-Host ''
    if ($Full) { Hint 'Fully QUIT VS Code (every window) and reopen it - a window reload is not enough.' }
    else { Hint 'Start a new Claude Code session to apply it (VS Code: Ctrl+Shift+P > Developer: Reload Window).' }
}

# ---------- the .env file ----------
function Read-EnvFile([string]$path) {
    $d = [ordered]@{}
    if (-not (Test-Path $path)) { return $d }
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
        $k, $v = $line -split '=', 2
        $d[$k.Trim()] = $v.Trim().Trim('"').Trim("'")
    }
    return $d
}
function Get-Val($d, $k) { if ($d.Contains($k) -and $null -ne $d[$k]) { return [string]$d[$k] }; return '' }

function Save-EnvFile($d) {
    $L = New-Object System.Collections.Generic.List[string]
    function Add-Line($s) { $L.Add($s) }
    Add-Line '# Claude Code on Amazon Bedrock - your settings. Never commit this file.'
    Add-Line '# Change values with the bedrock command, or edit here and run:  bedrock apply'
    Add-Line ''
    Add-Line '# 1 = Claude Code uses Amazon Bedrock, 0 = your Claude subscription'
    Add-Line "$OnVar=$(Get-Val $d $OnVar)"
    Add-Line ''
    Add-Line '# Bedrock API key: AWS console > Amazon Bedrock > API keys'
    Add-Line "$KeyVar=$(Get-Val $d $KeyVar)"
    Add-Line ''
    Add-Line '# The region the key was created in (keys are region-scoped)'
    Add-Line "AWS_REGION=$(Get-Val $d 'AWS_REGION')"
    Add-Line ''
    Add-Line '# Models behind /model opus, sonnet and haiku (empty = Claude Code''s default)'
    foreach ($f in $Families) { Add-Line "$($PinVar[$f])=$(Get-Val $d $PinVar[$f])" }
    Add-Line ''
    Add-Line '# Model new sessions start on (empty = the pinned Opus)'
    Add-Line "ANTHROPIC_MODEL=$(Get-Val $d 'ANTHROPIC_MODEL')"
    $known = @($OnVar, $KeyVar, 'AWS_REGION', 'ANTHROPIC_MODEL') + @($PinVar.Values)
    $extra = @($d.Keys | Where-Object { $known -notcontains $_ })
    if ($extra.Count) {
        Add-Line ''
        Add-Line '# Other values (kept as they are)'
        foreach ($k in $extra) { Add-Line "$k=$($d[$k])" }
    }
    if (-not (Test-Path $AppDir)) { New-Item -ItemType Directory -Force $AppDir | Out-Null }
    [IO.File]::WriteAllText($EnvFile, (($L -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
}

# ---------- settings.json ----------
function Has($obj, $name) { return ($null -ne $obj) -and ($null -ne $obj.PSObject.Properties[$name]) }
function Set-Prop($obj, $name, $value) { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }
function Del-Prop($obj, $name) { if (Has $obj $name) { $obj.PSObject.Properties.Remove($name) } }
function Read-Json($path) {
    if (-not (Test-Path $path)) { return [pscustomobject]@{} }
    $raw = [IO.File]::ReadAllText($path)
    if ([string]::IsNullOrWhiteSpace($raw)) { return [pscustomobject]@{} }
    try { return ($raw | ConvertFrom-Json) }
    catch { Fail "$path is not valid JSON. Fix or move it first - refusing to overwrite it." }
}
function Write-Json($path, $obj) {
    $dir = Split-Path $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    if (Test-Path $path) {
        Copy-Item $path ("$path.bak-" + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force
        Get-ChildItem "$path.bak-*" | Sort-Object Name -Descending | Select-Object -Skip $KeepBackups | Remove-Item -Force
    }
    [IO.File]::WriteAllText($path, ($obj | ConvertTo-Json -Depth 50) + "`n", (New-Object Text.UTF8Encoding($false)))
}
function Is-On($d) { return (Get-Val $d $OnVar) -match '^(1|true|yes|on)$' }
function Is-BedrockModelId($m) { return ("$m" -match '^([a-z-]+\.)?anthropic\.claude-') -or ("$m" -match '^arn:aws:bedrock:') }

# The env values settings.json should hold, given the .env. Empty when Bedrock is off.
function Get-Desired($d) {
    $w = [ordered]@{}
    if (-not (Is-On $d)) { return $w }
    $w[$OnVar] = '1'
    foreach ($k in @('AWS_REGION') + @($Families | ForEach-Object { $PinVar[$_] }) + @('ANTHROPIC_MODEL')) {
        $v = Get-Val $d $k; if ($v) { $w[$k] = $v }
    }
    if (@($Families | Where-Object { (Get-Val $d $PinVar[$_]) -like 'global.*' }).Count) { $w['ANTHROPIC_BEDROCK_REGION_PREFIX'] = 'global' }
    return $w
}
function Test-InSync($d, $cfg) {
    $want = Get-Desired $d
    foreach ($k in $Managed) {
        $have = if ((Has $cfg 'env') -and (Has $cfg.env $k)) { [string]$cfg.env.$k } else { '' }
        $need = if ($want.Contains($k)) { $want[$k] } else { '' }
        if ($have -ne $need) { return $false }
    }
    return $true
}

# ---------- Windows: user variables and PATH ----------
function Send-EnvChange {
    # Tell Explorer (and so every app started afterwards) that user variables changed.
    if (-not ('ClaudeBedrock.Native' -as [type])) {
        Add-Type -Namespace ClaudeBedrock -Name Native -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
    }
    $r = [UIntPtr]::Zero
    [void][ClaudeBedrock.Native]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$r)
}
function Get-UserVar($name) { return [Environment]::GetEnvironmentVariable($name, $VarScope) }
function Set-UserVar($name, $value) {
    if ((Get-UserVar $name) -ceq $value) { return }
    [Environment]::SetEnvironmentVariable($name, $value, $VarScope)
    [Environment]::SetEnvironmentVariable($name, $value, 'Process')
}
function Test-OnPath {
    return [bool](@($env:Path -split ';') | Where-Object { $_ -and ($_.TrimEnd('\') -ieq $BinDir.TrimEnd('\')) })
}
# Edits the raw registry value so entries like %USERPROFILE%\... stay unexpanded.
function Update-UserPath([switch]$Remove) {
    $inProcess = @($env:Path -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ine $BinDir.TrimEnd('\')) })
    $env:Path = (@(if (-not $Remove) { $BinDir }) + $inProcess) -join ';'
    if ($Sandbox) { return $false }
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $parts = @($raw -split ';' | Where-Object { $_ })
        $mine = { [Environment]::ExpandEnvironmentVariables($args[0]).TrimEnd('\') -ieq $BinDir.TrimEnd('\') }
        $has = @($parts | Where-Object { & $mine $_ }).Count -gt 0
        if ($Remove -and $has) { $parts = @($parts | Where-Object { -not (& $mine $_) }) }
        elseif (-not $Remove -and -not $has) { $parts += $BinDir }
        else { return $false }
        $key.SetValue('Path', ($parts -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
    } finally { $key.Close() }
    Send-EnvChange
    return $true
}

# ---------- apply the .env ----------
function Apply-Settings($d, [switch]$Quiet) {
    $region = Get-Val $d 'AWS_REGION'
    if ($region) { Test-Region $region }
    # The key: a Windows user variable, seen by every app started afterwards (VS Code included).
    $key = Get-Val $d $KeyVar
    if ($key) {
        $was = Get-UserVar $KeyVar
        Set-UserVar $KeyVar $key
        if (-not $Quiet -and $was -cne $key) { Good "key stored in your Windows user variable $KeyVar" }
    }
    # Everything else: the env block of settings.json, so it reaches Claude Code only
    # (an AWS_REGION user variable would also change the AWS CLI's region).
    $cfg = Read-Json $Settings
    $before = $cfg | ConvertTo-Json -Depth 50
    if (-not (Has $cfg 'env')) { Set-Prop $cfg 'env' ([pscustomobject]@{}) }
    # A Bedrock id as "model" breaks the subscription and skips Claude Code's
    # profile check; it belongs in ANTHROPIC_MODEL, which only applies while on.
    if ((Has $cfg 'model') -and (Is-BedrockModelId $cfg.model)) {
        if (-not (Get-Val $d 'ANTHROPIC_MODEL')) { $d['ANTHROPIC_MODEL'] = [string]$cfg.model; Save-EnvFile $d }
        Del-Prop $cfg 'model'
        if (-not $Quiet) { Good "moved `"model`": `"$($d['ANTHROPIC_MODEL'])`" from settings.json to ANTHROPIC_MODEL in .env" }
    }
    foreach ($k in $Managed) { Del-Prop $cfg.env $k }
    $want = Get-Desired $d
    foreach ($k in $want.Keys) { Set-Prop $cfg.env $k $want[$k] }
    if (@($cfg.env.PSObject.Properties).Count -eq 0) { Del-Prop $cfg 'env' }
    if (($cfg | ConvertTo-Json -Depth 50) -ne $before) {
        Write-Json $Settings $cfg
        if (-not $Quiet) { Good "Claude Code settings updated ($Settings, backup kept)" }
    } elseif (-not $Quiet) { Good 'Claude Code settings already match' }
    # A machine-level switch beats settings.json, so "off" would silently do nothing.
    $os = Get-UserVar $OnVar
    if ($os) {
        Warn "$OnVar=$os is set as a Windows user variable and overrides these settings."
        if (Confirm-Step '  Remove that variable?' $true) {
            [Environment]::SetEnvironmentVariable($OnVar, $null, $VarScope); Good 'removed'
        }
    }
}

# ---------- Bedrock calls ----------
function Test-Region($r) {
    if ("$r" -notmatch '^[a-z]{2}(-gov)?-[a-z]+-\d$') { Fail "'$r' is not an AWS region name (e.g. us-east-1, ap-southeast-1)" }
}
function Get-ProfileIds($key, $region) {
    $headers = @{ Authorization = "Bearer $key" }
    $ids = New-Object System.Collections.Generic.List[string]; $next = $null
    try {
        do {
            $u = "https://bedrock.$region.amazonaws.com/inference-profiles?maxResults=1000&typeEquals=SYSTEM_DEFINED"
            if ($next) { $u += '&nextToken=' + [uri]::EscapeDataString($next) }
            $r = Invoke-RestMethod -Uri $u -Headers $headers -Method Get -TimeoutSec 30
            foreach ($p in @($r.inferenceProfileSummaries)) { if ($p) { $ids.Add([string]$p.inferenceProfileId) } }
            $next = $r.nextToken
        } while ($next)
        return [pscustomobject]@{ ok = $true; ids = $ids.ToArray(); rejected = $false; msg = '' }
    } catch {
        $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
        if ($code -eq 401 -or $code -eq 403) {
            return [pscustomobject]@{ ok = $false; ids = @(); rejected = $true
                msg = "Bedrock rejected the key in $region ($code): the key was made in another region, it has expired, or it lacks bedrock:ListInferenceProfiles." }
        }
        return [pscustomobject]@{ ok = $false; ids = @(); rejected = $false; msg = "could not reach Bedrock in ${region}: $($_.Exception.Message)" }
    }
}
function Need-ProfileIds($key, $region) {
    if (-not $key) { Fail 'no key stored - run: bedrock key' }
    $r = Get-ProfileIds $key $region
    if (-not $r.ok) { Fail $r.msg }
    return , $r.ids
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
        $out += [pscustomobject]@{ id = $id; score = ([int]$m.Groups['maj'].Value) * 10000 + $min * 100 + $rank }
    }
    return , @($out | Sort-Object score -Descending | ForEach-Object { $_.id })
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
function Invoke-Test($d, $id) {
    $region = Get-Val $d 'AWS_REGION'
    Step "Test call to $id in $region"
    try { Good "model replied: $(Converse (Get-Val $d $KeyVar) $region $id)"; return $true }
    catch {
        $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
        Warn "test call failed$(if ($code) { " ($code)" }): $($_.Exception.Message)"
        Hint 'Listing models worked but calling one did not: check bedrock:InvokeModel* permissions on the key,'
        Hint 'and that Anthropic models are enabled (Bedrock console > Model catalog).'
        return $false
    }
}

# ---------- walkthrough prompts ----------
function Looks-LikeKey($k) { return "$k" -match '^(ABSK|bedrock-api-key-)[A-Za-z0-9+/=_.\-]{20,}$' }
function Read-BedrockKey([string]$current) {
    Write-Host ''
    Write-Host "    $KeyVar  [$(if ($current) { 'set: ' + (Mask $current) } else { 'not set' })]" -ForegroundColor White
    Hint 'Create one: AWS console > Amazon Bedrock > API keys. It starts with ABSK.'
    Hint 'Easiest: COPY the key, then just press Enter here - it is read from the clipboard and never shown.'
    Hint 'You can also paste it after the prompt (right-click pastes in every console).'
    if ($current) { Hint 'Press Enter with no new key copied to KEEP the current one.' }
    while ($true) {
        $typed = Read-Host '    Key'
        if (-not [string]::IsNullOrWhiteSpace($typed)) {
            $k = $typed.Trim().Trim('"').Trim("'")
            if (Looks-LikeKey $k) { Good "got it: $(Mask $k)"; return $k }
            Warn "that doesn't look like a Bedrock API key (they start with ABSK or bedrock-api-key-)."
            if (Confirm-Step '    Use it anyway?' $false) { return $k }
            continue
        }
        $clip = (@(Get-Clipboard -ErrorAction SilentlyContinue) -join '').Trim().Trim('"').Trim("'")
        if ((Looks-LikeKey $clip) -and $clip -cne $current) {
            if (-not $current -or (Confirm-Step "    Use the key on your clipboard ($(Mask $clip)) instead of the current one?" $true)) {
                Good "read from the clipboard: $(Mask $clip)"; return $clip
            }
        }
        if ($current) { Good "keeping the current key $(Mask $current)"; return $current }
        Warn 'no key on the clipboard. Copy the key in the AWS console, then press Enter again.'
    }
}
function Read-Region([string]$current) {
    Write-Host ''
    Write-Host "    AWS_REGION  [current: $current]" -ForegroundColor White
    Hint 'The region the key was created in (keys only work in their own region).'
    Hint "Common: $Regions"
    while ($true) {
        $r = (Ask '    Press Enter to keep, or type a region' $current).ToLower()
        if ($r -match '^[a-z]{2}(-gov)?-[a-z]+-\d$') { return $r }
        Warn "'$r' is not an AWS region name"
    }
}
# Keeps the current pin when the region still has it, else the newest.
function Choose-Pins($d, $ids, $region, [bool]$keepCurrent, [bool]$ask) {
    $picks = @{}; $cands = @{}
    foreach ($f in $Families) {
        $c = Get-Candidates $ids $f $region
        $cands[$f] = $c
        $cur = Get-Val $d $PinVar[$f]
        $picks[$f] = if ($keepCurrent -and $cur -and ($ids -contains $cur)) { $cur } elseif ($c.Count) { $c[0] } else { '' }
    }
    if (-not ($picks.opus -or $picks.sonnet)) {
        Fail "no current Claude models visible in $region. Enable them: Bedrock console > Model catalog > an Anthropic model > submit the use-case form."
    }
    $show = {
        foreach ($f in $Families) {
            if (-not $picks[$f]) { Warn ('{0,-7} not pinned (Claude Code uses its default)' -f $f); continue }
            $newer = if ($cands[$f].Count -and $cands[$f][0] -ne $picks[$f]) { "   (newer: $($cands[$f][0]))" } else { '' }
            Good ('{0,-7} {1}{2}' -f $f, $picks[$f], $newer)
        }
    }
    & $show
    if ($ask -and -not $Yes -and -not (Confirm-Step '  Use these?' $true)) {
        foreach ($f in $Families) {
            $c = $cands[$f]
            if (-not $c.Count) { continue }
            Write-Host ''; Info "$f models:"
            $def = 1
            for ($i = 0; $i -lt $c.Count; $i++) {
                if ($c[$i] -eq $picks[$f]) { $def = $i + 1 }
                Info ('  {0,2}) {1}' -f ($i + 1), $c[$i])
            }
            Info '   0) do not pin (Claude Code picks its default)'
            $a = Ask "  Choose $f [$def]" "$def"
            if ($a -eq '0') { $picks[$f] = '' }
            elseif ($a -match '^\d+$' -and [int]$a -ge 1 -and [int]$a -le $c.Count) { $picks[$f] = $c[[int]$a - 1] }
            else { Warn "not a choice - keeping $($picks[$f])" }
        }
        Write-Host ''; & $show
    }
    foreach ($f in $Families) { $d[$PinVar[$f]] = $picks[$f] }
}
# Region (and key) until Bedrock accepts them; returns the visible profile ids.
function Resolve-Access($d, [bool]$askKey, [bool]$askRegion) {
    $key = Get-Val $d $KeyVar
    $region = if ($Region) { $Region.ToLower() } elseif (Get-Val $d 'AWS_REGION') { Get-Val $d 'AWS_REGION' } else { 'us-east-1' }
    if ($askKey -and -not $Yes) { $key = Read-BedrockKey $key }
    if ($askRegion -and -not $Yes -and -not $Region) { $region = Read-Region $region }
    if (-not $key) { Fail "no key in $EnvFile - run: bedrock setup" }
    while ($true) {
        Test-Region $region
        Write-Host ''
        Step "Checking the key with Bedrock in $region"
        $res = Get-ProfileIds $key $region
        if ($res.ok) { break }
        Warn $res.msg
        if ($Yes) { Fail 'stopped (one-shot mode)' }
        $c = (Ask '    [k] enter the key again   [r] try another region   [q] quit   (k)' 'k').ToLower()
        if ($c.StartsWith('q')) { Fail 'stopped - nothing was changed' }
        elseif ($c.StartsWith('r')) { $region = Read-Region $region }
        else { $key = Read-BedrockKey '' }
    }
    Good "key accepted - $($res.ids.Count) model profiles visible in $region"
    # Saved only now, so a rejected key never replaces a working one.
    $d[$KeyVar] = $key; $d['AWS_REGION'] = $region
    return , $res.ids
}

# ---------- older versions of this tool ----------
# Seeds a new .env from what an earlier setup left behind.
function Get-Settings {
    $d = Read-EnvFile $EnvFile
    if (Test-Path $EnvFile) { return $d }
    $cfg = Read-Json $Settings
    if (Has $cfg 'env') { foreach ($k in $Managed) { if ((Has $cfg.env $k) -and $k -ne 'ANTHROPIC_BEDROCK_REGION_PREFIX') { $d[$k] = [string]$cfg.env.$k } } }
    if ((Has $cfg 'model') -and (Is-BedrockModelId $cfg.model)) { $d['ANTHROPIC_MODEL'] = [string]$cfg.model }
    $oldState = Join-Path $env:USERPROFILE '.claude-bedrock\state.json'
    if (-not $Sandbox -and (Test-Path $oldState)) {
        $s = Read-Json $oldState
        if (Has $s 'env') { foreach ($p in $s.env.PSObject.Properties) { if ($p.Name -ne 'ANTHROPIC_BEDROCK_REGION_PREFIX') { $d[$p.Name] = [string]$p.Value } } }
        if (Has $s 'model') { $d['ANTHROPIC_MODEL'] = [string]$s.model }
        $d[$OnVar] = '0'   # state.json only exists while the old tool had Bedrock off
    }
    if (-not (Get-Val $d $KeyVar)) { $k = Get-UserVar $KeyVar; if ($k) { $d[$KeyVar] = $k } }
    return $d
}
function Remove-OldInstall {
    if ($Sandbox) { return }
    $start = '# >>> claude-bedrock >>>'; $end = '# <<< claude-bedrock <<<'
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $files = @((Join-Path $docs 'PowerShell\profile.ps1'), (Join-Path $docs 'WindowsPowerShell\profile.ps1'), (Join-Path $env:USERPROFILE '.bashrc'))
    foreach ($f in $files) {
        if (-not (Test-Path $f)) { continue }
        $text = [IO.File]::ReadAllText($f)
        if (-not $text.Contains($start)) { continue }
        $text = [regex]::Replace($text, "(?s)\r?\n?" + [regex]::Escape($start) + '.*?' + [regex]::Escape($end) + "\r?\n?", "`n")
        $bash = $f -like '*.bashrc'
        $text = $text.TrimEnd() + $(if ($bash) { "`n" } else { "`r`n" })
        [IO.File]::WriteAllText($f, $text, (New-Object Text.UTF8Encoding(-not $bash)))
        Good "removed the old bedrock* helper block from $f"
    }
    $old = Join-Path $env:USERPROFILE '.claude-bedrock'
    if (Test-Path $old) { Remove-Item $old -Recurse -Force; Good "removed the old $old folder (its settings are in .env now)" }
}

# =================== commands ===================
function Cmd-Setup {
    Title 'Claude Code on Amazon Bedrock - setup'
    Info "Your settings file: $EnvFile"
    Info 'Safe to re-run: press Enter to keep anything that is already set.'
    if ($Yes) { Warn 'ONE-SHOT MODE: no questions; uses what .env already holds.' }
    $d = Get-Settings

    Title '1. API key and region'
    $ids = Resolve-Access $d $true $true

    Title '2. Models'
    Hint 'The newest Opus, Sonnet and Haiku your account can call (your current picks are kept).'
    Choose-Pins $d $ids (Get-Val $d 'AWS_REGION') $true $true
    $start = Get-Val $d 'ANTHROPIC_MODEL'
    if ($start -and ($Aliases -notcontains $start) -and ($start -notmatch '^arn:') -and ($ids -notcontains $start)) {
        Warn "start model $start is not available in $(Get-Val $d 'AWS_REGION') - cleared (sessions start on the pinned Opus)"
        $d['ANTHROPIC_MODEL'] = ''
    }

    Title '3. Switch Claude Code to Bedrock'
    $on = Confirm-Step '  Use Amazon Bedrock now? (no = stay on your Claude subscription; switch later with: bedrock on)' $true
    $d[$OnVar] = if ($on) { '1' } else { '0' }
    Save-EnvFile $d
    Good "saved $EnvFile"
    Apply-Settings $d

    if (-not $NoTest) {
        Title '4. Test call'
        $probe = @(@('haiku', 'sonnet', 'opus') | ForEach-Object { Get-Val $d $PinVar[$_] } | Where-Object { $_ })[0]
        [void](Invoke-Test $d $probe)
    }

    Title '5. The bedrock command'
    if (Update-UserPath) { Good "added $BinDir to your PATH" } else { Good "$BinDir is on your PATH" }
    Remove-OldInstall

    Title 'Done!'
    Info "Provider: $(if ($on) { 'Amazon Bedrock' } else { 'Claude subscription (Bedrock ready: bedrock on)' })"
    Write-Host ''
    Write-Host '  1. Fully QUIT VS Code (every window) and reopen it - a reload is not enough.' -ForegroundColor Green
    Write-Host '  2. In Claude Code run /status - the provider should read "Amazon Bedrock".' -ForegroundColor Green
    Write-Host '  3. In a NEW terminal type  bedrock  for the menu (switch, key, region, models).' -ForegroundColor Green
    Write-Host ''
    Hint 'Change anything later? Run  bedrock setup  again - it keeps what you set.'
    Hint 'On Bedrock, WebSearch is not available; WebFetch still works.'
}

function Cmd-Status {
    $d = Read-EnvFile $EnvFile
    $cfg = Read-Json $Settings
    $live = (Has $cfg 'env') -and (Has $cfg.env $OnVar) -and ("$($cfg.env.$OnVar)" -match '^(1|true)$')
    Title 'Status'
    if ($live) { Write-Host '  Claude Code provider: Amazon Bedrock' -ForegroundColor Green }
    elseif ([Environment]::GetEnvironmentVariable('ANTHROPIC_API_KEY', $VarScope) -or ((Has $cfg 'env') -and (Has $cfg.env 'ANTHROPIC_API_KEY'))) {
        Write-Host '  Claude Code provider: Anthropic API key (ANTHROPIC_API_KEY)' -ForegroundColor Green
    } else { Write-Host '  Claude Code provider: Claude subscription (your /login account)' -ForegroundColor Green }
    if (-not (Test-Path $EnvFile)) { Warn "Bedrock is not set up yet - run: bedrock setup"; Write-Host ''; return }
    Write-Host ''
    Info ('{0,-8} {1}' -f 'bedrock', $(if (Is-On $d) { 'on' } else { 'off (bedrock on to use it)' }))
    Info ('{0,-8} {1}' -f 'region', $(if (Get-Val $d 'AWS_REGION') { Get-Val $d 'AWS_REGION' } else { '(not set)' }))
    foreach ($f in $Families) { Info ('{0,-8} {1}' -f $f, $(if (Get-Val $d $PinVar[$f]) { Get-Val $d $PinVar[$f] } else { '(not pinned)' })) }
    Info ('{0,-8} {1}' -f 'start', $(if (Get-Val $d 'ANTHROPIC_MODEL') { Get-Val $d 'ANTHROPIC_MODEL' } else { '(pinned Opus)' }))
    Info ('{0,-8} {1}' -f 'key', (Mask (Get-Val $d $KeyVar)))
    Info ('{0,-8} {1}' -f 'files', "$EnvFile  ->  $Settings")
    Write-Host ''
    if (-not (Test-InSync $d $cfg)) { Warn 'Claude Code settings do not match .env - run: bedrock apply' }
    if ((Get-Val $d $KeyVar) -and (Get-UserVar $KeyVar) -cne (Get-Val $d $KeyVar)) { Warn "the $KeyVar user variable differs from .env - run: bedrock apply" }
    if (Get-UserVar $OnVar) { Warn "$OnVar is set as a Windows user variable and overrides on/off - bedrock apply offers to remove it" }
    if ((Has $cfg 'model') -and (Is-BedrockModelId $cfg.model)) { Warn "settings.json has a Bedrock `"model`" - bedrock apply moves it to .env" }
    if (-not (Test-OnPath)) { Hint "the bedrock command is not on PATH in this terminal yet (open a new one, or run bedrock setup)" }
}

function Set-OnOff([bool]$on) {
    $d = Read-EnvFile $EnvFile
    if (-not (Get-Val $d $KeyVar)) {
        if ($on) { Warn 'no Bedrock key yet - running setup'; Cmd-Setup; return }
        Fail "nothing to switch off - Bedrock is not set up ($EnvFile)"
    }
    $d[$OnVar] = if ($on) { '1' } else { '0' }
    Save-EnvFile $d
    Apply-Settings $d -Quiet
    if ($on) { Good 'Bedrock is ON' }
    else {
        Good 'Bedrock is OFF - Claude Code uses your Claude subscription again'
        Hint 'Your key, region and models stay in .env. bedrock on switches back.'
        Hint 'If Claude Code asks you to sign in, run /login and choose your Claude account.'
    }
    Restart-Note -Full
}

function Cmd-Key {
    $d = Read-EnvFile $EnvFile
    $d[$KeyVar] = ''
    Title 'New Bedrock API key'
    $old = Get-UserVar $KeyVar
    if (-not $Yes) { $d[$KeyVar] = Read-BedrockKey '' }
    elseif ($env:BEDROCK_API_KEY) { $d[$KeyVar] = $env:BEDROCK_API_KEY }
    [void](Resolve-Access $d $false $false)
    Save-EnvFile $d
    Apply-Settings $d -Quiet
    Good "key saved ($(Mask $d[$KeyVar]))$(if ($old -and $old -ceq $d[$KeyVar]) { ' - same as before' })"
    Restart-Note -Full
}

function Cmd-Region($r) {
    $d = Read-EnvFile $EnvFile
    if (-not $r) { $r = $Region }
    if (-not $r) { $r = Read-Region (Get-Val $d 'AWS_REGION') }
    $script:Region = $r
    $ids = Resolve-Access $d $false $false
    Choose-Pins $d $ids $r $true $false
    Save-EnvFile $d
    Apply-Settings $d -Quiet
    Good "region is now $r"
    Restart-Note
}

function Cmd-Models {
    $d = Read-EnvFile $EnvFile
    $r = Get-Val $d 'AWS_REGION'; if (-not $r) { Fail 'no region set - run: bedrock setup' }
    $ids = Need-ProfileIds (Get-Val $d $KeyVar) $r
    $pinned = @($Families | ForEach-Object { Get-Val $d $PinVar[$_] } | Where-Object { $_ })
    Title "Claude models your key can call in $r   (* = pinned)"
    $claude = @($ids | Where-Object { $_ -match '\.anthropic\.claude-' } | Sort-Object)
    foreach ($id in $claude) { Write-Host "   $(if ($pinned -contains $id) { '*' } else { ' ' }) $id" }
    if (-not $claude.Count) { Warn 'none - enable them in the Bedrock console (Model catalog > Anthropic)' }
}

function Cmd-Pin($a1, $a2) {
    $d = Read-EnvFile $EnvFile
    $r = Get-Val $d 'AWS_REGION'; if (-not $r) { Fail 'no region set - run: bedrock setup' }
    $ids = Need-ProfileIds (Get-Val $d $KeyVar) $r
    if (-not $a1 -or $a1 -eq 'auto' -or $a1 -eq 'latest') {
        Title 'Pinning the newest models'; Choose-Pins $d $ids $r $false $false
    } elseif ($a1 -eq 'pick') {
        if ($Yes) { Fail 'bedrock pin pick needs a console' }
        Title 'Choose models'; Choose-Pins $d $ids $r $true $true
    } else {
        $f = $a1.ToLower()
        if (-not $PinVar.ContainsKey($f)) { Fail "family must be opus, sonnet or haiku (got '$a1')" }
        if (-not $a2) { Fail "usage: bedrock pin $f <profile-id>   (see: bedrock models)" }
        if ($a2 -eq 'none') { $d[$PinVar[$f]] = ''; Good "$f unpinned" }
        else {
            if (($ids -notcontains $a2) -and ($a2 -notmatch '^arn:aws:bedrock:')) { Fail "'$a2' is not a profile your key can call in $r - see: bedrock models" }
            $d[$PinVar[$f]] = $a2; Good "$f pinned to $a2"
        }
    }
    Save-EnvFile $d
    Apply-Settings $d -Quiet
    Restart-Note
}

# The model new sessions start on. Pins only cover the opus / sonnet / haiku
# aliases; this is how to run on anything else.
function Cmd-Use($what) {
    $d = Read-EnvFile $EnvFile
    if (-not $what) { Fail 'usage: bedrock use <profile-id | opus | sonnet | haiku | default>   (see: bedrock models)' }
    $w = $what.Trim()
    if ($w -eq 'default' -or $w -eq 'none') { $d['ANTHROPIC_MODEL'] = ''; $msg = 'sessions start on the pinned Opus' }
    elseif ($Aliases -contains $w.ToLower()) { $d['ANTHROPIC_MODEL'] = $w.ToLower(); $msg = "sessions start on the '$($w.ToLower())' alias" }
    else {
        if ($w -notmatch '^arn:aws:bedrock:') {
            $r = Get-Val $d 'AWS_REGION'
            $ids = Need-ProfileIds (Get-Val $d $KeyVar) $r
            if ($ids -notcontains $w) { Fail "'$w' is not a profile your key can call in $r - see: bedrock models" }
        }
        $d['ANTHROPIC_MODEL'] = $w; $msg = "sessions start on $w"
    }
    Save-EnvFile $d
    Apply-Settings $d -Quiet
    Good "$msg$(if (-not (Is-On $d)) { ' (applies when Bedrock is on)' })"
    Restart-Note
}

function Cmd-Test($what) {
    $d = Read-EnvFile $EnvFile
    if (-not (Get-Val $d $KeyVar)) { Fail 'no key stored - run: bedrock setup' }
    $id = if ($what -and $PinVar.ContainsKey($what.ToLower())) { Get-Val $d $PinVar[$what.ToLower()] }
          elseif ($what) { $what }
          else { @(@('haiku', 'sonnet', 'opus') | ForEach-Object { Get-Val $d $PinVar[$_] } | Where-Object { $_ })[0] }
    if (-not $id) { Fail 'nothing pinned to test - run: bedrock pin, or pass a profile id' }
    if (-not (Invoke-Test $d $id)) { Fail 'test failed' }
}

function Cmd-Apply {
    if (-not (Test-Path $EnvFile)) { Fail "no $EnvFile yet - run: bedrock setup" }
    $d = Read-EnvFile $EnvFile
    Apply-Settings $d
    Good "applied $EnvFile ($(if (Is-On $d) { 'Bedrock on' } else { 'Bedrock off' }))"
    Restart-Note -Full
}

function Cmd-Edit {
    if (-not (Test-Path $EnvFile)) { Save-EnvFile (Get-Settings) }
    Step "Opening $EnvFile - save and close Notepad to apply it"
    Start-Process notepad.exe -ArgumentList "`"$EnvFile`"" -Wait
    Cmd-Apply
}

function Cmd-Update {
    if (-not (Test-Path (Join-Path $AppDir '.git'))) { Fail "$AppDir is not a git clone - reinstall with setup.ps1" }
    Step 'Pulling the latest version'
    git -C "$AppDir" pull --ff-only
    if ($LASTEXITCODE -ne 0) { Fail 'git pull failed (see above)' }
    Good 'up to date'
}

function Cmd-Uninstall {
    Title 'Remove the Bedrock setup'
    $d = Read-EnvFile $EnvFile
    $d[$OnVar] = '0'
    Apply-Settings $d -Quiet
    Good 'Bedrock settings removed from settings.json (your Claude subscription is used again)'
    if (Update-UserPath -Remove) { Good "removed $BinDir from your PATH" }
    if (Get-UserVar $KeyVar) {
        if (Confirm-Step "  Also delete the $KeyVar Windows user variable?" $true) {
            [Environment]::SetEnvironmentVariable($KeyVar, $null, $VarScope); Good 'key variable deleted'
        } else { Info "kept $KeyVar" }
    }
    if ((Test-Path $EnvFile) -and (Confirm-Step "  Delete $EnvFile (it holds the key)?" $true)) { Remove-Item $EnvFile -Force; Good '.env deleted' }
    Hint "To remove the program too, close this terminal and delete $AppDir"
}

function Cmd-Help {
    Title 'bedrock - Claude Code on Amazon Bedrock'
    $rows = @(
        @('bedrock',                     'Menu (the easy way)'),
        @('bedrock setup',               'Walk through key, region and models (safe to re-run)'),
        @('bedrock status',              'Which provider Claude Code uses, plus region, models, key'),
        @('bedrock on',                  'Use Amazon Bedrock'),
        @('bedrock off',                 'Back to your Claude subscription (settings are kept)'),
        @('bedrock key',                 'Replace the API key (checked before it is saved)'),
        @('bedrock region <region>',     'Switch region, e.g. bedrock region us-east-1'),
        @('bedrock models',              'Claude models your key can call ( * = pinned )'),
        @('bedrock pin',                 'Re-pin the newest Opus / Sonnet / Haiku'),
        @('bedrock pin pick',            'Choose each pinned model from a list'),
        @('bedrock pin <family> <id>',   'Pin one family, e.g. bedrock pin sonnet global.anthropic.claude-sonnet-4-6'),
        @('bedrock pin <family> none',   'Unpin one family'),
        @('bedrock use <id|alias>',      'Start sessions on a model; bedrock use default to clear'),
        @('bedrock test [family|id]',    'One tiny test call (default: the pinned Haiku)'),
        @('bedrock edit',                'Open .env in Notepad, then apply it'),
        @('bedrock apply',               'Apply .env after editing it by hand'),
        @('bedrock update',              'Get the latest version (git pull)'),
        @('bedrock uninstall',           'Remove the Bedrock settings and the command')
    )
    foreach ($r in $rows) { Write-Host ('  {0,-28} {1}' -f $r[0], $r[1]) }
    Write-Host ''
    Hint "Settings: $EnvFile"
    Hint 'Add -Yes to any command to skip its questions.'
    Write-Host ''
}

function Cmd-Menu {
    if ($Yes) { Cmd-Help; return }
    while ($true) {
        $d = Read-EnvFile $EnvFile
        $set = Test-Path $EnvFile
        $on = $set -and (Is-On $d)
        Title 'Claude Code on Amazon Bedrock'
        if (-not $set) { Info 'Not set up yet.' }
        else { Info "Now: $(if ($on) { "Amazon Bedrock ($(Get-Val $d 'AWS_REGION'))" } else { 'Claude subscription (Bedrock off)' })" }
        Write-Host ''
        $items = [ordered]@{}
        if (-not $set) { $items['1'] = @('Set up Bedrock', { Cmd-Setup }) }
        elseif ($on) { $items['1'] = @('Switch to my Claude subscription', { Set-OnOff $false }) }
        else { $items['1'] = @('Switch to Amazon Bedrock', { Set-OnOff $true }) }
        $items['2'] = @('Status', { Cmd-Status })
        $items['3'] = @('Change API key', { Cmd-Key })
        $items['4'] = @('Change region', { Cmd-Region '' })
        $items['5'] = @('Choose models', { Cmd-Pin 'pick' '' })
        $items['6'] = @('Test call', { Cmd-Test '' })
        $items['7'] = @('Edit .env in Notepad', { Cmd-Edit })
        $items['8'] = @('Run the full setup again', { Cmd-Setup })
        $items['9'] = @('Update this tool', { Cmd-Update })
        foreach ($k in $items.Keys) { Write-Host ("  {0}) {1}" -f $k, $items[$k][0]) }
        Write-Host '  0) Quit'
        $c = Read-Host "`n  Choose"
        if ([string]::IsNullOrWhiteSpace($c) -or $c.Trim() -in @('0', 'q', 'quit', 'exit')) { return }
        $c = $c.Trim()
        if (-not $items.Contains($c)) { Warn "no option '$c'"; continue }
        try { & $items[$c][1] } catch { Show-Error $_ }
        [void](Read-Host "`n  Press Enter for the menu")
    }
}

function Show-Error($e) {
    $m = $e.Exception.Message
    if ($m.StartsWith('cb:')) { Write-Host "  X  $($m.Substring(3))" -ForegroundColor Red }
    else { Write-Host "  X  $m" -ForegroundColor Red; Hint "($($e.InvocationInfo.PositionMessage -replace '\s+', ' '))" }
}

try {
    switch ($Command.ToLower()) {
        ''          { Cmd-Menu }
        'menu'      { Cmd-Menu }
        'setup'     { Cmd-Setup }
        'help'      { Cmd-Help }
        'status'    { Cmd-Status }
        'on'        { Set-OnOff $true }
        'off'       { Set-OnOff $false }
        'key'       { Cmd-Key }
        'region'    { Cmd-Region $Arg1 }
        'models'    { Cmd-Models }
        'pin'       { Cmd-Pin $Arg1 $Arg2 }
        'use'       { Cmd-Use $Arg1 }
        'test'      { Cmd-Test $Arg1 }
        'apply'     { Cmd-Apply }
        'edit'      { Cmd-Edit }
        'update'    { Cmd-Update }
        'uninstall' { Cmd-Uninstall }
        default     { Warn "unknown command '$Command'"; Cmd-Help; exit 2 }
    }
} catch {
    Show-Error $_
    exit 1
}
