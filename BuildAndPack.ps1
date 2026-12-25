# BuildAndPack.ps1 - Automated Build, Timestamp Update, and Package Script for DotNetDupe
param(
    [string]$Configuration = "Release",
    [string]$OutputDirectory = "nuget_packages",
    [string]$WslDistro = "",
    [switch]$SkipLinux
)

$ErrorActionPreference = "Stop"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Building & Packaging DotNetDupe Library" -ForegroundColor Cyan
Write-Host " Configuration: $Configuration" -ForegroundColor Cyan
Write-Host " Output Directory: $OutputDirectory" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

# 1. Update timestamp in DotNetDupe.rc before build
$projectDir = Join-Path $PSScriptRoot "DotNetDupe"
$rcPath = Join-Path $projectDir "DotNetDupe.rc"

if (Test-Path $rcPath) {
    Write-Host "[1/6] Updating build timestamp in DotNetDupe.rc..." -ForegroundColor Yellow
    $utc = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ssZ')
    $local = [DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss K')
    $rcContent = Get-Content $rcPath -Raw
    $updatedRc = $rcContent -replace 'VALUE "BuildTime",\s*".*"', ("VALUE `"BuildTime`", `"" + $utc + " (Local: " + $local + ")\0`"")
    Set-Content -Path $rcPath -Value $updatedRc -NoNewline
    Write-Host "   Updated timestamp: UTC $utc | Local $local" -ForegroundColor Green
} else {
    Write-Warning "DotNetDupe.rc not found at $rcPath"
}

# Find msbuild executable
$msbuild = "msbuild"
if (-not (Get-Command msbuild -ErrorAction SilentlyContinue)) {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $vsPath = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath
        if ($vsPath) {
            $candidate = Join-Path $vsPath "MSBuild\Current\Bin\MSBuild.exe"
            if (Test-Path $candidate) { $msbuild = $candidate }
        }
    }
    if ($msbuild -eq "msbuild") {
        $fallbacks = @(
            "C:\Program Files\Microsoft Visual Studio\18\Community\MSBuild\Current\Bin\MSBuild.exe",
            "C:\Program Files\Microsoft Visual Studio\2022\Community\MSBuild\Current\Bin\MSBuild.exe",
            "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\MSBuild\Current\Bin\MSBuild.exe",
            "C:\Program Files\Microsoft Visual Studio\2022\Professional\MSBuild\Current\Bin\MSBuild.exe"
        )
        foreach ($fb in $fallbacks) {
            if (Test-Path $fb) {
                $msbuild = $fb
                break
            }
        }
    }
}

# 2. Build x64 Release Solution
Write-Host "[2/6] Building solution (x64 $Configuration)..." -ForegroundColor Yellow
& $msbuild DotNetDupe.sln /t:Clean /p:Configuration=$Configuration /p:Platform=x64 /v:m
& $msbuild DotNetDupe.sln /t:Build /p:Configuration=$Configuration /p:Platform=x64 /v:m
if ($LASTEXITCODE -ne 0) {
    Throw "MSBuild x64 $Configuration build failed with exit code $LASTEXITCODE"
}
Write-Host "   x64 $Configuration Build successful." -ForegroundColor Green

# 3. Build x64 Debug Solution (required for Debug NuGet binaries)
Write-Host "[3/6] Building solution (x64 Debug)..." -ForegroundColor Yellow
& $msbuild DotNetDupe.sln /t:Clean /p:Configuration=Debug /p:Platform=x64 /v:m
& $msbuild DotNetDupe.sln /t:Build /p:Configuration=Debug /p:Platform=x64 /v:m
if ($LASTEXITCODE -ne 0) {
    Throw "MSBuild x64 Debug build failed with exit code $LASTEXITCODE"
}
Write-Host "   x64 Debug Build successful." -ForegroundColor Green

# 4. Build Win32 (x86) Solution
Write-Host "[4/6] Building solution (x86 $Configuration)..." -ForegroundColor Yellow
& $msbuild DotNetDupe.sln /t:Clean /p:Configuration=$Configuration /p:Platform=x86 /v:m
& $msbuild DotNetDupe.sln /t:Build /p:Configuration=$Configuration /p:Platform=x86 /v:m
if ($LASTEXITCODE -ne 0) {
    Throw "MSBuild x86 build failed with exit code $LASTEXITCODE"
}
Write-Host "   x86 Build successful." -ForegroundColor Green

# 5. Build Linux x64 Release & Debug via WSL
if (-not $SkipLinux) {
    Write-Host "[5/6] Building Linux binaries (x64 Release & Debug) via WSL..." -ForegroundColor Yellow
    if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) {
        Throw "WSL is not installed. Install WSL or build build-wsl/libDotNetDupe.so and build-wsl/Debug/libDotNetDupe.so manually, then re-run with -SkipLinux."
    }

    if ([string]::IsNullOrWhiteSpace($WslDistro)) {
        $distros = @(& wsl --list --quiet | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object { $_ -and $_ -notmatch '^docker-desktop' })
        $ubuntu = $distros | Where-Object { $_ -match '^Ubuntu' } | Select-Object -First 1
        if ($ubuntu) {
            $WslDistro = $ubuntu
        } elseif ($distros.Count -gt 0) {
            $WslDistro = $distros[0]
        }
    }

    $wslArgs = @()
    if (-not [string]::IsNullOrWhiteSpace($WslDistro)) {
        Write-Host "   Using WSL distribution: $WslDistro" -ForegroundColor Cyan
        $wslArgs += @("-d", $WslDistro)
    }

    & wsl @wslArgs -- sh -c 'set -e; JOBS=$(nproc); if [ "$JOBS" -gt 4 ]; then JOBS=4; fi; cmake -S . -B build-wsl/Release -DCMAKE_BUILD_TYPE=Release && cmake --build build-wsl/Release --target DotNetDupe -j "$JOBS" && cp build-wsl/Release/libDotNetDupe.so build-wsl/libDotNetDupe.so'
    if ($LASTEXITCODE -ne 0) {
        Throw "WSL Linux Release build failed with exit code $LASTEXITCODE"
    }

    & wsl @wslArgs -- sh -c 'set -e; JOBS=$(nproc); if [ "$JOBS" -gt 4 ]; then JOBS=4; fi; cmake -S . -B build-wsl/Debug -DCMAKE_BUILD_TYPE=Debug && cmake --build build-wsl/Debug --target DotNetDupe -j "$JOBS"'
    if ($LASTEXITCODE -ne 0) {
        Throw "WSL Linux Debug build failed with exit code $LASTEXITCODE"
    }
    Write-Host "   Linux x64 Release & Debug Builds successful." -ForegroundColor Green
} else {
    Write-Host "[5/6] Skipping Linux WSL build (-SkipLinux specified)." -ForegroundColor Yellow
}

# 6. Pack NuGet Package
Write-Host "[6/6] Creating NuGet Package using DotNetDupe.nuspec..." -ForegroundColor Yellow
$checkQualityGates = Join-Path $PSScriptRoot "scripts\Check-QualityGates.ps1"
if (Test-Path $checkQualityGates) {
    & $checkQualityGates
    if ($LASTEXITCODE -ne 0) {
        Throw "Check-QualityGates failed with exit code $LASTEXITCODE"
    }
}

if (-not (Test-Path $OutputDirectory)) {
    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
}

$nuspecPath = Join-Path $PSScriptRoot "DotNetDupe.nuspec"
& nuget pack $nuspecPath -OutputDirectory $OutputDirectory
if ($LASTEXITCODE -ne 0) {
    Throw "NuGet pack failed with exit code $LASTEXITCODE"
}

Write-Host "==========================================================" -ForegroundColor Green
Write-Host " SUCCESS: DotNetDupe package created in '$OutputDirectory'" -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green
