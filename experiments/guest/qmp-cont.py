#!/usr/bin/env python3
"""Send QMP 'cont' to a paused QEMU."""
import json
import socket
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "qmp.sock"
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(path)
f = s.makefile("rwb", buffering=0)
json.loads(f.readline())
for cmd in ({"execute": "qmp_capabilities"}, {"execute": "cont"}):
    f.write((json.dumps(cmd) + "\n").encode())
    while True:
        msg = json.loads(f.readline())
        if "return" in msg or "error" in msg:
            if "error" in msg:
                raise SystemExit(msg["error"])
            break
print("continued")
