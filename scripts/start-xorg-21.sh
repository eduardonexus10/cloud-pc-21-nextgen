#!/bin/bash
# start-xorg-21.sh — Sobe Xorg :21 NVIDIA com BusID dinamico e modo 1080p/4k
set -euo pipefail

MODE="1080p"
if [ -f /etc/X11/res-21.conf ]; then
  # shellcheck disable=SC1091
  . /etc/X11/res-21.conf || true
fi

if [ "$MODE" = "4k" ]; then
  VIRT_RES="3840 2160"
else
  VIRT_RES="1920 1080"
fi

BUS_HEX="$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader | head -n1 | cut -d: -f2-)"
B=$((16#${BUS_HEX%%:*}))
REST="${BUS_HEX#*:}"
D=$((16#${REST%%.*}))
F=$((16#${REST#*.}))

cat > /etc/X11/xorg-21.conf <<XORG
Section "ServerLayout"
    Identifier "Layout0"
    Screen 0 "Screen0" 0 0
    Option "AutoAddDevices" "false"
EndSection
Section "ServerFlags"
    Option "BlankTime" "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime" "0"
EndSection
Section "Device"
    Identifier "Device0"
    Driver "nvidia"
    BusID "PCI:${B}:${D}:${F}"
    Option "UseDisplayDevice" "None"
    Option "AllowEmptyInitialConfiguration" "True"
EndSection
Section "Screen"
    Identifier "Screen0"
    Device "Device0"
    DefaultDepth 24
    SubSection "Display"
        Depth 24
        Virtual ${VIRT_RES}
    EndSubSection
EndSection
XORG

exec /usr/bin/Xorg :21 -config /etc/X11/xorg-21.conf -noreset -novtswitch -sharevts -nolisten tcp -ac
