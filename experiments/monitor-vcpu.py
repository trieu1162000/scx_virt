#!/usr/bin/env python3
"""Sample vCPU host threads: CPU (migrations) + schedstat wait/run deltas."""
import csv
import sys
import time

tids_file, duration, out = sys.argv[1], float(sys.argv[2]), sys.argv[3]
tids = []
for line in open(tids_file):
    parts = line.split()
    if len(parts) >= 2:
        tids.append(int(parts[1]))
    elif parts:
        tids.append(int(parts[0]))


def schedstat(tid):
    try:
        with open(f"/proc/{tid}/schedstat") as f:
            return [int(x) for x in f.read().split()[:3]]
    except OSError:
        return None


def cpu_of(tid):
    try:
        with open(f"/proc/{tid}/stat") as f:
            s = f.read()
        rest = s[s.rfind(")") + 2 :].split()
        return int(rest[36])  # field 39 (processor), 0-based after state
    except (OSError, IndexError, ValueError):
        return -1


start = time.monotonic()
last = {t: schedstat(t) for t in tids}
last_cpu = {t: cpu_of(t) for t in tids}
migrations = {t: 0 for t in tids}
max_wait = {t: 0 for t in tids}
rows = []

with open(out, "w", newline="") as f:
    w = csv.writer(f)
    w.writerow(["t", "tid", "cpu", "wait_delta_ns", "run_delta_ns"])
    while time.monotonic() - start < duration:
        now = time.monotonic() - start
        for t in tids:
            cur = schedstat(t)
            cpu = cpu_of(t)
            if cur is None:
                continue
            prev = last[t]
            wait_d = cur[1] - prev[1] if prev else 0
            run_d = cur[0] - prev[0] if prev else 0
            if cpu != last_cpu[t]:
                migrations[t] += 1
                last_cpu[t] = cpu
            max_wait[t] = max(max_wait[t], wait_d)
            last[t] = cur
            w.writerow([f"{now:.3f}", t, cpu, wait_d, run_d])
        f.flush()
        time.sleep(0.01)

print("vCPU monitor summary")
for t in tids:
    print(f"tid={t} migrations={migrations[t]} max_wait_interval_ns={max_wait[t]}")
