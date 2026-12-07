# Build MaxiboostPort natively on Windows using MSYS2 CLANG64.
# Prerequisites (MSYS2 CLANG64):
#   pacman -S --needed mingw-w64-clang-x86_64-clang mingw-w64-clang-x86_64-lld \
#     mingw-w64-clang-x86_64-cmake mingw-w64-clang-x86_64-ninja mingw-w64-clang-x86_64-pkgconf \
#     mingw-w64-clang-x86_64-vulkan-headers mingw-w64-clang-x86_64-vulkan-loader \
#     mingw-w64-clang-x86_64-glslang mingw-w64-clang-x86_64-vulkan-memory-allocator \
#     mingw-w64-clang-x86_64-fmt mingw-w64-clang-x86_64-boost mingw-w64-clang-x86_64-robin-map \
#     mingw-w64-clang-x86_64-xxhash mingw-w64-clang-x86_64-sdl3 mingw-w64-clang-x86_64-zydis \
#     mingw-w64-clang-x86_64-ffmpeg mingw-w64-clang-x86_64-freetype mingw-w64-clang-x86_64-zlib
# Optional for online / LAN play (libbbnet.dll + gvnet-server.exe):
#   pacman -S --needed mingw-w64-clang-x86_64-protobuf mingw-w64-clang-x86_64-nlohmann-json \
#     mingw-w64-clang-x86_64-openssl mingw-w64-clang-x86_64-miniupnpc
param(
    [switch]$Test,
    [switch]$Lto,
    [switch]$NoNet,
    [string]$MsysRoot = "C:\msys64\clang64"
)
$ErrorActionPreference = "Stop"
$RepoRoot = $PSScriptRoot
$ClangBin = Join-Path $MsysRoot "bin"
if (-not (Test-Path (Join-Path $ClangBin "clang.exe"))) {
    throw "MSYS2 CLANG64 clang.exe not found at $ClangBin. Pass -MsysRoot <path>."
}
$env:PATH = "$ClangBin;$env:PATH"
Set-Location $RepoRoot

New-Item -ItemType Directory -Force -Path "out\win" | Out-Null

# 1. Apply FSR-Vulkan patches (idempotent)
foreach ($p in (Get-ChildItem "gpu\patches\fsr-vulkan\*.patch" -ErrorAction SilentlyContinue)) {
    git -C "gpu/third_party/fsr-vulkan" apply --reverse --check $p.FullName 2>$null
    if ($LASTEXITCODE -ne 0) {
        git -C "gpu/third_party/fsr-vulkan" apply $p.FullName
        if ($LASTEXITCODE -ne 0) { throw "Failed to apply $($p.Name)" }
    }
}

# 2. Configure & build GPU library (libbbgpu.a) and optional online module (libbbnet.dll + gvnet-server.exe)
$ltoFlag = if ($Lto) { "ON" } else { "OFF" }
$netFlag = if ($NoNet) { "OFF" } else { "ON" }
Write-Host "Configuring GPU library (LTO=$ltoFlag, NET=$netFlag)..."
cmake -S gpu -B out/gpu-win -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo "-DBB_LTO=$ltoFlag" "-DBB_NET=$netFlag"
if ($LASTEXITCODE -ne 0) { throw "CMake configure failed" }

Write-Host "Building libbbgpu.a..."
ninja -C out/gpu-win bbgpu
if ($LASTEXITCODE -ne 0) { throw "Ninja bbgpu build failed" }

if ($NoNet) {
    Remove-Item -Force -ErrorAction SilentlyContinue "out/libbbnet.dll", "out/gvnet-server.exe"
} elseif (Select-String -Path "out/gpu-win/build.ninja" -Pattern "^build bbnet: phony" -Quiet) {
    Write-Host "Building libbbnet.dll and gvnet-server.exe..."
    ninja -C out/gpu-win bbnet gvnet-server
    if ($LASTEXITCODE -ne 0) { throw "Ninja bbnet/gvnet-server build failed" }
    Copy-Item -Force "out/gpu-win/libbbnet.dll" "out/libbbnet.dll"
    Copy-Item -Force "out/gpu-win/gvnet-server.exe" "out/gvnet-server.exe"
    Write-Host "Built $RepoRoot\out\libbbnet.dll and $RepoRoot\out\gvnet-server.exe"
}

# 3. Build LibAtrac9 static library
$atracDir = "out\win\atrac9"
$atracLib = "out\win\libatrac9.a"
New-Item -ItemType Directory -Force -Path $atracDir | Out-Null
$atracObjs = @()
foreach ($src in (Get-ChildItem "third_party\LibAtrac9\C\src\*.c")) {
    $obj = Join-Path $atracDir ($src.BaseName + ".o")
    $atracObjs += $obj
    if (-not (Test-Path $obj) -or $src.LastWriteTime -gt (Get-Item $obj).LastWriteTime) {
        clang -std=c99 -O2 -g -w -c $src.FullName -o $obj
        if ($LASTEXITCODE -ne 0) { throw "Failed compiling $($src.Name)" }
    }
}
llvm-ar rcs $atracLib @atracObjs
if ($LASTEXITCODE -ne 0) { throw "Failed archiving libatrac9.a" }

# 4. Compile runtime + loader C objects
$inc = @(
    "-I.", "-Isrc", "-Ithird_party/LibAtrac9/C/src",
    "-I$MsysRoot/include", "-I$MsysRoot/include/freetype2"
)
$cFlags = @("-std=c11", "-O2", "-g", "-Wall", "-Wextra", "-Wno-unused-parameter", "-pthread")
$rtObjDir = "out\win\obj"
New-Item -ItemType Directory -Force -Path $rtObjDir | Out-Null

$rtObjs = @()
foreach ($src in (Get-ChildItem "src\runtime*.c")) {
    $obj = Join-Path $rtObjDir ($src.BaseName + ".o")
    $rtObjs += $obj
    clang @cFlags @inc -c $src.FullName -o $obj
    if ($LASTEXITCODE -ne 0) { throw "Failed compiling $($src.Name)" }
}
foreach ($extra in @("src\probe.c", "src\vulkan_smoke.c")) {
    $base = [System.IO.Path]::GetFileNameWithoutExtension($extra)
    $obj = Join-Path $rtObjDir ($base + ".o")
    clang @cFlags @inc -c $extra -o $obj
    if ($LASTEXITCODE -ne 0) { throw "Failed compiling $extra" }
}

# 5. Collect GPU static archives & link bb-probe.exe
$gpuLibs = @(
    "out/gpu-win/libbbgpu.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_portable.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_fsr4_v07_vulkan.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_fsr3_host_1_1_4.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_fsr3_vk_backend_1_1_4.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_fsr4_v07_assets.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_framegeneration_presenter_policy.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_temporal_lifecycle.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_fsr3_vk_backend_3_1_5.a",
    "out/gpu-win/third_party/fsr-vulkan/libffx_vulkan_fsr3_vk_framegeneration_3_1_6.a",
    "out/gpu-win/third_party/sirit/src/libsirit.a",
    "out/gpu-win/_deps/miniz-build/libminiz.a"
) | Where-Object { Test-Path $_ }

$sysLibs = @(
    "-L$MsysRoot/lib",
    "-lSDL3", "-lfreetype", "-lvulkan-1", "-lfmt", "-lxxhash", "-lZydis", "-lZycore",
    "-lavformat", "-lavcodec", "-lavutil", "-lswscale", "-lswresample", "-lz",
    "-lws2_32", "-lwinmm", "-ldbghelp", "-lbcrypt", "-lmincore", "-lntdll", "-lpthread", "-lm"
)

Write-Host "Linking out/bb-probe.exe..."
clang++ -O2 -g -pthread `
    "$rtObjDir/probe.o" "$rtObjDir/vulkan_smoke.o" @rtObjs $atracLib `
    "-Wl,--start-group" @gpuLibs "-Wl,--end-group" @sysLibs `
    -o "out/bb-probe.exe"
if ($LASTEXITCODE -ne 0) { throw "Failed linking out/bb-probe.exe" }
Write-Host "Built $RepoRoot\out\bb-probe.exe"

if ($Test) {
    Write-Host "Building and running Windows runtime self-test..."
    clang @cFlags @inc -c tests/test_win32_runtime.c -o out/win/test_win32_runtime.o
    if ($LASTEXITCODE -ne 0) { throw "Failed compiling test_win32_runtime.c" }
    clang++ -O2 -g -pthread out/win/test_win32_runtime.o @rtObjs $atracLib `
        "-Wl,--start-group" @gpuLibs "-Wl,--end-group" @sysLibs -o out/win/test_win32_runtime.exe
    if ($LASTEXITCODE -ne 0) { throw "Failed linking test_win32_runtime.exe" }
    & out/win/test_win32_runtime.exe
    if ($LASTEXITCODE -ne 0) { throw "test_win32_runtime.exe failed" }

    Write-Host "All Windows runtime tests passed!"
}
