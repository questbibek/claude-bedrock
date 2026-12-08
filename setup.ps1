# =============================================================
#  Claude Code on Amazon Bedrock - setup (Windows)
#
#  One line, from any folder (PowerShell):
#    irm https://raw.githubusercontent.com/questbibek/claude-bedrock/main/setup.ps1 | iex
#
#  Or from a downloaded copy:
#    powershell -ExecutionPolicy Bypass -File .\setup.ps1
#
#  It installs Git if it is missing, puts this repo in
#  %USERPROFILE%\claude-bedrock (or updates it there), then walks you
#  through the key, region and models. Safe to re-run: it keeps what
#  you set and only asks you to confirm or change it.
#
#  One-shot (no questions; uses what %USERPROFILE%\claude-bedrock\.env holds):
#    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/questbibek/claude-bedrock/main/setup.ps1))) -Yes
# =============================================================
param(
    [Alias('y', 'NonInteractive')][switch]$Yes,
    [string]$Region,
    [switch]$NoTest,
    [string]$Repo = 'https://github.com/questbibek/claude-bedrock.git'
)

# No "exit" anywhere: under "irm | iex" it would close your PowerShell window.
$AppDir = if ($env:CLAUDE_BEDROCK_HOME) { $env:CLAUDE_BEDROCK_HOME } else { Join-Path $env:USERPROFILE 'claude-bedrock' }
function Title($m) { Write-Host "`n=== $m ===" -ForegroundColor Cyan }
function Step($m)  { Write-Host "  > $m" -ForegroundColor Gray }
function Good($m)  { Write-Host "  OK $m" -ForegroundColor Green }
function Warn($m)  { Write-Host "  !  $m" -ForegroundColor Yellow }

function Install-Git {
    if (Get-Command git -ErrorAction SilentlyContinue) { Good 'Git present'; return $true }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Warn 'Git is missing and winget is not available. Install Git from https://git-scm.com and run this again.'
        return $false
    }
    Step 'Installing Git (winget)...'
    winget install --id Git.Git --source winget --accept-source-agreements --accept-package-agreements
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    if (Get-Command git -ErrorAction SilentlyContinue) { Good 'Git installed'; return $true }
    Warn 'Git still not found. Open a NEW PowerShell window and run this again.'
    return $false
}

function Sync-Repo {
    if (Test-Path (Join-Path $AppDir '.git')) {
        Step "Updating $AppDir"
        git -C "$AppDir" pull --ff-only
        if ($LASTEXITCODE -ne 0) { Warn 'could not update (local changes?) - continuing with the copy you have' }
        return $true
    }
    if (Test-Path $AppDir) {
        $bak = "$AppDir.bak-" + (Get-Date -Format 'yyyyMMdd-HHmmss')
        Warn "$AppDir exists but is not a git clone - moving it to $bak"
        Move-Item $AppDir $bak
    }
    Step "Downloading to $AppDir"
    git clone "$Repo" "$AppDir"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $AppDir 'bedrock.ps1'))) { Warn 'download failed (see above)'; return $false }
    return $true
}

Title 'Claude Code on Amazon Bedrock'
Write-Host '  Points Claude Code (CLI + VS Code) at Amazon Bedrock with a Bedrock API key.'
Write-Host "  Installs to $AppDir; your settings stay in its .env file."

Title 'Getting the tool'
if ((Install-Git) -and (Sync-Repo)) {
    Good 'ready'
    $fwd = @('setup')
    if ($Yes) { $fwd += '-Yes' }
    if ($NoTest) { $fwd += '-NoTest' }
    if ($Region) { $fwd += @('-Region', $Region) }
    # Same PowerShell edition as this window; a child process so the execution policy can't block it.
    $ps = (Get-Process -Id $PID).Path
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $AppDir 'bedrock.ps1') @fwd
} else {
    Warn 'setup stopped - fix the problem above and run it again.'
}
