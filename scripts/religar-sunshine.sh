#!/bin/bash
# religar-sunshine.sh — Sobe o Sunshine em Wayland Zero-Copy (labwc) ou fallback X11 (:21)
set -u

if pgrep -x sunshine >/dev/null 2>&1; then
  echo "JA_ESTA_RODANDO (PID: $(pgrep -x sunshine | tr '\n' ' '))"
  exit 0
fi

BACKEND="x11"
[ -f /etc/cloudpc-backend.conf ] && . /etc/cloudpc-backend.conf || true
BACKEND="${CLOUDPC_BACKEND:-$BACKEND}"

unset XSHIM_DEBUG
[ "$(id -u)" -eq 0 ] && { mkdir -p /dev/input && chmod 1777 /dev/input; } || true
[ -x /usr/bin/sunshine ] && setcap -r /usr/bin/sunshine 2>/dev/null || true
[ -x /usr/local/bin/garantir-audio-e-controle.sh ] && /usr/local/bin/garantir-audio-e-controle.sh >/dev/null 2>&1 || true

if [ "$BACKEND" = "wayland" ] && [ -S /run/user/1001/wayland-0 ] && [ -f /usr/local/lib/uinput_wlr_shim.so ]; then
  chmod 666 /dev/dri/card* /dev/dri/renderD* 2>/dev/null || true
  PRELOAD_LIST="/usr/local/lib/uinput_wlr_shim.so:/usr/local/lib/nvenc_container_fix.so"
  # SEM DISPLAY no ambiente para garantir window_system_e::WAYLAND e captura DMA-BUF VRAM zero-copy
  runuser -u user -- setsid env -i \
    HOME=/home/user \
    USER=user \
    LOGNAME=user \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=pt_BR.UTF-8 \
    WAYLAND_DISPLAY=wayland-0 \
    XDG_RUNTIME_DIR=/run/user/1001 \
    XDG_SESSION_TYPE=wayland \
    PULSE_SERVER=unix:/run/user/1001/pulse/native \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent \
    DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent \
    PIPEWIRE_LATENCY="480/48000" \
    PULSE_LATENCY_MSEC=30 \
    __GL_THREADED_OPTIMIZATIONS=0 \
    GBM_BACKEND=nvidia-drm \
    __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/10_nvidia.json \
    XKB_DEFAULT_LAYOUT=br \
    LD_PRELOAD="${PRELOAD_LIST}" \
    /usr/bin/sunshine </dev/null >/home/user/sunshine.log 2>&1 &
else
  PRELOAD_LIST="/usr/local/lib/nvenc_container_fix.so"
  if [ -f /usr/local/lib/uinput_xtest_shim.so ]; then
    PRELOAD_LIST="/usr/local/lib/uinput_xtest_shim.so:${PRELOAD_LIST}"
  fi
  runuser -u user -- setsid /usr/bin/env \
    HOME=/home/user \
    USER=user \
    DISPLAY=:21 \
    XDG_RUNTIME_DIR=/run/user/1001 \
    PULSE_SERVER=unix:/run/user/1001/pulse/native \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent \
    DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent \
    PIPEWIRE_LATENCY="480/48000" \
    PULSE_LATENCY_MSEC=30 \
    LD_LIBRARY_PATH="/usr/local/lib/sunshine_libs" \
    LD_PRELOAD="${PRELOAD_LIST}" \
    /usr/bin/sunshine </dev/null >/home/user/sunshine.log 2>&1 &
fi

sleep 6
pgrep -a -x sunshine || echo "ERRO: SUNSHINE NAO SUBIU"
tail -n 10 /home/user/sunshine.log 2>/dev/null || true
