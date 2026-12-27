#!/bin/bash
# launch-steam-limpa-coop.sh — Steam 100% limpa (sem SLSsteam.so) para Seamless Co-op (Spacewar 480)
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

# Guarda anti-duplicacao: se chamado sem argumentos e ja houver uma Steam limpa rodando, sai com 0
if [ "$#" -eq 0 ] && pgrep -u "$(id -u)" -x steam >/dev/null 2>&1; then
    CLEAN_RUNNING=1
    for sp in $(pgrep -u "$(id -u)" -x steam 2>/dev/null); do
        if [ -r "/proc/$sp/maps" ] && grep -q "SLSsteam\.so" "/proc/$sp/maps" 2>/dev/null; then
            CLEAN_RUNNING=0
        elif [ -r "/proc/$sp/environ" ] && tr '\0' '\n' < "/proc/$sp/environ" 2>/dev/null | grep -qiE '^LD_AUDIT=.*SLSsteam'; then
            CLEAN_RUNNING=0
        fi
    done
    if [ "$CLEAN_RUNNING" -eq 1 ]; then
        exit 0
    fi
fi

# Se nao houver Steam rodando, limpa travas obsoletas antes de iniciar
if ! pgrep -u "$(id -u)" -x steam >/dev/null 2>&1; then
    rm -f /home/user/.steam/steam.pid /home/user/.steam/steam.pipe /home/user/.steam/starting /home/user/.steam/debian-installation/.crash
fi

unset LD_AUDIT SLSM_STEAM_BIN GTK_IM_MODULE QT_IM_MODULE XMODIFIERS XIM
[ -f /run/user/1001/wayland-session.env ] && . /run/user/1001/wayland-session.env || true
export DISPLAY="${DISPLAY:-:21}"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games"
export LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt:en

export SDL_VIDEO_X11_XRANDR=0 SDL_VIDEO_X11_XINERAMA=0 SDL_VIDEO_X11_XVIDMODE=0
export SDL_VIDEO_MINIMIZE_ON_FOCUS_LOSS=0
[ -f "$HOME/.config/win11-scale.conf" ] && . "$HOME/.config/win11-scale.conf"
export STEAM_FORCE_DESKTOPUI_SCALING="${STEAM_SCALE:-2.50}"
export STEAM_FORCE_CLIENT=steamrt64
export STEAM_RUNTIME=1
export STEAM_FRAME_FORCE_CLOSE=1
export STEAM_RUNTIME_STEAMRT="$HOME/.local/share/steamrt-bypass"

export __NV_PRIME_RENDER_OFFLOAD=1
export __GLX_VENDOR_LIBRARY_NAME=nvidia
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
export VK_DRIVER_FILES=/etc/vulkan/icd.d/nvidia_icd.json

mkdir -p "$HOME/.cache/nv-shaders" "$HOME/.cache/dxvk" "$HOME/.cache/vkd3d"
export __GL_SHADER_DISK_CACHE=1
export __GL_SHADER_DISK_CACHE_SIZE=10737418240
export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
export __GL_SHADER_DISK_CACHE_PATH="$HOME/.cache/nv-shaders"
export __GL_THREADED_OPTIMIZATIONS=1
export DXVK_STATE_CACHE=1 DXVK_STATE_CACHE_PATH="$HOME/.cache/dxvk"
export VKD3D_SHADER_CACHE_PATH="$HOME/.cache/vkd3d"

export PROTON_ENABLE_NVAPI=1 PROTON_HIDE_NVIDIA_GPU=0
export PROTON_NVIDIA_LIBS=1 PROTON_NVIDIA_NVCUDA=1
export PROTON_ENABLE_NGX_UPDATER=1 PROTON_NO_XIM=1
export VKD3D_CONFIG="${VKD3D_CONFIG:-dxr}"
export DXVK_NVAPI_DRS_SETTINGS="${DXVK_NVAPI_DRS_SETTINGS:-NGX_DLSS_SR_OVERRIDE=on,NGX_DLSS_RR_OVERRIDE=on,NGX_DLSS_FG_OVERRIDE=on,NGX_DLSS_SR_OVERRIDE_RENDER_PRESET_SELECTION=render_preset_latest}"
export PROTON_NO_FSYNC=0 WINEFSYNC=1

export PIPEWIRE_LATENCY="480/48000"
export PULSE_LATENCY_MSEC=30

STEAM_SH="$HOME/.steam/debian-installation/steam.sh"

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

[ -x "$STEAM_SH" ] || STEAM_SH="$(command -v /usr/games/steam || command -v steam)"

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

exec "$STEAM_SH" \
  -cef-disable-gpu -cef-disable-gpu-sandbox -cef-disable-sandbox \
  -cef-disable-seccomp-sandbox -no-cef-sandbox \
  "$@" >> "$HOME/steam-coop.log" 2>&1
