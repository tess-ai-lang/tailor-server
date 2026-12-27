# Tailor Server Docker deployment package build script
#
# Usage (Windows PowerShell 5.1 / PowerShell 7+; other platforms may use pwsh):
#   powershell -File deploy/docker/build.ps1 [-OutputDir output]
#
# Cross-compiles src/ for x86_64-unknown-linux-gnu with `tessc build --target` and
# writes the Linux deployment package under <OutputDir> (default deploy/docker/output):
#   tailor_server  - Linux x86-64 ELF executable (plugin-free native path)
#   Dockerfile     - image definition (debian:bookworm-slim, non-root user, /data volume)
#   build.sh       - Linux shell script: `sh build.sh` builds the Docker image
# Copy the output directory to the Linux server and run `sh build.sh` there.
#
# The current host build uses Windows-only plugins (tess.toml [plugins.*]) and
# Winsock/kernel32 backends, so the Linux cross build is staged in a temp directory:
#   - all src/*.tess files are copied,
#   - native_net.tess / native_fs.tess are replaced by their *_posix.tess variants,
#   - a plugin-free tess.toml manifest is written,
#   - the Linux runtime archive is built into runtime/prebuilt/x86_64-unknown-linux-gnu/,
#   - entry src/main_posix.tess (with server_posix.tess) is compiled.
# The temp staging directory is always removed in finally. Any failure aborts.
# Output text files are UTF-8 without BOM; build.sh uses LF line endings.

param(
    [string]$OutputDir = "output"
)

function Show-Step([string]$Command) {
    Write-Host "> $Command"
}

$ErrorActionPreference = "Stop"
$ScriptDir = (Resolve-Path $PSScriptRoot).Path
$RepoRoot = (Resolve-Path (Join-Path $ScriptDir "..\..")).Path
if (-not [System.IO.Path]::IsPathRooted($OutputDir)) {
    $OutputDir = Join-Path $ScriptDir $OutputDir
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

$RequiredFiles = @(
    "src\main_posix.tess",
    "src\server_posix.tess",
    "src\native_net_posix.tess",
    "src\native_fs_posix.tess"
)
foreach ($Rel in $RequiredFiles) {
    $Path = Join-Path $RepoRoot $Rel
    Show-Step "Test-Path `"$Path`""
    if (-not (Test-Path $Path)) {
        throw "linux cross-build source not found: $Path"
    }
}

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Stage = Join-Path ([System.IO.Path]::GetTempPath()) ("tailor-server-docker-" + [System.Guid]::NewGuid().ToString("N"))
$StageSrc = Join-Path $Stage "src"
$StageRuntimeDir = Join-Path $Stage "runtime\prebuilt\x86_64-unknown-linux-gnu"
$StageRuntime = Join-Path $StageRuntimeDir "libtessrt.a"
$StageExe = Join-Path $Stage "tailor_server"
$DockerfilePath = Join-Path $OutputDir "Dockerfile"
$BuildShPath = Join-Path $OutputDir "build.sh"
$OutBinary = Join-Path $OutputDir "tailor_server"

New-Item -ItemType Directory -Path $StageSrc -Force | Out-Null
New-Item -ItemType Directory -Path $StageRuntimeDir -Force | Out-Null
try {
    Show-Step "Copy-Item src\*.tess -> `"$StageSrc`""
    Copy-Item (Join-Path $RepoRoot "src\*.tess") $StageSrc
    Show-Step "Copy-Item src\native_net_posix.tess -> stage\src\native_net.tess"
    Copy-Item (Join-Path $RepoRoot "src\native_net_posix.tess") (Join-Path $StageSrc "native_net.tess") -Force
    Show-Step "Copy-Item src\native_fs_posix.tess -> stage\src\native_fs.tess"
    Copy-Item (Join-Path $RepoRoot "src\native_fs_posix.tess") (Join-Path $StageSrc "native_fs.tess") -Force

    $StageManifest = "[package]`nname = `"$PackageName`"`nversion = `"$Version`"`n"
    Show-Step "WriteAllText `"$Stage\tess.toml`" (plugin-free manifest)"
    [System.IO.File]::WriteAllText((Join-Path $Stage "tess.toml"), $StageManifest, $Utf8NoBom)

    # tessc needs stage-relative forward-slash output paths (absolute Windows paths fail
    # with "cannot write ... No such file or directory").
    $StageRuntimeRel = "runtime/prebuilt/x86_64-unknown-linux-gnu/libtessrt.a"
    $StageExeRel = "tailor_server"
    Push-Location $Stage
    try {
        Show-Step "tessc build-runtime --target x86_64-unknown-linux-gnu -o `"$StageRuntimeRel`""
        & tessc build-runtime --target x86_64-unknown-linux-gnu -o $StageRuntimeRel
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $StageRuntime)) {
            throw "tessc build-runtime failed (x86_64-unknown-linux-gnu)"
        }

        Show-Step "tessc build --target x86_64-unknown-linux-gnu -o `"$StageExeRel`" src/main_posix.tess"
        & tessc build --target x86_64-unknown-linux-gnu -o $StageExeRel "src/main_posix.tess"
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $StageExe)) {
            throw "tessc build failed (x86_64-unknown-linux-gnu)"
        }
    } finally {
        Show-Step "Pop-Location"
        Pop-Location
    }

    Show-Step "New-Item -ItemType Directory -Path `"$OutputDir`" -Force"
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

    if (Test-Path $OutBinary) {
        Show-Step "Remove-Item -Force `"$OutBinary`""
        Remove-Item -Force $OutBinary
    }
    Show-Step "Copy-Item `"$StageExe`" `"$OutBinary`""
    Copy-Item $StageExe $OutBinary

    $Dockerfile = @'
# Tailor Server Docker image (build context = this directory: tailor_server + Dockerfile).
# Generated by deploy/docker/build.ps1; do not edit in output/.
FROM debian:bookworm-slim

LABEL org.opencontainers.image.title="tailor-server" \
      org.opencontainers.image.version="__VERSION__"

RUN groupadd --system --gid 1000 tailor \
    && useradd --system --uid 1000 --gid tailor --home-dir /app --shell /usr/sbin/nologin tailor

WORKDIR /app
COPY tailor_server /app/tailor_server
RUN chmod 0755 /app/tailor_server \
    && mkdir -p /data \
    && chown -R tailor:tailor /app /data

USER tailor
VOLUME ["/data"]
EXPOSE 8080

# Data directory via env: override with docker run -e TAILOR_DATA_DIR=<dir>
ENV TAILOR_DATA_DIR=/data
# Optional write auth: docker run -e TAILOR_TOKEN=<token>
# Persistent data: docker run -v tailor-data:/data
ENTRYPOINT ["/app/tailor_server"]
CMD ["--host", "0.0.0.0", "--port", "8080"]
'@
    $Dockerfile = ($Dockerfile -replace "`r`n", "`n").Replace("__VERSION__", $Version)
    Show-Step "WriteAllText `"$DockerfilePath`""
    [System.IO.File]::WriteAllText($DockerfilePath, $Dockerfile, $Utf8NoBom)

    $BuildSh = @'
#!/usr/bin/env sh
# Tailor Server Docker image build script (run on the Linux server).
# Generated by deploy/docker/build.ps1; do not edit in output/.
#
# Usage:
#   sh build.sh
#   IMAGE_NAME=myrepo/tailor-server IMAGE_TAG=1.2.3 sh build.sh
set -eu

cd "$(dirname "$0")"

IMAGE_NAME="${IMAGE_NAME:-tailor-server}"
IMAGE_TAG="${IMAGE_TAG:-__VERSION__}"

docker build -t "${IMAGE_NAME}:${IMAGE_TAG}" -t "${IMAGE_NAME}:latest" .
echo "built ${IMAGE_NAME}:${IMAGE_TAG} and ${IMAGE_NAME}:latest"
'@
    $BuildSh = ($BuildSh -replace "`r`n", "`n").Replace("__VERSION__", $Version)
    Show-Step "WriteAllText `"$BuildShPath`""
    [System.IO.File]::WriteAllText($BuildShPath, $BuildSh, $Utf8NoBom)
} finally {
    if (Test-Path $Stage) {
        Show-Step "Remove-Item -Recurse -Force `"$Stage`""
        Remove-Item -Recurse -Force $Stage
    }
}

Write-Host "Tailor Server Docker package built"
Write-Host "  package  : $PackageName"
Write-Host "  version  : $Version"
Write-Host "  target   : x86_64-unknown-linux-gnu"
Write-Host "  output   : $OutputDir"
Write-Host "  binary   : $OutBinary ($((Get-Item $OutBinary).Length) bytes)"
Write-Host "  files    : Dockerfile, tailor_server, build.sh"
Write-Host "Copy the output directory to the Linux server and run: sh build.sh"
