#!/bin/bash
# fix-luatools-hosts.sh — Garante rota funcional para lua.tools sem usar sed -i (Docker bind-mount)
set -u

mkdir -p /var/lock
exec 9>/var/lock/fix-luatools-hosts.lock
flock -w 5 9 || exit 0

TARGET_IP="${LUATOOLS_IP:-104.21.30.1}"
if ! grep -qE '[[:space:]]lua\.tools([[:space:]]|$)' /etc/hosts 2>/dev/null; then
  TMP_HOSTS="$(mktemp /tmp/hosts.clean.XXXXXX)"
  trap 'rm -f "$TMP_HOSTS"' EXIT
  cp /etc/hosts "$TMP_HOSTS"
  echo "${TARGET_IP} lua.tools" >> "$TMP_HOSTS"
  cat "$TMP_HOSTS" > /etc/hosts
fi
