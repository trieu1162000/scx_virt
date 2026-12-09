#!/usr/bin/env python3
"""Small QMP helper: list vCPU threads or continue a paused QEMU."""
import json
import socket
import sys


def connect(path):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect(path)
    f = s.makefile("rwb", buffering=0)
    json.loads(f.readline())
    return f


def command(f, name):
    f.write((json.dumps({"execute": name}) + "\n").encode())
    while True:
        msg = json.loads(f.readline())
        if "return" in msg or "error" in msg:
            return msg


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("cpus", "cont"):
        print("usage: qmp.py <cpus|cont> <socket>", file=sys.stderr)
        return 2
    action, path = sys.argv[1], sys.argv[2]
    f = connect(path)
    command(f, "qmp_capabilities")
    if action == "cont":
        msg = command(f, "cont")
        if "error" in msg:
            print(msg["error"], file=sys.stderr)
            return 1
        print("continued")
        return 0
    msg = command(f, "query-cpus-fast")
    for cpu in msg.get("return", []):
        print(cpu.get("cpu-index"), cpu.get("thread-id"), cpu.get("target", ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
