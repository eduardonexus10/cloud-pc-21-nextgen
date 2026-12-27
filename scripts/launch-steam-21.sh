#!/bin/bash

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

[ -f /run/user/1001/wayland-session.env ] && . /run/user/1001/wayland-session.env || true
export SDL_VIDEO_X11_XRANDR=0 SDL_VIDEO_X11_XINERAMA=0 SDL_VIDEO_X11_XVIDMODE=0
export DISPLAY="${DISPLAY:-:21}" LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en
export XAUTHORITY=/dev/null
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/dbus/session_bus_socket" ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/dbus/session_bus_socket"
fi
export PULSE_SERVER="unix:${XDG_RUNTIME_DIR}/pulse/native"
if [ -z "${WAYLAND_DISPLAY:-}" ]; then
    export XDG_CURRENT_DESKTOP=XFCE
    export XDG_SESSION_DESKTOP=xfce
    export DESKTOP_SESSION=xfce
fi
unset KDE_FULL_SESSION KDE_SESSION_VERSION KDE_APPLICATIONS_AS_SCOPE GTK_IM_MODULE QT_IM_MODULE XMODIFIERS XIM
[ -f "$HOME/.config/win11-scale.conf" ] && . "$HOME/.config/win11-scale.conf"
export STEAM_FORCE_DESKTOPUI_SCALING="${STEAM_SCALE:-1.25}"
export LP_NUM_THREADS=1 STEAM_FORCE_CLIENT=steamrt64
export STEAM_RUNTIME_STEAMRT="/home/user/.local/share/steamrt-bypass"
export __GL_SHADER_DISK_CACHE=1 __GL_SHADER_DISK_CACHE_SIZE=10737418240
export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
export __GL_SHADER_DISK_CACHE_PATH=$HOME/.cache/nv-shaders
export __GL_THREADED_OPTIMIZATIONS=1
export __GL_SYNC_TO_VBLANK=0
export DXVK_STATE_CACHE=1 DXVK_STATE_CACHE_PATH=$HOME/.cache/dxvk
export VKD3D_SHADER_CACHE_PATH=$HOME/.cache/vkd3d
export PROTON_ENABLE_NVAPI=1 PROTON_HIDE_NVIDIA_GPU=0
export PROTON_NVIDIA_LIBS=1 PROTON_NVIDIA_NVCUDA=1
export PROTON_ENABLE_NGX_UPDATER=1
export VKD3D_CONFIG="${VKD3D_CONFIG:-dxr}"
export DXVK_NVAPI_DRS_SETTINGS="${DXVK_NVAPI_DRS_SETTINGS:-NGX_DLSS_SR_OVERRIDE=on,NGX_DLSS_RR_OVERRIDE=on,NGX_DLSS_FG_OVERRIDE=on,NGX_DLSS_SR_OVERRIDE_RENDER_PRESET_SELECTION=render_preset_latest}"
export WINEFSYNC=1 PROTON_NO_FSYNC=0
export WINEDEBUG=-all
export DXVK_LOG_LEVEL=none
export VKD3D_DEBUG=none
export PROTON_LOG=0
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
export VK_DRIVER_FILES=/etc/vulkan/icd.d/nvidia_icd.json

mkdir -p "$HOME/.cache/nv-shaders" "$HOME/.cache/dxvk" "$HOME/.cache/vkd3d"

STEAM_SH="/home/user/.steam/debian-installation/steam.sh"

if [ ! -x "$STEAM_SH" ] && [ -f /usr/lib/steam/bootstraplinux_ubuntu12_32.tar.xz ]; then
    mkdir -p /home/user/.steam/debian-installation
    tar --skip-old-files -xJf /usr/lib/steam/bootstraplinux_ubuntu12_32.tar.xz -C /home/user/.steam/debian-installation
    ln -sfn /home/user/.steam/debian-installation /home/user/.steam/steam
    ln -sfn /home/user/.steam/debian-installation /home/user/.steam/root
    ln -sfn /home/user/.steam/debian-installation/ubuntu12_32 /home/user/.steam/bin32
    ln -sfn /home/user/.steam/bin32 /home/user/.steam/bin
    ln -sfn /home/user/.steam/debian-installation/linux32 /home/user/.steam/sdk32
    ln -sfn /home/user/.steam/debian-installation/linux64 /home/user/.steam/sdk64
    chmod +x "$STEAM_SH" 2>/dev/null || true
fi

if [ ! -x "$STEAM_SH" ]; then
    echo "ERRO: $STEAM_SH não encontrado ou não executável." >&2
    command -v zenity >/dev/null 2>&1 && zenity --error --width=460 \
        --title="Erro ao abrir a Steam" \
        --text="Arquivo não encontrado:\n$STEAM_SH" 2>/dev/null || true
    exit 1
fi

patch_steam_container_compat() {
    local f magic
    local targets=(
        "/home/user/.steam/debian-installation/ubuntu12_32/steam-runtime/amd64/usr/bin/steam-runtime-check-requirements"
        "/home/user/.steam/debian-installation/ubuntu12_32/steam-runtime/i386/usr/bin/steam-runtime-check-requirements"
        /home/user/.steam/debian-installation/steamapps/common/SteamLinuxRuntime*/pressure-vessel/bin/steam-runtime-check-requirements
    )
    for f in "${targets[@]}"; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        magic=$(head -c 4 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')
        if [ "$magic" = "7f454c46" ]; then
            [ -e "${f}.orig" ] || cp -a "$f" "${f}.orig" 2>/dev/null || true
            printf '#!/bin/sh\nexit 0\n' > "$f" 2>/dev/null || true
            chmod +x "$f" 2>/dev/null || true
        fi
    done

    for f in /home/user/.steam/debian-installation/steamapps/common/SteamLinuxRuntime*/_v2-entry-point; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        if ! grep -q "steamrt-bypass" "$f" 2>/dev/null; then
            [ -e "${f}.orig" ] || cp -a "$f" "${f}.orig" 2>/dev/null || true
            cat > "$f" 2>/dev/null << 'EOF' || true
#!/bin/bash
# Bypass pressure-vessel/bwrap inside Docker/Vast.ai containers (no CLONE_NEWUSER)
unset PRESSURE_VESSEL_PREFIX
exec "/home/user/.local/share/steamrt-bypass/pressure-vessel/bin/pressure-vessel-unruntime" "$@"
EOF
            chmod +x "$f" 2>/dev/null || true
        fi
    done
}

patch_steam_container_compat
(
    for _ in $(seq 1 180); do
        pgrep -u "$(id -u)" -x steamwebhelper >/dev/null 2>&1 && break
        patch_steam_container_compat
        for p in $(pgrep -x steamwebhelper 2>/dev/null); do
            renice -n 15 -p "$p" >/dev/null 2>&1 || true
            ionice -c 3 -p "$p" >/dev/null 2>&1 || true
        done
        sleep 1
    done
) >/dev/null 2>&1 &

if ! pgrep -u "$(id -u)" -f '/(ubuntu12_32|steamrt64)/steam([[:space:]]|$)' >/dev/null 2>&1; then
    rm -f /home/user/.steam/steam.pid /home/user/.steam/steam.pipe /home/user/.steam/starting
fi
rm -f /home/user/.steam/debian-installation/.crash

# Garante Lumen ativo com LUMEN_LUA_DIR/LUMEN_BACKEND_DIR (fallback; SLSsteam/path/steam também gerencia)
if [ ! -x /home/user/.local/share/SLSsteam/path/steam ] && ! pgrep -u "$(id -u)" -x lumen >/dev/null 2>&1 && [ -x /home/user/.local/share/Lumen/lumen ]; then
    env -u LD_AUDIT -u LD_PRELOAD -u LD_LIBRARY_PATH \
        LUMEN_BACKEND_DIR="/home/user/.local/share/Lumen/luatools/backend" \
        LUMEN_LUA_DIR="/home/user/.local/share/Lumen/lua" \
        setsid /home/user/.local/share/Lumen/lumen >/home/user/lumen.log 2>&1 </dev/null &
    sleep 0.5
fi

SLS_WRAPPER="/home/user/.local/share/SLSsteam/path/steam"
if [ -x "$SLS_WRAPPER" ]; then
    export SLSM_STEAM_BIN="$STEAM_SH"
    exec "$SLS_WRAPPER" -cef-disable-gpu -cef-disable-gpu-sandbox -cef-disable-sandbox -cef-disable-seccomp-sandbox -no-cef-sandbox "$@"
fi

exec "$STEAM_SH" -cef-disable-gpu -cef-disable-gpu-sandbox -cef-disable-sandbox -cef-disable-seccomp-sandbox -no-cef-sandbox "$@"
