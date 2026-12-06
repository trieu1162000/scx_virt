#!/usr/bin/env python3
"""Summarize one evaluation cell: guest latency/throughput and host vCPU wait."""
import csv
import os
import re
import sys

d = sys.argv[1]
rows = list(csv.DictReader(open(os.path.join(d, "monitor.csv"))))
wait = {}
run = {}
mig = {}
last_cpu = {}
max_wait = {}
for r in rows:
    t = r["tid"]
    cpu = int(r["cpu"])
    wait.setdefault(t, 0)
    run.setdefault(t, 0)
    mig.setdefault(t, 0)
    max_wait.setdefault(t, 0)
    wait[t] += int(r["wait_delta_ns"])
    run[t] += int(r["run_delta_ns"])
    w = int(r["wait_delta_ns"])
    max_wait[t] = max(max_wait[t], w)
    if t in last_cpu and cpu != last_cpu[t] and cpu >= 0:
        mig[t] += 1
    last_cpu[t] = cpu

log = open(os.path.join(d, "guest.log"), errors="replace").read()
lat = re.search(r"LAT n=(\d+) p50_us=([\d.]+) p99_us=([\d.]+) p999_us=([\d.]+) max_us=([\d.]+)", log)
thr = re.search(r"THR iterations=(\d+)", log)
print(f"dir={d}")
if lat:
    print(f"guest lat n={lat.group(1)} p50={lat.group(2)}us p99={lat.group(3)}us "
          f"p999={lat.group(4)}us max={lat.group(5)}us")
if thr:
    print(f"guest throughput iterations={thr.group(1)}")
for t in sorted(wait):
    print(f"vcpu tid={t} wait_ms={wait[t]/1e6:.2f} run_ms={run[t]/1e6:.2f} "
          f"max_wait_interval_ms={max_wait[t]/1e6:.2f} migrations={mig[t]}")
