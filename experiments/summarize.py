#!/usr/bin/env python3
"""Recompute the headline table from per-run directories.

Usage:
  summarize.py <run-dir> [<run-dir> ...]
  summarize.py --table <results-root>

A run directory is the output of experiments/run-cell.sh. The script uses only
the committed guest log, monitor CSV, and QMP TID file, so the table can be
recomputed without rerunning the scheduler.
"""
import csv
import re
import statistics
import sys
from pathlib import Path

LAT_RE = re.compile(
    r"LAT n=(\d+) p50_us=([\d.]+) p99_us=([\d.]+) p999_us=([\d.]+) max_us=([\d.]+)"
)
THR_RE = re.compile(r"THR iterations=(\d+)")

POLICY_ORDER = ["EEVDF", "scx_simple", "scx_layered", "scx_virt"]
POLICY_NAMES = {
    "eevdf": "EEVDF",
    "simple": "scx_simple",
    "layered": "scx_layered",
    "scx": "scx_virt",
}


def policy_of(path: Path) -> str:
    name = path.name.lower()
    if "overcommit" in name:
        for key in ("eevdf", "simple", "layered", "scx"):
            if name.endswith(key):
                return POLICY_NAMES[key]
    for key in ("eevdf", "simple", "layered", "scx"):
        if name.startswith(key):
            return POLICY_NAMES[key]
    return name


def load_of(path: Path) -> str:
    m = re.search(r"(\d+x)", path.name)
    if m:
        return m.group(1)
    if "overcommit" in path.name:
        return "overcommit-4v/2p"
    return "?"


def tids_of(path: Path) -> dict[int, int]:
    tids = {}
    f = path / "vcpu_tids.txt"
    if not f.exists():
        return tids
    for line in f.read_text(errors="replace").splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
            tids[int(parts[0])] = int(parts[1])
    return tids


def metrics_of(path: Path) -> dict:
    log = (path / "guest.log").read_text(errors="replace") if (path / "guest.log").exists() else ""
    lat = LAT_RE.search(log)
    thr = THR_RE.search(log)
    tids = tids_of(path)
    wait = {tid: 0 for tid in tids.values()}
    mon = path / "monitor.csv"
    if mon.exists():
        with mon.open(newline="") as f:
            for row in csv.DictReader(f):
                try:
                    tid = int(row["tid"])
                    wait[tid] = wait.get(tid, 0) + int(row["wait_delta_ns"])
                except (KeyError, ValueError):
                    continue
    row = {
        "run": path.name,
        "policy": policy_of(path),
        "load": load_of(path),
        "p50": "",
        "p99": "",
        "p999": "",
        "max": "",
        "throughput": "",
        "vcpu0_wait_ms": "",
        "vcpu1_wait_ms": "",
        "status": "ok" if lat else "no-guest-result",
    }
    if lat:
        row.update(
            p50=lat.group(2),
            p99=lat.group(3),
            p999=lat.group(4),
            max=lat.group(5),
        )
    if thr:
        row["throughput"] = thr.group(1)
    for idx in (0, 1):
        tid = tids.get(idx)
        if tid in wait:
            row[f"vcpu{idx}_wait_ms"] = f"{wait[tid] / 1e6:.2f}"
    return row


def print_table(rows: list[dict]) -> None:
    for load in sorted({r["load"] for r in rows}):
        print(f"\n### {load}\n")
        print("| Policy | p50 (µs) | p99 (µs) | p999 (µs) | Throughput | vCPU0 wait (ms) | vCPU1 wait (ms) | n |")
        print("|---|---:|---:|---:|---:|---:|---:|---:|")
        for policy in POLICY_ORDER:
            group = [r for r in rows if r["load"] == load and r["policy"] == policy]
            if not group:
                continue
            def med(key):
                vals = [float(r[key]) for r in group if r[key] != ""]
                return statistics.median(vals) if vals else None

            def fmt(key, spec):
                value = med(key)
                return "—" if value is None else format(value, spec)

            print(
                f"| {policy} | {fmt('p50', '.2f')} | {fmt('p99', '.2f')} | "
                f"{fmt('p999', '.2f')} | {fmt('throughput', '.3e')} | "
                f"{fmt('vcpu0_wait_ms', '.2f')} | {fmt('vcpu1_wait_ms', '.2f')} | {len(group)} |"
            )


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--table"]
    table = "--table" in sys.argv
    if not args:
        print(__doc__, file=sys.stderr)
        return 2
    paths = [Path(a) for a in args]
    if len(paths) == 1 and paths[0].is_dir() and any(p.is_dir() for p in paths[0].iterdir()):
        paths = sorted(p for p in paths[0].iterdir() if p.is_dir())
    rows = [metrics_of(p) for p in paths]
    if table:
        print_table(rows)
    else:
        fields = ["run", "policy", "load", "p50", "p99", "p999", "max", "throughput",
                  "vcpu0_wait_ms", "vcpu1_wait_ms", "status"]
        writer = csv.DictWriter(sys.stdout, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
