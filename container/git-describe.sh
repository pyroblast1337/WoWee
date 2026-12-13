#!/usr/bin/env bash
# git-describe.sh [checkout] - print what the version of a build of the checkout
# is made from, for builds that cannot ask git themselves: the container builds
# copy the tree without .git, and the Linux image has no git at all. The run-*.sh
# scripts pass it in as WOWEE_GIT_DESCRIBE, and cmake/GitVersion.cmake, which
# works it out the same way where git is at hand, makes the client's version
# from it.
#
# `git describe --tags --long --always`, with "-dirty" on the end when tracked
# files differ from HEAD: "v3.1.56-119-g4ea3aba8-dirty". The SPIR-V the build
# compiles next to the GLSL does not count as a change, being the build's own
# output, and neither do line endings (cmake/GitVersion.cmake says why). Prints
# nothing when there is no git or no checkout.
#
# git-describe.ps1 does the same for the PowerShell scripts.

set -uo pipefail

root="${1:-.}"
describe="$(git -C "$root" describe --tags --long --always 2>/dev/null)" || exit 0
if [ -n "$(git -C "$root" -c core.autocrlf=input --no-optional-locks status --porcelain \
        --untracked-files=no -- . ':(exclude)assets/shaders/*.spv' 2>/dev/null)" ]; then
    describe+="-dirty"
fi
printf '%s\n' "$describe"
