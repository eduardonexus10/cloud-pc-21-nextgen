#!/bin/bash
# start-xfce-21.sh — Inicializacao supervisionada e limpa do XFCE na tela :21
# Executado pelo supervisord como usuario 'user' (desvinculado de terminal).

ulimit -n 524288 2>/dev/null || ulimit -n 65536 2>/dev/null || true
set -u

export HOME="/home/user"
cd "$HOME" 2>/dev/null || true
export USER="user"
export LOGNAME="user"
export DISPLAY=":21"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/home/user/.local/bin"
export XAUTHORITY=/dev/null
export XDG_RUNTIME_DIR="/run/user/1001"
export XDG_DATA_DIRS="/home/user/.local/share:/usr/local/share:/usr/share"
export PULSE_SERVER="unix:/run/user/1001/pulse/native"
export PULSE_RUNTIME_PATH="/run/user/1001/pulse"
export PIPEWIRE_RUNTIME_DIR="/run/user/1001"
export TZ="America/Sao_Paulo"
export LANG="pt_BR.UTF-8"
export LANGUAGE="pt_BR:pt"
export LC_ALL="pt_BR.UTF-8"
export XDG_SESSION_TYPE="x11"
export XDG_CURRENT_DESKTOP="XFCE"
export XDG_SESSION_DESKTOP="xfce"
export DESKTOP_SESSION="xfce"
export XDG_MENU_PREFIX="xfce-"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_DATA_HOME="$HOME/.local/share"
[ -f "$HOME/.config/win11-scale.conf" ] && . "$HOME/.config/win11-scale.conf"
export QT_QPA_PLATFORMTHEME="qt5ct"
export QT_AUTO_SCREEN_SCALE_FACTOR=1
export QT_FONT_DPI="${QT_FONT_DPI:-120}"
export XCURSOR_THEME="Fluent-dark-cursors"
export XCURSOR_SIZE="${CURSOR_SIZE:-32}"
export SDL_JOYSTICK_DISABLE_UDEV=1
export SDL_HIDAPI_JOYSTICK_DISABLE_UDEV=1

# Remove variaveis herdadas do template KDE (:20) e sessoes anteriores
unset KDE_FULL_SESSION KDE_SESSION_VERSION KDE_APPLICATIONS_AS_SCOPE SESSION_MANAGER

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [xfce-21] $*"
}

# 1. Aguarda Xorg :21 ficar pronto (nao reinicia x-server-21)
log "Aguardando Xorg em DISPLAY=:21..."
X_READY=0
for _ in $(seq 1 30); do
    if timeout 2 xset -display :21 q >/dev/null 2>&1; then
        X_READY=1
        break
    fi
    sleep 1
done
if [ "$X_READY" -ne 1 ]; then
    log "ERRO: DISPLAY=:21 nao respondeu em 30s." >&2
    exit 1
fi

# 2. Limpeza de cache de sessao salva e locks obsoletos do ICEauthority
rm -rf "$HOME/.cache/sessions/"* 2>/dev/null || true
rm -f "$HOME/.ICEauthority-c" "$HOME/.ICEauthority-l" \
      "$XDG_RUNTIME_DIR/ICEauthority-c" "$XDG_RUNTIME_DIR/ICEauthority-l" 2>/dev/null || true

# 3. Encerra apenas daemons XFCE/desktop orfaos que estejam especificamente na :21
#    (preserva Xorg, Sunshine, Antigravity, Chrome, Steam e qualquer app do usuario)
cleanup_orphan_xfce_21() {
    local p pid comm args pids=()
    for p in /proc/[0-9]*; do
        pid="${p#/proc/}"
        [ "$pid" = "$$" ] && continue
        [ -r "$p/environ" ] || continue
        comm=$(cat "$p/comm" 2>/dev/null) || continue
        args=$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null || true)

        # Limpa daemons orfaos presos a sessoes temporarias /tmp/dbus-* (nunca toca no socket compartilhado)
        if tr '\0' '\n' < "$p/environ" 2>/dev/null | grep -q '^DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/dbus-'; then
            case "$comm" in
                dbus-daemon|gvfs*|at-spi*|xfce4-notifyd|agent)
                    pids+=("$pid")
                    continue
                    ;;
            esac
        fi
        if [[ "$args" == *"dbus-daemon --nofork --print-address 4 --session"* ]] && \
           [[ "$args" != *"container-session.conf"* ]]; then
            pids+=("$pid")
            continue
        fi

        grep -qz '^DISPLAY=:21$' "$p/environ" 2>/dev/null || continue
        case "$comm" in
            xfce4-session|xfwm4|xfce4-panel|xfdesktop|xfsettingsd|xfce4-notifyd|nemo-desktop|picom|xcape)
                pids+=("$pid")
                ;;
            *)
                case "$args" in
                    *"/xfce4/panel/wrapper-2.0"*|*"Thunar --daemon"*)
                        pids+=("$pid")
                        ;;
                esac
                ;;
        esac
    done
    if [ "${#pids[@]}" -gt 0 ]; then
        log "Encerrando residuos XFCE na :21: ${pids[*]}"
        kill -CONT "${pids[@]}" 2>/dev/null || true
        kill -TERM "${pids[@]}" 2>/dev/null || true
        for _ in 1 2 3 4; do
            local alive=0
            for pid in "${pids[@]}"; do
                kill -0 "$pid" 2>/dev/null && alive=1
            done
            [ "$alive" -eq 0 ] && break
            sleep 0.5
        done
        kill -KILL "${pids[@]}" 2>/dev/null || true
    fi
}
cleanup_orphan_xfce_21

# 4. Higiene de tela, teclado ABNT2 e mouse na :21
xset -display :21 s off -dpms s noblank 2>/dev/null || true
setxkbmap -display :21 -rules evdev -model abnt2 -layout br -variant "" 2>/dev/null || true
xset -display :21 -r 107 -r 96 -r 218 2>/dev/null || true
PTR_ID=$(xinput -display :21 list --id-only "Virtual core XTEST pointer" 2>/dev/null | head -n1 || true)
[ -n "$PTR_ID" ] && DISPLAY=:21 xinput set-prop "$PTR_ID" "Coordinate Transformation Matrix" 2.2 0 0 0 2.2 0 0 0 1 2>/dev/null || true
xset -display :21 m 6/1 1 2>/dev/null || true
xsetroot -display :21 -cursor_name left_ptr 2>/dev/null || true

# Aplica recursos de fonte/DPI X11 (Xft.dpi) se existirem
[ -f "$HOME/.Xresources" ] && xrdb -display :21 -merge "$HOME/.Xresources" 2>/dev/null || true

# 5. Reutiliza o barramento D-Bus compartilhado do supervisord (dbus-session) para evitar multiplos barramentos
SUP_DBUS_SOCK="$XDG_RUNTIME_DIR/dbus/session_bus_socket"
SUP_DBUS_READY=0
for _ in $(seq 1 20); do
    if [ -S "$SUP_DBUS_SOCK" ] && DBUS_SESSION_BUS_ADDRESS="unix:path=$SUP_DBUS_SOCK" \
       dbus-send --session --dest=org.freedesktop.DBus --type=method_call \
       --print-reply /org/freedesktop/DBus org.freedesktop.DBus.GetId >/dev/null 2>&1; then
        SUP_DBUS_READY=1
        break
    fi
    sleep 0.5
done

if [ "$SUP_DBUS_READY" -eq 1 ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$SUP_DBUS_SOCK"
    dbus-update-activation-environment \
        HOME USER LOGNAME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME \
        DISPLAY LANG LANGUAGE LC_ALL TZ PATH XDG_DATA_DIRS \
        XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP DESKTOP_SESSION XDG_SESSION_TYPE \
        XDG_RUNTIME_DIR PULSE_SERVER PULSE_RUNTIME_PATH PIPEWIRE_RUNTIME_DIR \
        QT_QPA_PLATFORMTHEME QT_AUTO_SCREEN_SCALE_FACTOR QT_FONT_DPI XCURSOR_THEME XCURSOR_SIZE SDL_JOYSTICK_DISABLE_UDEV SDL_HIDAPI_JOYSTICK_DISABLE_UDEV 2>/dev/null || true
    log "Iniciando startxfce4 via dbus-session compartilhado ($SUP_DBUS_SOCK)"
    exec /usr/bin/startxfce4
else
    log "Socket dbus-session indisponivel; iniciando startxfce4 via dbus-run-session"
    exec /usr/bin/dbus-run-session -- /usr/bin/startxfce4
fi
