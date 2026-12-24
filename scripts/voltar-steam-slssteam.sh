#!/bin/bash
# voltar-steam-slssteam.sh — Fecha jogo/Steam limpa e retorna para SLSsteam + Lumen/LuaTools
export DISPLAY=:21
export XDG_RUNTIME_DIR=/run/user/1001
export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket"

if pgrep -f 'Game/eldenring\.exe' >/dev/null 2>&1; then
  pkill -TERM -f 'Game/eldenring\.exe' 2>/dev/null || true
  for _ in $(seq 1 5); do
    pgrep -f 'Game/eldenring\.exe' >/dev/null 2>&1 || break
    sleep 1
  done
fi

timeout 5 /home/user/.steam/debian-installation/steam.sh -shutdown >/dev/null 2>&1 || true
sleep 2
pkill -x steam 2>/dev/null || true
pkill -x steamwebhelper 2>/dev/null || true
sleep 1
rm -f /home/user/.steam/steam.pid /home/user/.steam/steam.pipe /home/user/.steam/starting

if ! pgrep -u "$(id -u)" -x lumen >/dev/null 2>&1 && [ -x /home/user/.local/share/Lumen/lumen ]; then
  env -u LD_AUDIT -u LD_PRELOAD -u LD_LIBRARY_PATH \
    LUMEN_BACKEND_DIR="/home/user/.local/share/Lumen/luatools/backend" \
    LUMEN_LUA_DIR="/home/user/.local/share/Lumen/lua" \
    setsid /home/user/.local/share/Lumen/lumen >/home/user/lumen.log 2>&1 </dev/null &
  sleep 1
fi

nohup /home/user/launch-steam-21.sh > /home/user/steam.log 2>&1 </dev/null &
command -v notify-send >/dev/null 2>&1 && notify-send "Steam SLSsteam + LuaTools" "Voltando para a Steam com SLSsteam + Lumen/LuaTools..." 2>/dev/null || true
