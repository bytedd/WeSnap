param(
    [string]$Version = "",
    [string]$Runtime = "win-x64"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$BuildScript = Join-Path $PSScriptRoot "build-windows.ps1"
$DistDir = Join-Path $RepoRoot "dist"

if ([string]::IsNullOrWhiteSpace($Version)) {
    $VersionFile = Join-Path $RepoRoot "VERSION"
    if (Test-Path $VersionFile) {
        $Version = (Get-Content $VersionFile -Raw).Trim()
    } else {
        $Version = "1.0.0"
    }
}

& $BuildScript -Version $Version -Runtime $Runtime

$PublishDir = Join-Path $RepoRoot "windows\publish\$Runtime"
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

$ZipName = "WeSnap-v$Version-$Runtime.zip"
$ZipPath = Join-Path $DistDir $ZipName
if (Test-Path $ZipPath) {
    Remove-Item -Force $ZipPath
}

Write-Host "==> Packaging $ZipName..." -ForegroundColor Green
$StageDir = Join-Path ([System.IO.Path]::GetTempPath()) ("WeSnap_win_stage_" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
try {
    Copy-Item -Path (Join-Path $PublishDir "*") -Destination $StageDir -Recurse -Force
    Get-ChildItem -Path $StageDir -Filter "*.pdb" -Recurse -File | Remove-Item -Force
    $StagedEntries = @(Get-ChildItem -Path $StageDir)
    if ($StagedEntries.Count -eq 0) {
        throw "No publish artifacts found in $PublishDir"
    }
    Compress-Archive -Path (Join-Path $StageDir "*") -DestinationPath $ZipPath -CompressionLevel Optimal
} finally {
    if (Test-Path $StageDir) {
        Remove-Item -Recurse -Force $StageDir
    }
}

$Hash = (Get-FileHash -Algorithm SHA256 -Path $ZipPath).Hash.ToLowerInvariant()
$ShaPath = "$ZipPath.sha256"
[System.IO.File]::WriteAllText($ShaPath, "$Hash  $ZipName`n", [System.Text.Encoding]::ASCII)

Write-Host "==> Packaged: $ZipPath" -ForegroundColor Green
Write-Host "==> SHA-256 : $Hash" -ForegroundColor Cyan
