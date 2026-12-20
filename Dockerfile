# Dockerfile — Cloud PC 21 NextGen (Camada 1: 100% publica, ZERO segredos, OCI zstd)
# Base Vast.ai garante compatibilidade de nvidia_drv.so no Xorg :21 em qualquer host.
# Nenhuma senha, token, chave, cookie, rclone.conf ou cakey.pem entra nesta imagem.
FROM vastai/linux-desktop:cuda-12.9-ubuntu24.04-2026-10-23

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=pt_BR.UTF-8 \
    LC_ALL=pt_BR.UTF-8 \
    TZ=America/Sao_Paulo

# 1. APT IPv4 rapido + pacotes base, i386, XFCE4/Win11, Nemo, picom, dnsmasq, PipeWire, age, sqlite3
RUN printf 'Acquire::ForceIPv4 "true";\nAcquire::http::Timeout "15";\nAcquire::https::Timeout "15";\nAcquire::Retries "2";\n' > /etc/apt/apt.conf.d/99-fast-ipv4 && \
    dpkg --add-architecture i386 && \
    apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl wget git sudo unzip zstd xz-utils jq rsync sqlite3 age \
      gcc make build-essential supervisor dbus-x11 ffmpeg dnsmasq \
      xserver-xorg-core x11-xserver-utils x11-utils xdotool wmctrl xinput \
      libx11-dev libxrandr-dev libxtst-dev \
      xfce4 xfce4-terminal xfce4-whiskermenu-plugin xfce4-notifyd xfce4-screenshooter \
      gtk2-engines-murrine sassc fonts-inter language-pack-pt language-pack-gnome-pt \
      hunspell-pt-br locales tzdata gvfs gvfs-daemons gvfs-backends gvfs-fuse \
      dconf-cli xdg-desktop-portal-gtk picom nemo feh rofi yad papirus-icon-theme \
      tumbler ffmpegthumbnailer pavucontrol libadwaita-1-0 libgtk-4-1 libgraphene-1.0-0 libdisplay-info1 \
      pipewire pipewire-audio-client-libraries wireplumber libspa-0.2-modules pulseaudio-utils \
      vulkan-tools libvulkan1 libvulkan1:i386 libgl1 libgl1:i386 mesa-utils libxnvctrl0 vkbasalt gamemode \
      libcap2-bin iproute2 \
    && locale-gen pt_BR.UTF-8 en_US.UTF-8 \
    && update-locale LANG=pt_BR.UTF-8 LANGUAGE=pt_BR:pt LC_ALL=pt_BR.UTF-8 \
    && ln -snf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime \
    && echo "America/Sao_Paulo" > /etc/timezone \
    && rm -rf /var/lib/apt/lists/*

# 2. Usuario 'user' com limits altos, sem HOME=/root, e 15 servicos ociosos + ollama desativados
RUN (id -u user >/dev/null 2>&1 || useradd -m -u 1001 -s /bin/bash user) && \
    usermod -aG video,render user && \
    sed -i '/^HOME=\/root$/d' /etc/environment 2>/dev/null || true && \
    ([ -f /etc/supervisor/conf.d/dbus-session.conf ] && sed -i 's|HOME=/root|HOME=/home/user|g' /etc/supervisor/conf.d/dbus-session.conf || true) && \
    for svc in caddy coturn guacd instance_portal jupyter kde pyworker selkies syncthing tensorboard tomcat tunnel_manager vgl-desktop-patcher x11vnc x-server ollama; do \
      [ -f "/etc/supervisor/conf.d/${svc}.conf" ] && sed -i 's/^autostart=.*/autostart=false/' "/etc/supervisor/conf.d/${svc}.conf" || true; \
    done && \
    mkdir -p /home/user/.config/xdg-desktop-portal /etc/security/limits.d /etc/X11 /etc/dnsmasq.d /var/lib/tailscale /run/tailscale && \
    printf '[preferred]\ndefault=gtk\n' > /home/user/.config/xdg-desktop-portal/portals.conf && \
    printf 'user soft nofile 524288\nuser hard nofile 1048576\n' > /etc/security/limits.d/99-cloudpc.conf && \
    echo 'MODE="1080p"' > /etc/X11/res-21.conf

# 3. Ferramentas: rclone, Ludusavi v0.31.0, Tailscale, MangoHud v0.8.4
RUN curl -fsSL https://downloads.rclone.org/rclone-current-linux-amd64.zip -o /tmp/rclone.zip && \
    unzip -oq /tmp/rclone.zip -d /tmp/rclone && \
    install -m 0755 /tmp/rclone/rclone-*/rclone /usr/local/bin/rclone && \
    rm -rf /tmp/rclone* && \
    curl -fsSL https://github.com/mtkennerly/ludusavi/releases/download/v0.31.0/ludusavi-v0.31.0-linux.tar.gz -o /tmp/lud.tar.gz && \
    tar -xzf /tmp/lud.tar.gz -C /usr/local/bin ludusavi && chmod 0755 /usr/local/bin/ludusavi && rm -f /tmp/lud.tar.gz && \
    (MH_URL=$(curl -fsSL https://api.github.com/repos/flightlessmango/MangoHud/releases/latest | python3 -c "import sys,json;d=json.load(sys.stdin);print(next(a['browser_download_url'] for a in d['assets'] if a['name'].endswith('.tar.gz')))") && \
      curl -fsSL "$MH_URL" -o /tmp/mh.tar.gz && \
      mkdir -p /tmp/mh && tar -xzf /tmp/mh.tar.gz -C /tmp/mh && \
      bash "$(find /tmp/mh -name mangohud-setup.sh | head -n1)" install || true) && \
    rm -rf /tmp/mh* && \
    curl -fsSL https://tailscale.com/install.sh | sh && \
    rm -rf /var/lib/apt/lists/*

# 4. Sunshine (Ubuntu 24.04) + setcap -r (permite LD_PRELOAD em container)
RUN SUN_URL=$(curl -fsSL https://api.github.com/repos/LizardByte/Sunshine/releases/latest | python3 -c "import sys,json;d=json.load(sys.stdin);print(next(a['browser_download_url'] for a in d['assets'] if '24.04' in a['name'] and a['name'].endswith('amd64.deb')))") && \
    curl -fsSL "$SUN_URL" -o /tmp/sunshine.deb && \
    apt-get update && apt-get install -y --no-install-recommends /tmp/sunshine.deb && \
    rm -f /tmp/sunshine.deb && rm -rf /var/lib/apt/lists/* && \
    (setcap -r /usr/bin/sunshine || true)

# 5. Google Chrome, Discord e Steam base (steam_latest.deb + steam-libs:i386)
RUN curl -fsSL https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb -o /tmp/chrome.deb && \
    apt-get update && apt-get install -y --no-install-recommends /tmp/chrome.deb && rm -f /tmp/chrome.deb && \
    (curl -fsSL "https://discord.com/api/download?platform=linux&format=deb" -o /tmp/discord.deb && \
      apt-get install -y --no-install-recommends /tmp/discord.deb && rm -f /tmp/discord.deb || true) && \
    (echo steam steam/question select "I AGREE" | debconf-set-selections && \
      echo steam steam/license note '' | debconf-set-selections && \
      curl -fsSL "https://cdn.akamai.steamstatic.com/client/installer/steam.deb" -o /tmp/steam.deb && \
      apt-get install -y --no-install-recommends /tmp/steam.deb && \
      (apt-get install -y --no-install-recommends steam-libs:i386 || true) && \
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
    touch /home/user/.steam/debian-installation/.cef-enable-remote-debugging

# 7. Compilar shims NVENC (0x201/0x214/0x215) e libXrandr.so.2 dinamico (1080p/4k)
RUN mkdir -p /usr/local/lib/sunshine_libs /usr/local/src/moonlight-gamepad && \
    cat <<'EOF' > /usr/local/lib/nvenc_container_fix.c
#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdint.h>
#include <stdarg.h>
#include <dirent.h>
#include <unistd.h>
static int (*real_ioctl)(int, unsigned long, ...) = NULL;
static pthread_once_t init_once = PTHREAD_ONCE_INIT;
static uint32_t allowed_ids[32];
static int allowed_cnt = 0;
struct nvos54 { uint32_t hClient, hObject, cmd, flags; uint64_t params; uint32_t paramsSize, status; };
static void do_init(void) {
    real_ioctl = dlsym(RTLD_NEXT, "ioctl");
    DIR *d = opendir("/proc/driver/nvidia/gpus"); if (!d) return;
    struct dirent *de;
    while ((de = readdir(d)) != NULL && allowed_cnt < 32) {
        if (de->d_name[0] == '.') continue;
        unsigned dom=0, bus=0, dev=0, fn=0;
        if (sscanf(de->d_name, "%x:%x:%x.%x", &dom, &bus, &dev, &fn) != 4) continue;
        char infopath[512]; snprintf(infopath, sizeof(infopath), "/proc/driver/nvidia/gpus/%s/information", de->d_name);
        FILE *f = fopen(infopath, "r"); if (!f) continue;
        int minor = -1; char line[256];
        while (fgets(line, sizeof(line), f)) if (sscanf(line, "Device Minor: %d", &minor) == 1) break;
        fclose(f);
        if (minor >= 0) {
            char devnode[64]; snprintf(devnode, sizeof(devnode), "/dev/nvidia%d", minor);
            if (access(devnode, R_OK | W_OK) == 0)
                allowed_ids[allowed_cnt++] = ((dom & 0xffffU) << 16) | ((bus & 0xffU) << 8) | ((dev & 0x1fU) << 3) | (fn & 0x7U);
        }
    }
    closedir(d);
}
int ioctl(int fd, unsigned long req, ...) {
    pthread_once(&init_once, do_init);
    va_list ap; va_start(ap, req); void *arg = va_arg(ap, void *); va_end(ap);
    struct nvos54 *p = (req == 0xc020462aUL && arg) ? (struct nvos54 *)arg : NULL;
    if (p && p->cmd == 0x00000215U && p->params && p->paramsSize >= 128 && allowed_cnt > 0) {
        uint32_t *ids = (uint32_t *)(uintptr_t)p->params;
        if (ids[0] == 0x0000ffffU) for (int i = 0; i < 32; i++) ids[i] = (i < allowed_cnt) ? allowed_ids[i] : 0xffffffffU;
    }
    int rc = real_ioctl(fd, req, arg);
    if (rc == 0 && p && p->status == 0 && (p->cmd == 0x00000201U || p->cmd == 0x00000214U) && p->params && p->paramsSize >= 128 && allowed_cnt > 0) {
        uint32_t *ids = (uint32_t *)(uintptr_t)p->params; uint32_t out[32]; int k = 0;
        for (int i = 0; i < 32; i++) {
            if (ids[i] == 0xffffffffU) break;
            for (int j = 0; j < allowed_cnt; j++) if (allowed_ids[j] == ids[i]) { out[k++] = ids[i]; break; }
        }
        for (int i = 0; i < 32; i++) ids[i] = (i < k) ? out[i] : 0xffffffffU;
    }
    return rc;
}
EOF
    gcc -shared -fPIC -O2 -pthread /usr/local/lib/nvenc_container_fix.c -o /usr/local/lib/nvenc_container_fix.so -ldl && \
    cat <<'EOF' > /usr/local/lib/sunshine_libs/xrandr_shim.c
#define _GNU_SOURCE
#include <X11/Xlib.h>
#include <X11/extensions/Xrandr.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static void get_res(unsigned int *w, unsigned int *h, const char **name) {
    *w = 1920; *h = 1080; *name = "1920x1080";
    FILE *f = fopen("/etc/X11/res-21.conf", "r");
    if (!f) return;
    char line[128];
    while (fgets(line, sizeof(line), f)) {
        if (strstr(line, "4k") || strstr(line, "4K") || strstr(line, "3840")) {
            *w = 3840; *h = 2160; *name = "3840x2160";
            break;
        }
    }
    fclose(f);
}
XRRScreenResources* XRRGetScreenResources(Display *dpy, Window w) {
    unsigned int rw, rh; const char *rn; get_res(&rw, &rh, &rn);
    XRRScreenResources *r = calloc(1, sizeof(*r));
    r->noutput=1; r->outputs=calloc(1,sizeof(RROutput)); r->outputs[0]=1001;
    r->ncrtc=1; r->crtcs=calloc(1,sizeof(RRCrtc)); r->crtcs[0]=1002;
    r->nmode=1; r->modes=calloc(1,sizeof(XRRModeInfo));
    r->modes[0].id=1003; r->modes[0].width=rw; r->modes[0].height=rh; r->modes[0].name=strdup(rn); r->modes[0].nameLength=(int)strlen(rn);
    return r;
}
XRRScreenResources* XRRGetScreenResourcesCurrent(Display *dpy, Window w) { return XRRGetScreenResources(dpy, w); }
void XRRFreeScreenResources(XRRScreenResources *r) { if(!r)return; free(r->outputs); free(r->crtcs); if(r->modes){free(r->modes[0].name); free(r->modes);} free(r); }
XRROutputInfo* XRRGetOutputInfo(Display *dpy, XRRScreenResources *r, RROutput o) {
    XRROutputInfo *i = calloc(1, sizeof(*i));
    i->name=strdup("screen"); i->nameLen=6; i->crtc=1002; i->connection=RR_Connected;
    i->nmode=1; i->modes=calloc(1,sizeof(RRMode)); i->modes[0]=1003;
    i->ncrtc=1; i->crtcs=calloc(1,sizeof(RRCrtc)); i->crtcs[0]=1002;
    return i;
}
void XRRFreeOutputInfo(XRROutputInfo *i) { if(!i)return; free(i->name); free(i->modes); free(i->crtcs); free(i); }
XRRCrtcInfo* XRRGetCrtcInfo(Display *dpy, XRRScreenResources *r, RRCrtc c) {
    unsigned int rw, rh; const char *rn; get_res(&rw, &rh, &rn);
    XRRCrtcInfo *i = calloc(1, sizeof(*i));
    i->width=rw; i->height=rh; i->mode=1003; i->rotation=RR_Rotate_0;
    i->noutput=1; i->outputs=calloc(1,sizeof(RROutput)); i->outputs[0]=1001;
    return i;
}
void XRRFreeCrtcInfo(XRRCrtcInfo *i) { if(!i)return; free(i->outputs); free(i); }
EOF
    gcc -shared -fPIC -O2 /usr/local/lib/sunshine_libs/xrandr_shim.c -o /usr/local/lib/sunshine_libs/libXrandr.so.2 -ldl -lX11 -pthread && \
    ln -sf /usr/local/lib/sunshine_libs/libXrandr.so.2 /usr/local/lib/sunshine_libs/libXrandr.so

# 8. Copiar scripts publicos limpos (0% segredos) e configurar supervisor/cron/onstart
COPY scripts/start-xorg-21.sh /usr/local/bin/start-xorg-21.sh
COPY scripts/fix-luatools-hosts.sh /usr/local/bin/fix-luatools-hosts.sh
COPY scripts/mic-bridge-vm.py /usr/local/bin/mic-bridge-vm.py
COPY scripts/garantir-audio-e-controle.sh /usr/local/bin/garantir-audio-e-controle.sh
COPY scripts/cloudpc-autoboot.sh /usr/local/bin/cloudpc-autoboot.sh
COPY scripts/sunshine-watchdog.sh /usr/local/bin/sunshine-watchdog.sh
COPY scripts/chrome-fix /usr/local/bin/chrome-fix
COPY scripts/religar-sunshine.sh /home/user/religar-sunshine.sh
COPY scripts/launch-steam-21.sh /home/user/launch-steam-21.sh
COPY scripts/launch-steam-limpa-coop.sh /home/user/launch-steam-limpa-coop.sh
COPY scripts/voltar-steam-slssteam.sh /home/user/voltar-steam-slssteam.sh
COPY scripts/steamrt-bypass-entry /home/user/.local/share/steamrt-bypass/_v2-entry-point
COPY entrypoint-cloud21.sh /usr/local/bin/entrypoint-cloud21.sh
COPY sync-saves-imortais.sh /usr/local/bin/sync-saves-imortais.sh

RUN ln -sf /usr/local/bin/chrome-fix /usr/local/bin/google-chrome && \
    printf '#!/bin/bash\n/usr/local/bin/cloudpc-autoboot.sh >> /var/log/cloudpc-autoboot.log 2>&1\n' > /root/onstart.sh && \
    printf '[program:x-server-21]\ncommand=/usr/local/bin/start-xorg-21.sh\nautorestart=true\npriority=20\nstdout_logfile=/var/log/supervisor/x-server-21.log\nstderr_logfile=/var/log/supervisor/x-server-21.err\n' > /etc/supervisor/conf.d/x-server-21.conf && \
    printf '[program:dnsmasq]\ncommand=/usr/sbin/dnsmasq -k\nautostart=true\nautorestart=true\npriority=10\nstdout_logfile=/var/log/supervisor/dnsmasq.log\nstderr_logfile=/var/log/supervisor/dnsmasq.err\n' > /etc/supervisor/conf.d/dnsmasq.conf && \
    printf '[program:tailscaled]\ncommand=/usr/sbin/tailscaled --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock --tun=userspace-networking\nautostart=true\nautorestart=true\npriority=15\nstdout_logfile=/var/log/tailscaled.log\nredirect_stderr=true\n' > /etc/supervisor/conf.d/tailscaled.conf && \
    printf '* * * * * root /usr/local/bin/sunshine-watchdog.sh\n' > /etc/cron.d/sunshine-watchdog && \
    printf '*/5 * * * * root /usr/local/bin/fix-luatools-hosts.sh >/dev/null 2>&1\n' > /etc/cron.d/fix-luatools-hosts && \
    printf '@reboot root /usr/local/bin/garantir-audio-e-controle.sh >/dev/null 2>&1\n' > /etc/cron.d/garantir-audio-e-controle && \
    chmod 644 /etc/cron.d/sunshine-watchdog /etc/cron.d/fix-luatools-hosts /etc/cron.d/garantir-audio-e-controle && \
    chmod 0755 /usr/local/bin/start-xorg-21.sh /usr/local/bin/fix-luatools-hosts.sh /usr/local/bin/mic-bridge-vm.py \
      /usr/local/bin/garantir-audio-e-controle.sh /usr/local/bin/cloudpc-autoboot.sh /usr/local/bin/sunshine-watchdog.sh \
      /usr/local/bin/chrome-fix /usr/local/bin/entrypoint-cloud21.sh /usr/local/bin/sync-saves-imortais.sh \
      /root/onstart.sh /home/user/religar-sunshine.sh /home/user/launch-steam-21.sh \
      /home/user/launch-steam-limpa-coop.sh /home/user/voltar-steam-slssteam.sh \
      /home/user/.local/share/steamrt-bypass/_v2-entry-point && \
    chown -R user:root /home/user

# Hook opcional para compilar uinput_xtest_shim.so v2 + virtual_gamepad_evdev.so se fontes forem adicionados em shims/moonlight-gamepad/
# (Mantem imagem 100% publica mesmo quando o diretorio nao contem fontes ainda)
RUN mkdir -p /usr/local/src/moonlight-gamepad && \
    if [ -f /usr/local/src/moonlight-gamepad/uinput_xtest_shim_v2.c ]; then \
      gcc -shared -fPIC -O2 -pthread /usr/local/src/moonlight-gamepad/uinput_xtest_shim_v2.c -o /usr/local/lib/uinput_xtest_shim.so -ldl -lX11 -lXtst; \
    fi && \
    if [ -f /usr/local/src/moonlight-gamepad/virtual_gamepad_evdev.c ]; then \
      gcc -shared -fPIC -O2 -pthread /usr/local/src/moonlight-gamepad/virtual_gamepad_evdev.c -o /usr/local/lib/virtual_gamepad_evdev.so -ldl; \
    fi

EXPOSE 22/tcp 47984/tcp 47989/tcp 47990/tcp 48010/tcp 47998/udp 47999/udp 48000/udp 41641/udp
ENTRYPOINT ["/usr/local/bin/entrypoint-cloud21.sh"]
