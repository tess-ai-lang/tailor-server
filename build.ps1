# Tailor Server host executable build script (tessc 0.6.15+)
#
# Usage (Windows PowerShell 5.1 / PowerShell 7+; other platforms may use pwsh):
#   powershell -File build.ps1 [-OutputDir dist] [-Platform win|posix]
#
# Compiles src/main.tess in static plugin mode using the root tess.toml manifest
# and the prebuilt plugin .tlb files under libs/, producing
# <OutputDir>/tailor_server[.exe].
# Validates that every [plugins.*] tlb referenced by tess.toml exists and that
# its target matches the requested platform. Prints the command text of each
# step before executing it. Any failure aborts the build.

param(
    [string]$OutputDir = "dist",
    [ValidateSet("win", "posix")]
    [string]$Platform = $(if ($env:OS -eq "Windows_NT") { "win" } else { "posix" })
)

function Show-Step([string]$Command) {
    Write-Host "> $Command"
}

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path $PSScriptRoot).Path
if (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $RepoRoot $OutputDir
}

Show-Step "Get-Command tessc -ErrorAction SilentlyContinue"
if ($null -eq (Get-Command tessc -ErrorAction SilentlyContinue)) {
    throw "tessc not found in PATH"
}

$Manifest = Join-Path $RepoRoot "tess.toml"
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
if ($ManifestText -notmatch '(?ms)^\s*\[package\].*?^\s*version\s*=\s*"([^"]+)"') {
    throw "package version not found in [package] section of $Manifest"
}
$Version = $Matches[1]

$TlbMatches = [regex]::Matches($ManifestText, '(?m)^\s*tlb\s*=\s*"([^"]+)"\s*$')
if ($TlbMatches.Count -eq 0) {
    throw "no [plugins.*] tlb entries found in $Manifest"
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
foreach ($Match in $TlbMatches) {
    $TlbRel = $Match.Groups[1].Value
    $TlbPath = Join-Path $RepoRoot $TlbRel
    Show-Step "Test-Path `"$TlbPath`""
    if (-not (Test-Path $TlbPath)) {
        throw "plugin tlb not found: $TlbPath"
    }
    Show-Step "[System.IO.Compression.ZipFile]::OpenRead(`"$TlbPath`") # read tlb.json target"
    $Zip = [System.IO.Compression.ZipFile]::OpenRead($TlbPath)
    try {
        $MetaEntry = $Zip.GetEntry("tlb.json")
        if ($null -eq $MetaEntry) {
            throw "plugin tlb has no tlb.json: $TlbPath"
        }
        $MetaReader = New-Object System.IO.StreamReader($MetaEntry.Open())
        try {
            $Meta = $MetaReader.ReadToEnd() | ConvertFrom-Json
        } finally {
            $MetaReader.Close()
        }
        $Target = [string]$Meta.target
        if ($Platform -eq "win" -and $Target -notmatch "windows") {
            throw "plugin tlb '$TlbRel' target '$Target' does not match platform 'win'"
        }
        if ($Platform -eq "posix" -and $Target -notmatch "linux") {
            throw "plugin tlb '$TlbRel' target '$Target' does not match platform 'posix' (rebuild POSIX-target tlbs from sibling repos first)"
        }
    } finally {
        $Zip.Dispose()
    }
}

$Source = Join-Path $RepoRoot "src/main.tess"
Show-Step "Test-Path `"$Source`""
if (-not (Test-Path $Source)) {
    throw "entry source not found: $Source"
}

$ExeName = if ($Platform -eq "win") { "$PackageName.exe" } else { $PackageName }
$Exe = Join-Path $OutputDir $ExeName
Show-Step "New-Item -ItemType Directory -Path `"$OutputDir`" -Force"
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
if (Test-Path $Exe) {
    Show-Step "Remove-Item -Force `"$Exe`""
    Remove-Item -Force $Exe
}

Show-Step "Push-Location `"$RepoRoot`""
Push-Location $RepoRoot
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

Write-Host "Tailor Server executable built"
Write-Host "  package  : $PackageName"
Write-Host "  version  : $Version"
Write-Host "  platform : $Platform"
Write-Host "  exe      : $Exe"
Write-Host "  size     : $((Get-Item $Exe).Length) bytes"
