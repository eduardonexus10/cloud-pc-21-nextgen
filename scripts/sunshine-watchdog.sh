#!/bin/bash
# sunshine-watchdog.sh — Cron 1/min; respeita parada manual (/tmp/sunshine-manual-stop)
[ -f /tmp/sunshine-manual-stop ] && exit 0
pgrep -x sunshine >/dev/null 2>&1 && exit 0
[ -x /home/user/religar-sunshine.sh ] && /home/user/religar-sunshine.sh >/dev/null 2>&1
