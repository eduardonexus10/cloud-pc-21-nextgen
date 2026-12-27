#!/bin/bash
# sunshine-watchdog.sh — Cron 1/min; garante Sunshine, mic-bridge-vm (:47995), mic unmuted e remocao de surround51/71
# Respeita parada manual (/tmp/sunshine-manual-stop) e NAO reinicia labwc/Sunshine sem necessidade.

# 1. Auto-cura leve do modo voz / audio PipeWire (sem interromper Sunshine)
RUNTIME_DIR="/run/user/1001"
PULSE_ADDR="unix:${RUNTIME_DIR}/pulse/native"
run_pw() {
  runuser -u user -- env XDG_RUNTIME_DIR="$RUNTIME_DIR" PULSE_SERVER="$PULSE_ADDR" "$@"
}

if run_pw pactl info >/dev/null 2>&1; then
  for mod_id in $(run_pw pactl list short modules 2>/dev/null | awk '/sink-sunshine-surround(51|71)/ {print $1}'); do
    run_pw pactl unload-module "$mod_id" >/dev/null 2>&1 || true
  done
  CUR_SRC="$(run_pw pactl get-default-source 2>/dev/null || true)"
  if [ "$CUR_SRC" != "mic_notebook_eduardo" ] && run_pw pactl list short sources 2>/dev/null | grep -q 'mic_notebook_eduardo'; then
    run_pw pactl set-default-source mic_notebook_eduardo >/dev/null 2>&1 || true
  fi
  if run_pw pactl list short sources 2>/dev/null | grep -q 'mic_notebook_eduardo'; then
    run_pw pactl set-source-mute mic_notebook_eduardo 0 >/dev/null 2>&1 || true
    run_pw pactl set-source-volume mic_notebook_eduardo 100% >/dev/null 2>&1 || true
  fi
  if run_pw pactl list short sinks 2>/dev/null | grep -q 'mic_bridge_sink'; then
    run_pw pactl set-sink-mute mic_bridge_sink 0 >/dev/null 2>&1 || true
    run_pw pactl set-sink-volume mic_bridge_sink 100% >/dev/null 2>&1 || true
  fi
fi

# 2. Auto-cura do mic-bridge-vm.py (:47995)
if [ -x /usr/local/bin/mic-bridge-vm.py ]; then
  if ! pgrep -f '/usr/local/bin/mic-bridge-vm.py' >/dev/null 2>&1 || ! ss -tln 2>/dev/null | grep -q ':47995 '; then
    pkill -f '/usr/local/bin/mic-bridge-vm.py' 2>/dev/null || true
    sleep 0.3
    runuser -u user -- setsid env XDG_RUNTIME_DIR="$RUNTIME_DIR" PULSE_SERVER="$PULSE_ADDR" \
      /usr/bin/python3 /usr/local/bin/mic-bridge-vm.py >/tmp/mic-bridge-vm.log 2>&1 </dev/null &
  fi
fi

# 3. Protecao do Sunshine (respeita /tmp/sunshine-manual-stop)
[ -f /tmp/sunshine-manual-stop ] && exit 0
pgrep -x sunshine >/dev/null 2>&1 && exit 0
[ -x /home/user/religar-sunshine.sh ] && /home/user/religar-sunshine.sh >/dev/null 2>&1
