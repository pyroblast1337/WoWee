# git-describe.ps1 [checkout] - what the version of a build of the checkout is
# made from: `git describe --tags --long --always`, with "-dirty" on the end when
# tracked files other than the compiled shaders differ from HEAD in more than
# their line endings. The run-*.ps1 scripts pass it into the containers as
# WOWEE_GIT_DESCRIBE; git-describe.sh, its twin, says more. Returns "" when there
# is no git or no checkout.

param(
    [string]$Root = "."
)

# The callers stop at any error, and Windows PowerShell takes every line a native
# program writes to stderr for one, even with 2>$null: a warning from git would
# lose the whole version, not just the "-dirty".
$ErrorActionPreference = "Continue"

try {
    $describe = git -C $Root describe --tags --long --always 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $describe) { return "" }
    $describe = "$describe".Trim()
    $changes = git -C $Root -c core.autocrlf=input --no-optional-locks status --porcelain `
        --untracked-files=no -- . ':(exclude)assets/shaders/*.spv' 2>$null
    if ($LASTEXITCODE -eq 0 -and $changes) { $describe += "-dirty" }
    return $describe
} catch {
    # No git here.
    return ""
}
