#!/bin/bash
# start-labwc-wayland.sh — Sobe compositor Wayland headless labwc na GPU NVIDIA (Zero-Copy DMA-BUF)
set -euo pipefail

MODE="4k"
if [ -f /etc/X11/res-21.conf ]; then
  # shellcheck disable=SC1091
  . /etc/X11/res-21.conf || true
fi

if [ "$MODE" = "4k" ]; then
  INIT_RES="3840x2160@60Hz"
else
  INIT_RES="1920x1080@60Hz"
fi

# Determinar /dev/dri/cardX da GPU NVIDIA (CUDA 0)
CARD_DEV="/dev/dri/card0"
RAW_PCI="$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader 2>/dev/null | head -n1 | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]' || true)"
if [ -n "$RAW_PCI" ] && [ -d "/sys/bus/pci/devices/${RAW_PCI}/drm" ]; then
  FOUND_CARD="$(ls "/sys/bus/pci/devices/${RAW_PCI}/drm" 2>/dev/null | grep -E '^card[0-9]+$' | head -n1 || true)"
  [ -n "$FOUND_CARD" ] && CARD_DEV="/dev/dri/${FOUND_CARD}"
fi
RENDER_DEV="$(ls /dev/dri/renderD* 2>/dev/null | head -n1 || echo /dev/dri/renderD128)"
if [ -n "$RAW_PCI" ] && [ -d "/sys/bus/pci/devices/${RAW_PCI}/drm" ]; then
  FOUND_REND="$(ls "/sys/bus/pci/devices/${RAW_PCI}/drm" 2>/dev/null | grep -E '^renderD[0-9]+$' | head -n1 || true)"
  [ -n "$FOUND_REND" ] && RENDER_DEV="/dev/dri/${FOUND_REND}"
fi

# Permissoes para abrir DRM/GBM como usuario 'user' sem CAP_SYS_ADMIN
chmod 666 "$CARD_DEV" "$RENDER_DEV" 2>/dev/null || true
RENDER_GID="$(stat -c '%g' "$RENDER_DEV" 2>/dev/null || true)"
[ -n "$RENDER_GID" ] && [ "$RENDER_GID" != "0" ] && usermod -aG "$RENDER_GID" user 2>/dev/null || true

mkdir -p /run/user/1001/dbus /home/user/.config/labwc /home/user/.config/waybar
chown -R user:root /run/user/1001 /home/user/.config/labwc /home/user/.config/waybar
chmod 0700 /run/user/1001
rm -f /run/user/1001/wayland-0 /run/user/1001/wayland-0.lock

# Background watcher: seta resolucao inicial e cria ponte XWayland :21 -> :0 assim que socket subir
(
  for _ in $(seq 1 30); do
    [ -S /run/user/1001/wayland-0 ] && break
    sleep 0.5
  done
  if [ -S /run/user/1001/wayland-0 ]; then
    OUT="$(runuser -u user -- env XDG_RUNTIME_DIR=/run/user/1001 WAYLAND_DISPLAY=wayland-0 wlr-randr 2>/dev/null | awk 'NR==1{print $1}' || true)"
    [ -n "$OUT" ] && runuser -u user -- env XDG_RUNTIME_DIR=/run/user/1001 WAYLAND_DISPLAY=wayland-0 wlr-randr --output "$OUT" --custom-mode "$INIT_RES" >/dev/null 2>&1 || true
  fi
  for _ in $(seq 1 20); do
    if [ -S /tmp/.X11-unix/X0 ] && ! pgrep -f 'Xorg :21' >/dev/null 2>&1; then
      ln -sfn /tmp/.X11-unix/X0 /tmp/.X11-unix/X21 2>/dev/null || true
      command -v xhost >/dev/null 2>&1 && runuser -u user -- env DISPLAY=:0 XAUTHORITY=/dev/null xhost +local: >/dev/null 2>&1 || true
      break
    fi
    sleep 0.5
  done
) &

cd /home/user 2>/dev/null || true

# Encerrar daemons orfaos da sessao Wayland anterior para evitar waybar/guard duplicados apos restart
pkill -u user -f 'waybar-fullscreen-guard.py' 2>/dev/null || true
pkill -u user -f 'win11-desktop-wayland.py' 2>/dev/null || true
pkill -u user -x waybar swaybg 2>/dev/null || true
sleep 0.3

# Ladder Rule: prefere stack Explicit Sync nativo labwc 0.9+/wlroots 0.19+ em /opt/wayland-es (sem barreira glFinish);
# se ausente ou versao < 0.9, faz fallback seguro para /usr/bin/labwc + wlroots_glfinish_shim.so.
LABWC_BIN="/usr/bin/labwc"
LABWC_PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/home/user/.local/bin"
WLR_GLFINISH_PRELOAD=""
if [ -x /opt/wayland-es/bin/labwc ] && [ -x /opt/wayland-es/bin/Xwayland ] && \
   /opt/wayland-es/bin/labwc --version 2>&1 | grep -qE 'labwc (0\.9\.|0\.2[0-9]\.|[1-9]\.)'; then
  LABWC_BIN="/opt/wayland-es/bin/labwc"
  LABWC_PATH="/opt/wayland-es/bin:${LABWC_PATH}"
  printf 'EXPLICIT_SYNC=native labwc=%s\n' "$("$LABWC_BIN" --version 2>&1 | head -n1)" > /tmp/labwc-es.log
else
  if [ -f /usr/local/lib/wlroots_glfinish_shim.so ]; then
    WLR_GLFINISH_PRELOAD="/usr/local/lib/wlroots_glfinish_shim.so"
  fi
  printf 'EXPLICIT_SYNC=shim_fallback preload=%s\n' "${WLR_GLFINISH_PRELOAD:-none}" > /tmp/labwc-es.log
fi
chmod 0666 /tmp/labwc-es.log 2>/dev/null || true

exec runuser -u user -- env -i \
  HOME=/home/user \
  USER=user \
  LOGNAME=user \
  PATH="$LABWC_PATH" \
  LANG=pt_BR.UTF-8 \
  LANGUAGE=pt_BR:pt:en \
  XDG_RUNTIME_DIR=/run/user/1001 \
  XDG_SESSION_TYPE=wayland \
  XDG_CURRENT_DESKTOP=labwc:wlroots \
  PULSE_SERVER=unix:/run/user/1001/pulse/native \
  DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/dbus/session_bus_socket \
  WLR_BACKENDS=headless \
  WLR_RENDERER=gles2 \
  WLR_LIBINPUT_NO_DEVICES=1 \
  LIBSEAT_BACKEND=noop \
  WLR_DRM_DEVICES="$CARD_DEV" \
  WLR_RENDER_DRM_DEVICE="$RENDER_DEV" \
  GBM_BACKEND=nvidia-drm \
  __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/10_nvidia.json \
  __GL_THREADED_OPTIMIZATIONS=0 \
  XKB_DEFAULT_LAYOUT=br \
  XCURSOR_THEME=Fluent-dark-cursors \
  XCURSOR_SIZE=56 \
  GTK_THEME=Fluent-round-Dark \
  GDK_SCALE=2 \
  GDK_DPI_SCALE=1.25 \
  QT_SCALE_FACTOR=2.5 \
  ${WLR_GLFINISH_PRELOAD:+LD_PRELOAD=$WLR_GLFINISH_PRELOAD} \
  "$LABWC_BIN"
