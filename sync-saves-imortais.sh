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
    chown -Rh user:root "$LOCAL_DIR" 2>/dev/null || true
    runuser -u user -- ludusavi restore --force --path "$LOCAL_DIR" || true
    chown -Rh user:root "$LOCAL_DIR" 2>/dev/null || true
    ;;
  backup)
    echo "[Saves Imortais] Fazendo snapshot via Ludusavi -> $LOCAL_DIR..."
    chown -Rh user:root "$LOCAL_DIR" 2>/dev/null || true
    runuser -u user -- ludusavi backup --force --path "$LOCAL_DIR"
    chown -Rh user:root "$LOCAL_DIR" 2>/dev/null || true
    if [ -z "$(find "$LOCAL_DIR" -mindepth 1 -print -quit 2>/dev/null)" ]; then
      echo "[Saves Imortais] AVISO: backup local vazio; abortando envio para proteger o Drive." >&2
      exit 1
    fi
    echo "[Saves Imortais] Enviando (nao destrutivo) para $REMOTE..."
    rclone copy "$LOCAL_DIR" "$REMOTE" --transfers 6 --checkers 8 --fast-list
    ;;
  *)
    echo "Uso: $0 [restore|backup]"
    exit 1
    ;;
esac
