#!/bin/bash
# Evita clique duplo abrindo duas Steams ao mesmo tempo
exec 9>/tmp/jogar-seamless.lock
flock -n 9 || exit 0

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

# Elden Ring - Seamless Co-op (Wayland Zero-Copy ou X11 :21 + Steam limpa Spacewar 480 + GE-Proton11-19 + CCD 0)
export XDG_RUNTIME_DIR=/run/user/1001
export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1001/dbus/session_bus_socket"
export PULSE_SERVER=unix:/run/user/1001/pulse/native
export LANG=pt_BR.UTF-8
export LANGUAGE=pt_BR:pt:en
if [ -f /run/user/1001/wayland-session.env ]; then
    # shellcheck disable=SC1091
    . /run/user/1001/wayland-session.env || true
fi
export DISPLAY="${DISPLAY:-:21}"

GAME_DIR="/home/user/.steam/debian-installation/steamapps/common/ELDEN RING/Game"
KIT_DIR="/home/user/.local/share/eldenring-coop-kit"
PROTON="/home/user/.local/share/Steam/compatibilitytools.d/GE-Proton11-19-x86_64/proton"

notify_msg() {
    local title="$1" body="$2"
    command -v notify-send >/dev/null 2>&1 && notify-send "$title" "$body" 2>/dev/null || true
    echo "[$title] $body" >&2
}

show_error() {
    local title="$1" body="$2"
    notify_msg "$title" "$body"
    if command -v yad >/dev/null 2>&1; then
        yad --error --width=460 --title="$title" --text="$body" 2>/dev/null || true
    elif command -v zenity >/dev/null 2>&1; then
        zenity --error --width=460 --title="$title" --text="$body" 2>/dev/null || true
    fi
}

# 0. Checa se o jogo base esta instalado pela Steam
if [ ! -f "$GAME_DIR/eldenring.exe" ]; then
    show_error "ELDEN RING não instalado" "Instale o ELDEN RING pela Steam primeiro e depois clique novamente neste atalho (os mods Co-op serão restaurados automaticamente)."
    exit 1
fi

# 1. Auto-cura do kit Co-op / ModEngine2 / OnlineFix / MapForGoblins (preserva configs existentes)
if [ -d "$KIT_DIR" ]; then
    RESTORED=0
    for f in modengine2_launcher.exe modengine2.dll lua.dll OnlineFix64.dll OnlineFix.ini steam_appid.txt; do
        if [ ! -s "$GAME_DIR/$f" ] && [ -f "$KIT_DIR/$f" ]; then
            cp -a "$KIT_DIR/$f" "$GAME_DIR/$f"
            RESTORED=1
        fi
    done
    # Nunca sobrescreve config_eldenring.toml ou ersc_settings.ini se ja existirem
    if [ ! -s "$GAME_DIR/config_eldenring.toml" ] && [ -f "$KIT_DIR/config_eldenring.toml" ]; then
        cp -a "$KIT_DIR/config_eldenring.toml" "$GAME_DIR/config_eldenring.toml"
        RESTORED=1
    fi
    if [ ! -s "$GAME_DIR/SeamlessCoop/ersc_settings.ini" ] && [ -f "$KIT_DIR/SeamlessCoop/ersc_settings.ini" ]; then
        mkdir -p "$GAME_DIR/SeamlessCoop"
        cp -a "$KIT_DIR/SeamlessCoop/ersc_settings.ini" "$GAME_DIR/SeamlessCoop/ersc_settings.ini"
        RESTORED=1
    fi
    if [ ! -s "$GAME_DIR/SeamlessCoop/ersc.dll" ] && [ -f "$KIT_DIR/SeamlessCoop/ersc.dll" ]; then
        mkdir -p "$GAME_DIR/SeamlessCoop"
        cp -a "$KIT_DIR/SeamlessCoop/ersc.dll" "$GAME_DIR/SeamlessCoop/ersc.dll"
        RESTORED=1
    fi
    for sub in SeamlessCoop/crashpad SeamlessCoop/locale modengine2/crashpad MapForGoblins mod; do
        if [ ! -e "$GAME_DIR/$sub" ] && [ -d "$KIT_DIR/$sub" ]; then
            mkdir -p "$(dirname "$GAME_DIR/$sub")"
            cp -a "$KIT_DIR/$sub" "$GAME_DIR/$sub"
            RESTORED=1
        fi
    done
    # Garante demais arquivos de modengine2 sem apagar logs
    if [ -d "$KIT_DIR/modengine2" ]; then
        mkdir -p "$GAME_DIR/modengine2/logs"
        cp -an "$KIT_DIR/modengine2/." "$GAME_DIR/modengine2/" 2>/dev/null || true
    fi
    mkdir -p "$GAME_DIR/SeamlessCoop/crashdumps" "$GAME_DIR/modengine2/logs"
    chmod +x "$GAME_DIR/modengine2_launcher.exe" \
             "$GAME_DIR/SeamlessCoop/crashpad/crashpad_handler.exe" \
             "$GAME_DIR/modengine2/crashpad/crashpad_handler.exe" 2>/dev/null || true
    [ "$RESTORED" -eq 1 ] && notify_msg "ELDEN RING Seamless Co-op" "Arquivos do Co-op/ModEngine2 restaurados automaticamente!"
fi

# 2. Garante pastas de cache de shaders (10 GB)
mkdir -p /home/user/.cache/nv-shaders /home/user/.cache/dxvk /home/user/.cache/vkd3d

# 3. Garante EXATAMENTE UMA Steam limpa (sem SLSsteam.so, sem Session Replaced) e logada
STEAM_NEED_RESTART=0
STEAM_IS_RUNNING=0
STEAM_COUNT=$(pgrep -u "$(id -u)" -f '/steam\.sh([[:space:]]|$)' 2>/dev/null | wc -l)
if [ "$STEAM_COUNT" -gt 1 ]; then
    notify_msg "ELDEN RING Seamless Co-op" "Detectadas $STEAM_COUNT Steams simultaneas; reiniciando uma unica Steam limpa..."
    STEAM_NEED_RESTART=1
fi
for sp in $(pgrep -u "$(id -u)" -x steam 2>/dev/null); do
    STEAM_IS_RUNNING=1
    if [ -r "/proc/$sp/maps" ] && grep -q "SLSsteam\.so" "/proc/$sp/maps" 2>/dev/null; then
        STEAM_NEED_RESTART=1
    elif [ -r "/proc/$sp/environ" ] && tr '\0' '\n' < "/proc/$sp/environ" 2>/dev/null | grep -qiE '^LD_AUDIT=.*SLSsteam'; then
        STEAM_NEED_RESTART=1
    fi
done
CONN_LOG="/home/user/.steam/debian-installation/logs/connection_log.txt"
if [ "$STEAM_IS_RUNNING" -eq 1 ] && [ "$STEAM_NEED_RESTART" -eq 0 ] && [ -f "$CONN_LOG" ]; then
    LAST_CONN_EVT=$(grep -E "RecvMsgClientLogOnResponse\(\) : .* 'OK'|Session Replaced|Sending SteamServersDisconnected_t" "$CONN_LOG" 2>/dev/null | tail -n 1)
    if echo "$LAST_CONN_EVT" | grep -qE "Session Replaced|Sending SteamServersDisconnected_t"; then
        notify_msg "ELDEN RING Seamless Co-op" "Steam desconectada ($LAST_CONN_EVT); reconectando limpa..."
        STEAM_NEED_RESTART=1
    fi
fi

if [ "$STEAM_NEED_RESTART" -eq 1 ]; then
    timeout 6 /home/user/.steam/debian-installation/steam.sh -shutdown >/dev/null 2>&1 || true
    for _ in $(seq 1 8); do
        pgrep -u "$(id -u)" -x steam >/dev/null 2>&1 || break
        sleep 1
    done
    pkill -TERM -u "$(id -u)" -x steam 2>/dev/null || true
    pkill -TERM -u "$(id -u)" -x steamwebhelper 2>/dev/null || true
    pkill -TERM -u "$(id -u)" -x lumen 2>/dev/null || true
    for spid in $(pgrep -u "$(id -u)" -f '/steam\.sh([[:space:]]|$)' 2>/dev/null); do
        kill -TERM "$spid" 2>/dev/null || true
    done
    sleep 2
    pkill -KILL -u "$(id -u)" -x steam 2>/dev/null || true
    rm -f /home/user/.steam/steam.pid /home/user/.steam/steam.pipe /home/user/.steam/starting /home/user/.steam/debian-installation/.crash
    STEAM_IS_RUNNING=0
fi

if [ "$STEAM_IS_RUNNING" -eq 0 ]; then
    PREV_OK=$(grep -c "RecvMsgClientLogOnResponse() : .* 'OK'" "$CONN_LOG" 2>/dev/null || true); PREV_OK=${PREV_OK:-0}
    nohup /home/user/launch-steam-limpa-coop.sh > /home/user/steam-coop.log 2>&1 </dev/null 9>&- &
    WEB_UP=0
    for _ in $(seq 1 45); do
        [ "$WEB_UP" -eq 0 ] && pgrep -u "$(id -u)" -x steamwebhelper >/dev/null 2>&1 && WEB_UP=1
        CUR_OK=$(grep -c "RecvMsgClientLogOnResponse() : .* 'OK'" "$CONN_LOG" 2>/dev/null || true); CUR_OK=${CUR_OK:-0}
        if [ "$WEB_UP" -eq 1 ] && [ "$CUR_OK" -gt "$PREV_OK" ]; then
            break
        fi
        sleep 1
    done
    sleep 2
fi

# Reduz prioridade de CPU/I/O do steamwebhelper para nao competir com o jogo
for p in $(pgrep -x steamwebhelper 2>/dev/null); do
    renice -n 15 -p "$p" >/dev/null 2>&1 || true
    ionice -c 3 -p "$p" >/dev/null 2>&1 || true
done

# 4. Aceleracao 3D total na GPU NVIDIA em 4K nativo puro (sem escala GTK/Qt; XWayland por padrao)
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
export VK_DRIVER_FILES=/etc/vulkan/icd.d/nvidia_icd.json
export __NV_PRIME_RENDER_OFFLOAD=1
export __GLX_VENDOR_LIBRARY_NAME=nvidia
export __GL_SYNC_TO_VBLANK=0
export MANGOHUD="${MANGOHUD:-1}"
export MANGOHUD_CONFIGFILE="/home/user/.config/MangoHud/MangoHud.conf"
unset GDK_SCALE GDK_DPI_SCALE QT_SCALE_FACTOR
if [ -n "${WAYLAND_DISPLAY:-}" ] && [ "${ELDENRING_WAYLAND:-0}" = "1" ]; then
    export PROTON_ENABLE_WAYLAND=1
else
    unset PROTON_ENABLE_WAYLAND
fi

# 5. Caches de shader para evitar engasgos
export __GL_SHADER_DISK_CACHE=1
export __GL_SHADER_DISK_CACHE_SIZE=10737418240
export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
export __GL_SHADER_DISK_CACHE_PATH="/home/user/.cache/nv-shaders"
export __GL_THREADED_OPTIMIZATIONS=1
export DXVK_STATE_CACHE=1
export DXVK_STATE_CACHE_PATH="/home/user/.cache/dxvk"
export VKD3D_SHADER_CACHE_PATH="/home/user/.cache/vkd3d"
export PROTON_ENABLE_NVAPI=1
export PROTON_HIDE_NVIDIA_GPU=0
export PROTON_NVIDIA_LIBS=1
export PROTON_NVIDIA_NVCUDA=1
export PROTON_ENABLE_NGX_UPDATER=1
export VKD3D_CONFIG="${VKD3D_CONFIG:-dxr}"
export DXVK_NVAPI_DRS_SETTINGS="${DXVK_NVAPI_DRS_SETTINGS:-NGX_DLSS_SR_OVERRIDE=on,NGX_DLSS_RR_OVERRIDE=on,NGX_DLSS_FG_OVERRIDE=on,NGX_DLSS_SR_OVERRIDE_RENDER_PRESET_SELECTION=render_preset_latest}"

# 6. Proton / NVAPI / FSYNC nativo (kernel suporta futex_waitv)
export PROTON_ENABLE_NVAPI=1
export PROTON_HIDE_NVIDIA_GPU=0
export PROTON_NVIDIA_LIBS=1
export PROTON_NVIDIA_NVCUDA=1
export PROTON_NO_FSYNC=0
export WINEFSYNC=1
export WINEDEBUG=-all
export DXVK_LOG_LEVEL=none
export VKD3D_DEBUG=none
export PROTON_LOG=0

cd "$GAME_DIR" || exit 1
export SteamAppId="480"
export SteamGameId="480"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$HOME/.steam/debian-installation"
export STEAM_COMPAT_DATA_PATH="$HOME/.steam/debian-installation/steamapps/compatdata/1245620"
export WINEDLLOVERRIDES="OnlineFix64=n,b"

# Auto-cura do wineserver: se winedevice.exe ficou vivo sem virtual_gamepad_evdev.so, reinicia limpo
if [ -f /usr/local/lib/virtual_gamepad_evdev.so ] && ! pgrep -f 'Game/eldenring\.exe$' >/dev/null 2>&1; then
    NEED_WS_RESET=0
    for wp in $(pgrep -u "$(id -u)" -f 'winedevice\.exe' 2>/dev/null); do
        if [ -r "/proc/$wp/maps" ] && ! grep -q "virtual_gamepad_evdev\.so" "/proc/$wp/maps" 2>/dev/null; then
            NEED_WS_RESET=1
            break
        fi
    done
    if [ "$NEED_WS_RESET" -eq 1 ]; then
        WS_BIN="$(dirname "$PROTON")/files/bin/wineserver"
        [ -x "$WS_BIN" ] && WINEPREFIX="$STEAM_COMPAT_DATA_PATH/pfx" "$WS_BIN" -k >/dev/null 2>&1 || true
        sleep 1
    fi
fi

exec "$PROTON" run ./modengine2_launcher.exe -t er -c ./config_eldenring.toml -p ./eldenring.exe
