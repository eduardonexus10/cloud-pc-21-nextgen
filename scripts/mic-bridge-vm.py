#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mic-bridge-vm.py — Ponte TCP 127.0.0.1:47995 -> PipeWire mic_bridge_sink (anti-eco).
- Preempcao instantanea: nova conexao encerra imediatamente sessao/pw-cat obsoletos.
- TCP_NODELAY + SO_KEEPALIVE (5s/3s/3) para detectar quedas sem travar por 30s.
- Auto-heal do pw-cat caso PipeWire reinicie e garantia de unmute/100% ao conectar.
- Mantem node.dont-reconnect=true para impedir desvio de audio pelo PipeWire/Sunshine.
"""

import os
import signal
import socket
import subprocess
import sys
import threading
import time

HOST = "127.0.0.1"
PORT = 47995
UID = 1001
RUNTIME_DIR = f"/run/user/{UID}"


def _log(msg: str) -> None:
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    print(f"[{ts}] {msg}", flush=True)


def _build_env() -> dict:
    env = os.environ.copy()
    env["XDG_RUNTIME_DIR"] = RUNTIME_DIR
    env["PULSE_SERVER"] = f"unix:{RUNTIME_DIR}/pulse/native"
    env["PIPEWIRE_LATENCY"] = "480/48000"
    return env


def _ensure_mic_unmuted(env: dict) -> None:
    cmds = [
        ["pactl", "set-sink-mute", "mic_bridge_sink", "0"],
        ["pactl", "set-sink-volume", "mic_bridge_sink", "100%"],
        ["pactl", "set-source-mute", "mic_notebook_eduardo", "0"],
        ["pactl", "set-source-volume", "mic_notebook_eduardo", "100%"],
        ["pactl", "set-default-source", "mic_notebook_eduardo"],
    ]
    for cmd in cmds:
        try:
            subprocess.run(
                cmd,
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=3,
            )
        except Exception:
            pass


def _spawn_pw_cat(env: dict) -> subprocess.Popen:
    cmd = [
        "pw-cat",
        "--playback",
        "--format=s16",
        "--rate=48000",
        "--channels=1",
        "--target=mic_bridge_sink",
        "--properties=node.name=MicBridge_Windows node.dont-reconnect=true",
        "-",
    ]
    return subprocess.Popen(cmd, stdin=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env)


def _stop_proc(proc: subprocess.Popen | None) -> None:
    if not proc:
        return
    try:
        if proc.stdin:
            proc.stdin.close()
    except Exception:
        pass
    try:
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=1.5)
    except Exception:
        try:
            proc.kill()
        except Exception:
            pass


def _configure_socket(conn: socket.socket) -> None:
    conn.settimeout(10.0)
    try:
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    except OSError:
        pass
    try:
        conn.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        if hasattr(socket, "TCP_KEEPIDLE"):
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPIDLE, 5)
        if hasattr(socket, "TCP_KEEPINTVL"):
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPINTVL, 3)
        if hasattr(socket, "TCP_KEEPCNT"):
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_KEEPCNT, 3)
    except OSError:
        pass


class _Session:
    def __init__(self, sid: int, conn: socket.socket, env: dict):
        self.sid = sid
        self.conn = conn
        self.env = env
        self.cancel = threading.Event()
        self.proc: subprocess.Popen | None = None
        self.lock = threading.Lock()
        self.thread = threading.Thread(target=self._run, daemon=True)

    def abort(self) -> None:
        self.cancel.set()
        try:
            self.conn.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass
        try:
            self.conn.close()
        except Exception:
            pass
        with self.lock:
            p = self.proc
            self.proc = None
        _stop_proc(p)

    def _run(self) -> None:
        _log(f"sessao #{self.sid} aberta (garantindo mic_bridge_sink/mic_notebook_eduardo ativos)")
        _ensure_mic_unmuted(self.env)
        total_bytes = 0
        last_heal = 0.0
        try:
            with self.lock:
                if self.cancel.is_set():
                    return
                self.proc = _spawn_pw_cat(self.env)
            while not self.cancel.is_set():
                try:
                    chunk = self.conn.recv(4096)
                except socket.timeout:
                    # Verifica se pw-cat continua vivo durante silencio/timeout
                    with self.lock:
                        dead = self.proc is None or self.proc.poll() is not None
                    if dead and not self.cancel.is_set():
                        now = time.monotonic()
                        if now - last_heal > 1.0:
                            last_heal = now
                            _log(f"sessao #{self.sid} pw-cat encerrou; reiniciando auto-heal")
                            _ensure_mic_unmuted(self.env)
                            with self.lock:
                                old = self.proc
                                self.proc = _spawn_pw_cat(self.env) if not self.cancel.is_set() else None
                            _stop_proc(old)
                    continue
                if not chunk:
                    break
                total_bytes += len(chunk)
                for attempt in range(2):
                    with self.lock:
                        p = self.proc
                    if p is None or p.poll() is not None or p.stdin is None:
                        if self.cancel.is_set():
                            break
                        _log(f"sessao #{self.sid} pw-cat ausente/morto; recriando")
                        _ensure_mic_unmuted(self.env)
                        with self.lock:
                            old = self.proc
                            self.proc = _spawn_pw_cat(self.env) if not self.cancel.is_set() else None
                            p = self.proc
                        _stop_proc(old)
                    if p is None or p.stdin is None:
                        break
                    try:
                        p.stdin.write(chunk)
                        p.stdin.flush()
                        break
                    except (BrokenPipeError, OSError):
                        if attempt == 0 and not self.cancel.is_set():
                            _log(f"sessao #{self.sid} BrokenPipe no pw-cat; tentando auto-heal")
                            _ensure_mic_unmuted(self.env)
                            with self.lock:
                                old = self.proc
                                self.proc = _spawn_pw_cat(self.env) if not self.cancel.is_set() else None
                            _stop_proc(old)
                        else:
                            raise
        except Exception as exc:
            if not self.cancel.is_set():
                _log(f"sessao #{self.sid} erro: {exc}")
        finally:
            try:
                self.conn.close()
            except Exception:
                pass
            with self.lock:
                p = self.proc
                self.proc = None
            _stop_proc(p)
            _log(f"sessao #{self.sid} encerrada (bytes={total_bytes})")


def main() -> int:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((HOST, PORT))
    srv.listen(4)
    _log(f"mic-bridge-vm escutando em {HOST}:{PORT}")

    stopping = {"v": False}
    active: list[_Session] = []
    active_lock = threading.Lock()
    seq = 0

    def _stop(_sig, _frm):
        stopping["v"] = True
        try:
            srv.close()
        except Exception:
            pass
        with active_lock:
            cur = active[0] if active else None
            active.clear()
        if cur:
            cur.abort()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    env = _build_env()
    while not stopping["v"]:
        try:
            conn, addr = srv.accept()
        except OSError:
            break
        _configure_socket(conn)
        seq += 1
        sess = _Session(seq, conn, env)
        with active_lock:
            old = active[0] if active else None
            active[:] = [sess]
        if old:
            _log(f"preemptando sessao obsoleta #{old.sid} por nova conexao #{seq} de {addr[0]}:{addr[1]}")
            old.abort()
            try:
                old.thread.join(timeout=1.5)
            except Exception:
                pass
        else:
            _log(f"nova conexao #{seq} de {addr[0]}:{addr[1]}")
        sess.thread.start()

    _log("mic-bridge-vm finalizado")
    return 0


if __name__ == "__main__":
    sys.exit(main())
