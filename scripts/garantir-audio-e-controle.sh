#!/bin/bash
# garantir-audio-e-controle.sh — Script mestre idempotente (Regra #34 / Bloco 5.13)
# 1) Audio limpo 480/48000, remove surround51/71, cria standby_audio_sink (priority 900)
# 2) Microfone anti-eco mic_bridge_sink (priority 100) + mic_notebook_eduardo + mic-bridge-vm.py
# 3) Controle 8BitDo userspace (MOONLIGHT_GAMEPAD_V2) em todos os launchers de Steam/Proton/Jogos
set -u

USER_NAME="user"
UID_NUM="1001"
RUNTIME_DIR="/run/user/${UID_NUM}"
PULSE_ADDR="unix:${RUNTIME_DIR}/pulse/native"
PW_CONF_DIR="/home/${USER_NAME}/.config/pipewire/pipewire.conf.d"

mkdir -p /dev/input "$PW_CONF_DIR" "$RUNTIME_DIR"
chmod 1777 /dev/input
chown -R "${USER_NAME}:root" "$PW_CONF_DIR" "$RUNTIME_DIR" 2>/dev/null || true

# Sunshine sem file capabilities (permite LD_PRELOAD e LD_LIBRARY_PATH em container)
[ -x /usr/bin/sunshine ] && setcap -r /usr/bin/sunshine 2>/dev/null || true

# Garantir chaves de audio/gamepad/NVENC/backend no sunshine.conf se existir
BACKEND_CFG="x11"
[ -f /etc/cloudpc-backend.conf ] && . /etc/cloudpc-backend.conf || true
BACKEND_CFG="${CLOUDPC_BACKEND:-$BACKEND_CFG}"
SUN_CONF="/home/${USER_NAME}/.config/sunshine/sunshine.conf"
if [ -f "$SUN_CONF" ]; then
  python3 - "$SUN_CONF" "$BACKEND_CFG" <<'PY'
import sys
p, backend = sys.argv[1], sys.argv[2]
lines = open(p).read().splitlines()
kv, order = {}, []
for l in lines:
    s = l.strip()
    if not s or s.startswith("#") or "=" not in s:
        continue
    k, v = [x.strip() for x in s.split("=", 1)]
    if k not in kv:
        order.append(k)
    kv[k] = v
updates = {
    "audio_sink": "sink-sunshine-stereo",
    "gamepad": "x360",
    "fec_percentage": "20",
    "key_repeat_delay": "600",
    "key_repeat_frequency": "20",
    "nvenc_preset": "4",
    "nvenc_spatial_aq": "enabled",
    "nvenc_twopass": "quarter_res",
    "nvenc_latency_over_power": "enabled",
    "nvenc_vbv_increase": "10",
}
if backend == "wayland":
    updates["capture"] = "wlr"
    updates["output_name"] = "HEADLESS-1"
for k, v in updates.items():
    if k not in kv:
        order.append(k)
    kv[k] = v
with open(p, "w") as f:
    for k in order:
        f.write(f"{k} = {kv[k]}\n")
PY
  chown "${USER_NAME}:root" "$SUN_CONF" 2>/dev/null || true
fi

# Configuracao PipeWire quantum dinamico 480 (min 256 / max 1024 contra XRUN em picos de CPU)
cat > "${PW_CONF_DIR}/10-quantum-480.conf" <<'EOF'
context.properties = {
  default.clock.rate = 48000
  default.clock.allowed-rates = [ 48000 ]
  default.clock.quantum = 480
  default.clock.min-quantum = 256
  default.clock.max-quantum = 1024
}
EOF
chown "${USER_NAME}:root" "${PW_CONF_DIR}/10-quantum-480.conf" 2>/dev/null || true

run_pw() {
  runuser -u "$USER_NAME" -- env XDG_RUNTIME_DIR="$RUNTIME_DIR" PULSE_SERVER="$PULSE_ADDR" "$@"
}

if run_pw pactl info >/dev/null 2>&1; then
  run_pw pw-metadata -n settings 0 clock.force-quantum 0 >/dev/null 2>&1 || true

  # Descarrega sinks surround problemáticos
  for mod_id in $(run_pw pactl list short modules | awk '/sink-sunshine-surround(51|71)/ {print $1}'); do
    run_pw pactl unload-module "$mod_id" >/dev/null 2>&1 || true
  done

  # Garante sink-sunshine-stereo (Default Sink 200%)
  if ! run_pw pactl list short sinks | grep -q 'sink-sunshine-stereo'; then
    run_pw pactl load-module module-null-sink sink_name=sink-sunshine-stereo \
      sink_properties=device.description=Sunshine_Stereo rate=48000 channels=2 >/dev/null 2>&1 || true
  fi

  # Garante standby_audio_sink (impede Sunshine de cair em mic_bridge_sink ao desconectar)
  if ! run_pw pactl list short sinks | grep -q 'standby_audio_sink'; then
    run_pw pactl load-module module-null-sink sink_name=standby_audio_sink \
      sink_properties="device.description=Standby_Audio priority.session=900" rate=48000 channels=2 >/dev/null 2>&1 || true
  fi

  # Garante mic_bridge_sink (priority 100) + mic_notebook_eduardo (Default Source)
  if ! run_pw pactl list short sinks | grep -q 'mic_bridge_sink'; then
    run_pw pactl load-module module-null-sink sink_name=mic_bridge_sink \
      sink_properties="device.description=Mic_Bridge_Sink priority.session=100" rate=48000 channels=1 >/dev/null 2>&1 || true
  fi
  if ! run_pw pactl list short sources | grep -q 'mic_notebook_eduardo'; then
    run_pw pactl load-module module-remap-source source_name=mic_notebook_eduardo \
      master=mic_bridge_sink.monitor source_properties=device.description=Mic_Notebook_Eduardo \
      rate=48000 channels=1 >/dev/null 2>&1 || true
  fi

  run_pw pactl set-default-sink sink-sunshine-stereo >/dev/null 2>&1 || true
  run_pw pactl set-sink-mute sink-sunshine-stereo 0 >/dev/null 2>&1 || true
  run_pw pactl set-sink-volume sink-sunshine-stereo 200% >/dev/null 2>&1 || true
  run_pw pactl set-sink-mute mic_bridge_sink 0 >/dev/null 2>&1 || true
  run_pw pactl set-sink-volume mic_bridge_sink 100% >/dev/null 2>&1 || true
  run_pw pactl set-default-source mic_notebook_eduardo >/dev/null 2>&1 || true
  run_pw pactl set-source-mute mic_notebook_eduardo 0 >/dev/null 2>&1 || true
  run_pw pactl set-source-volume mic_notebook_eduardo 100% >/dev/null 2>&1 || true
fi

# Sobe mic-bridge-vm.py se processo nao existir ou porta 47995 nao estiver ouvindo
if [ -x /usr/local/bin/mic-bridge-vm.py ]; then
  if ! pgrep -f '/usr/local/bin/mic-bridge-vm.py' >/dev/null 2>&1 || ! ss -tln 2>/dev/null | grep -q ':47995 '; then
    pkill -f '/usr/local/bin/mic-bridge-vm.py' 2>/dev/null || true
    sleep 0.3
    runuser -u "$USER_NAME" -- setsid env XDG_RUNTIME_DIR="$RUNTIME_DIR" PULSE_SERVER="$PULSE_ADDR" \
      /usr/bin/python3 /usr/local/bin/mic-bridge-vm.py >/tmp/mic-bridge-vm.log 2>&1 </dev/null &
  fi
fi

# Injeta bloco idempotente MOONLIGHT_GAMEPAD_V2 em todos os launchers de Steam/Proton/jogos
MARKER_START="# >>> MOONLIGHT_GAMEPAD_V2 >>>"
MARKER_END="# <<< MOONLIGHT_GAMEPAD_V2 <<<"
read -r -d '' GP_BLOCK <<'BLOCK' || true
# >>> MOONLIGHT_GAMEPAD_V2 >>>
export SDL_JOYSTICK_DISABLE_UDEV=1
export SDL_HIDAPI_JOYSTICK_DISABLE_UDEV=1
export PROTON_PREFER_SDL=1
export PROTON_USE_SDL=1
export PROTON_DISABLE_HIDRAW=1
export PROTON_ENABLE_HIDRAW=0
export PROTON_NO_STEAMINPUT=1
unset SDL_GAMECONTROLLER_IGNORE_DEVICES SDL_GAMECONTROLLER_IGNORE_DEVICES_EXCEPT SteamVirtualGamepadInfo SteamVirtualGamepadInfo_Proton SDL_GAMECONTROLLER_ALLOW_STEAM_VIRTUAL_GAMEPAD
if [ -f /usr/local/lib/virtual_gamepad_evdev.so ]; then
    case ":${LD_PRELOAD:-}:" in
        *:/usr/local/lib/virtual_gamepad_evdev.so:*) ;;
        *) export LD_PRELOAD="/usr/local/lib/virtual_gamepad_evdev.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
    esac
    if [ -n "${WINE_LD_PRELOAD:-}" ]; then
        case ":${WINE_LD_PRELOAD}:" in
            *:/usr/local/lib/virtual_gamepad_evdev.so:*) ;;
            *) export WINE_LD_PRELOAD="/usr/local/lib/virtual_gamepad_evdev.so:${WINE_LD_PRELOAD}" ;;
        esac
    fi
fi
# <<< MOONLIGHT_GAMEPAD_V2 <<<
BLOCK

inject_gp_block() {
  local f="$1"
  [ -f "$f" ] || return 0
  grep -q "$MARKER_START" "$f" 2>/dev/null && return 0
  head -n1 "$f" | grep -q '^#!' || return 0
  local tmp
  tmp="$(mktemp)"
  {
    head -n1 "$f"
    printf '\n%s\n\n' "$GP_BLOCK"
    tail -n +2 "$f"
  } > "$tmp"
  cat "$tmp" > "$f"
  rm -f "$tmp"
  chmod +x "$f" 2>/dev/null || true
}

for target in \
  /home/user/launch-steam*.sh \
  /home/user/jogar-*.sh \
  /home/user/.local/share/steamrt-bypass/_v2-entry-point \
  /usr/local/bin/steam-*-wrap \
  /home/user/.steam/debian-installation/steamapps/common/SteamLinuxRuntime*/_v2-entry-point
do
  [ -f "$target" ] && inject_gp_block "$target"
done

exit 0
