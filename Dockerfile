# syntax=docker/dockerfile:1

ARG BASE_IMAGE=ubuntu:26.04

FROM ${BASE_IMAGE} AS builder

ENV DEBIAN_FRONTEND=noninteractive

SHELL ["/bin/bash", "-euxo", "pipefail", "-c"]

ENV HTTP_PROXY=http://blubb:7070
ENV HTTPS_PROXY=http://blubb:7070
ENV NO_PROXY=.blubb.ch
ENV http_proxy=http://blubb:7070
ENV https_proxy=http://blubb:7070
ENV no_proxy=.blubb.ch


# Enable deb-src entries so build dependencies can be installed.
RUN sed -i \
      's/^Types: deb$/Types: deb deb-src/' \
      /etc/apt/sources.list.d/ubuntu.sources \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
         build-essential \
         ca-certificates \
         cmake \
         devscripts \
         dpkg-dev \
         file \
         git \
         libfdk-aac-dev \
         meson \
         ninja-build \
         pkg-config \
    && apt-get build-dep -y freerdp3 gnome-remote-desktop \
    && rm -rf /var/lib/apt/lists/*

ADD https://blubb/Cert/custom.tar.gz /usr/local/share/ca-certificates/
RUN tar -xzf /usr/local/share/ca-certificates/custom.tar.gz -C /usr/local/share/ca-certificates/
RUN update-ca-certificates

# -----------------------------------------------------------------------------
# FreeRDP master
# -----------------------------------------------------------------------------

WORKDIR /build

RUN git clone \
      --branch master \
      --depth 1 \
      https://github.com/FreeRDP/FreeRDP.git freerdp

RUN cmake \
      -GNinja \
      -S /build/freerdp \
      -B /build/freerdp-build \
      -DCMAKE_BUILD_TYPE=RelWithDebInfo \
      -DCMAKE_INSTALL_PREFIX=/opt/freerdp-master \
      -DCMAKE_INSTALL_LIBDIR=lib \
      '-DCMAKE_INSTALL_RPATH=$ORIGIN' \
      -DCMAKE_SKIP_INSTALL_ALL_DEPENDENCY=ON \
      -DBUILD_TESTING=OFF \
      -DWITH_SERVER=ON \
      -DWITH_SHADOW=OFF \
      -DWITH_PROXY=OFF \
      -DWITH_PLATFORM_SERVER=OFF \
      -DWITH_SAMPLE=OFF \
      -DWITH_FFMPEG=OFF \
      -DWITH_SWSCALE=OFF \
      -DWITH_WEBVIEW=OFF \
    && cmake --build /build/freerdp-build \
    && cmake --install /build/freerdp-build

# Keep the exact master commit in the resulting package.
RUN FREERDP_COMMIT="$(git -C /build/freerdp rev-parse HEAD)" \
    && FREERDP_VERSION="$( \
         sed -n 's/^Version:[[:space:]]*//p' \
           /opt/freerdp-master/lib/pkgconfig/freerdp3.pc \
       )" \
    && test -n "${FREERDP_COMMIT}" \
    && test -n "${FREERDP_VERSION}" \
    && printf 'FreeRDP version: %s\nFreeRDP commit: %s\n' \
         "${FREERDP_VERSION}" \
         "${FREERDP_COMMIT}" \
         | tee /build/freerdp-build-info.txt \
    && { \
         cmake -LA -N /build/freerdp-build \
           | grep -E 'WITH_SERVER|SMARTCARD' || true; \
       }

# Force all subsequent pkg-config and CMake lookups to use FreeRDP master.
ENV PKG_CONFIG_PATH=/opt/freerdp-master/lib/pkgconfig
ENV CMAKE_PREFIX_PATH=/opt/freerdp-master

RUN pkg-config --print-errors --exists \
      freerdp3 \
      freerdp-client3 \
      freerdp-server3 \
      winpr3 \
    && printf 'freerdp3:        %s\n' \
         "$(pkg-config --modversion freerdp3)" \
    && printf 'freerdp-client3: %s\n' \
         "$(pkg-config --modversion freerdp-client3)" \
    && printf 'freerdp-server3: %s\n' \
         "$(pkg-config --modversion freerdp-server3)" \
    && printf 'winpr3:          %s\n' \
         "$(pkg-config --modversion winpr3)"

# -----------------------------------------------------------------------------
# GNOME Remote Desktop main
# -----------------------------------------------------------------------------

WORKDIR /build

RUN git clone \
      --branch main \
      --depth 1 \
      https://gitlab.gnome.org/GNOME/gnome-remote-desktop.git \
      gnome-remote-desktop

WORKDIR /build/gnome-remote-desktop

RUN test "$(git branch --show-current)" = 'main' \
    && git log -1 --oneline --decorate \
    && git rev-parse HEAD > /build/gnome-remote-desktop-commit.txt

RUN meson setup build \
      --prefix=/usr \
      --libexecdir=libexec \
      --buildtype=debugoptimized \
      -Dvnc=false \
      -Dtests=false \
      -Dc_link_args=-Wl,-rpath,/opt/freerdp-master/lib \
    && meson compile -C build

# Verify Meson selected the custom FreeRDP build and the daemon has the
# expected runtime search path.
RUN grep -iE 'freerdp|winpr' build/meson-logs/meson-log.txt \
    && readelf -d build/src/gnome-remote-desktop-daemon \
         | grep -E 'RPATH|RUNPATH' \
    && ldd build/src/gnome-remote-desktop-daemon \
         | grep -Ei 'freerdp|winpr' \
         | tee /build/gnome-remote-desktop-linked-libraries.txt \
    && ! grep -q '/usr/lib/.*/libfreerdp' \
         /build/gnome-remote-desktop-linked-libraries.txt \
    && ! grep -q '/usr/lib/.*/libwinpr' \
         /build/gnome-remote-desktop-linked-libraries.txt

# -----------------------------------------------------------------------------
# Package staging
# -----------------------------------------------------------------------------

RUN DESTDIR=/package meson install -C build \
    && mkdir -p \
         /package/opt \
         /package/usr/share/doc/gnome-remote-desktop-freerdp-master \
    && cp -a \
         /opt/freerdp-master \
         /package/opt/ \
    && cp \
         /build/freerdp-build-info.txt \
         /package/usr/share/doc/gnome-remote-desktop-freerdp-master/build-info.txt \
    && printf 'GNOME Remote Desktop commit: %s\n' \
         "$(cat /build/gnome-remote-desktop-commit.txt)" \
         >> /package/usr/share/doc/gnome-remote-desktop-freerdp-master/build-info.txt

# Create a minimal source control file required by dpkg-shlibdeps.
RUN mkdir -p debian /package/DEBIAN /out \
    && printf '%s\n' \
         'Source: gnome-remote-desktop-freerdp-master' \
         'Section: gnome' \
         'Priority: optional' \
         'Maintainer: Local Build <root@localhost>' \
         'Standards-Version: 4.6.2' \
         '' \
         'Package: gnome-remote-desktop-freerdp-master' \
         'Architecture: any' \
         'Description: GNOME Remote Desktop with FreeRDP master' \
         > debian/control

# Calculate dependencies for GNOME Remote Desktop and every bundled FreeRDP
# ELF object. Missing dependency metadata for the bundled /opt libraries is
# expected and ignored; their external system-library dependencies are still
# collected.
RUN mapfile -d '' CANDIDATES < <( \
       find \
         /package/usr/bin \
         /package/usr/libexec \
         /package/opt/freerdp-master \
         -type f \
         -print0 \
     ) \
    && ELF_ARGS=() \
    && for candidate in "${CANDIDATES[@]}"; do \
         if file -b "${candidate}" | grep -q '^ELF '; then \
           ELF_ARGS+=("-e${candidate}"); \
         fi; \
       done \
    && test "${#ELF_ARGS[@]}" -gt 0 \
    && SHLIBS_DEPENDS="$( \
         dpkg-shlibdeps \
           --ignore-missing-info \
           -l/opt/freerdp-master/lib \
           -O \
           "${ELF_ARGS[@]}" \
         | sed -n 's/^shlibs:Depends=//p' \
       )" \
    && test -n "${SHLIBS_DEPENDS}" \
    && ARCHITECTURE="$(dpkg --print-architecture)" \
    && GRD_COMMIT="$(git -C /build/gnome-remote-desktop rev-parse --short=12 HEAD)" \
    && FREERDP_COMMIT="$(git -C /build/freerdp rev-parse --short=12 HEAD)" \
    && printf '%s\n' \
         'Package: gnome-remote-desktop-freerdp-master' \
         "Version: 0~git${GRD_COMMIT}+freerdp.git${FREERDP_COMMIT}" \
         'Section: gnome' \
         'Priority: optional' \
         "Architecture: ${ARCHITECTURE}" \
         'Provides: gnome-remote-desktop' \
         'Conflicts: gnome-remote-desktop' \
         'Replaces: gnome-remote-desktop' \
         "Depends: ${SHLIBS_DEPENDS}" \
         'Maintainer: Local Build <root@localhost>' \
         'Description: GNOME Remote Desktop main with FreeRDP master' \
         ' GNOME Remote Desktop built from the main branch and linked to a bundled' \
         ' snapshot of the FreeRDP master branch under /opt/freerdp-master.' \
         > /package/DEBIAN/control

RUN printf '%s\n' \
      '#!/bin/sh' \
      'set -e' \
      'systemd-sysusers 2>/dev/null || true' \
      'systemd-tmpfiles --create 2>/dev/null || true' \
      'glib-compile-schemas /usr/share/glib-2.0/schemas 2>/dev/null || true' \
      'systemctl daemon-reload 2>/dev/null || true' \
      'exit 0' \
      > /package/DEBIAN/postinst \
    && chmod 0755 /package/DEBIAN/postinst

RUN dpkg-deb \
      --root-owner-group \
      --build /package \
      /out/gnome-remote-desktop_main_freerdp-master.deb

# Final checks against the staged package contents.
RUN LD_LIBRARY_PATH=/package/opt/freerdp-master/lib \
      ldd /package/usr/libexec/gnome-remote-desktop-daemon \
        | grep -Ei 'freerdp|winpr|not found' \
    && dpkg-deb --info \
         /out/gnome-remote-desktop_main_freerdp-master.deb \
    && dpkg-deb --contents \
         /out/gnome-remote-desktop_main_freerdp-master.deb \
         | grep -E 'gnome-remote-desktop-daemon|/opt/freerdp-master/lib/lib(freerdp|winpr)'

# Export only the finished package with Docker BuildKit.
FROM scratch AS artifact

COPY --from=builder \
  /out/gnome-remote-desktop_main_freerdp-master.deb \
  /

