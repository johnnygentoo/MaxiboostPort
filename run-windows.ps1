# Run MaxiboostPort natively on Windows.
# Usage:
#   .\run-windows.ps1 -GameDir "D:\PS4\CUSA18758"
#   .\run-windows.ps1 -GameDir .\CUSA15000 -SkipGameCheck -SkipPatches -Online -Instance 1
#   .\run-windows.ps1 -GameDir .\CUSA15000 -SkipGameCheck -SkipPatches -Online -Instance 2
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$GameDir,
    [string]$UserDir = "",
    [string]$OutDir = "",
    [string]$MsysRoot = "C:\msys64\clang64",
    [string]$Python = "python",
    [Nullable[int]]$Timeout = $null,
    [switch]$SkipGameCheck,
    [switch]$SkipPatches,
    [switch]$Online,
    [ValidateSet("", "host", "join")]
    [string]$Lan = "",
    [string]$Server = "",
    [string]$Npid = "",
    [int]$P2pPort = 0,
    [int]$Instance = 0,
    [switch]$PadBackground,
    [switch]$KeepServer,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs
)
$ErrorActionPreference = "Stop"
$RepoRoot = $PSScriptRoot
$Probe = Join-Path $RepoRoot "out\bb-probe.exe"
if (-not (Test-Path $Probe)) {
    throw "out\bb-probe.exe not found. Run .\build-windows.ps1 first."
}

$Eboot = Join-Path $GameDir "eboot.bin"
if (-not (Test-Path $Eboot)) {
    throw "eboot.bin not found in $GameDir"
}

# Snapshot any env vars we modify so they never leak into the caller's PowerShell session.
$SavedEnv = @{}
function Set-ScopedEnv([string]$Name, [string]$Value) {
    if (-not $SavedEnv.ContainsKey($Name)) {
        $SavedEnv[$Name] = [Environment]::GetEnvironmentVariable($Name, "Process")
    }
    [Environment]::SetEnvironmentVariable($Name, $Value, "Process")
}
function Set-ScopedEnvDefault([string]$Name, [string]$Value) {
    if (-not [Environment]::GetEnvironmentVariable($Name, "Process")) {
        Set-ScopedEnv $Name $Value
    }
}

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

function Get-LanIPv4 {
    # Mirror run.sh's `ip -4 route get 1.1.1.1`: pick the source IP for the default route,
    # avoiding WSL/Hyper-V/Docker virtual adapters.
    try {
        $route = Find-NetRoute -RemoteIPAddress "1.1.1.1" -ErrorAction Stop
        $src = $route | Where-Object { $_ -is [Microsoft.Management.Infrastructure.CimInstance] -and $_.CimClass.CimClassName -eq "MSFT_NetIPAddress" } |
            Select-Object -First 1 -ExpandProperty IPAddress
        if ($src -and $src -notlike "127.*" -and $src -notlike "169.254.*") {
            return $src
        }
    } catch {}
    $defRoute = Get-NetRoute -DestinationPrefix "0.0.0.0/0" -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Sort-Object { $_.RouteMetric + $_.InterfaceMetric } |
        Select-Object -First 1
    if ($defRoute) {
        $ip = Get-NetIPAddress -InterfaceIndex $defRoute.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" } |
            Select-Object -First 1 -ExpandProperty IPAddress
        if ($ip) { return $ip }
    }
    return (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object {
            $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" -and
            $_.InterfaceAlias -notmatch "vEthernet|WSL|Docker|Loopback"
        } | Select-Object -First 1 -ExpandProperty IPAddress)
}

function Invoke-WithNamedMutex([string]$Name, [scriptblock]$Action) {
    $createdNew = $false
    $mtx = New-Object System.Threading.Mutex($false, $Name, [ref]$createdNew)
    $acquired = $false
    try {
        try {
            $acquired = $mtx.WaitOne(30000)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Timed out waiting for lock $Name"
        }
        & $Action
    } finally {
        if ($acquired) { $mtx.ReleaseMutex() }
        $mtx.Dispose()
    }
}

$GvnetProc = $null
$exitCode = 1

try {
    $ClangBin = Join-Path $MsysRoot "bin"
    if (Test-Path $ClangBin) {
        Set-ScopedEnv "PATH" "$ClangBin;$env:PATH"
    }

    # Resolve instance-scoped defaults when -Instance N (> 0) is provided.
    if ($Instance -gt 0) {
        if (-not $OutDir) { $OutDir = Join-Path $RepoRoot "out\inst_$Instance" }
        if (-not $UserDir) { $UserDir = Join-Path $RepoRoot "user_p$Instance" }
        if (-not $Npid) {
            $baseName = if ($env:USERNAME) { $env:USERNAME } else { "Player" }
            $Npid = "${baseName}_$Instance"
        }
        if ($P2pPort -le 0) { $P2pPort = 3658 + $Instance - 1 }
        if (-not $PadBackground) { Set-ScopedEnvDefault "BB_PAD_BACKGROUND" "1" }
    }

    if (-not $OutDir) {
        $OutDir = Join-Path $RepoRoot "out"
    }
    if (-not $UserDir) {
        if ($env:BB_USER_DIR) {
            $UserDir = $env:BB_USER_DIR
        } else {
            $UserDir = Join-Path $RepoRoot "user"
        }
    }
    $EffectiveTimeout = if ($null -ne $Timeout) {
        [int]$Timeout
    } elseif ($env:BB_TIMEOUT) {
        [int]$env:BB_TIMEOUT
    } else {
        0
    }

    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    New-Item -ItemType Directory -Force -Path $UserDir | Out-Null
    $OutDirFull = (Resolve-Path $OutDir).Path

    if ($SkipGameCheck) {
        Set-ScopedEnv "BB_SKIP_GAME_CHECK" "1"
    }
    if ($PadBackground) {
        Set-ScopedEnv "BB_PAD_BACKGROUND" "1"
    }

    # Match run.sh defaults for MAXIBOOST ON (always bind BB_GPU_USER_DIR to this launch's UserDir).
    Set-ScopedEnvDefault "BB_CONFIG" (Join-Path $RepoRoot "bbport.ini")
    Set-ScopedEnv "BB_GPU_USER_DIR" $UserDir
    Set-ScopedEnvDefault "BB_GAME_ENV" (Join-Path $RepoRoot "data\maxiboost_env.json")
    Set-ScopedEnvDefault "BB_GAME_ENV_TSS_SLOT" "1"
    Set-ScopedEnvDefault "BB_PREUPLOAD" "1"
    Set-ScopedEnvDefault "BB_PC_MODEL" "0"
    Set-ScopedEnvDefault "BB_GUEST_IN_PLACE" $env:BB_PC_MODEL
    Set-ScopedEnvDefault "BB_READBACKS" "2"
    Set-ScopedEnvDefault "BB_HONEST_LABELS" "1"
    Set-ScopedEnvDefault "BB_NEO" "1"
    Set-ScopedEnvDefault "BB_UFFD" "0"
    Set-ScopedEnvDefault "BB_COPY_GPU_BUFFERS" "1"
    Set-ScopedEnvDefault "BB_GPU_WRITE_TWINS" "0"
    Set-ScopedEnvDefault "BB_GPU_WRITE_TWINS_MAX" "65536"
    Set-ScopedEnvDefault "BB_VBLANK_HZ" "60"

    # Online / LAN configuration (mirrors run.sh)
    if ($Lan) {
        Set-ScopedEnv "BB_LAN" $Lan
    }
    if ($Online -or $env:BB_LAN) {
        Set-ScopedEnv "BB_ONLINE" "1"
    }
    if ($Server) {
        if ($env:BB_LAN -eq "join") {
            Set-ScopedEnv "BB_LAN_SERVER" $Server
        } else {
            Set-ScopedEnv "BB_SHADNET_SERVER" $Server
        }
    }
    if ($Npid) {
        Set-ScopedEnv "BB_SHADNET_NPID" $Npid
    }
    if ($P2pPort -gt 0) {
        Set-ScopedEnv "SHADPS4_P2P_PORT" "$P2pPort"
    }

    switch ($env:BB_LAN) {
        "host" {
            $lanIp = Get-LanIPv4
            if (-not $lanIp) { throw "STOP: this PC has no LAN IPv4 address for other PCs to reach" }
            Set-ScopedEnvDefault "BB_SHADNET_SERVER" "${lanIp}:31333"
            Set-ScopedEnvDefault "SHADPS4_P2P_PORT" "3658"
            Write-Host "Network play: other PCs join this one at $lanIp"
        }
        "join" {
            if (-not $env:BB_LAN_SERVER) { throw "STOP: -Lan join needs -Server <host_ip[:port]> (or BB_LAN_SERVER)" }
            $srv = $env:BB_LAN_SERVER
            if ($srv -notmatch ":") { $srv = "${srv}:31333" }
            Set-ScopedEnvDefault "BB_SHADNET_SERVER" $srv
            Set-ScopedEnvDefault "SHADPS4_P2P_PORT" "3658"
        }
    }

    # Warn if another bb-probe is already running and this online launch didn't pass unique NPID/P2P port.
    if ($env:BB_ONLINE -eq "1" -and $Instance -le 0 -and (-not $Npid -or $P2pPort -le 0)) {
        if (Get-Process -Name "bb-probe" -ErrorAction SilentlyContinue) {
            Write-Warning "Another bb-probe instance is already running. Use -Instance <N> (or distinct -Npid, -P2pPort, -UserDir, -OutDir) to avoid NPID/port/file collisions."
        }
    }

    # Serialize image preparation per OutDir so concurrent launches don't corrupt boot-linked.bin.
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $outHash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($OutDirFull.ToLowerInvariant()))) -replace "-", "").Substring(0, 16)
    $sha.Dispose()

    $PatchArgs = @()
    Invoke-WithNamedMutex "Local\MaxiboostPort_Out_$outHash" {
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

        if (-not $SkipPatches) {
            & $Python (Join-Path $RepoRoot "scripts\patches.py") --out $OutDir --fps "60" --extra "" `
                --settings $env:BB_CONFIG --game-dir $GameDir --render-res "" --output-res "" `
                --patches-dir (Join-Path $RepoRoot "patches") --patches-config (Join-Path $RepoRoot "patches.json")
            if ($LASTEXITCODE -ne 0) { throw "scripts/patches.py failed" }
            $script:PatchArgs = @("--patches", (Join-Path $OutDir "patches.bin"))
        }
    }

    $ProbeArgs = @(
        (Join-Path $OutDir "boot-linked.bin"),
        "--content-profile", (Join-Path $OutDir "content.bin")
    ) + $PatchArgs + @(
        "--app0", $GameDir,
        "--user", $UserDir,
        "--timeout", "$EffectiveTimeout"
    )
    if ($ExtraArgs) {
        $ProbeArgs += $ExtraArgs
    }

    if ($env:BB_ONLINE -eq "1") {
        Set-ScopedEnvDefault "BB_SHADNET_SERVER" "127.0.0.1:31333"
        Set-ScopedEnvDefault "BB_SHADNET_NPID" $(if ($env:USERNAME) { $env:USERNAME } else { "Player" })
        Set-ScopedEnvDefault "BB_SHADNET_PASSWORD" "local"
        Set-ScopedEnvDefault "BB_UPNP" "0"
        $parts = $env:BB_SHADNET_SERVER -split ":"
        $serverHost = $parts[0]
        $serverPort = if ($parts.Length -gt 1) { [int]$parts[1] } else { 31333 }
        Set-ScopedEnvDefault "BB_SHADNET_WEBAPI" "http://${serverHost}:$($serverPort + 2)"

        if ($serverHost -eq "127.0.0.1" -or $serverHost -eq "localhost" -or $env:BB_LAN -eq "host") {
            Invoke-WithNamedMutex "Local\MaxiboostPort_Gvnet_$serverPort" {
                if (-not (Test-TcpPort $serverHost $serverPort)) {
                    $gvnet = Join-Path $RepoRoot "out\gvnet-server.exe"
                    if (-not (Test-Path $gvnet)) {
                        throw "STOP: online play needs $gvnet (rebuild with .\build-windows.ps1)"
                    }
                    $bind = if ($env:BB_LAN -eq "host") { "0.0.0.0" } else { "127.0.0.1" }
                    $proc = Start-Process -FilePath $gvnet -ArgumentList @("--bind", $bind, "--port", "$serverPort") -NoNewWindow -PassThru
                    $ready = $false
                    for ($i = 0; $i -lt 50; $i++) {
                        if ($proc.HasExited) { break }
                        if (Test-TcpPort $serverHost $serverPort) { $ready = $true; break }
                        Start-Sleep -Milliseconds 100
                    }
                    if ($proc.HasExited) {
                        throw "STOP: gvnet-server exited unexpectedly (code $($proc.ExitCode))"
                    }
                    if (-not $ready) {
                        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
                        throw "STOP: gvnet-server did not start listening on ${bind}:${serverPort}"
                    }
                    $script:GvnetProc = $proc
                    Write-Host "Online: gvnet-server on ${bind}:${serverPort} (PID $($proc.Id))"
                }
            }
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
    }
} finally {
    # Stop gvnet-server only if we started it, -KeepServer was not requested, and no other
    # bb-probe instance on this PC is still using it.
    if ($GvnetProc -and -not $GvnetProc.HasExited -and -not $KeepServer) {
        $otherProbes = Get-Process -Name "bb-probe" -ErrorAction SilentlyContinue
        if (-not $otherProbes) {
            Stop-Process -Id $GvnetProc.Id -Force -ErrorAction SilentlyContinue
        } else {
            Write-Host "Online: leaving gvnet-server (PID $($GvnetProc.Id)) running for other active bb-probe instance(s)"
        }
    }
    foreach ($kv in $SavedEnv.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($kv.Key, $kv.Value, "Process")
    }
}
exit $exitCode
