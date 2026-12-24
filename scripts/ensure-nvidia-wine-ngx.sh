#!/bin/bash
# ensure-nvidia-wine-ngx.sh — Baixa e instala APENAS _nvngx.dll e nvngx.dll oficiais
# correspondentes a versao exata do driver NVIDIA do host (containers Vast.ai omitem wine NGX).
set -euo pipefail

mkdir -p /var/lock
exec 9>/var/lock/nvngx-setup.lock
flock -n 9 || exit 0

command -v nvidia-smi >/dev/null 2>&1 || exit 0
DRV="$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n1 | tr -d '[:space:]')"
[ -n "$DRV" ] || exit 0

DEST_DIR="/usr/lib/x86_64-linux-gnu/nvidia/wine"
STAMP="${DEST_DIR}/.driver_version"
VODKA_SYS32="/home/user/.local/share/vodka/proton/pfx/drive_c/windows/system32"
COMPAT_ROOT="/home/user/.steam/debian-installation/steamapps/compatdata"

sync_prefixes() {
  local targets=("$VODKA_SYS32")
  if [ -d "$COMPAT_ROOT" ]; then
    for d in "$COMPAT_ROOT"/*/pfx/drive_c/windows/system32; do
      [ -d "$d" ] && targets+=("$d")
    done
  fi
  for sys32 in "${targets[@]}"; do
    [ -d "$sys32" ] || continue
    for fn in _nvngx.dll nvngx.dll; do
      if [ -f "${DEST_DIR}/${fn}" ] && [ ! -f "${sys32}/${fn}" ]; then
        install -m 0755 -o user -g root "${DEST_DIR}/${fn}" "${sys32}/${fn}" || true
      fi
    done
  done
}

if [ -s "${DEST_DIR}/_nvngx.dll" ] && [ -s "${DEST_DIR}/nvngx.dll" ] && \
   [ -f "$STAMP" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$DRV" ]; then
  sync_prefixes
  echo "[nvngx] Ja instalado para driver ${DRV}."
  exit 0
fi

# Checar espaco livre em /tmp (exige >= 2048 MB antes de baixar e extrair o pacote NVIDIA)
TMP_FREE_MB="$(df -Pm /tmp 2>/dev/null | awk 'NR==2{print $4}' || echo 0)"
if [ "${TMP_FREE_MB:-0}" -lt 2048 ]; then
  echo "[nvngx] AVISO: espaco insuficiente em /tmp (${TMP_FREE_MB:-0} MB < 2048 MB); pulando download NGX." >&2
  exit 0
fi

LOW_PRIO=(nice -n 19)
if command -v ionice >/dev/null 2>&1 && ionice -c 3 true 2>/dev/null; then
  LOW_PRIO=(nice -n 19 ionice -c 3)
fi

TMP_DIR="$(mktemp -d /tmp/nvngx_dl.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

URLS=(
  "https://us.download.nvidia.com/XFree86/Linux-x86_64/${DRV}/NVIDIA-Linux-x86_64-${DRV}.run"
  "https://download.nvidia.com/XFree86/Linux-x86_64/${DRV}/NVIDIA-Linux-x86_64-${DRV}.run"
  "https://us.download.nvidia.com/tesla/${DRV}/NVIDIA-Linux-x86_64-${DRV}.run"
)

DOWNLOADED=0
for u in "${URLS[@]}"; do
  if "${LOW_PRIO[@]}" curl -fSL --retry 2 --connect-timeout 15 --max-time 240 -o "${TMP_DIR}/nv.run" "$u"; then
    DOWNLOADED=1
    echo "[nvngx] Baixado de ${u}"
    break
  fi
done

if [ "$DOWNLOADED" -ne 1 ]; then
  echo "[nvngx] AVISO: nao foi possivel baixar o pacote do driver ${DRV}." >&2
  exit 0
fi

"${LOW_PRIO[@]}" sh "${TMP_DIR}/nv.run" --extract-only --target "${TMP_DIR}/extracted" >/dev/null
mkdir -p "$DEST_DIR"

FOUND=0
for fn in _nvngx.dll nvngx.dll; do
  src="$(find "${TMP_DIR}/extracted" -maxdepth 3 -type f -name "$fn" | head -n1 || true)"
  if [ -n "$src" ]; then
    install -m 0755 -o root -g root "$src" "${DEST_DIR}/${fn}"
    FOUND=$((FOUND + 1))
  fi
done

if [ "$FOUND" -ge 2 ]; then
  printf '%s\n' "$DRV" > "$STAMP"
  chmod 0644 "$STAMP"
  sync_prefixes
  echo "[nvngx] OK: _nvngx.dll e nvngx.dll instalados para driver ${DRV}."
else
  echo "[nvngx] AVISO: arquivos NGX incompletos no pacote ${DRV} (encontrados=${FOUND})." >&2
fi
