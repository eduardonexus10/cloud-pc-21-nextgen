#!/bin/bash
# fix-luatools-hosts.sh — Garante rota funcional para lua.tools sem usar sed -i (Docker bind-mount)
set -u

TARGET_IP="${LUATOOLS_IP:-104.21.30.1}"
if ! grep -qE '[[:space:]]lua\.tools([[:space:]]|$)' /etc/hosts 2>/dev/null; then
  cp /etc/hosts /tmp/hosts.clean
  echo "${TARGET_IP} lua.tools" >> /tmp/hosts.clean
  cat /tmp/hosts.clean > /etc/hosts
  rm -f /tmp/hosts.clean
fi
