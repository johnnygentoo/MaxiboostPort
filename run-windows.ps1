# Run MaxiboostPort natively on Windows.
# Usage:
#   .\run-windows.ps1 -GameDir "D:\PS4\CUSA18758"
param(
    [Parameter(Mandatory = $true)]
    [string]$GameDir,
    [string]$UserDir = "",
    [string]$MsysRoot = "C:\msys64\clang64",
    [string]$Python = "python"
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
if (-not $UserDir) {
    $UserDir = Join-Path $env:LOCALAPPDATA "MaxiboostPort"
}
New-Item -ItemType Directory -Force -Path $UserDir | Out-Null

$BootFile = Join-Path $UserDir "boot.bbprobe"
$Eboot = Join-Path $GameDir "eboot.bin"
if (-not (Test-Path $Eboot)) {
    throw "eboot.bin not found in $GameDir"
}

if (-not (Test-Path $BootFile)) {
    Write-Host "Preparing PS4 image into $BootFile..."
    & $Python (Join-Path $RepoRoot "scripts\link_modules.py") $GameDir $BootFile
    if ($LASTEXITCODE -ne 0) { throw "scripts/link_modules.py failed" }
}

Write-Host "Launching MaxiboostPort..."
& $Probe $BootFile --app0 $GameDir --user-dir $UserDir --timeout 0
exit $LASTEXITCODE
