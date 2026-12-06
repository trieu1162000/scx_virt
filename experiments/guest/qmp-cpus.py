#!/usr/bin/env python3
"""Print QEMU vCPU -> host thread id mapping via QMP."""
import json
import socket
import sys

sock_path = sys.argv[1] if len(sys.argv) > 1 else "qmp.sock"
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sock_path)
f = s.makefile("rwb", buffering=0)

json.loads(f.readline())  # greeting
for cmd in ({"execute": "qmp_capabilities"},
            {"execute": "query-cpus-fast"}):
    f.write((json.dumps(cmd) + "\n").encode())
    while True:
        msg = json.loads(f.readline())
        if "return" in msg or "error" in msg:
            if cmd["execute"] == "query-cpus-fast":
                for cpu in msg.get("return", []):
                    print(cpu.get("cpu-index"), cpu.get("thread-id"),
                          cpu.get("target", ""))
            break
