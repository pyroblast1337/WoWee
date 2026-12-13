# run-windows.ps1 - Cross-compile WoWee for Windows (x86_64) inside a Docker container.
#
# Usage (run from project root):
#   .\container\run-windows.ps1 [-RebuildImage]

param(
    [switch]$RebuildImage
)

$ErrorActionPreference = "Stop"

$ScriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Definition
$ProjectRoot = (Resolve-Path "$ScriptDir\..").Path

$ImageName   = "wowee-builder-windows"
$BuildOutput = "$ProjectRoot\build\windows"

# Verify Docker is available
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Error "docker is not installed or not in PATH."
    exit 1
}

# Is the image there? Asked in a scope of its own, where errors do not stop the
# script: docker says "No such image" on stderr, which Windows PowerShell takes
# for one even with 2>$null. The exit code tells, not the output: that is "[]"
# for no image too.
& { $ErrorActionPreference = "Continue"; docker image inspect $ImageName 2>$null | Out-Null }
$imageExists = $LASTEXITCODE -eq 0

# Build the image (skip if already present and -RebuildImage not given)
if ($RebuildImage -or -not $imageExists) {
    Write-Host "==> Building Docker image: $ImageName"
    docker build `
        -f "$ScriptDir\builder-windows.Dockerfile" `
        -t $ImageName `
        "$ScriptDir"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} else {
    Write-Host "==> Using existing Docker image: $ImageName"
}

# Create output directory on the host
New-Item -ItemType Directory -Force -Path $BuildOutput | Out-Null

# What the version is made from, worked out here: the container builds a copy
# of the tree without .git. cmake/GitVersion.cmake makes the version the client
# reports from it.
$GitDescribe = & "$ScriptDir\git-describe.ps1" $ProjectRoot

Write-Host "==> Starting Windows cross-compile build (output: $BuildOutput)"

$dockerArgs = @(
    "run", "--rm",
    "--mount", "type=bind,src=$ProjectRoot,dst=/src,readonly",
    "--mount", "type=bind,src=$BuildOutput,dst=/out",
    "--env", "WOWEE_GIT_DESCRIBE=$GitDescribe"
)

$dockerArgs += $ImageName

& docker @dockerArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host "==> Windows cross-compile build complete. Artifacts in: $BuildOutput"
