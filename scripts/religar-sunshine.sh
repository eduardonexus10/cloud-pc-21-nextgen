#!/bin/bash
# religar-sunshine.sh — Sobe o Sunshine na tela :21 SOMENTE se nao estiver rodando (setsid)
set -u

if pgrep -x sunshine >/dev/null 2>&1; then
  echo "JA_ESTA_RODANDO (PID: $(pgrep -x sunshine | tr '\n' ' '))"
  exit 0
fi

unset XSHIM_DEBUG
[ "$(id -u)" -eq 0 ] && { mkdir -p /dev/input && chmod 1777 /dev/input; } || true
[ -x /usr/bin/sunshine ] && setcap -r /usr/bin/sunshine 2>/dev/null || true
[ -x /usr/local/bin/garantir-audio-e-controle.sh ] && /usr/local/bin/garantir-audio-e-controle.sh >/dev/null 2>&1 || true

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

sleep 6
pgrep -a -x sunshine || echo "ERRO: SUNSHINE NAO SUBIU"
tail -n 10 /home/user/sunshine.log 2>/dev/null || true
