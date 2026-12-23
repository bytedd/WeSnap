param(
    [string]$Version = "",
    [string]$Runtime = "win-x64",
    [string]$Configuration = "Release"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$ProjPath = Join-Path $RepoRoot "windows\WeSnap.Windows.csproj"
$OutDir = Join-Path $RepoRoot "windows\publish\$Runtime"

if ([string]::IsNullOrWhiteSpace($Version)) {
    $VersionFile = Join-Path $RepoRoot "VERSION"
    if (Test-Path $VersionFile) {
        $Version = (Get-Content $VersionFile -Raw).Trim()
    } else {
        $Version = "1.0.0"
    }
}

$BaseVersion = ($Version -replace '-.*$', '')
if ($BaseVersion -match '^\d+\.\d+\.\d+$') {
    $AssemblyVersion = "$BaseVersion.0"
} elseif ($BaseVersion -match '^\d+\.\d+\.\d+\.\d+$') {
    $AssemblyVersion = $BaseVersion
} else {
    $AssemblyVersion = "1.0.0.0"
}

Write-Host "==> Building WeSnap Windows ($Runtime, v$Version)..." -ForegroundColor Green

if (Test-Path $OutDir) {
    Remove-Item -Recurse -Force $OutDir
}

dotnet publish $ProjPath `
    -c $Configuration `
    -r $Runtime `
    --self-contained true `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:EnableCompressionInSingleFile=true `
    -p:DebugType=none `
    -p:DebugSymbols=false `
    -p:Version=$Version `
    -p:AssemblyVersion=$AssemblyVersion `
    -p:FileVersion=$AssemblyVersion `
    -o $OutDir

if ($LASTEXITCODE -ne 0) {
    throw "dotnet publish failed with exit code $LASTEXITCODE"
}

$ExePath = Join-Path $OutDir "WeSnap.exe"
if (-not (Test-Path $ExePath)) {
    throw "Build failed: WeSnap.exe not found at $ExePath"
}

$SizeMB = [Math]::Round((Get-Item $ExePath).Length / 1MB, 2)
Write-Host "==> Windows build succeeded: $ExePath ($SizeMB MB)" -ForegroundColor Green
