#!/bin/bash
# xfce-21-watchdog.sh — Watchdog leve para XFCE (:21) e residuos de Wine/Proton
# NUNCA reinicia x-server-21 nem sunshine.
# Para pausar em manutencao: touch /tmp/xfce21-watchdog-pause

set -u

CHECK_INTERVAL=20
XFCE_FAIL_THRESHOLD=2        # 2 falhas consecutivas (~40s) antes de reiniciar xfce-21
XFCE_RESTART_COOLDOWN=90     # minimo 90s entre reinicios automaticos do xfce-21
ORPHAN_WINE_THRESHOLD=3      # 3 ciclos (~60s) sem jogo ativo antes de limpar daemons Wine
PIDS_WARN_PERCENT=85         # alerta no log acima de 85% do pids.max
PIDS_WARN_COOLDOWN=300       # alerta de threads no maximo 1x a cada 5 min
LOCK_FILE="/var/lock/xfce-21-recovery.lock"
PAUSE_FILE="/tmp/xfce21-watchdog-pause"
TARGET_USER="user"
TARGET_UID=1001
TARGET_GID=0

XFCE_FAIL_COUNT=0
LAST_XFCE_RESTART=0
ORPHAN_WINE_TICKS=0
LAST_PIDS_WARN=0
X21_DOWN_LOGGED=0

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [watchdog-21] $*"
}

read_pids_usage() {
    local cur="?" max="?"
    [ -r /sys/fs/cgroup/pids.current ] && read -r cur < /sys/fs/cgroup/pids.current
    [ -r /sys/fs/cgroup/pids.max ] && read -r max < /sys/fs/cgroup/pids.max
    echo "${cur}/${max}"
}

check_pids_pressure() {
    local cur max now pct
    [ -r /sys/fs/cgroup/pids.current ] && [ -r /sys/fs/cgroup/pids.max ] || return 0
    read -r cur < /sys/fs/cgroup/pids.current
    read -r max < /sys/fs/cgroup/pids.max
    [[ "$cur" =~ ^[0-9]+$ ]] && [[ "$max" =~ ^[0-9]+$ ]] && [ "$max" -gt 0 ] || return 0
    pct=$(( cur * 100 / max ))
    now=$(date +%s)
    if [ "$pct" -ge "$PIDS_WARN_PERCENT" ] && [ $(( now - LAST_PIDS_WARN )) -ge "$PIDS_WARN_COOLDOWN" ]; then
        log "ALERTA de threads: pids=${cur}/${max} (${pct}%)"
        LAST_PIDS_WARN="$now"
    fi
}

# Em containers sem CAP_SYS_PTRACE, ler /proc/<pid>/environ de processos do 'user' exige rodar como TARGET_UID
find_stopped_xfce_21() {
    setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --clear-groups bash -c '
        for p in /proc/[0-9]*; do
            pid="${p#/proc/}"
            [ -r "$p/environ" ] || continue
            grep -qz "^DISPLAY=:21$" "$p/environ" 2>/dev/null || continue
            comm=$(cat "$p/comm" 2>/dev/null) || continue
            case "$comm" in
                xfce4-session|xfwm4)
                    stat=$(ps -o stat= -p "$pid" 2>/dev/null | tr -d " ")
                    if [[ "$stat" == T* ]]; then
                        echo "${comm}(PID=${pid},STAT=${stat})"
                        exit 0
                    fi
                    ;;
            esac
        done
        exit 1
    ' 2>/dev/null
}

wake_stopped_xfce_21() {
    setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --clear-groups bash -c '
        for p in /proc/[0-9]*; do
            pid="${p#/proc/}"
            [ -r "$p/environ" ] || continue
            grep -qz "^DISPLAY=:21$" "$p/environ" 2>/dev/null || continue
            comm=$(cat "$p/comm" 2>/dev/null) || continue
            case "$comm" in
                xfce4-session|xfwm4|xfce4-panel|xfdesktop|xfsettingsd)
                    kill -CONT "$pid" 2>/dev/null || true
                    ;;
            esac
        done
    ' 2>/dev/null || true
}

read_proc_dbus() {
    local target_pid="$1"
    local addr=""
    addr=$(setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --clear-groups \
        bash -c 'tr "\0" "\n" < "/proc/$1/environ" 2>/dev/null | sed -n "s/^DBUS_SESSION_BUS_ADDRESS=//p" | head -n 1' _ "$target_pid" 2>/dev/null || true)
    if [ -z "$addr" ] && [ -S "/run/user/${TARGET_UID}/dbus/session_bus_socket" ]; then
        addr="unix:path=/run/user/${TARGET_UID}/dbus/session_bus_socket"
    fi
    echo "$addr"
}

check_xfce_health() {
    local sup_state xfce_pid xfce_stat wm_win wm_pid wm_stat xfce_dbus stopped_hit reason=""

    # Nao tenta recuperar se x-server-21 nao esta respondendo (nunca reinicia Xorg/Sunshine)
    if ! timeout 3 xdpyinfo -display :21 >/dev/null 2>&1; then
        if [ "$X21_DOWN_LOGGED" -eq 0 ]; then
            log "AVISO: DISPLAY=:21 indisponivel; aguardando sem reiniciar x-server-21."
            X21_DOWN_LOGGED=1
        fi
        XFCE_FAIL_COUNT=0
        return 0
    fi
    X21_DOWN_LOGGED=0

    sup_state=$(supervisorctl status xfce-21 2>/dev/null | awk '{print $2}')
    # Se sup_state veio vazio por pressao extrema de threads (EAGAIN no fork), nao gera falso positivo
    if [ -z "$sup_state" ] || [ "$sup_state" = "RUNNING" ]; then
        local _cur _max
        if [ -r /sys/fs/cgroup/pids.current ] && [ -r /sys/fs/cgroup/pids.max ]; then
            read -r _cur < /sys/fs/cgroup/pids.current
            read -r _max < /sys/fs/cgroup/pids.max
            if [[ "$_cur" =~ ^[0-9]+$ ]] && [[ "$_max" =~ ^[0-9]+$ ]] && [ "$_cur" -ge $(( _max - 5 )) ]; then
                if [ -z "$sup_state" ]; then
                    log "Pressao critica de threads (${_cur}/${_max}); ignorando falha de fork ao consultar xfce-21."
                    return 0
                fi
            fi
        fi
    fi

    case "$sup_state" in
        STOPPED|STARTING)
            XFCE_FAIL_COUNT=0
            return 0
            ;;
        RUNNING)
            xfce_pid=$(supervisorctl pid xfce-21 2>/dev/null | tr -d ' ')
            if ! [[ "$xfce_pid" =~ ^[0-9]+$ ]] || [ "$xfce_pid" -le 0 ] || [ ! -d "/proc/$xfce_pid" ]; then
                local _cur _max
                if [ -r /sys/fs/cgroup/pids.current ] && [ -r /sys/fs/cgroup/pids.max ]; then
                    read -r _cur < /sys/fs/cgroup/pids.current
                    read -r _max < /sys/fs/cgroup/pids.max
                    if [[ "$_cur" =~ ^[0-9]+$ ]] && [[ "$_max" =~ ^[0-9]+$ ]] && [ "$_cur" -ge $(( _max - 5 )) ]; then
                        log "Pressao critica de threads (${_cur}/${_max}); ignorando leitura vazia do PID de xfce-21."
                        return 0
                    fi
                fi
                reason="PID de xfce-21 invalido ($xfce_pid)"
            else
                xfce_stat=$(ps -o stat= -p "$xfce_pid" 2>/dev/null | tr -d ' ')
                if [[ "$xfce_stat" == T* ]]; then
                    reason="xfce4-session (PID $xfce_pid) em estado Stopped ($xfce_stat)"
                fi
            fi

            if [ -z "$reason" ]; then
                stopped_hit=$(find_stopped_xfce_21 || true)
                if [ -n "$stopped_hit" ]; then
                    reason="processo XFCE congelado em Stopped: $stopped_hit"
                fi
            fi

            if [ -z "$reason" ]; then
                wm_win=$(timeout 2 xprop -display :21 -root _NET_SUPPORTING_WM_CHECK 2>/dev/null | awk '{print $NF}')
                if [[ ! "$wm_win" =~ ^0x[0-9a-fA-F]+$ ]]; then
                    reason="nenhum window manager ativo na :21 (_NET_SUPPORTING_WM_CHECK invalido)"
                else
                    wm_pid=$(timeout 2 xprop -display :21 -id "$wm_win" _NET_WM_PID 2>/dev/null | awk '{print $NF}')
                    if [[ ! "$wm_pid" =~ ^[0-9]+$ ]] || [ ! -d "/proc/$wm_pid" ]; then
                        reason="xfwm4 ausente na :21 (WM_PID=$wm_pid)"
                    else
                        wm_stat=$(ps -o stat= -p "$wm_pid" 2>/dev/null | tr -d ' ')
                        if [[ "$wm_stat" == T* ]]; then
                            reason="xfwm4 (PID $wm_pid) em estado Stopped ($wm_stat)"
                        fi
                    fi
                fi
            fi

            if [ -z "$reason" ]; then
                xfce_dbus=$(read_proc_dbus "$xfce_pid")
                if [ -n "$xfce_dbus" ]; then
                    if ! setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --clear-groups \
                        env DBUS_SESSION_BUS_ADDRESS="$xfce_dbus" \
                        dbus-send --session --dest=org.xfce.SessionManager --type=method_call \
                            --print-reply --reply-timeout=4000 \
                            /org/xfce/SessionManager org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
                        reason="xfce4-session (PID $xfce_pid) nao respondeu ao D-Bus Peer.Ping em 4s"
                    fi
                fi
            fi
            ;;
        FATAL|EXITED|BACKOFF)
            reason="servico xfce-21 em estado $sup_state no supervisord"
            ;;
        *)
            return 0
            ;;
    esac

    if [ -z "$reason" ]; then
        XFCE_FAIL_COUNT=0
        return 0
    fi

    XFCE_FAIL_COUNT=$((XFCE_FAIL_COUNT + 1))
    log "Falha detectada no XFCE (${XFCE_FAIL_COUNT}/${XFCE_FAIL_THRESHOLD}): ${reason} | pids=$(read_pids_usage)"

    local now
    now=$(date +%s)
    if [ "$XFCE_FAIL_COUNT" -ge "$XFCE_FAIL_THRESHOLD" ] && [ $(( now - LAST_XFCE_RESTART )) -ge "$XFCE_RESTART_COOLDOWN" ]; then
        (
            flock -n 9 || { log "Recuperacao ja em andamento (lock ocupado); pulando."; exit 0; }
            log "Executando recuperacao automatica de xfce-21 (sem tocar em x-server-21/sunshine)..."
            wake_stopped_xfce_21
            if [ "$sup_state" = "FATAL" ] || [ "$sup_state" = "EXITED" ]; then
                supervisorctl start xfce-21 || true
            else
                supervisorctl restart xfce-21 || true
            fi
            log "Recuperacao concluida | status=$(supervisorctl status xfce-21 2>/dev/null) | pids=$(read_pids_usage)"
        ) 9>"$LOCK_FILE"
        LAST_XFCE_RESTART="$now"
        XFCE_FAIL_COUNT=0
    fi
}

check_stuck_wine_mono_20() {
    local scan has_mono wine20_pids
    # Usa setpriv para ler /proc/<pid>/environ do usuario sem CAP_SYS_PTRACE; nunca toca em DISPLAY=:21
    scan=$(setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --clear-groups bash -c '
        for p in /proc/[0-9]*; do
            pid="${p#/proc/}"
            [ -r "$p/environ" ] || continue
            grep -qz "^DISPLAY=:20$" "$p/environ" 2>/dev/null || continue
            cmd=$(tr "\0" " " < "$p/cmdline" 2>/dev/null || true)
            low=$(printf "%s" "$cmd" | tr "A-Z" "a-z")
            case "$low" in
                *control.exe*install_mono*)
                    etimes=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d " ")
                    if [[ "$etimes" =~ ^[0-9]+$ ]] && [ "$etimes" -ge 120 ]; then
                        echo "MONO $pid"
                    fi
                    ;;
                *services.exe*|*plugplay.exe*|*explorer.exe*|*svchost.exe*|*rpcss.exe*|*winedevice.exe*|*control.exe*)
                    echo "WINE20 $pid"
                    ;;
            esac
        done
    ' 2>/dev/null || true)

    has_mono=$(printf '%s\n' "$scan" | awk '$1=="MONO"{c++} END{print c+0}')
    if [ "$has_mono" -eq 0 ]; then
        return 0
    fi
    wine20_pids=$(printf '%s\n' "$scan" | awk '{print $2}' | tr '\n' ' ')
    if [ -n "${wine20_pids// /}" ]; then
        (
            flock -n 9 || exit 0
            local before after
            before=$(read_pids_usage)
            log "Limpando instalador Wine Mono travado no DISPLAY=:20 (>=120s): PIDs ${wine20_pids}| pids=${before}"
            # shellcheck disable=SC2086
            kill -CONT $wine20_pids 2>/dev/null || true
            # shellcheck disable=SC2086
            kill -TERM $wine20_pids 2>/dev/null || true
            sleep 2
            # shellcheck disable=SC2086
            kill -KILL $wine20_pids 2>/dev/null || true
            after=$(read_pids_usage)
            log "Limpeza Wine Mono (:20) concluida | pids=${before} -> ${after}"
        ) 9>"$LOCK_FILE"
    fi
}

check_orphan_wine() {
    # Usa ps -ww sem coluna comm para evitar truncamento de caminhos longos e deslocamento por espacos
    local scan active_count daemon_pids
    scan=$(ps -u "$TARGET_USER" -ww -eo pid=,stat=,etimes=,args= 2>/dev/null | awk '
    {
        pid=$1; stat=$2; etimes=$3;
        sub(/^[ \t]*[0-9]+[ \t]+[^ \t]+[ \t]+[0-9]+[ \t]+/, "");
        args=$0;
        low=tolower(args);
        split(args, tok, /[ \t]+/);
        first=tolower(tok[1]);
        base=first; sub(/^.*[\/\\]/, "", base);

        # Ignora shells, utilitarios e editores para nao haver falso positivo em texto de comandos
        if (base ~ /^(awk|mawk|gawk|grep|egrep|fgrep|sed|bash|sh|dash|zsh|tail|less|cat|vim|nano|code|antigravity|ps|su|sudo)$/) {
            next;
        }

        # Launcher Proton ou Steam reaper ativo => jogo/prefixo em uso
        if ((base ~ /^python[0-9.]*$/ && low ~ /\/proton[ \t]+(run|waitforexitandrun)([ \t]|$)/) ||
            (base == "reaper" && low ~ /steamlaunch/)) {
            print "ACTIVE " pid;
            next;
        }

        # wineserver eh daemon de infraestrutura Wine
        if (base == "wineserver") {
            print "DAEMON " pid;
            next;
        }

        # Qualquer binario .exe (incluindo zombies multi-thread [xalia.exe] <defunct>)
        if (low ~ /\.exe([ \t]|$)/ || low ~ /^\[.*\.exe\]/) {
            if (low ~ /(^|[\/\\\[\] \t])(winedevice|services|plugplay|svchost|lsass|rpcss|explorer|tabtip|xalia|conhost|crashpad_handler|winemenubuilder|wineboot)\.exe([\] \t]|$)/) {
                print "DAEMON " pid;
            } else {
                print "ACTIVE " pid;
            }
        }
    }')

    active_count=$(printf '%s\n' "$scan" | awk '$1=="ACTIVE"{c++} END{print c+0}')
    daemon_pids=$(printf '%s\n' "$scan" | awk '$1=="DAEMON"{print $2}' | tr '\n' ' ')

    if [ "$active_count" -gt 0 ] || [ -z "${daemon_pids// /}" ]; then
        ORPHAN_WINE_TICKS=0
        return 0
    fi

    ORPHAN_WINE_TICKS=$((ORPHAN_WINE_TICKS + 1))
    if [ "$ORPHAN_WINE_TICKS" -ge "$ORPHAN_WINE_THRESHOLD" ]; then
        (
            flock -n 9 || exit 0
            local before after
            before=$(read_pids_usage)
            log "Limpando daemons orfaos do Wine/Proton sem jogo ativo ha $((ORPHAN_WINE_TICKS * CHECK_INTERVAL))s: PIDs ${daemon_pids}| pids=${before}"
            # shellcheck disable=SC2086
            kill -CONT $daemon_pids 2>/dev/null || true
            # shellcheck disable=SC2086
            kill -TERM $daemon_pids 2>/dev/null || true
            sleep 3
            # shellcheck disable=SC2086
            kill -KILL $daemon_pids 2>/dev/null || true
            sleep 1
            after=$(read_pids_usage)
            log "Limpeza Wine concluida | pids=${before} -> ${after}"
        ) 9>"$LOCK_FILE"
        ORPHAN_WINE_TICKS=0
    fi
}

trap 'log "Watchdog encerrado por sinal."; exit 0' TERM INT

log "Iniciado (intervalo=${CHECK_INTERVAL}s, pids=$(read_pids_usage))."
while true; do
    if [ ! -f "$PAUSE_FILE" ]; then
        check_pids_pressure
        check_xfce_health
        check_orphan_wine
        check_stuck_wine_mono_20
    fi
    sleep "$CHECK_INTERVAL" &
    wait $!
done
