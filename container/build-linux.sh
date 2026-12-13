#!/bin/bash
# Linux amd64 build entrypoint - runs INSIDE the linux container.
# Mounts:
#   /src   (ro)     - project source
#   /out   (rw)     - host ./build/linux; receives the AppImage and nothing else
#   /build (volume) - the CMake build tree, kept between runs so the next one
#                     compiles only what changed
#
# Needs no network and no git: the AppImage tools come with the image, and
# run-linux.sh works out what the version is made from with the host's git and
# passes it in as WOWEE_GIT_DESCRIBE (see container/git-describe.sh).

set -euo pipefail

SRC=/src
OUT=/out
BUILD=/build
NPROC=$(nproc)

# A build tree left by another image is started over. CMake keeps the library
# paths it found there, which this image need not have (24.04's
# /usr/lib/libstorm.so is under /usr/lib/x86_64-linux-gnu/ on 26.04), and
# object files, LTO bytecode above all, do not mix between compiler releases.
# shellcheck source=/dev/null
BUILDER_ID="$(. /etc/os-release && echo "${ID}-${VERSION_ID}") $(dpkg --print-architecture) gcc-$(gcc -dumpfullversion)"
mkdir -p "${BUILD}"
if [ "$(cat "${BUILD}/.wowee-builder" 2>/dev/null)" != "${BUILDER_ID}" ]; then
    if [ -n "$(ls -A "${BUILD}")" ]; then
        echo "==> [linux] Build tree is from another image; starting it over"
        find "${BUILD}" -mindepth 1 -delete
    fi
    echo "${BUILDER_ID}" > "${BUILD}/.wowee-builder"
fi

echo "==> [linux] Copying source tree..."
# The FidelityFX SDKs are left behind: the AMD backends are off by default
# (CMakeLists.txt) and nothing here turns them on, and a checkout's copies of
# the two run to gigabytes.
mkdir -p /wowee-build-src
tar -C "${SRC}" \
    --exclude='./build' --exclude='./logs' --exclude='./cache' \
    --exclude='./container' --exclude='./.git' \
    --exclude='./extern/FidelityFX-FSR2' --exclude='./extern/FidelityFX-SDK' \
    --exclude='./Data/character' --exclude='./Data/creature' \
    --exclude='./Data/db' --exclude='./Data/environment' \
    --exclude='./Data/interface' --exclude='./Data/item' \
    --exclude='./Data/misc' --exclude='./Data/sound' \
    --exclude='./Data/spell' --exclude='./Data/terrain' \
    --exclude='./Data/world' \
    -cf - . | tar -C /wowee-build-src -xf -

cd /wowee-build-src

# WOWEE_BUILD_TESTS=OFF to not compile tests as they aren't needed here
echo "==> [linux] Configuring with CMake (Release, Ninja, amd64)..."
cmake -S . -B "${BUILD}" \
    -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER=gcc \
    -DCMAKE_CXX_COMPILER=g++ \
    -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
    -DWOWEE_BUILD_TESTS=OFF

echo "==> [linux] Building with ${NPROC} cores..."
cmake --build "${BUILD}" --parallel "${NPROC}"

echo "==> [linux] Packaging the AppImage..."
# Run from the mounted checkout: the copy being built here has neither .git nor container/.
"${SRC}/container/appimage/build-appimage.sh" "${BUILD}"

# Replace whatever an earlier run left in /out with this build's AppImage.
rm -f "${OUT}"/wowee-*.AppImage
install -m 755 "${BUILD}"/wowee-*.AppImage "${OUT}/"

echo ""
echo "==> [linux] Build complete."
ls -1 "${OUT}"/wowee-*.AppImage
