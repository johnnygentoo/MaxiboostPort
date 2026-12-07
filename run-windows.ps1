# Run MaxiboostPort natively on Windows.
# Usage:
#   .\run-windows.ps1 -GameDir "D:\PS4\CUSA18758"
#   .\run-windows.ps1 -GameDir .\CUSA15000 -SkipGameCheck -SkipPatches -Online -Npid Player1 -P2pPort 3658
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
    [switch]$Online,
    [ValidateSet("", "host", "join")]
    [string]$Lan = "",
    [string]$Server = "",
    [string]$Npid = "",
    [int]$P2pPort = 0,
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

# Online / LAN configuration (mirrors run.sh)
if ($Lan) {
    $env:BB_LAN = $Lan
}
if ($Online -or $env:BB_LAN) {
    $env:BB_ONLINE = "1"
}
if ($Server) {
    if ($env:BB_LAN -eq "join") {
        $env:BB_LAN_SERVER = $Server
    } else {
        $env:BB_SHADNET_SERVER = $Server
    }
}
if ($Npid) {
    $env:BB_SHADNET_NPID = $Npid
}
if ($P2pPort -gt 0) {
    $env:SHADPS4_P2P_PORT = "$P2pPort"
}

switch ($env:BB_LAN) {
    "host" {
        $lanIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" -and $_.PrefixOrigin -ne "WellKnown" } |
            Select-Object -First 1 -ExpandProperty IPAddress)
        if (-not $lanIp) { throw "STOP: this PC has no LAN IPv4 address for other PCs to reach" }
        Set-EnvDefault "BB_SHADNET_SERVER" "${lanIp}:31333"
        Set-EnvDefault "SHADPS4_P2P_PORT" "3658"
        Write-Host "Network play: other PCs join this one at $lanIp"
    }
    "join" {
        if (-not $env:BB_LAN_SERVER) { throw "STOP: -Lan join needs -Server <host_ip[:port]> (or BB_LAN_SERVER)" }
        $srv = $env:BB_LAN_SERVER
        if ($srv -notmatch ":") { $srv = "${srv}:31333" }
        Set-EnvDefault "BB_SHADNET_SERVER" $srv
        Set-EnvDefault "SHADPS4_P2P_PORT" "3658"
    }
}

Write-Host "Preparing PS4 image in $OutDir..."
& $Python (Join-Path $RepoRoot "scripts\prepare.py") $GameDir --out $OutDir
if ($LASTEXITCODE -ne 0) { throw "scripts/prepare.py failed" }

$Modules = @("libc.prx", "libSceFios2.prx")
if ($env:BB_ONLINE -eq "1" -and (Test-Path (Join-Path $GameDir "sce_module\libSceNpToolkit2.prx"))) {
    $Modules += "libSceNpToolkit2.prx"
}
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

$GvnetProc = $null
if ($env:BB_ONLINE -eq "1") {
    Set-EnvDefault "BB_SHADNET_SERVER" "127.0.0.1:31333"
    Set-EnvDefault "BB_SHADNET_NPID" $(if ($env:USERNAME) { $env:USERNAME } else { "Player" })
    Set-EnvDefault "BB_SHADNET_PASSWORD" "local"
    Set-EnvDefault "BB_UPNP" "0"
    $parts = $env:BB_SHADNET_SERVER -split ":"
    $serverHost = $parts[0]
    $serverPort = if ($parts.Length -gt 1) { [int]$parts[1] } else { 31333 }
    Set-EnvDefault "BB_SHADNET_WEBAPI" "http://${serverHost}:$($serverPort + 2)"

    function Test-TcpPort([string]$HostName, [int]$Port) {
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            $iar = $client.BeginConnect($HostName, $Port, $null, $null)
            $ok = $iar.AsyncWaitHandle.WaitOne(150, $false) -and $client.Connected
            $client.Close()
            return $ok
        } catch {
            return $false
        }
    }

    if (($serverHost -eq "127.0.0.1" -or $serverHost -eq "localhost" -or $env:BB_LAN -eq "host") -and -not (Test-TcpPort $serverHost $serverPort)) {
        $gvnet = Join-Path $RepoRoot "out\gvnet-server.exe"
        if (-not (Test-Path $gvnet)) {
            throw "STOP: online play needs $gvnet (rebuild with .\build-windows.ps1)"
        }
        $bind = if ($env:BB_LAN -eq "host") { "0.0.0.0" } else { "127.0.0.1" }
        $GvnetProc = Start-Process -FilePath $gvnet -ArgumentList @("--bind", $bind, "--port", "$serverPort") -NoNewWindow -PassThru
        for ($i = 0; $i -lt 50; $i++) {
            if (Test-TcpPort $serverHost $serverPort) { break }
            Start-Sleep -Milliseconds 100
        }
        Write-Host "Online: gvnet-server on ${bind}:${serverPort} for this launch (PID $($GvnetProc.Id))"
    }
}

Write-Host "Launching MaxiboostPort..."
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    & $Probe @ProbeArgs
    $exitCode = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $prevEap
    if ($GvnetProc -and -not $GvnetProc.HasExited) {
        Stop-Process -Id $GvnetProc.Id -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
