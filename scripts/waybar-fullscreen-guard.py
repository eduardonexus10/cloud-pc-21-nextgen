#!/usr/bin/env python3
"""
waybar-fullscreen-guard.py — Supervisiona a Waybar e oculta automaticamente
quando uma janela fullscreen/borderless (Wayland ou XWayland 4K) estiver em foco.
- Usa terminate()/spawn_waybar() (sem SIGUSR1, evitando bug de remap no labwc 0.7.1 + waybar 0.9.24).
- Cruza o toplevel ACTIVATED do Wayland com WM_CLASS do X11 para que Alt+Tab para Chrome/Steam
  sempre mostre a Waybar imediatamente (mesmo com jogo XWayland fullscreen ao fundo).
- Usa cwd=/home/user para evitar spam 'sh: 0: getcwd() failed' no waybar.log.
"""
import os
import re
import select
import signal
import socket
import struct
import subprocess
import time

HOME = "/home/user"
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR", "/run/user/1001")
WAYLAND_DISPLAY = os.environ.get("WAYLAND_DISPLAY", "wayland-0")
ENV_FILE = os.path.join(RUNTIME_DIR, "wayland-session.env")
WAYBAR_CFG = os.path.join(HOME, ".config/waybar/config")
WAYBAR_CSS = os.path.join(HOME, ".config/waybar/style.css")
WAYBAR_LOG = os.path.join(HOME, "waybar.log")

# Enum zwlr_foreign_toplevel_handle_v1::state
STATE_MAXIMIZED = 0
STATE_MINIMIZED = 1
STATE_ACTIVATED = 2
STATE_FULLSCREEN = 3

IGNORE_IDS = {
    "win11-desktop-wayland",
    "win11-desktop-icons",
    "waybar",
    "fuzzel",
    "swaybg",
}

stopping = False


def log(msg):
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    print(f"[{ts}] {msg}", flush=True)


def load_session_env():
    env = os.environ.copy()
    env.setdefault("HOME", HOME)
    env.setdefault("USER", "user")
    env.setdefault("LOGNAME", "user")
    env.setdefault("XDG_RUNTIME_DIR", RUNTIME_DIR)
    env.setdefault("WAYLAND_DISPLAY", WAYLAND_DISPLAY)
    env.setdefault("PULSE_SERVER", f"unix:{RUNTIME_DIR}/pulse/native")
    env.setdefault("DBUS_SESSION_BUS_ADDRESS", f"unix:path={RUNTIME_DIR}/dbus/session_bus_socket")
    if os.path.isfile(ENV_FILE):
        try:
            with open(ENV_FILE, "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    m = re.match(r'\s*export\s+([A-Z0-9_]+)="?([^"\n]*)"?\s*$', line)
                    if m:
                        env[m.group(1)] = m.group(2)
        except Exception:
            pass
    env.setdefault("DISPLAY", ":0")
    return env


def wl_pack_str(s):
    b = s.encode("utf-8") + b"\x00"
    pad = (-len(b)) & 3
    return struct.pack("<I", len(b)) + b + (b"\x00" * pad)


def wl_read_str(payload, pos):
    if pos + 4 > len(payload):
        return "", len(payload)
    (slen,) = struct.unpack_from("<I", payload, pos)
    pos += 4
    if slen == 0 or pos + slen > len(payload):
        return "", len(payload)
    s = payload[pos : pos + max(0, slen - 1)].decode("utf-8", "replace")
    pos += (slen + 3) & ~3
    return s, pos


def wl_read_u32_array(payload, pos):
    if pos + 4 > len(payload):
        return [], len(payload)
    (alen,) = struct.unpack_from("<I", payload, pos)
    pos += 4
    if pos + alen > len(payload):
        return [], len(payload)
    count = alen // 4
    vals = list(struct.unpack_from(f"<{count}I", payload, pos)) if count > 0 else []
    pos += (alen + 3) & ~3
    return vals, pos


def wl_send(sock, obj_id, opcode, payload=b""):
    size = 8 + len(payload)
    sock.sendall(struct.pack("<II", obj_id, (size << 16) | opcode) + payload)


class WaylandToplevelWatcher:
    def __init__(self, sock_path):
        self.sock_path = sock_path
        self.sock = None
        self.buf = bytearray()
        self.reg_id = 2
        self.mgr_id = None
        self.next_id = 3
        self.tops = {}

    def connect(self):
        self.close()
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.setblocking(False)
        s.connect(self.sock_path)
        self.sock = s
        self.buf.clear()
        self.mgr_id = None
        self.next_id = 3
        self.tops.clear()
        wl_send(s, 1, 1, struct.pack("<I", self.reg_id))

    def close(self):
        if self.sock is not None:
            try:
                self.sock.close()
            except Exception:
                pass
            self.sock = None

    def fileno(self):
        return self.sock.fileno() if self.sock is not None else -1

    def read_events(self):
        if self.sock is None:
            return False, False
        changed = False
        try:
            while True:
                chunk = self.sock.recv(65536)
                if not chunk:
                    return changed, True
                self.buf.extend(chunk)
        except BlockingIOError:
            pass
        except OSError:
            return changed, True

        off = 0
        blen = len(self.buf)
        while blen - off >= 8:
            obj_id, size_op = struct.unpack_from("<II", self.buf, off)
            size = size_op >> 16
            op = size_op & 0xFFFF
            if size < 8 or blen - off < size:
                break
            payload = bytes(self.buf[off + 8 : off + size])
            off += size
            if self._handle(obj_id, op, payload):
                changed = True
        if off > 0:
            del self.buf[:off]
        return changed, False

    def _handle(self, obj_id, op, payload):
        if obj_id == 1:
            if op == 0 and len(payload) >= 8:
                err_obj, err_code = struct.unpack_from("<II", payload, 0)
                err_msg, _ = wl_read_str(payload, 8)
                log(f"wl_display error obj={err_obj} code={err_code} msg={err_msg}")
            return False

        if obj_id == self.reg_id:
            if op == 0 and len(payload) >= 4:
                (gname,) = struct.unpack_from("<I", payload, 0)
                iface, pos = wl_read_str(payload, 4)
                (ver,) = struct.unpack_from("<I", payload, pos) if pos + 4 <= len(payload) else (0,)
                if iface == "zwlr_foreign_toplevel_manager_v1" and self.mgr_id is None:
                    self.mgr_id = self.next_id
                    self.next_id += 1
                    bind_ver = min(ver, 3)
                    pl = struct.pack("<I", gname) + wl_pack_str(iface) + struct.pack("<II", bind_ver, self.mgr_id)
                    wl_send(self.sock, self.reg_id, 0, pl)
                    log(f"bound {iface} v{bind_ver} as id={self.mgr_id}")
            return False

        if self.mgr_id is not None and obj_id == self.mgr_id:
            if op == 0 and len(payload) >= 4:
                (hid,) = struct.unpack_from("<I", payload, 0)
                self.tops[hid] = {
                    "title": "",
                    "app_id": "",
                    "states": [],
                    "p_title": None,
                    "p_app_id": None,
                    "p_states": None,
                }
            elif op == 1:
                self.mgr_id = None
            return False

        t = self.tops.get(obj_id)
        if t is not None:
            if op == 0:
                t["p_title"], _ = wl_read_str(payload, 0)
            elif op == 1:
                t["p_app_id"], _ = wl_read_str(payload, 0)
            elif op == 4:
                t["p_states"], _ = wl_read_u32_array(payload, 0)
            elif op == 5:
                if t["p_title"] is not None:
                    t["title"] = t["p_title"]
                    t["p_title"] = None
                if t["p_app_id"] is not None:
                    t["app_id"] = t["p_app_id"]
                    t["p_app_id"] = None
                if t["p_states"] is not None:
                    t["states"] = t["p_states"]
                    t["p_states"] = None
                return True
            elif op == 6:
                self.tops.pop(obj_id, None)
                return True
        return False

    def get_activated(self):
        for t in self.tops.values():
            st = t["states"]
            aid = (t["app_id"] or "").lower()
            if aid in IGNORE_IDS:
                continue
            if STATE_ACTIVATED in st:
                return t
        return None


def query_x11_active_fs(env, wid_hex):
    if not wid_hex or wid_hex in ("0x0", "0"):
        return False, "", set()
    try:
        pr = subprocess.run(
            ["xprop", "-id", wid_hex, "_NET_WM_STATE", "_NET_WM_WINDOW_TYPE", "WM_CLASS"],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2,
        )
        out = pr.stdout or ""
        if "_NET_WM_WINDOW_TYPE_DESKTOP" in out or "_NET_WM_WINDOW_TYPE_DOCK" in out:
            return False, "", set()
        classes = set()
        m_cls = re.search(r"WM_CLASS\(STRING\)\s*=\s*(.*)", out)
        wm_cls = ""
        if m_cls:
            wm_cls = m_cls.group(1).strip()[:80]
            for c in re.findall(r'"([^"]+)"', wm_cls):
                classes.add(c.lower())
        if classes & IGNORE_IDS:
            return False, "", classes
        if "_NET_WM_STATE_FULLSCREEN" in out:
            return True, f"x11_fs:{wid_hex}({wm_cls})", classes

        ri = subprocess.run(
            ["xwininfo", "-root"],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2,
        )
        wi = subprocess.run(
            ["xwininfo", "-id", wid_hex],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2,
        )
        rw = re.search(r"Width:\s*(\d+)", ri.stdout or "")
        rh = re.search(r"Height:\s*(\d+)", ri.stdout or "")
        ww = re.search(r"Width:\s*(\d+)", wi.stdout or "")
        wh = re.search(r"Height:\s*(\d+)", wi.stdout or "")
        ax = re.search(r"Absolute upper-left X:\s*(-?\d+)", wi.stdout or "")
        ay = re.search(r"Absolute upper-left Y:\s*(-?\d+)", wi.stdout or "")
        if rw and rh and ww and wh and ax and ay:
            root_w, root_h = int(rw.group(1)), int(rh.group(1))
            win_w, win_h = int(ww.group(1)), int(wh.group(1))
            x, y = int(ax.group(1)), int(ay.group(1))
            if root_w > 0 and root_h > 0:
                if win_w >= root_w * 0.98 and win_h >= root_h * 0.98 and abs(x) <= 8 and abs(y) <= 8:
                    return True, f"x11_borderless:{wid_hex}({wm_cls} {win_w}x{win_h}+{x}+{y})", classes
        return False, "", classes
    except Exception:
        return False, "", set()


def spawn_waybar(base_env):
    env = base_env.copy()
    env["GDK_SCALE"] = "1"
    env["GDK_DPI_SCALE"] = "1"
    log_f = open(WAYBAR_LOG, "ab", buffering=0)
    proc = subprocess.Popen(
        ["waybar", "-c", WAYBAR_CFG, "-s", WAYBAR_CSS],
        cwd=HOME,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=log_f,
        stderr=log_f,
    )
    log_f.close()
    return proc


def stop_waybar(proc):
    if proc is None:
        return
    if proc.poll() is None:
        try:
            proc.terminate()
            proc.wait(timeout=1.0)
        except Exception:
            try:
                proc.kill()
                proc.wait(timeout=1.0)
            except Exception:
                pass


def spawn_xprop_spy(base_env):
    try:
        return subprocess.Popen(
            ["xprop", "-root", "-spy", "_NET_ACTIVE_WINDOW"],
            cwd=HOME,
            env=base_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
    except Exception as e:
        log(f"xprop -spy unavailable: {e}")
        return None


def main():
    global stopping
    try:
        os.chdir(HOME)
    except Exception:
        pass

    env = load_session_env()
    sock_path = os.path.join(env["XDG_RUNTIME_DIR"], env["WAYLAND_DISPLAY"])

    waybar_proc = None
    xprop_proc = None
    x11_wid = "0x0"
    x11_fs = False
    x11_reason = ""
    x11_classes = set()
    wl = WaylandToplevelWatcher(sock_path)
    last_want_hidden = None

    def handle_term(_sig, _frame):
        global stopping
        stopping = True

    signal.signal(signal.SIGTERM, handle_term)
    signal.signal(signal.SIGINT, handle_term)

    def compute_want_hidden():
        active = wl.get_activated()
        if active is not None:
            aid = (active["app_id"] or "").lower()
            st = active["states"]
            if STATE_FULLSCREEN in st:
                return True, f"wl_fs:{aid}({active['title'][:40]}) states={st}"
            # So considera x11_fs quando o app ativo no Wayland corresponder a WM_CLASS X11 ativa
            # ou for processo de jogo (steam_app_* / *.exe)
            if x11_fs and x11_wid not in ("0x0", "0"):
                if (aid and aid in x11_classes) or aid.startswith("steam_app_") or aid.endswith(".exe"):
                    return True, x11_reason
            return False, f"wl_normal:{aid or '?'}"
        # Fallback quando Wayland ainda nao reportou toplevels
        if wl.mgr_id is None and x11_fs:
            return True, x11_reason
        return False, "desktop"

    def apply_visibility():
        nonlocal waybar_proc, last_want_hidden
        want_hidden, reason = compute_want_hidden()
        if want_hidden:
            if waybar_proc is not None:
                stop_waybar(waybar_proc)
                waybar_proc = None
                log(f"waybar STOP ({reason})")
        else:
            if waybar_proc is None or waybar_proc.poll() is not None:
                waybar_proc = spawn_waybar(env)
                log(f"waybar START pid={waybar_proc.pid} ({reason})")
        last_want_hidden = want_hidden

    next_wl_retry = 0.0
    next_xprop_retry = 0.0

    log(f"guard starting wayland={sock_path} display={env.get('DISPLAY')}")
    try:
        # Conecta ao Wayland antes de decidir subir a waybar (evita piscar sobre jogo fullscreen)
        if os.path.exists(sock_path):
            try:
                wl.connect()
                log("connected to Wayland socket")
            except Exception as e:
                log(f"Wayland connect failed: {e}")
                wl.close()

        # Consulta inicial do X11 ativo
        try:
            r0 = subprocess.run(
                ["xprop", "-root", "_NET_ACTIVE_WINDOW"],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2,
            )
            m0 = re.search(r"0x[0-9a-fA-F]+", r0.stdout or "")
            if m0:
                x11_wid = m0.group(0)
                x11_fs, x11_reason, x11_classes = query_x11_active_fs(env, x11_wid)
        except Exception:
            pass

        # Aguarda rapidamente a enumeracao inicial de toplevels Wayland
        if wl.sock is not None:
            t_wait = time.monotonic() + 0.35
            while time.monotonic() < t_wait:
                rd, _, _ = select.select([wl.fileno()], [], [], 0.05)
                if not rd:
                    continue
                _, dead = wl.read_events()
                if dead:
                    wl.close()
                    break

        apply_visibility()

        while not stopping:
            now = time.monotonic()

            if wl.sock is None and now >= next_wl_retry:
                if os.path.exists(sock_path):
                    try:
                        wl.connect()
                        log("connected to Wayland socket")
                    except Exception as e:
                        log(f"Wayland connect failed: {e}")
                        wl.close()
                next_wl_retry = now + 2.0

            if xprop_proc is None or xprop_proc.poll() is not None:
                if now >= next_xprop_retry:
                    env = load_session_env()
                    xprop_proc = spawn_xprop_spy(env)
                    next_xprop_retry = now + 3.0

            # Se a waybar deveria estar visivel e caiu, reinicia
            if last_want_hidden is False and (waybar_proc is None or waybar_proc.poll() is not None):
                apply_visibility()

            rfds = []
            wl_fd = wl.fileno()
            if wl_fd >= 0:
                rfds.append(wl_fd)
            xp_fd = xprop_proc.stdout.fileno() if (xprop_proc and xprop_proc.stdout) else -1
            if xp_fd >= 0:
                rfds.append(xp_fd)

            try:
                ready, _, _ = select.select(rfds, [], [], 0.5)
            except (InterruptedError, ValueError, OSError):
                continue

            changed = False
            if wl_fd >= 0 and wl_fd in ready:
                wl_changed, wl_dead = wl.read_events()
                if wl_dead:
                    log("Wayland socket closed, will reconnect")
                    wl.close()
                    next_wl_retry = time.monotonic() + 1.0
                if wl_changed:
                    changed = True

            if xp_fd >= 0 and xp_fd in ready:
                line = xprop_proc.stdout.readline()
                if not line:
                    try:
                        xprop_proc.terminate()
                    except Exception:
                        pass
                    xprop_proc = None
                    next_xprop_retry = time.monotonic() + 2.0
                else:
                    m = re.search(r"0x[0-9a-fA-F]+", line)
                    if m:
                        new_wid = m.group(0)
                        if new_wid != x11_wid:
                            x11_wid = new_wid
                            x11_fs, x11_reason, x11_classes = query_x11_active_fs(env, x11_wid)
                            changed = True

            if changed:
                apply_visibility()
    finally:
        wl.close()
        if xprop_proc is not None and xprop_proc.poll() is None:
            try:
                xprop_proc.terminate()
                xprop_proc.wait(timeout=2)
            except Exception:
                try:
                    xprop_proc.kill()
                except Exception:
                    pass
        stop_waybar(waybar_proc)
        log("guard stopped")


if __name__ == "__main__":
    main()
