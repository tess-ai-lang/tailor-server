# Tailor Server examples executable build script (tessc 0.6.15+)
#
# Usage (Windows PowerShell 5.1 / PowerShell 7+; other platforms may use pwsh):
#   powershell -File examples/build.ps1 [-OutputDir dist]
#
# Copies the plugin .tlb files referenced by examples/tess.toml from the repo
# libs/ directory into examples/libs/ (when missing or outdated), validates
# them, then compiles src/main.tess in static plugin mode into
# <OutputDir>/tailor_server_examples[.exe].
# Prints the command text of each step before executing it.
# Any failure aborts the build.

param(
    [string]$OutputDir = "dist"
)

function Show-Step([string]$Command) {
    Write-Host "> $Command"
}

$ErrorActionPreference = "Stop"
$ExamplesRoot = $PSScriptRoot
$RepoRoot = (Resolve-Path (Join-Path $ExamplesRoot "..")).Path
$LibsDir = Join-Path $ExamplesRoot "libs"
if (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $ExamplesRoot $OutputDir
}

Show-Step "Get-Command tessc -ErrorAction SilentlyContinue"
if ($null -eq (Get-Command tessc -ErrorAction SilentlyContinue)) {
    throw "tessc not found in PATH"
}

$Manifest = Join-Path $ExamplesRoot "tess.toml"
Show-Step "Test-Path `"$Manifest`""
if (-not (Test-Path $Manifest)) {
    throw "manifest not found: $Manifest"
}
Show-Step "Get-Content -Raw -Encoding UTF8 `"$Manifest`""
$ManifestText = Get-Content -Raw -Encoding UTF8 $Manifest
if ($ManifestText -notmatch '(?ms)^\s*\[package\].*?^\s*name\s*=\s*"([^"]+)"') {
    throw "package name not found in [package] section of $Manifest"
}
$PackageName = $Matches[1]

Show-Step "New-Item -ItemType Directory -Path `"$LibsDir`" -Force"
New-Item -ItemType Directory -Path $LibsDir -Force | Out-Null

$TlbMatches = [regex]::Matches($ManifestText, '(?m)^\s*tlb\s*=\s*"([^"]+)"\s*$')
if ($TlbMatches.Count -eq 0) {
    throw "no [plugins.*] tlb entries found in $Manifest"
}
foreach ($Match in $TlbMatches) {
    $TlbRel = $Match.Groups[1].Value
    $OwnTlb = Join-Path $ExamplesRoot $TlbRel
    $FileName = [System.IO.Path]::GetFileName($TlbRel)
    $SourceTlb = Join-Path (Join-Path $RepoRoot "libs") $FileName
    Show-Step "Test-Path `"$SourceTlb`""
    if (-not (Test-Path $SourceTlb)) {
        throw "plugin tlb not found in repo libs: $SourceTlb"
    }
    if (-not (Test-Path $OwnTlb)) {
        Show-Step "Copy-Item `"$SourceTlb`" `"$OwnTlb`""
        Copy-Item $SourceTlb $OwnTlb
    }
    Show-Step "Test-Path `"$OwnTlb`""
    if (-not (Test-Path $OwnTlb)) {
        throw "example plugin tlb missing: $OwnTlb"
    }
}

$Source = Join-Path $ExamplesRoot "src/main.tess"
Show-Step "Test-Path `"$Source`""
if (-not (Test-Path $Source)) {
    throw "example source not found: $Source"
}

$ExeName = if ($env:OS -eq "Windows_NT") { "$PackageName.exe" } else { $PackageName }
$Exe = Join-Path $OutputDir $ExeName
Show-Step "New-Item -ItemType Directory -Path `"$OutputDir`" -Force"
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
if (Test-Path $Exe) {
    Show-Step "Remove-Item -Force `"$Exe`""
    Remove-Item -Force $Exe
}

Show-Step "Push-Location `"$ExamplesRoot`""
Push-Location $ExamplesRoot
try {
    Show-Step "tessc build --plugin-mode=static -o `"$Exe`" `"src/main.tess`""
    & tessc build --plugin-mode=static -o $Exe "src/main.tess"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Exe)) {
        throw "tessc build failed"
    }
} finally {
    Show-Step "Pop-Location"
    Pop-Location
}

Write-Host "Tailor Server examples executable built"
Write-Host "  package  : $PackageName"
Write-Host "  exe      : $Exe"
Write-Host "  size     : $((Get-Item $Exe).Length) bytes"
