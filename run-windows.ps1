# Run MaxiboostPort natively on Windows.
# Usage:
#   .\run-windows.ps1 -GameDir "D:\PS4\CUSA18758"
param(
    [Parameter(Mandatory = $true)]
    [string]$GameDir,
    [string]$UserDir = "",
    [string]$OutDir = "",
    [string]$MsysRoot = "C:\msys64\clang64",
    [string]$Python = "python",
    [int]$Timeout = 0,
    [switch]$SkipGameCheck,
    [switch]$SkipPatches,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs
)
$ErrorActionPreference = "Stop"
$RepoRoot = $PSScriptRoot
$Probe = Join-Path $RepoRoot "out\bb-probe.exe"
if (-not (Test-Path $Probe)) {
    throw "out\bb-probe.exe not found. Run .\build-windows.ps1 first."
}
$ClangBin = Join-Path $MsysRoot "bin"
if (Test-Path $ClangBin) {
    $env:PATH = "$ClangBin;$env:PATH"
}
if (-not $OutDir) {
    $OutDir = Join-Path $RepoRoot "out"
}
if (-not $UserDir) {
    $UserDir = Join-Path $RepoRoot "user"
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
New-Item -ItemType Directory -Force -Path $UserDir | Out-Null

$Eboot = Join-Path $GameDir "eboot.bin"
if (-not (Test-Path $Eboot)) {
    throw "eboot.bin not found in $GameDir"
}

if ($SkipGameCheck) {
    $env:BB_SKIP_GAME_CHECK = "1"
}

function Set-EnvDefault([string]$Name, [string]$Value) {
    if (-not [Environment]::GetEnvironmentVariable($Name)) {
        [Environment]::SetEnvironmentVariable($Name, $Value)
    }
}

# Match run.sh defaults for MAXIBOOST ON
Set-EnvDefault "BB_CONFIG" (Join-Path $RepoRoot "bbport.ini")
Set-EnvDefault "BB_GPU_USER_DIR" $UserDir
Set-EnvDefault "BB_GAME_ENV" (Join-Path $RepoRoot "data\maxiboost_env.json")
Set-EnvDefault "BB_GAME_ENV_TSS_SLOT" "1"
Set-EnvDefault "BB_PREUPLOAD" "1"
Set-EnvDefault "BB_PC_MODEL" "0"
Set-EnvDefault "BB_GUEST_IN_PLACE" $env:BB_PC_MODEL
Set-EnvDefault "BB_READBACKS" "2"
Set-EnvDefault "BB_HONEST_LABELS" "1"
Set-EnvDefault "BB_NEO" "1"
Set-EnvDefault "BB_UFFD" "0"
Set-EnvDefault "BB_COPY_GPU_BUFFERS" "1"
Set-EnvDefault "BB_GPU_WRITE_TWINS" "0"
Set-EnvDefault "BB_GPU_WRITE_TWINS_MAX" "65536"
Set-EnvDefault "BB_VBLANK_HZ" "60"

Write-Host "Preparing PS4 image in $OutDir..."
& $Python (Join-Path $RepoRoot "scripts\prepare.py") $GameDir --out $OutDir
if ($LASTEXITCODE -ne 0) { throw "scripts/prepare.py failed" }

$Modules = @("libc.prx", "libSceFios2.prx")
Write-Host "Linking modules ($($Modules -join ', '))..."
& $Python (Join-Path $RepoRoot "scripts\link_modules.py") $GameDir --out $OutDir --modules @Modules
if ($LASTEXITCODE -ne 0) { throw "scripts/link_modules.py failed" }

& $Python (Join-Path $RepoRoot "scripts\content_profile.py") $GameDir --out $OutDir --sku full
if ($LASTEXITCODE -ne 0) { throw "scripts/content_profile.py failed" }

$PatchArgs = @()
if (-not $SkipPatches) {
    & $Python (Join-Path $RepoRoot "scripts\patches.py") --out $OutDir --fps "60" --extra "" `
        --settings $env:BB_CONFIG --game-dir $GameDir --render-res "" --output-res "" `
        --patches-dir (Join-Path $RepoRoot "patches") --patches-config (Join-Path $RepoRoot "patches.json")
    if ($LASTEXITCODE -ne 0) { throw "scripts/patches.py failed" }
    $PatchArgs = @("--patches", (Join-Path $OutDir "patches.bin"))
}

$ProbeArgs = @(
    (Join-Path $OutDir "boot-linked.bin"),
    "--content-profile", (Join-Path $OutDir "content.bin")
) + $PatchArgs + @(
    "--app0", $GameDir,
    "--user", $UserDir,
    "--timeout", "$Timeout"
)
if ($ExtraArgs) {
    $ProbeArgs += $ExtraArgs
}

Write-Host "Launching MaxiboostPort..."
& $Probe @ProbeArgs
exit $LASTEXITCODE
