#!/usr/bin/env bash
# entrypoint-cloud21.sh — Compativel com modo Entrypoint e modo SSH/onstart da Vast.ai
set -euo pipefail

/usr/local/bin/cloudpc-autoboot.sh >> /var/log/cloudpc-autoboot.log 2>&1 || true

# Opcional: restaurar saves caso rclone.conf tenha sido fornecido pelo cofre local
if [ -f /root/.config/rclone/rclone.conf ] || [ -f /home/user/.config/rclone/rclone.conf ]; then
  /usr/local/bin/sync-saves-imortais.sh restore >/var/log/sync-saves-boot.log 2>&1 || true
fi

echo "[cloud-pc-21-nextgen] Boot concluido em :21! Logs: /var/log/cloudpc-autoboot.log | /home/user/sunshine.log"
touch /home/user/sunshine.log
exec tail -F /home/user/sunshine.log
