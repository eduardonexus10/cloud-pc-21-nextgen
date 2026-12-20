#!/usr/bin/env bash
# Sincronizador de Saves Imortais (Ludusavi v0.31.0 + rclone) para hook ou boot
set -euo pipefail

ACTION="${1:-backup}"
REMOTE="${RCLONE_SAVES_REMOTE:-gdrive-transferencia:save dos jogos/ludusavi}"
LOCAL_DIR="${LUDUSAVI_BACKUP_DIR:-/home/user/ludusavi-backup}"
mkdir -p "$LOCAL_DIR"

case "$ACTION" in
  restore)
    echo "[Saves Imortais] Baixando saves de $REMOTE -> $LOCAL_DIR..."
    rclone copy "$REMOTE" "$LOCAL_DIR" --transfers 6 --checkers 8 --fast-list || true
    runuser -u user -- ludusavi restore --force --path "$LOCAL_DIR" || true
    ;;
  backup)
    echo "[Saves Imortais] Fazendo snapshot via Ludusavi -> $LOCAL_DIR..."
    runuser -u user -- ludusavi backup --force --path "$LOCAL_DIR"
    echo "[Saves Imortais] Enviando para $REMOTE..."
    rclone sync "$LOCAL_DIR" "$REMOTE" --transfers 6 --checkers 8 --fast-list
    ;;
  *)
    echo "Uso: $0 [restore|backup]"
    exit 1
    ;;
esac
