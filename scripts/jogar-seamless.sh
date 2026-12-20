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

# Elden Ring - Seamless Co-op na tela :21 (RTX 5060 Ti + GE-Proton + MangoHud)
export DISPLAY=:21
export XDG_RUNTIME_DIR=/run/user/1001
export PULSE_SERVER=unix:/run/user/1001/pulse/native
export LANG=pt_BR.UTF-8
export LANGUAGE=pt_BR:pt:en

# 1. Garante pastas de cache de shaders (10 GB)
mkdir -p /home/user/.cache/nv-shaders /home/user/.cache/dxvk /home/user/.cache/vkd3d

# 2. Garante que a Steam está aberta na tela :21 (necessária para Spacewar / Co-op)
if ! pgrep -x steam > /dev/null; then
    nohup /home/user/launch-steam-limpa-coop.sh > /home/user/steam.log 2>&1 </dev/null &
    for i in $(seq 1 25); do
        pgrep -x steamwebhelper > /dev/null && break
        sleep 1
    done
    sleep 2
fi

# Reduz prioridade de CPU/I/O do steamwebhelper para não competir com o jogo
for p in $(pgrep -x steamwebhelper 2>/dev/null); do
    renice -n 15 -p "$p" >/dev/null 2>&1 || true
    ionice -c 3 -p "$p" >/dev/null 2>&1 || true
done

# 3. Aceleração 3D total na RTX 5060 Ti + MangoHud
export VK_ICD_FILENAMES=/etc/vulkan/icd.d/nvidia_icd.json
export VK_DRIVER_FILES=/etc/vulkan/icd.d/nvidia_icd.json
export __NV_PRIME_RENDER_OFFLOAD=1
export __GLX_VENDOR_LIBRARY_NAME=nvidia
export __GL_SYNC_TO_VBLANK=0
export MANGOHUD=1

# 4. Caches de shader para evitar engasgos
export __GL_SHADER_DISK_CACHE=1
export __GL_SHADER_DISK_CACHE_SIZE=10737418240
export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
export __GL_SHADER_DISK_CACHE_PATH="/home/user/.cache/nv-shaders"
export __GL_THREADED_OPTIMIZATIONS=1
export DXVK_STATE_CACHE=1
export DXVK_STATE_CACHE_PATH="/home/user/.cache/dxvk"
export VKD3D_SHADER_CACHE_PATH="/home/user/.cache/vkd3d"

# 5. Proton / NVAPI / FSYNC nativo (kernel suporta futex_waitv)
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

GAME_DIR="/home/user/.steam/debian-installation/steamapps/common/ELDEN RING/Game"
PROTON="/home/user/.local/share/Steam/compatibilitytools.d/GE-Proton11-19-x86_64/proton"

cd "$GAME_DIR" || exit 1
export SteamAppId="480"
export SteamGameId="480"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$HOME/.steam/debian-installation"
export STEAM_COMPAT_DATA_PATH="$HOME/.steam/debian-installation/steamapps/compatdata/1245620"
export WINEDLLOVERRIDES="OnlineFix64=n,b"

exec "$PROTON" run ./modengine2_launcher.exe -t er -c ./config_eldenring.toml -p ./eldenring.exe
