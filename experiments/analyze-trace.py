#!/usr/bin/env python3
"""Classify host sched_switch time on the vCPU pCPUs.

ftrace here uses the initial PID namespace, not the QMP/loader namespace, so
classify by thread comm rather than by QMP TID. This is the trace-side check
for the host-steering policy: on the reserved pCPUs, how much time goes to QEMU
vCPU threads, host load (`yes`), idle, and everything else.

Usage: analyze-trace.py <trace.txt> [--all] [--timeline] [--vcpu-pcpus=0-1]
"""
import collections
import re
import sys

path = sys.argv[1]

vcpu_cpus = {0, 1}
for arg in sys.argv[2:]:
    if arg.startswith("--vcpu-pcpus="):
        vcpu_cpus = set()
        for part in arg.split("=", 1)[1].split(","):
            if "-" in part:
                lo, hi = part.split("-", 1)
                vcpu_cpus.update(range(int(lo), int(hi) + 1))
            elif part:
                vcpu_cpus.add(int(part))
switch_re = re.compile(
    r"^(?P<task>.*?)-(\d+)\s+\[(?P<cpu>\d+)\].*?\s+"
    r"(?P<ts>\d+\.\d+): sched_switch: "
    r"prev_comm=(?P<prev_comm>.*?) prev_pid=(?P<prev_pid>\d+) "
    r"prev_prio=\d+ prev_state=\S+ ==> "
    r"next_comm=(?P<next_comm>.*?) next_pid=(?P<next_pid>\d+) "
    r"next_prio=\d+"
)

events = collections.defaultdict(list)
tmin = None
tmax = None
for line in open(path, errors="replace"):
    m = switch_re.search(line)
    if not m:
        continue
    ts = float(m.group("ts"))
    cpu = int(m.group("cpu"))
    events[cpu].append((ts, m.group("next_comm"), int(m.group("next_pid"))))
    tmin = ts if tmin is None else min(tmin, ts)
    tmax = ts if tmax is None else max(tmax, ts)


def cls(comm):
    if comm.startswith("CPU ") and comm.endswith("/KVM"):
        return "vcpu"
    if comm == "yes":
        return "host_hog"
    if comm.startswith("swapper"):
        return "idle"
    return "other"


print(f"trace={path} span_ms={(tmax - tmin) * 1000:.1f}")
for cpu in sorted(events):
    ev = sorted(events[cpu])
    total = 0.0
    by = collections.Counter()
    switches = len(ev)
    for i, (ts, comm, _) in enumerate(ev):
        end = ev[i + 1][0] if i + 1 < len(ev) else tmax
        d = max(0.0, end - ts)
        by[cls(comm)] += d
        total += d
    if "--all" in sys.argv or cpu in vcpu_cpus or by["host_hog"]:
        parts = " ".join(
            f"{k}={by[k] * 100 / total:.1f}%" if total else f"{k}=0%"
            for k in ("vcpu", "host_hog", "idle", "other")
        )
        print(f"cpu{cpu}: switches={switches} {parts}")
        if cpu in vcpu_cpus and "--timeline" in sys.argv:
            for ts, comm, _ in ev[:40]:
                print(f"  {ts - tmin:9.6f} {comm}")
