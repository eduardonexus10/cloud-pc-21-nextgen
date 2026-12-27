#!/bin/bash
# cloudpc-autoboot.sh — Auto-boot unificado (:21 + dnsmasq + PipeWire + Audio/Mic/8BitDo + Tailscale + Sunshine)
set -u

mkdir -p /var/lock
exec 9>/var/lock/cloudpc-autoboot.lock
flock -n 9 || exit 0

mkdir -p /var/run /var/log/supervisor /run/user/1001/dbus /tmp/.ICE-unix /dev/input /run/tailscale /var/lib/tailscale /home/user/.config/sunshine /etc/dnsmasq.d
chown root:root /tmp/.ICE-unix
chmod 1777 /tmp/.ICE-unix /dev/input
chown -R user:root /run/user/1001 /home/user/.config/sunshine 2>/dev/null || true

# Remover HOME=/root se existir
sed -i '/^HOME=\/root$/d' /etc/environment 2>/dev/null || true
if [ -f /etc/supervisor/conf.d/dbus-session.conf ]; then
  sed -i 's|HOME=/root|HOME=/home/user|g' /etc/supervisor/conf.d/dbus-session.conf
fi

# DNS cache local (dnsmasq) + rota lua.tools
cat > /etc/dnsmasq.d/local-cache.conf <<'DNSCONF'
listen-address=127.0.0.1
bind-interfaces
port=53
no-resolv
server=9.9.9.9
server=1.1.1.1
server=8.8.8.8
all-servers
cache-size=4096
min-cache-ttl=60
neg-ttl=30
dns-forward-max=1024
filter-AAAA
user=nobody
no-dhcp-interface=lo
DNSCONF

cat > /etc/resolv.conf <<'RESOLV'
nameserver 127.0.0.1
nameserver 1.1.1.1
nameserver 8.8.8.8
options timeout:2 attempts:2
RESOLV

[ -x /usr/local/bin/fix-luatools-hosts.sh ] && /usr/local/bin/fix-luatools-hosts.sh || true

# Desativar 15 servicos ociosos do template + ollama
for svc in caddy coturn guacd instance_portal jupyter kde pyworker selkies syncthing tensorboard tomcat tunnel_manager vgl-desktop-patcher x11vnc x-server ollama; do
  [ -f "/etc/supervisor/conf.d/${svc}.conf" ] && sed -i 's/^autostart=.*/autostart=false/' "/etc/supervisor/conf.d/${svc}.conf"
done

# Corrigir pipewire.sh (template Vast espera X20, mas nosso display e :21)
[ -f /opt/supervisor-scripts/pipewire.sh ] && sed -i 's|socket="/tmp/.X11-unix/X\${DISPLAY#\*:}"|socket="/tmp/.X11-unix/X21"|g' /opt/supervisor-scripts/pipewire.sh || true
for cf in /etc/supervisor/conf.d/pipewire.conf /etc/supervisor/conf.d/pipewire-pulse.conf /etc/supervisor/conf.d/wireplumber.conf; do
  if [ -f "$cf" ] && ! grep -q 'DISPLAY=":21"' "$cf"; then
    sed -i 's|HOME="/home/user",PROC_NAME=|HOME="/home/user",DISPLAY=":21",XDG_RUNTIME_DIR="/run/user/1001",PROC_NAME=|g' "$cf"
  fi
done

SUP_BIN="$(command -v supervisord || echo /usr/local/bin/supervisord)"
supervisor_alive() {
  [ -S /var/run/supervisor.sock ] && supervisorctl pid >/dev/null 2>&1
}
if ! supervisor_alive; then
  if pgrep -f '/supervisord([[:space:]]|$)' >/dev/null 2>&1; then
    for _ in $(seq 1 8); do
      supervisor_alive && break
      sleep 1
    done
  fi
  if ! supervisor_alive; then
    pkill -TERM -f '/supervisord([[:space:]]|$)' 2>/dev/null || true
    for _ in $(seq 1 12); do
      pgrep -f '/supervisord([[:space:]]|$)' >/dev/null 2>&1 || break
      sleep 1
    done
    pkill -KILL -f '/supervisord([[:space:]]|$)' 2>/dev/null || true
    sleep 1
    rm -f /var/run/supervisor.sock
    "$SUP_BIN" -c /etc/supervisor/supervisord.conf </dev/null 9>&-
    for _ in $(seq 1 10); do
      supervisor_alive && break
      sleep 1
    done
  fi
fi

for svc in caddy coturn guacd instance_portal jupyter kde pyworker selkies syncthing tensorboard tomcat tunnel_manager vgl-desktop-patcher x11vnc x-server ollama; do
  supervisorctl stop "$svc" >/dev/null 2>&1 || true
done

BACKEND="x11"
[ -f /etc/cloudpc-backend.conf ] && . /etc/cloudpc-backend.conf || true
BACKEND="${CLOUDPC_BACKEND:-$BACKEND}"

supervisorctl reread >/dev/null 2>&1 || true
supervisorctl update >/dev/null 2>&1 || true
if [ "$BACKEND" = "wayland" ]; then
  chmod 666 /dev/dri/card* /dev/dri/renderD* 2>/dev/null || true
  supervisorctl stop x-server-21 xhost-21 xfce-21 xfce-21-watchdog >/dev/null 2>&1 || true
  for svc in cron dbus-system dbus-session dnsmasq tailscaled labwc-21 pipewire pipewire-pulse wireplumber; do
    supervisorctl start "$svc" >/dev/null 2>&1 || true
  done
  for _ in $(seq 1 20); do
    [ -S /run/user/1001/wayland-0 ] && break
    sleep 1
  done
  [ -f /run/user/1001/wayland-session.env ] && . /run/user/1001/wayland-session.env || true
else
  supervisorctl stop labwc-21 >/dev/null 2>&1 || true
  for svc in cron dbus-system dbus-session dnsmasq tailscaled x-server-21 xhost-21 xfce-21 xfce-21-watchdog pipewire pipewire-pulse wireplumber; do
    supervisorctl start "$svc" >/dev/null 2>&1 || true
  done
  # Aguardar Xorg :21
  for _ in $(seq 1 15); do
    DISPLAY=:21 XAUTHORITY=/dev/null xset q >/dev/null 2>&1 && break
    sleep 1
  done
fi
for _ in $(seq 1 15); do
  runuser -u user -- env XDG_RUNTIME_DIR=/run/user/1001 PULSE_SERVER=unix:/run/user/1001/pulse/native pactl info >/dev/null 2>&1 && break
  sleep 1
done

# Blindar Workspace unica 0 no XFCE (apenas backend X11)
if [ "$BACKEND" != "wayland" ]; then
  DISPLAY=:21 XAUTHORITY=/dev/null wmctrl -s 0 2>/dev/null || true
  DISPLAY=:21 XAUTHORITY=/dev/null wmctrl -n 1 2>/dev/null || true
  DISPLAY=:21 xset s off -dpms s noblank 2>/dev/null || true
  runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket" timeout 5 xfconf-query -c xfwm4 -p /general/workspace_count -n -t int -s 1 2>/dev/null || true
  runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket" timeout 5 xfconf-query -c xfwm4 -p /general/scroll_workspaces -n -t bool -s false 2>/dev/null || true
fi

# Audio 480/48000 + Microfone anti-eco + 8BitDo em todos os launchers
[ -x /usr/local/bin/garantir-audio-e-controle.sh ] && /usr/local/bin/garantir-audio-e-controle.sh 9>&- || true

# Tailscale automatico via env (efemero ou reutilizavel) — chave NUNCA gravada em imagem
if [ -n "${TAILSCALE_AUTHKEY:-}" ] && command -v tailscale >/dev/null 2>&1; then
  for _ in $(seq 1 8); do
    [ -S /run/tailscale/tailscaled.sock ] && break
    sleep 1
  done
  tailscale --socket=/run/tailscale/tailscaled.sock up \
    --authkey="${TAILSCALE_AUTHKEY}" \
    --hostname="${TAILSCALE_HOSTNAME:-cloud-pc-21}" >/var/log/tailscale-up.log 2>&1 9>&- || true
fi

# Config padrao do Sunshine caso cofre pessoal ainda nao tenha sido enviado
if [ ! -f /home/user/.config/sunshine/sunshine.conf ]; then
  SUN_CAP="x11"
  [ "$BACKEND" = "wayland" ] && SUN_CAP="wlr"
  cat > /home/user/.config/sunshine/sunshine.conf <<SCONF
encoder = nvenc
capture = ${SUN_CAP}
hevc_mode = 2
av1_mode = 2
nvenc_preset = 4
nvenc_twopass = quarter_res
nvenc_spatial_aq = enabled
nvenc_latency_over_power = enabled
nvenc_vbv_increase = 10
nvenc_split_encode = driver_decides
fec_percentage = 20
ping_timeout = 60000
system_tray = disabled
audio_sink = sink-sunshine-stereo
gamepad = x360
origin_web_ui_allowed = wan
SCONF
  [ "$BACKEND" = "wayland" ] && echo "output_name = HEADLESS-1" >> /home/user/.config/sunshine/sunshine.conf
  chown user:root /home/user/.config/sunshine/sunshine.conf
fi

# Wallpaper gsettings (Cinnamon/GNOME usados pelo nemo-desktop)
if [ -f /home/user/Pictures/Wallpapers/win11-bloom-dark.jpg ] && [ -S /run/user/1001/dbus/session_bus_socket ]; then
  WP_URI='file:///home/user/Pictures/Wallpapers/win11-bloom-dark.jpg'
  runuser -u user -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket" gsettings set org.cinnamon.desktop.background picture-uri "$WP_URI" 2>/dev/null || true
  runuser -u user -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket" gsettings set org.gnome.desktop.background picture-uri "$WP_URI" 2>/dev/null || true
  runuser -u user -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket" gsettings set org.gnome.desktop.background picture-uri-dark "$WP_URI" 2>/dev/null || true
fi

# Subir Sunshine via setsid apenas apos display (Wayland ou Xorg :21) responder
if ! pgrep -x sunshine >/dev/null 2>&1; then
  if { [ "$BACKEND" = "wayland" ] && [ -S /run/user/1001/wayland-0 ]; } || DISPLAY=:21 XAUTHORITY=/dev/null xset q >/dev/null 2>&1; then
    [ -x /home/user/religar-sunshine.sh ] && /home/user/religar-sunshine.sh 9>&- || true
  fi
fi

# Helper: resolve endereco D-Bus valido do xfce4-session
resolve_real_dbus() {
  local addr=""
  addr=$(runuser -u user -- bash -c '
    p=$(pgrep -u user -x xfce4-session | head -n1 || true)
    [ -n "$p" ] && [ -r "/proc/$p/environ" ] && tr "\0" "\n" < "/proc/$p/environ" | sed -n "s/^DBUS_SESSION_BUS_ADDRESS=//p" | head -n1
  ' 2>/dev/null || true)
  if [ -z "$addr" ] && [ -S /run/user/1001/dbus/session_bus_socket ]; then
    addr="unix:path=/run/user/1001/dbus/session_bus_socket"
  fi
  if [[ "$addr" == unix:path=* ]]; then
    local sp="${addr#unix:path=}"
    sp="${sp%%,*}"
    [ -S "$sp" ] || addr=""
  fi
  printf '%s' "$addr"
}

# Garantir xfdesktop apenas se xfce4-session ja estiver ativo e xfdesktop faltar apos 4s
if pgrep -u user -x xfce4-session >/dev/null 2>&1 && DISPLAY=:21 XAUTHORITY=/dev/null xset q >/dev/null 2>&1; then
  for _ in 1 2 3 4; do
    pgrep -u user -x xfdesktop >/dev/null 2>&1 && break
    sleep 1
  done
  if ! pgrep -u user -x xfdesktop >/dev/null 2>&1; then
    REAL_DBUS="$(resolve_real_dbus)"
    if [ -n "$REAL_DBUS" ]; then
      runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" timeout 5 xfconf-query -c xfce4-desktop -p /desktop-icons/style -n -t int -s 2 >/dev/null 2>&1 || true
      runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" timeout 5 xfconf-query -c xfce4-desktop -p /desktop-icons/style -s 2 >/dev/null 2>&1 || true
      nohup runuser -u user -- setsid env \
        HOME=/home/user USER=user LOGNAME=user \
        DISPLAY=:21 XAUTHORITY=/dev/null \
        XDG_RUNTIME_DIR=/run/user/1001 \
        DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" \
        PULSE_SERVER=unix:/run/user/1001/pulse/native \
        LANG=pt_BR.UTF-8 \
        XDG_CURRENT_DESKTOP=XFCE XDG_SESSION_DESKTOP=xfce DESKTOP_SESSION=xfce \
        bash -c 'exec xfdesktop >/home/user/xfdesktop.log 2>&1' </dev/null 9>&- &
    fi
  fi
fi

# Reaplicar audio 200% apos Sunshine, wallpaper Win11 headless, auto-NVNGX e auto-start Steam
sleep 2
[ -x /usr/local/bin/garantir-audio-e-controle.sh ] && /usr/local/bin/garantir-audio-e-controle.sh 9>&- || true

if [ "$BACKEND" != "wayland" ] && [ -f /home/user/Pictures/Wallpapers/win11-bloom-dark.jpg ] && DISPLAY=:21 XAUTHORITY=/dev/null xset q >/dev/null 2>&1; then
  WP="/home/user/Pictures/Wallpapers/win11-bloom-dark.jpg"
  REAL_DBUS="$(resolve_real_dbus)"
  if [ -n "$REAL_DBUS" ]; then
    runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" timeout 5 xfconf-query -c xfce4-desktop -p /backdrop/single-workspace-mode -n -t bool -s true >/dev/null 2>&1 || true
    runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" timeout 5 xfconf-query -c xfce4-desktop -p /backdrop/single-workspace-number -n -t int -s 0 >/dev/null 2>&1 || true
    for m in monitor0 monitorscreen monitordefault monitorHDMI-0 monitorDP-0 monitorDFP-0; do
      runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" timeout 5 xfconf-query -c xfce4-desktop -p "/backdrop/screen0/${m}/workspace0/last-image" -n -t string -s "$WP" >/dev/null 2>&1 || true
      runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" timeout 5 xfconf-query -c xfce4-desktop -p "/backdrop/screen0/${m}/workspace0/image-style" -n -t int -s 5 >/dev/null 2>&1 || true
    done
    timeout 5 runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null DBUS_SESSION_BUS_ADDRESS="$REAL_DBUS" xfdesktop --reload >/dev/null 2>&1 || true
  fi
  runuser -u user -- env DISPLAY=:21 XAUTHORITY=/dev/null feh --no-fehbg --bg-fill "$WP" >/dev/null 2>&1 || true
fi

if [ -x /usr/local/bin/ensure-nvidia-wine-ngx.sh ]; then
  nohup /usr/local/bin/ensure-nvidia-wine-ngx.sh >/var/log/nvngx-setup.log 2>&1 </dev/null 9>&- &
fi

if [ "${SKIP_STEAM_START:-0}" != "1" ] && \
   [ -s /home/user/.steam/debian-installation/local.vdf ] && \
   [ -s /home/user/.steam/debian-installation/config/loginusers.vdf ] && \
   [ -x /home/user/launch-steam-21.sh ] && \
   { { [ "$BACKEND" = "wayland" ] && [ -S /run/user/1001/wayland-0 ]; } || DISPLAY=:21 XAUTHORITY=/dev/null xset q >/dev/null 2>&1; }; then
  if ! pgrep -u user -f '/(steamrt64|ubuntu12_32)/steam([[:space:]]|$)' >/dev/null 2>&1; then
    : > /home/user/steam.log
    chown user:root /home/user/steam.log 2>/dev/null || true
    STEAM_WLD=""
    STEAM_DISP=":21"
    if [ "$BACKEND" = "wayland" ]; then
      STEAM_WLD="wayland-0"
      [ -f /run/user/1001/wayland-session.env ] && . /run/user/1001/wayland-session.env || true
      STEAM_DISP="${DISPLAY:-:0}"
    fi
    nohup runuser -u user -- setsid env \
      HOME=/home/user USER=user LOGNAME=user \
      WAYLAND_DISPLAY="$STEAM_WLD" \
      DISPLAY="$STEAM_DISP" XAUTHORITY=/dev/null \
      XDG_RUNTIME_DIR=/run/user/1001 \
      DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1001/dbus/session_bus_socket \
      PULSE_SERVER=unix:/run/user/1001/pulse/native \
      LANG=pt_BR.UTF-8 \
      /home/user/launch-steam-21.sh >/home/user/steam.log 2>&1 </dev/null 9>&- &
  fi
fi
