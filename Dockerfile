# Dockerfile — Cloud PC 21 NextGen (Camada 1: 100% publica, ZERO segredos, OCI zstd)
# Base Vast.ai garante compatibilidade de nvidia_drv.so no Xorg :21 em qualquer host.
# Nenhuma senha, token, chave, cookie, rclone.conf ou cakey.pem entra nesta imagem.
FROM vastai/linux-desktop:cuda-12.9-ubuntu24.04-2026-10-23

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=pt_BR.UTF-8 \
    LC_ALL=pt_BR.UTF-8 \
    TZ=America/Sao_Paulo \
    NVIDIA_DRIVER_CAPABILITIES=all

# 1. APT IPv4 rapido + pacotes base, i386, XFCE4/Win11, Nemo, picom, dnsmasq, PipeWire, age, sqlite3
RUN printf 'Acquire::ForceIPv4 "true";\nAcquire::http::Timeout "15";\nAcquire::https::Timeout "15";\nAcquire::Retries "2";\n' > /etc/apt/apt.conf.d/99-fast-ipv4 && \
    dpkg --add-architecture i386 && \
    apt-get update && apt-get install -y --no-install-recommends \
      -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
      ca-certificates curl wget git sudo unzip zstd xz-utils jq rsync sqlite3 age \
      gcc make build-essential dbus-x11 ffmpeg dnsmasq \
      xserver-xorg-core x11-xserver-utils x11-utils xdotool wmctrl xinput xclip xcape \
      libx11-dev libxrandr-dev libxtst-dev \
      xfce4 xfce4-terminal xfce4-whiskermenu-plugin xfce4-notifyd xfce4-screenshooter \
      xfce4-genmon-plugin xfce4-clipman-plugin \
      gnome-text-editor gnome-system-monitor gnome-calculator \
      libcurl4-openssl-dev libssl-dev libluajit-5.1-dev pkg-config \
      gtk2-engines-murrine sassc fonts-inter language-pack-pt language-pack-gnome-pt \
      hunspell-pt-br locales tzdata gvfs gvfs-daemons gvfs-backends gvfs-fuse \
      dconf-cli xdg-desktop-portal-gtk picom nemo feh rofi yad papirus-icon-theme \
      tumbler ffmpegthumbnailer pavucontrol libadwaita-1-0 libgtk-4-1 libgraphene-1.0-0 libdisplay-info1 \
      pipewire pipewire-audio-client-libraries wireplumber libspa-0.2-modules pulseaudio-utils \
      vulkan-tools libvulkan1 libvulkan1:i386 libgl1 libgl1:i386 mesa-utils libxnvctrl0 vkbasalt gamemode \
      libcap2-bin iproute2 \
      labwc wlr-randr waybar swaybg xwayland grim fuzzel wofi wl-clipboard \
      gir1.2-gtklayershell-0.1 python3-gi python3-gi-cairo gir1.2-gtk-3.0 \
      libwayland-dev libwayland-bin wayland-protocols libxkbcommon-dev \
    && locale-gen pt_BR.UTF-8 en_US.UTF-8 \
    && update-locale LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt LC_ALL=pt_BR.UTF-8 \
    && ln -snf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime \
    && echo "America/Sao_Paulo" > /etc/timezone \
    && rm -rf /var/lib/apt/lists/*

# 2. Usuario 'user' com limits altos, sem HOME=/root, e 15 servicos ociosos + ollama desativados
RUN (id -u user >/dev/null 2>&1 || useradd -m -u 1001 -s /bin/bash user) && \
    usermod -aG video,render user && \
    sed -i '/^HOME=\/root$/d; /^DISPLAY=:20$/d; /^KDE_/d; /^KWIN_/d; /^DESKTOP_SESSION=plasma$/d; /^XDG_CURRENT_DESKTOP=KDE$/d; /^PIPEWIRE_LATENCY=128\/48000$/d' /etc/environment 2>/dev/null || true && \
    printf 'DISPLAY=:21\nXDG_CURRENT_DESKTOP=XFCE\nXDG_SESSION_DESKTOP=xfce\nDESKTOP_SESSION=xfce\nPIPEWIRE_LATENCY=480/48000\n' >> /etc/environment && \
    rm -f /etc/xdg/autostart/picom.desktop && \
    ([ -f /opt/supervisor-scripts/pipewire.sh ] && sed -i 's|socket="/tmp/.X11-unix/X\${DISPLAY#\*:}"|socket="/tmp/.X11-unix/X21"|g' /opt/supervisor-scripts/pipewire.sh || true) && \
    for pcf in /etc/supervisor/conf.d/pipewire.conf /etc/supervisor/conf.d/pipewire-pulse.conf /etc/supervisor/conf.d/wireplumber.conf; do \
      [ -f "$pcf" ] && sed -i 's|HOME="/home/user",PROC_NAME=|HOME="/home/user",DISPLAY=":21",XDG_RUNTIME_DIR="/run/user/1001",PROC_NAME=|g' "$pcf" || true; \
    done && \
    ([ -f /etc/supervisor/conf.d/dbus-session.conf ] && sed -i 's|HOME=/root|HOME=/home/user|g' /etc/supervisor/conf.d/dbus-session.conf || true) && \
    ([ -f /etc/supervisor/conf.d/lactd.conf ] && sed -i 's/^autostart=.*/autostart=false/' /etc/supervisor/conf.d/lactd.conf || true) && \
    for svc in caddy coturn guacd instance_portal jupyter kde pyworker selkies syncthing tensorboard tomcat tunnel_manager vgl-desktop-patcher x11vnc x-server ollama; do \
      [ -f "/etc/supervisor/conf.d/${svc}.conf" ] && sed -i 's/^autostart=.*/autostart=false/' "/etc/supervisor/conf.d/${svc}.conf" || true; \
    done && \
    mkdir -p /home/user/.config/xdg-desktop-portal /etc/security/limits.d /etc/X11 /etc/dnsmasq.d /var/lib/tailscale /run/tailscale && \
    printf '[preferred]\ndefault=gtk\n' > /home/user/.config/xdg-desktop-portal/portals.conf && \
    printf 'user soft nofile 524288\nuser hard nofile 1048576\n' > /etc/security/limits.d/99-cloudpc.conf && \
    echo 'MODE="4k"' > /etc/X11/res-21.conf

# 3. Ferramentas: rclone, Ludusavi v0.31.0, Tailscale, MangoHud v0.8.4
RUN curl -fsSL https://downloads.rclone.org/rclone-current-linux-amd64.zip -o /tmp/rclone.zip && \
    unzip -oq /tmp/rclone.zip -d /tmp/rclone && \
    install -m 0755 /tmp/rclone/rclone-*/rclone /usr/local/bin/rclone && \
    rm -rf /tmp/rclone* && \
    curl -fsSL https://github.com/mtkennerly/ludusavi/releases/download/v0.31.0/ludusavi-v0.31.0-linux.tar.gz -o /tmp/lud.tar.gz && \
    tar -xzf /tmp/lud.tar.gz -C /usr/local/bin ludusavi && chmod 0755 /usr/local/bin/ludusavi && rm -f /tmp/lud.tar.gz && \
    curl -fsSL "https://github.com/flightlessmango/MangoHud/releases/download/v0.8.4/MangoHud-0.8.4.r0.g992103e.tar.gz" -o /tmp/mh.tar.gz && \
    mkdir -p /tmp/mh && tar -xzf /tmp/mh.tar.gz -C /tmp/mh && \
    MH_DIR="$(dirname "$(find /tmp/mh -name mangohud-setup.sh | head -n1)")" && \
    ([ -f "$MH_DIR/MangoHud-package.tar" ] && tar -xf "$MH_DIR/MangoHud-package.tar" -C "$MH_DIR" || true) && \
    (cd "$MH_DIR" && bash ./mangohud-setup.sh install) && \
    command -v mangohud >/dev/null && ls /usr/share/vulkan/implicit_layer.d/*MangoHud*.json >/dev/null && \
    rm -rf /tmp/mh* && \
    curl -fsSL https://tailscale.com/install.sh | sh && \
    rm -rf /var/lib/apt/lists/*

# 4. Sunshine (Ubuntu 24.04) + setcap -r (permite LD_PRELOAD em container)
RUN curl -fsSL "https://github.com/SunshineStream/Sunshine/releases/download/v2026.914.233613/sunshine_2026.914.233613-1%2Bubuntu24.04_amd64.deb" -o /tmp/sunshine.deb && \
    apt-get update && apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" /tmp/sunshine.deb && \
    rm -f /tmp/sunshine.deb && rm -rf /var/lib/apt/lists/* && \
    (setcap -r /usr/bin/sunshine || true)

# 5. Google Chrome, Discord e Steam base (steam_latest.deb + steam-libs:i386)
RUN curl -fsSL https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb -o /tmp/chrome.deb && \
    apt-get update && apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" /tmp/chrome.deb && rm -f /tmp/chrome.deb && \
    (curl -fsSL "https://discord.com/api/download?platform=linux&format=deb" -o /tmp/discord.deb && \
      apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" /tmp/discord.deb && rm -f /tmp/discord.deb || true) && \
    (echo steam steam/question select "I AGREE" | debconf-set-selections && \
      echo steam steam/license note '' | debconf-set-selections && \
      curl -fsSL "https://cdn.akamai.steamstatic.com/client/installer/steam.deb" -o /tmp/steam.deb && \
      apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" /tmp/steam.deb && \
      (apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" steam-libs:i386 || true) && \
      rm -f /tmp/steam.deb || true) && \
    rm -rf /var/lib/apt/lists/*

# 6. GE-Proton11-19-x86_64 (sem require_tool_appid) e symlink compatibilitytools.d
RUN mkdir -p /home/user/.local/share/Steam/compatibilitytools.d /home/user/.steam/debian-installation && \
    curl -fsSL "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/GE-Proton11-19/GE-Proton11-19-x86_64.tar.gz" -o /tmp/gep.tar.gz && \
    tar -xzf /tmp/gep.tar.gz -C /home/user/.local/share/Steam/compatibilitytools.d && \
    rm -f /tmp/gep.tar.gz && \
    TMF=$(find /home/user/.local/share/Steam/compatibilitytools.d/GE-Proton11-19* -maxdepth 2 -name toolmanifest.vdf 2>/dev/null | head -n1 || true) && \
    ([ -n "$TMF" ] && sed -i '/require_tool_appid/d' "$TMF" || true) && \
    ln -sfn /home/user/.local/share/Steam/compatibilitytools.d /home/user/.steam/debian-installation/compatibilitytools.d && \
    ([ -f /usr/lib/steam/bootstraplinux_ubuntu12_32.tar.xz ] && tar --skip-old-files -xJf /usr/lib/steam/bootstraplinux_ubuntu12_32.tar.xz -C /home/user/.steam/debian-installation || true) && \
    ln -sfn /home/user/.steam/debian-installation /home/user/.steam/steam && \
    ln -sfn /home/user/.steam/debian-installation /home/user/.steam/root && \
    ln -sfn /home/user/.steam/debian-installation/ubuntu12_32 /home/user/.steam/bin32 && \
    ln -sfn /home/user/.steam/bin32 /home/user/.steam/bin && \
    ln -sfn /home/user/.steam/debian-installation/linux32 /home/user/.steam/sdk32 && \
    ln -sfn /home/user/.steam/debian-installation/linux64 /home/user/.steam/sdk64 && \
    mkdir -p /home/user/.local/share/steamrt-bypass/pressure-vessel/bin /home/user/.local/share/steamrt-bypass/pressure-vessel/libexec/steam-runtime-tools-0 /home/user/.local/share/steamrt-bypass/bin && \
    printf '#!/bin/sh\nexit 0\n' > /home/user/.local/share/steamrt-bypass/bin/steam-runtime-check-requirements && \
    printf '#!/bin/sh\nexit 0\n' > /home/user/.local/share/steamrt-bypass/pressure-vessel/bin/steam-runtime-check-requirements && \
    printf '#!/bin/bash\nexport container=pressure-vessel\nexec "/home/user/.local/share/steamrt-bypass/_v2-entry-point" "$@"\n' > /home/user/.local/share/steamrt-bypass/pressure-vessel/libexec/steam-runtime-tools-0/srt-client-container && \
    chmod 0755 /home/user/.local/share/steamrt-bypass/bin/steam-runtime-check-requirements /home/user/.local/share/steamrt-bypass/pressure-vessel/bin/steam-runtime-check-requirements /home/user/.local/share/steamrt-bypass/pressure-vessel/libexec/steam-runtime-tools-0/srt-client-container && \
    printf '#!/bin/bash\nwhile [ "$#" -gt 0 ]; do case "$1" in --) shift; break;; --*) shift;; *) break;; esac; done\nexec "$@"\n' > /home/user/.local/share/steamrt-bypass/pressure-vessel/bin/pressure-vessel-unruntime && \
    chmod 0755 /home/user/.local/share/steamrt-bypass/pressure-vessel/bin/pressure-vessel-unruntime && \
    printf '#!/bin/sh\nexport DISPLAY="${DISPLAY:-:21}"\nexport XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"\n[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/dbus/session_bus_socket" ] && export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/dbus/session_bus_socket"\nexec xfce4-panel --plugin-event=shopno-menu:popup:bool:true "$@"\n' > /usr/local/bin/xfce4-popup-shopno-menu && \
    chmod 0755 /usr/local/bin/xfce4-popup-shopno-menu && \
    touch /home/user/.steam/debian-installation/.cef-enable-remote-debugging

# 7. Compilar shims NVENC (0x201/0x214/0x215), glFlush->glFinish (wlroots/Xwayland) e libXrandr.so.2 dinamico (1080p/4k)
COPY shims/nvenc_container_fix.c /usr/local/lib/nvenc_container_fix.c
COPY shims/wlroots_glfinish_shim.c /usr/local/lib/wlroots_glfinish_shim.c
COPY shims/xrandr_shim.c /usr/local/lib/sunshine_libs/xrandr_shim.c
RUN mkdir -p /usr/local/lib/sunshine_libs /usr/local/src/moonlight-gamepad && \
    gcc -shared -fPIC -O2 -pthread /usr/local/lib/nvenc_container_fix.c -o /usr/local/lib/nvenc_container_fix.so -ldl && \
    gcc -shared -fPIC -O2 -pthread /usr/local/lib/wlroots_glfinish_shim.c -o /usr/local/lib/wlroots_glfinish_shim.so -ldl && \
    chmod 0755 /usr/local/lib/wlroots_glfinish_shim.so && \
    gcc -shared -fPIC -O2 /usr/local/lib/sunshine_libs/xrandr_shim.c -o /usr/local/lib/sunshine_libs/libXrandr.so.2 -ldl -lX11 -pthread && \
    ln -sf /usr/local/lib/sunshine_libs/libXrandr.so.2 /usr/local/lib/sunshine_libs/libXrandr.so

# 8a. Embutir tema Win11 publico (Fluent-round-Dark, Win11-dark, Fluent cursors, Shopno Menu/QS)
RUN set -e; \
    ln -sf /usr/bin/picom /usr/local/bin/picom; \
    curl -fsSL --retry 3 "https://ppa.launchpadcontent.net/xubuntu-dev/extras/ubuntu/pool/main/x/xfce4-docklike-plugin/xfce4-docklike-plugin_0.4.2-0ppa1~bpo24.04_amd64.deb" -o /tmp/docklike.deb; \
    curl -fsSL --retry 3 "https://github.com/fa-saikat/xfce4-shopno-menu-plugin/releases/download/v0.3.0/xfce4-shopno-menu-plugin_0.3.0-1.ubuntu24.04_amd64.deb" -o /tmp/shopno-menu.deb; \
    curl -fsSL --retry 3 "https://github.com/fa-saikat/xfce4-shopno-quicksettings-plugin/releases/download/v0.6.0/xfce4-shopno-quicksettings-plugin_0.6.0-1.ubuntu24.04_amd64.deb" -o /tmp/shopno-qs.deb; \
    apt-get update && apt-get install -y --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" /tmp/docklike.deb /tmp/shopno-menu.deb /tmp/shopno-qs.deb; \
    rm -rf /tmp/docklike.deb /tmp/shopno-menu.deb /tmp/shopno-qs.deb /var/lib/apt/lists/*; \
    git clone --depth 1 https://github.com/vinceliuice/Fluent-gtk-theme.git /tmp/fluent-gtk; \
    bash /tmp/fluent-gtk/install.sh -d /usr/share/themes -t default -c dark --tweaks round; \
    rm -rf /tmp/fluent-gtk; \
    git clone --depth 1 https://github.com/yeyushengfan258/Win11-icon-theme.git /tmp/win11-icons; \
    bash /tmp/win11-icons/install.sh -d /usr/share/icons -t default; \
    rm -rf /tmp/win11-icons; \
    git clone --depth 1 --filter=blob:none --sparse https://github.com/vinceliuice/Fluent-icon-theme.git /tmp/fluent-cur; \
    git -C /tmp/fluent-cur sparse-checkout set cursors; \
    mkdir -p /usr/share/icons; \
    cp -r /tmp/fluent-cur/cursors/dist /usr/share/icons/Fluent-cursors; \
    cp -r /tmp/fluent-cur/cursors/dist-dark /usr/share/icons/Fluent-dark-cursors; \
    rm -rf /tmp/fluent-cur; \
    test -d /usr/share/themes/Fluent-round-Dark; \
    test -d /usr/share/icons/Win11-dark; \
    test -d /usr/share/icons/Fluent-dark-cursors

# 8b. Pre-instalar binarios limpos de slsteam-moon (compilado da branch mais nova) + Lumen + LuaTools (0% sessoes/tokens)
RUN su -s /bin/bash user -c 'export HOME=/home/user USER=user LOGNAME=user LANG=pt_BR.UTF-8 PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/home/user/.local/bin"; curl -fsSL https://raw.githubusercontent.com/swwayps/luatools-moon/main/install.sh | bash' </dev/null || true && \
    git clone --depth 1 -b slsteam-moon https://github.com/swwayps/slsteam-moon.git /tmp/slsm && \
    PKG_CONFIG_PATH=/usr/lib/x86_64-linux-gnu/pkgconfig make -C /tmp/slsm -j"$(nproc)" build && \
    mkdir -p /home/user/.local/share/SLSsteam && \
    install -m 0755 -o user -g root /tmp/slsm/bin/SLSsteam.so /home/user/.local/share/SLSsteam/SLSsteam.so && \
    install -m 0755 -o user -g root /tmp/slsm/bin/pattern-refresh /home/user/.local/share/SLSsteam/pattern-refresh && \
    rm -rf /tmp/slsm && \
    test -s /home/user/.local/share/SLSsteam/SLSsteam.so && test -s /home/user/.local/share/SLSsteam/pattern-refresh && \
    ([ -f /home/user/.local/share/SLSsteam/path/steam ] && chmod 0755 /home/user/.local/share/SLSsteam/path/steam || true) && \
    rm -f /home/user/.local/share/Lumen/luatools/backend/data/lua_tools_auth.json \
      /home/user/.steam/steam.pid /home/user/.steam/steam.pipe /home/user/.steam/starting /home/user/.steam/debian-installation/.crash && \
    rm -rf /home/user/.config/SLSsteam/config.yaml /home/user/.steam/debian-installation/config/stplug-in && \
    chown -Rh user:root /home/user

# 8c. Embutir ERPT-BR v0.9.7 (Dublagem PT-BR completa Elden Ring 1.17.1 - Linux x86_64)
RUN rm -rf /opt/erpt-br /tmp/erpt-br-stage /tmp/erpt-br.tar.gz && \
    mkdir -p /tmp/erpt-br-stage /opt/erpt-br /home/user/Desktop && \
    curl -fsSL --retry 3 "https://github.com/lorepamplona/ERPT-BR/releases/download/v0.9.7/ERPT-BR-v0.9.7-Linux-x86_64.tar.gz" -o /tmp/erpt-br.tar.gz && \
    tar -xzf /tmp/erpt-br.tar.gz -C /tmp/erpt-br-stage && \
    rm -f /tmp/erpt-br.tar.gz && \
    ENTRIES=(/tmp/erpt-br-stage/*) && \
    if [ "${#ENTRIES[@]}" -eq 1 ] && [ -d "${ENTRIES[0]}" ]; then \
      mv "${ENTRIES[0]}"/* /opt/erpt-br/ && \
      (mv "${ENTRIES[0]}"/.[!.]* /opt/erpt-br/ 2>/dev/null || true); \
    else \
      mv /tmp/erpt-br-stage/* /opt/erpt-br/; \
    fi && \
    rm -rf /tmp/erpt-br-stage && \
    test -f /opt/erpt-br/ERPT-BR.sh && test ! -L /opt/erpt-br/ERPT-BR.sh && \
    test -f /opt/erpt-br/interno/INICIAR_LINUX.sh && \
    chmod 0755 /opt/erpt-br/ERPT-BR.sh && \
    printf '[Desktop Entry]\nType=Application\nName=Dublagem PT-BR Elden Ring\nComment=Instalador ERPT-BR v0.9.7 (Dublagem PT-BR completa)\nExec=env DISPLAY=:21 /opt/erpt-br/ERPT-BR.sh\nIcon=audio-x-generic\nTerminal=false\nCategories=Game;\n' > /usr/share/applications/erpt-br.desktop && \
    cp -f /usr/share/applications/erpt-br.desktop "/home/user/Desktop/Dublagem PT-BR Elden Ring.desktop" && \
    chmod 0644 /usr/share/applications/erpt-br.desktop && \
    chmod 0755 "/home/user/Desktop/Dublagem PT-BR Elden Ring.desktop" && \
    chown -Rh user:root /opt/erpt-br /home/user/Desktop

# 8d. Embutir Google Antigravity Linux x64 (binario publico limpo, 0% sessoes/tokens)
RUN rm -rf /tmp/Antigravity.tar.gz /tmp/agy-stage /home/user/Applications/Antigravity-x64 && \
    mkdir -p /tmp/agy-stage /home/user/Applications && \
    curl -fsSL --retry 3 "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.34.0-5887025308631040/linux-x64/Antigravity.tar.gz" -o /tmp/Antigravity.tar.gz && \
    tar -xzf /tmp/Antigravity.tar.gz -C /tmp/agy-stage && \
    rm -f /tmp/Antigravity.tar.gz && \
    BIN=$(find /tmp/agy-stage -maxdepth 3 -name antigravity -type f | head -n 1) && \
    test -n "$BIN" && \
    mv "$(dirname "$BIN")" /home/user/Applications/Antigravity-x64 && \
    rm -rf /tmp/agy-stage && \
    chmod 0755 /home/user/Applications/Antigravity-x64/antigravity && \
    chown -Rh user:root /home/user/Applications

# 8e. Compilar stack Wayland Explicit Sync 100% nativo em /opt/wayland-es (wayland 1.23.1 + pixman 0.43.4 + libdisplay-info 0.2.0 + xorgproto 2024.1 + Xwayland 24.1.6 + wlroots 0.19.0 + labwc 0.9.2)
COPY scripts/build-wayland-explicit-sync.sh /usr/local/bin/build-wayland-explicit-sync.sh
RUN chmod 0755 /usr/local/bin/build-wayland-explicit-sync.sh && \
    /usr/local/bin/build-wayland-explicit-sync.sh && \
    rm -rf /var/lib/apt/lists/*

# 9. Compilar shims 8BitDo userspace v2 (X11 uinput_xtest_shim.so + Wayland uinput_wlr_shim.so + virtual_gamepad_evdev.so com FF_RUMBLE)
COPY shims/moonlight-gamepad/ /usr/local/src/moonlight-gamepad/
RUN wayland-scanner client-header /usr/local/src/moonlight-gamepad/protocols/wlr-virtual-pointer-unstable-v1.xml /tmp/wlr-virtual-pointer-unstable-v1-client-protocol.h && \
    wayland-scanner private-code /usr/local/src/moonlight-gamepad/protocols/wlr-virtual-pointer-unstable-v1.xml /tmp/wlr-virtual-pointer-unstable-v1-protocol.c && \
    wayland-scanner client-header /usr/local/src/moonlight-gamepad/protocols/virtual-keyboard-unstable-v1.xml /tmp/virtual-keyboard-unstable-v1-client-protocol.h && \
    wayland-scanner private-code /usr/local/src/moonlight-gamepad/protocols/virtual-keyboard-unstable-v1.xml /tmp/virtual-keyboard-unstable-v1-protocol.c && \
    gcc -shared -fPIC -O2 -pthread /usr/local/src/moonlight-gamepad/uinput_xtest_shim_v2.c -o /usr/local/lib/uinput_xtest_shim.so -ldl -lX11 -lXtst && \
    gcc -shared -fPIC -O2 -pthread -I/tmp /usr/local/src/moonlight-gamepad/uinput_wlr_shim.c /tmp/wlr-virtual-pointer-unstable-v1-protocol.c /tmp/virtual-keyboard-unstable-v1-protocol.c $(pkg-config --cflags --libs wayland-client xkbcommon) -ldl -o /usr/local/lib/uinput_wlr_shim.so && \
    gcc -shared -fPIC -O2 -pthread /usr/local/src/moonlight-gamepad/virtual_gamepad_evdev.c -o /usr/local/lib/virtual_gamepad_evdev.so -ldl && \
    rm -f /tmp/wlr-virtual-pointer-unstable-v1-* /tmp/virtual-keyboard-unstable-v1-* && \
    chmod 0755 /usr/local/lib/uinput_xtest_shim.so /usr/local/lib/uinput_wlr_shim.so /usr/local/lib/virtual_gamepad_evdev.so

# 10. Camada leve final (assets + scripts + supervisor + crons) — edicoes aqui rebuildam em ~1-2 min com Buildx cache!
COPY assets/win11-bloom-dark.jpg /home/user/Pictures/Wallpapers/win11-bloom-dark.jpg
COPY assets/win11-start.svg /home/user/.local/share/icons/win11-start.svg
COPY assets/win11-taskbar-pill-active.svg /home/user/.local/share/icons/win11-taskbar-pill-active.svg
COPY assets/win11-taskbar-pill-open.svg /home/user/.local/share/icons/win11-taskbar-pill-open.svg
COPY assets/docklike-4.rc /home/user/.config/xfce4/panel/docklike-4.rc
COPY assets/xfce-perchannel-xml/ /home/user/.config/xfce4/xfconf/xfce-perchannel-xml/
COPY assets/labwc/ /home/user/.config/labwc/
COPY assets/waybar/ /home/user/.config/waybar/
COPY assets/fuzzel/ /home/user/.config/fuzzel/
COPY assets/wofi/ /home/user/.config/wofi/
COPY assets/mangohud/MangoHud.conf /home/user/.config/MangoHud/MangoHud.conf
COPY scripts/start-xorg-21.sh /usr/local/bin/start-xorg-21.sh
COPY scripts/start-labwc-wayland.sh /usr/local/bin/start-labwc-wayland.sh
COPY scripts/build-wayland-explicit-sync.sh /usr/local/bin/build-wayland-explicit-sync.sh
COPY scripts/sunshine-wlr-prep.sh /usr/local/bin/sunshine-wlr-prep.sh
COPY scripts/win11-desktop-wayland.py /usr/local/bin/win11-desktop-wayland.py
COPY scripts/waybar-fullscreen-guard.py /usr/local/bin/waybar-fullscreen-guard.py
COPY scripts/antigravity-br /home/user/.local/bin/antigravity-br
COPY scripts/start-xfce-21.sh /usr/local/bin/start-xfce-21.sh
COPY scripts/xfce-21-watchdog.sh /usr/local/bin/xfce-21-watchdog.sh
COPY scripts/fix-luatools-hosts.sh /usr/local/bin/fix-luatools-hosts.sh
COPY scripts/ensure-nvidia-wine-ngx.sh /usr/local/bin/ensure-nvidia-wine-ngx.sh
COPY scripts/mic-bridge-vm.py /usr/local/bin/mic-bridge-vm.py
COPY scripts/garantir-audio-e-controle.sh /usr/local/bin/garantir-audio-e-controle.sh
COPY scripts/cloudpc-autoboot.sh /usr/local/bin/cloudpc-autoboot.sh
COPY scripts/sunshine-watchdog.sh /usr/local/bin/sunshine-watchdog.sh
COPY scripts/chrome-fix /usr/local/bin/chrome-fix
COPY scripts/discord-fix /usr/local/bin/discord-fix
COPY scripts/steam-eldenring-coop-wrap /usr/local/bin/steam-eldenring-coop-wrap
COPY scripts/religar-sunshine.sh /home/user/religar-sunshine.sh
COPY scripts/launch-steam-21.sh /home/user/launch-steam-21.sh
COPY scripts/launch-steam-limpa-coop.sh /home/user/launch-steam-limpa-coop.sh
COPY scripts/jogar-seamless.sh /home/user/jogar-seamless.sh
COPY scripts/jogar-eldenring.sh /home/user/jogar-eldenring.sh
COPY scripts/voltar-steam-slssteam.sh /home/user/voltar-steam-slssteam.sh
COPY scripts/steamrt-bypass-entry /home/user/.local/share/steamrt-bypass/_v2-entry-point
COPY supervisor/xfce-21.conf /etc/supervisor/conf.d/xfce-21.conf
COPY supervisor/xhost-21.conf /etc/supervisor/conf.d/xhost-21.conf
COPY supervisor/xfce-21-watchdog.conf /etc/supervisor/conf.d/xfce-21-watchdog.conf
COPY supervisor/labwc-21.conf /etc/supervisor/conf.d/labwc-21.conf
COPY entrypoint-cloud21.sh /usr/local/bin/entrypoint-cloud21.sh
COPY sync-saves-imortais.sh /usr/local/bin/sync-saves-imortais.sh

RUN ln -sf /usr/local/bin/chrome-fix /usr/local/bin/google-chrome && \
    ln -sf /usr/local/bin/chrome-fix /usr/local/bin/google-chrome-stable && \
    ln -sf /usr/local/bin/discord-fix /usr/local/bin/discord && \
    ln -sf /home/user/launch-steam-21.sh /usr/local/bin/steam && \
    ([ -f /usr/share/applications/google-chrome.desktop ] && sed -i 's|^Exec=/usr/bin/google-chrome-stable|Exec=env DISPLAY=:21 /usr/local/bin/chrome-fix|g' /usr/share/applications/google-chrome.desktop || true) && \
    ([ -f /usr/share/applications/discord.desktop ] && sed -i 's|^Exec=/usr/bin/discord.*|Exec=env DISPLAY=:21 /usr/local/bin/discord-fix %U|g' /usr/share/applications/discord.desktop || true) && \
    ([ -f /usr/share/applications/steam.desktop ] && sed -i 's|^Exec=/home/user/\.local/share/SLSsteam/path/steam|Exec=env DISPLAY=:21 /home/user/launch-steam-21.sh|g; s|^Exec=/usr/bin/steam|Exec=env DISPLAY=:21 /home/user/launch-steam-21.sh|g' /usr/share/applications/steam.desktop || true) && \
    ([ -x /usr/local/bin/supervisord ] && [ ! -e /usr/bin/supervisord ] && ln -sf /usr/local/bin/supervisord /usr/bin/supervisord || true) && \
    printf '#!/bin/bash\n/usr/local/bin/cloudpc-autoboot.sh >> /var/log/cloudpc-autoboot.log 2>&1\n' > /root/onstart.sh && \
    printf '[program:x-server-21]\ncommand=/usr/local/bin/start-xorg-21.sh\nautorestart=true\npriority=20\nstdout_logfile=/var/log/supervisor/x-server-21.log\nstderr_logfile=/var/log/supervisor/x-server-21.err\n' > /etc/supervisor/conf.d/x-server-21.conf && \
    printf '[program:dnsmasq]\ncommand=/usr/sbin/dnsmasq -k --conf-dir=/etc/dnsmasq.d,*.conf\nautostart=true\nautorestart=true\npriority=10\nstdout_logfile=/var/log/supervisor/dnsmasq.log\nstderr_logfile=/var/log/supervisor/dnsmasq.err\n' > /etc/supervisor/conf.d/dnsmasq.conf && \
    printf '[program:tailscaled]\ncommand=/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock --tun=userspace-networking\nautostart=true\nautorestart=true\npriority=15\nstdout_logfile=/var/log/tailscaled.log\nredirect_stderr=true\n' > /etc/supervisor/conf.d/tailscaled.conf && \
    printf '* * * * * root /usr/local/bin/sunshine-watchdog.sh\n' > /etc/cron.d/sunshine-watchdog && \
    printf '*/5 * * * * root /usr/local/bin/fix-luatools-hosts.sh >/dev/null 2>&1\n' > /etc/cron.d/fix-luatools-hosts && \
    printf '@reboot root /usr/local/bin/garantir-audio-e-controle.sh >/dev/null 2>&1\n' > /etc/cron.d/garantir-audio-e-controle && \
    chmod 644 /etc/cron.d/sunshine-watchdog /etc/cron.d/fix-luatools-hosts /etc/cron.d/garantir-audio-e-controle && \
    printf 'CLOUDPC_BACKEND=wayland\n' > /etc/cloudpc-backend.conf && \
    chmod 0755 /usr/local/bin/start-xorg-21.sh /usr/local/bin/start-labwc-wayland.sh /usr/local/bin/sunshine-wlr-prep.sh /usr/local/bin/win11-desktop-wayland.py /usr/local/bin/waybar-fullscreen-guard.py /home/user/.local/bin/antigravity-br /home/user/.config/labwc/autostart /usr/local/bin/start-xfce-21.sh /usr/local/bin/xfce-21-watchdog.sh \
      /usr/local/bin/fix-luatools-hosts.sh /usr/local/bin/ensure-nvidia-wine-ngx.sh /usr/local/bin/mic-bridge-vm.py \
      /usr/local/bin/garantir-audio-e-controle.sh /usr/local/bin/cloudpc-autoboot.sh /usr/local/bin/sunshine-watchdog.sh \
      /usr/local/bin/chrome-fix /usr/local/bin/discord-fix /usr/local/bin/steam-eldenring-coop-wrap \
      /usr/local/bin/entrypoint-cloud21.sh /usr/local/bin/sync-saves-imortais.sh \
      /root/onstart.sh /home/user/religar-sunshine.sh /home/user/launch-steam-21.sh \
      /home/user/launch-steam-limpa-coop.sh /home/user/jogar-seamless.sh /home/user/jogar-eldenring.sh /home/user/voltar-steam-slssteam.sh \
      /home/user/.local/share/steamrt-bypass/_v2-entry-point && \
    mkdir -p /home/user/.config/xfce4/xfconf/xfce-perchannel-xml /home/user/.config/labwc /home/user/.config/waybar /home/user/.config/fuzzel /home/user/.config/wofi /home/user/.config/MangoHud /home/user/.local/bin /home/user/Pictures/Wallpapers /home/user/.local/share/icons && \
    chown -Rh user:root /home/user/Pictures /home/user/.local/share/icons /home/user/.local/bin /home/user/.config/xfce4 /home/user/.config/labwc /home/user/.config/waybar /home/user/.config/fuzzel /home/user/.config/wofi /home/user/.config/MangoHud /home/user/*.sh /home/user/.local/share/steamrt-bypass

EXPOSE 22/tcp 47984/tcp 47989/tcp 47990/tcp 48010/tcp 47998/udp 47999/udp 48000/udp 41641/udp
ENTRYPOINT ["/usr/local/bin/entrypoint-cloud21.sh"]
