# syntax=docker/dockerfile:1

# linuxdeploy and appimagetool for container/appimage/build-appimage.sh, and
# the AppImage runtime appimagetool would otherwise download as it packs,
# checked against their SHA-256 hashes here: the image then needs neither curl
# nor a CA bundle, and a build needs no network. Keep the two tools' releases
# and hashes in step with the ones in that script. Only the stage for the
# architecture being built is fetched.
FROM scratch AS appimage-tools-amd64
ADD --chmod=755 --checksum=sha256:4648f278ab3ef31f819e67c30d50f462640e5365a77637d7e6f2ad9fd0b4522a \
    https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20250213-2/linuxdeploy-x86_64.AppImage /linuxdeploy
ADD --chmod=755 --checksum=sha256:ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0 \
    https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage /appimagetool
ADD --chmod=644 --checksum=sha256:2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d \
    https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-x86_64 /runtime

FROM scratch AS appimage-tools-arm64
ADD --chmod=755 --checksum=sha256:06706ac8189797dccd36bd384105892cb5e6e71f784f4df526cc958adc223cd6 \
    https://github.com/linuxdeploy/linuxdeploy/releases/download/1-alpha-20250213-2/linuxdeploy-aarch64.AppImage /linuxdeploy
ADD --chmod=755 --checksum=sha256:f0837e7448a0c1e4e650a93bb3e85802546e60654ef287576f46c71c126a9158 \
    https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-aarch64.AppImage /appimagetool
ADD --chmod=644 --checksum=sha256:00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444 \
    https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-aarch64 /runtime

FROM appimage-tools-${TARGETARCH} AS appimage-tools

FROM ubuntu:26.04

ARG DEBIAN_FRONTEND=noninteractive

# g++ rather than build-essential: Ninja does the building, so make, and the
# perl that dpkg-dev brings, are not needed
# file: needed by linuxdeploy
# glslc: CMake compiles the shaders with it and with nothing else; without it
# only the committed .spv files exist, and eight shaders have none
# libsdl3-dev: packaged since 25.04, so SDL3 is no longer built here. Its
# dependencies bring the X11, Wayland and audio headers along, and linuxdeploy
# finds the licence of the libSDL3 it bundles through the package.
# libx11-dev: the client links libX11 itself, for its emergency mouse ungrab
#
# First, an empty mesa-libgallium. It is the shared core of the Mesa drivers and
# brings LLVM: some 210 MB that a build never loads. libgbm1, which libSDL3 links
# for its KMS/DRM video driver, depends on it, and so do the Mesa EGL and GLX
# packages that SDL3's development package brings along. A build uses no more of
# them than it links: libgbm.so.1 wants only libdrm and expat, and the drivers
# are for a running program to load. An empty package of that name and version
# satisfies those dependencies, so apt keeps a consistent state; the drivers in
# the image just cannot load. Should the archive stop carrying mesa-libgallium,
# the image is built without the stand-in, only bigger. The AppImage is
# unaffected: linuxdeploy leaves libgbm out, and it comes from the system that
# runs it.
RUN apt-get update && \
    gallium="$(apt-cache show --no-all-versions mesa-libgallium 2>/dev/null | sed -n 's/^Version: //p')" && \
    if [ -n "$gallium" ]; then \
        mkdir -p /tmp/mesa-libgallium/DEBIAN && \
        printf '%s\n' \
            'Package: mesa-libgallium' \
            "Version: $gallium" \
            "Architecture: $(dpkg --print-architecture)" \
            'Multi-Arch: same' \
            'Maintainer: WoWee builder <nobody@invalid>' \
            'Description: empty stand-in for the Mesa drivers, which builds never load' \
            > /tmp/mesa-libgallium/DEBIAN/control && \
        dpkg-deb --build /tmp/mesa-libgallium /tmp/mesa-libgallium.deb && \
        dpkg -i /tmp/mesa-libgallium.deb && \
        rm -rf /tmp/mesa-libgallium /tmp/mesa-libgallium.deb; \
    else \
        echo "note: the archive has no mesa-libgallium; the Mesa drivers come in whole"; \
    fi && \
    apt-get install -y --no-install-recommends \
        g++ \
        cmake \
        ninja-build \
        pkgconf \
        file \
        glslc \
        libsdl3-dev \
        libvulkan-dev \
        libx11-dev \
        libglm-dev \
        libssl-dev \
        zlib1g-dev \
        libavformat-dev \
        libavcodec-dev \
        libswscale-dev \
        libavutil-dev \
        libstorm-dev \
        libunicorn-dev && \
    rm -rf /var/lib/apt/lists/*

COPY --from=appimage-tools /linuxdeploy /appimagetool /runtime /opt/appimage/
ENV LINUXDEPLOY=/opt/appimage/linuxdeploy \
    APPIMAGETOOL=/opt/appimage/appimagetool \
    APPIMAGE_RUNTIME=/opt/appimage/runtime

COPY --chmod=755 build-linux.sh /build-platform.sh

ENTRYPOINT ["/build-platform.sh"]
