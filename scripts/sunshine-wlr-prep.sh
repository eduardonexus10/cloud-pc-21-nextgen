#!/bin/bash
# sunshine-wlr-prep.sh — Ajusta resolucao/refresh dinamicamente no labwc via wlr-randr
set -u
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/1001}"
export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"

OUT="$(wlr-randr 2>/dev/null | awk 'NR==1{print $1}' || true)"
[ -n "$OUT" ] || exit 0

if [ "${1:-}" = "toggle" ]; then
  CUR="$(wlr-randr 2>/dev/null | awk '/current/{print $1}' | head -n1 || true)"
  if [ "$CUR" = "3840x2160" ]; then
    TARGET="1920x1080@60Hz"
  else
    TARGET="3840x2160@60Hz"
  fi
else
  W="${SUNSHINE_CLIENT_WIDTH:-3840}"
  H="${SUNSHINE_CLIENT_HEIGHT:-2160}"
  FPS="${SUNSHINE_CLIENT_FPS:-60}"
  TARGET="${W}x${H}@${FPS}Hz"
fi

wlr-randr --output "$OUT" --custom-mode "$TARGET" >/dev/null 2>&1 || true
