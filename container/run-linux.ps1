# run-linux.ps1 - Build WoWee for Linux (amd64) inside a Docker container.
#
# The build leaves one file: build\linux\wowee-<version>-<arch>.AppImage.
#
# Usage (run from project root):
#   .\container\run-linux.ps1 [-RebuildImage]
#
# The CMake build tree is kept in the Docker volume wowee-linux-build, so a
# second run compiles only what changed. `docker volume rm wowee-linux-build`
# starts over.

param(
    [switch]$RebuildImage
)

$ErrorActionPreference = "Stop"

$ScriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Definition
$ProjectRoot = (Resolve-Path "$ScriptDir\..").Path

$ImageName   = "wowee-builder-linux"
$BuildVolume = "wowee-linux-build"
$BuildOutput = "$ProjectRoot\build\linux"

# Revision label of the builder image: an image without the current one is
# rebuilt instead of run. Changing it rebuilds every existing image.
$ImageRev    = "ubuntu-26.04"

# Verify Docker is available
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Error "docker is not installed or not in PATH."
    exit 1
}

# Is the image there, and does it carry the current revision label? Asked in a
# scope of its own, where errors do not stop the script: docker says "No such
# image" on stderr, which Windows PowerShell takes for one even with 2>$null.
$labels = & { $ErrorActionPreference = "Continue"; docker image inspect --format '{{json .Config.Labels}}' $ImageName 2>$null }
$imageCurrent = ($LASTEXITCODE -eq 0) -and (($labels | ConvertFrom-Json).'wowee.builder.rev' -eq $ImageRev)

# Build the image (skip if present, current, and -RebuildImage not given)
if ($RebuildImage -or -not $imageCurrent) {
    Write-Host "==> Building Docker image: $ImageName"
    docker build `
        -f "$ScriptDir\builder-linux.Dockerfile" `
        --label "wowee.builder.rev=$ImageRev" `
        -t $ImageName `
        "$ScriptDir"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} else {
    Write-Host "==> Using existing Docker image: $ImageName"
}

# Create output directory on the host
New-Item -ItemType Directory -Force -Path $BuildOutput | Out-Null

# What the version is made from, worked out here as the image has no git: the
# AppImage is named after it, and cmake/GitVersion.cmake makes the version the
# client reports from it.
$GitDescribe = & "$ScriptDir\git-describe.ps1" $ProjectRoot

Write-Host "==> Starting Linux build (output: $BuildOutput)"

$dockerArgs = @(
    "run", "--rm",
    "--mount", "type=bind,src=$ProjectRoot,dst=/src,readonly",
    "--mount", "type=bind,src=$BuildOutput,dst=/out",
    "--mount", "type=volume,src=$BuildVolume,dst=/build",
    "--env", "WOWEE_GIT_DESCRIBE=$GitDescribe",
    $ImageName
)

& docker @dockerArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$appImages = @(Get-ChildItem -Path $BuildOutput -Filter "wowee-*.AppImage" -File)
if ($appImages.Count -eq 0) {
    Write-Error "the container finished but left no AppImage in $BuildOutput."
    exit 1
}
Write-Host "==> Linux build complete: $($appImages.FullName -join ', ')"
