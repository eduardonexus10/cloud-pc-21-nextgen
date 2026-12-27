#!/bin/bash
# build-wayland-explicit-sync.sh — Compila stack Wayland Explicit Sync 100% nativo em /opt/wayland-es
# wayland 1.23.1 + pixman 0.43.4 + libdisplay-info 0.2.0 + xorgproto 2024.1 + Xwayland 24.1.6 + wlroots 0.19.0 + labwc 0.9.2
# Isolado em /opt/wayland-es para nao quebrar pacotes do sistema Ubuntu 24.04.
set -euo pipefail

PREFIX="/opt/wayland-es"
BUILD_ROOT="/tmp/es-build"
JOBS="$(nproc 2>/dev/null || echo 4)"
export DEBIAN_FRONTEND=noninteractive

mkdir -p "$PREFIX" "$BUILD_ROOT"
trap 'rm -rf "$BUILD_ROOT"' EXIT

echo "=== [1/8] Dependencias APT para Explicit Sync ==="
printf 'Acquire::ForceIPv4 "true";\nAcquire::http::Timeout "20";\nAcquire::https::Timeout "20";\nAcquire::Retries "3";\n' > /etc/apt/apt.conf.d/99-es-ipv4
if ! command -v meson >/dev/null 2>&1 || ! [ -f /usr/include/xkbcommon/xkbcommon.h ] || ! [ -f /usr/include/libdrm/drm.h ] || ! [ -f /usr/include/gcrypt.h ] || ! pkg-config --exists dri 2>/dev/null; then
  apt-get update -qq
  PKGS=(
    meson ninja-build pkg-config cmake flex bison python3-mako curl tar xz-utils
    libpixman-1-dev libexpat1-dev libffi-dev libxml2-dev libdrm-dev wayland-protocols
    libgbm-dev libegl-dev libgles2-mesa-dev mesa-common-dev libvulkan-dev glslang-tools
    libinput-dev libseat-dev libxkbcommon-dev liblcms2-dev libliftoff-dev
    libpango1.0-dev libcairo2-dev librsvg2-dev
    libxcb-icccm4-dev libxcb-res0-dev libxcb-ewmh-dev libxcb-composite0-dev
    libxcb-render-util0-dev libxcb-xinput-dev libxcb-dri3-dev libxcb-present-dev
    libxcb-xfixes0-dev libxcb-shape0-dev libxcb-randr0-dev libxcb-xkb-dev
    libxcb-glx0-dev libxcb-shm0-dev libxcb-sync-dev libx11-xcb-dev
    libxrender-dev libxfixes-dev libxext-dev libxshmfence-dev x11proto-dev
    libfontenc-dev libxcvt-dev libepoxy-dev libxfont-dev libtirpc-dev xtrans-dev
    libgcrypt20-dev libxau-dev libxdmcp-dev libxkbfile-dev libgl-dev libpciaccess-dev hwdata
  )
  if apt-cache show vulkan-utility-libraries-dev >/dev/null 2>&1; then
    PKGS+=(vulkan-utility-libraries-dev)
  fi
  apt-get install -y --no-install-recommends \
    -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
    "${PKGS[@]}"
else
  echo "  Dependencias APT ja presentes."
fi

export PATH="${PREFIX}/bin:${PATH}"
export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig:${PREFIX}/share/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/share/pkgconfig"
export LD_LIBRARY_PATH="${PREFIX}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LDFLAGS="-Wl,-rpath,${PREFIX}/lib"
export CFLAGS="-O2"

fetch_extract() {
  local name="$1"; shift
  local ok=0
  rm -rf "${BUILD_ROOT}/${name}" "${BUILD_ROOT}/${name}.tar.gz"
  for url in "$@"; do
    echo "  -> Baixando ${name} (${url})..."
    if curl -fsSL --retry 3 --retry-delay 4 --retry-all-errors "$url" -o "${BUILD_ROOT}/${name}.tar.gz"; then
      ok=1
      break
    fi
  done
  test "$ok" -eq 1
  mkdir -p "${BUILD_ROOT}/${name}"
  tar -xzf "${BUILD_ROOT}/${name}.tar.gz" -C "${BUILD_ROOT}/${name}" --strip-components=1
  rm -f "${BUILD_ROOT}/${name}.tar.gz"
}

echo "=== [2/8] wayland 1.23.1 ==="
if pkg-config --atleast-version=1.23.1 wayland-server 2>/dev/null; then
  echo "  Ja instalado: wayland-server $(pkg-config --modversion wayland-server)"
else
  fetch_extract wayland "https://gitlab.freedesktop.org/wayland/wayland/-/archive/1.23.1/wayland-1.23.1.tar.gz"
  meson setup "${BUILD_ROOT}/wayland/build" "${BUILD_ROOT}/wayland" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release \
    -Ddocumentation=false -Dtests=false -Ddtd_validation=false
  ninja -C "${BUILD_ROOT}/wayland/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/wayland/build" install
fi

echo "=== [3/8] pixman 0.43.4 (exigido por wlroots 0.19.0 >= 0.43.0) ==="
if pkg-config --atleast-version=0.43.0 pixman-1 2>/dev/null; then
  echo "  Ja instalado: pixman-1 $(pkg-config --modversion pixman-1)"
else
  fetch_extract pixman "https://gitlab.freedesktop.org/pixman/pixman/-/archive/pixman-0.43.4/pixman-pixman-0.43.4.tar.gz"
  meson setup "${BUILD_ROOT}/pixman/build" "${BUILD_ROOT}/pixman" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release \
    -Dtests=disabled -Ddemos=disabled
  ninja -C "${BUILD_ROOT}/pixman/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/pixman/build" install
fi

echo "=== [4/8] libdisplay-info 0.2.0 ==="
if pkg-config --atleast-version=0.2.0 libdisplay-info 2>/dev/null; then
  echo "  Ja instalado: libdisplay-info $(pkg-config --modversion libdisplay-info)"
else
  fetch_extract libdisplay-info "https://gitlab.freedesktop.org/emersion/libdisplay-info/-/archive/0.2.0/libdisplay-info-0.2.0.tar.gz"
  meson setup "${BUILD_ROOT}/libdisplay-info/build" "${BUILD_ROOT}/libdisplay-info" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release
  ninja -C "${BUILD_ROOT}/libdisplay-info/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/libdisplay-info/build" install
fi

echo "=== [5/8] xorgproto 2024.1 (presentproto >= 1.4, dri3proto >= 1.4) ==="
if pkg-config --atleast-version=1.4 presentproto 2>/dev/null && pkg-config --atleast-version=1.4 dri3proto 2>/dev/null; then
  echo "  Ja instalado: presentproto $(pkg-config --modversion presentproto), dri3proto $(pkg-config --modversion dri3proto)"
else
  fetch_extract xorgproto "https://gitlab.freedesktop.org/xorg/proto/xorgproto/-/archive/xorgproto-2024.1/xorgproto-xorgproto-2024.1.tar.gz"
  meson setup "${BUILD_ROOT}/xorgproto/build" "${BUILD_ROOT}/xorgproto" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release
  ninja -C "${BUILD_ROOT}/xorgproto/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/xorgproto/build" install
fi

echo "=== [6/8] Xwayland 24.1.6 (Explicit Sync) ==="
if [ -x "${PREFIX}/bin/Xwayland" ]; then
  echo "  Ja instalado: ${PREFIX}/bin/Xwayland"
else
  fetch_extract xwayland "https://gitlab.freedesktop.org/xorg/xserver/-/archive/xwayland-24.1.6/xserver-xwayland-24.1.6.tar.gz"
  meson setup "${BUILD_ROOT}/xwayland/build" "${BUILD_ROOT}/xwayland" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release \
    -Dxvfb=false -Dglamor=true -Ddri3=true -Dxselinux=false -Ddocs=false -Ddevel-docs=false \
    -Dipv6=true -Dsecure-rpc=false -Dxwayland_ei=false \
    -Dsha1=libgcrypt -Dxkb_dir=/usr/share/X11/xkb -Dxkb_bin_dir=/usr/bin -Dxkb_output_dir=/var/lib/xkb
  ninja -C "${BUILD_ROOT}/xwayland/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/xwayland/build" install
fi

echo "=== [7/8] wlroots 0.19.0 (Explicit Sync nativo wlr_scene + headless + gles2/vulkan) ==="
if pkg-config --atleast-version=0.19.0 wlroots-0.19 2>/dev/null; then
  echo "  Ja instalado: wlroots-0.19 $(pkg-config --modversion wlroots-0.19)"
else
  fetch_extract wlroots \
    "https://gitlab.freedesktop.org/wlroots/wlroots/-/releases/0.19.0/downloads/wlroots-0.19.0.tar.gz" \
    "https://github.com/swaywm/wlroots/archive/refs/tags/0.19.0.tar.gz" \
    "https://gitlab.freedesktop.org/wlroots/wlroots/-/archive/0.19.0/wlroots-0.19.0.tar.gz"
  WLR_RENDERERS="gles2"
  if pkg-config --exists vulkan 2>/dev/null && [ -f /usr/include/vulkan/utility/vk_format_utils.h ]; then
    WLR_RENDERERS="gles2,vulkan"
  fi
  meson setup "${BUILD_ROOT}/wlroots/build" "${BUILD_ROOT}/wlroots" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release -Dc_std=c11 \
    -Dexamples=false -Dbackends=drm,libinput -Drenderers="${WLR_RENDERERS}" \
    -Dallocators=gbm -Dsession=enabled -Dxwayland=enabled
  ninja -C "${BUILD_ROOT}/wlroots/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/wlroots/build" install
fi

echo "=== [8/8] labwc 0.9.2 (fallback 0.9.3 / 0.9.1) ==="
LABWC_VER="installed"
if [ -x "${PREFIX}/bin/labwc" ] && "${PREFIX}/bin/labwc" --version 2>&1 | grep -qE '0\.9\.'; then
  LABWC_VER="$("${PREFIX}/bin/labwc" --version 2>&1 | head -n1)"
  echo "  Ja instalado: ${LABWC_VER}"
else
  LABWC_OK=0
  for ver in 0.9.2 0.9.3 0.9.1; do
    if curl -fsSI --max-time 8 "https://github.com/labwc/labwc/archive/refs/tags/${ver}.tar.gz" >/dev/null 2>&1; then
      fetch_extract labwc "https://github.com/labwc/labwc/archive/refs/tags/${ver}.tar.gz"
      LABWC_VER="$ver"
      LABWC_OK=1
      break
    fi
  done
  test "$LABWC_OK" -eq 1
  meson setup "${BUILD_ROOT}/labwc/build" "${BUILD_ROOT}/labwc" \
    --prefix="$PREFIX" --libdir=lib --buildtype=release \
    -Dman-pages=disabled -Dnls=disabled -Dxwayland=enabled -Dicon=disabled
  ninja -C "${BUILD_ROOT}/labwc/build" -j"$JOBS"
  ninja -C "${BUILD_ROOT}/labwc/build" install
fi

echo "=== VALIDACAO ==="
"${PREFIX}/bin/labwc" --version
"${PREFIX}/bin/Xwayland" -version 2>&1 | head -n 3
ldd "${PREFIX}/bin/labwc" | grep "${PREFIX}/lib/libwlroots-0.19"
echo "EXPLICIT_SYNC_BUILD_OK labwc=${LABWC_VER} xwayland=24.1.6 wlroots=0.19.0 pixman=0.43.4 wayland=1.23.1 xorgproto=2024.1"
