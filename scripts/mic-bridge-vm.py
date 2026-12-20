#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mic-bridge-vm.py — Ponte TCP 127.0.0.1:47995 -> PipeWire mic_bridge_sink (anti-eco).
Mantem node.dont-reconnect=true para impedir o PipeWire/Sunshine de desviar audio.
"""

import os
import signal
import socket
import subprocess
import sys

HOST = "127.0.0.1"
PORT = 47995
UID = 1001
RUNTIME_DIR = f"/run/user/{UID}"


def _build_env() -> dict:
    env = os.environ.copy()
    env["XDG_RUNTIME_DIR"] = RUNTIME_DIR
    env["PULSE_SERVER"] = f"unix:{RUNTIME_DIR}/pulse/native"
    env["PIPEWIRE_LATENCY"] = "480/48000"
    return env


def _spawn_pw_cat() -> subprocess.Popen:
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
    return subprocess.Popen(cmd, stdin=subprocess.PIPE, stderr=subprocess.DEVNULL, env=_build_env())


def main() -> int:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((HOST, PORT))
    srv.listen(2)

    stopping = {"v": False}

    def _stop(_sig, _frm):
        stopping["v"] = True
        try:
            srv.close()
        except Exception:
            pass

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    while not stopping["v"]:
        try:
            conn, _addr = srv.accept()
        except OSError:
            break
        proc = None
        try:
            conn.settimeout(30.0)
            proc = _spawn_pw_cat()
            while not stopping["v"]:
                chunk = conn.recv(4096)
                if not chunk:
                    break
                if proc.stdin:
                    proc.stdin.write(chunk)
                    proc.stdin.flush()
        except Exception:
            pass
        finally:
            try:
                conn.close()
            except Exception:
                pass
            if proc:
                try:
                    if proc.stdin:
                        proc.stdin.close()
                    proc.terminate()
                    proc.wait(timeout=2)
                except Exception:
                    try:
                        proc.kill()
                    except Exception:
                        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
