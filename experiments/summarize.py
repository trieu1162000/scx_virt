#!/usr/bin/env python3
"""Recompute the summary table from per-run directories.

Usage:
  summarize.py <run-dir> [<run-dir> ...]
  summarize.py --table <results-root>

A run directory is the output of experiments/run-cell.sh. The script reads the
guest log, monitor CSV, QMP TID file, and optional host counter, so the table
can be recomputed without rerunning the scheduler.
"""
import csv
import math
import re
import statistics
import sys
from pathlib import Path

LAT_RE = re.compile(
    r"LAT n=(\d+) p50_us=([\d.]+) p99_us=([\d.]+) p999_us=([\d.]+) max_us=([\d.]+)"
)
THR_RE = re.compile(r"THR iterations=(\d+)")
SPIN_RE = re.compile(r"SPIN iterations=(\d+)")
REDIS_RE = re.compile(
    r'"(?:SET|GET)","([\d.]+)","([\d.]+)","([\d.]+)","([\d.]+)","([\d.]+)",'
    r'"([\d.]+)","([\d.]+)"'
)

POLICY_ORDER = ["EEVDF", "cpuset", "FIFO", "scx_simple", "scx_layered",
                "scx_lavd", "scx_virt", "scx_virt --no-wakeup",
                "scx_virt --no-preempt", "scx_virt --no-yield",
                "scx_virt cmax250", "scx_virt cmax1000"]
POLICY_NAMES = {
    "eevdf": "EEVDF",
    "cpuset": "cpuset",
    "fifo": "FIFO",
    "simple": "scx_simple",
    "layered": "scx_layered",
    "lavd": "scx_lavd",
    "scx": "scx_virt",
}


def policy_of(path: Path) -> str:
    name = path.name.lower()
    if "cmax250us" in name or "cmax250000" in name:
        return "scx_virt cmax250"
    if "cmax1000us" in name or "cmax1000000" in name:
        return "scx_virt cmax1000"
    if "no-wakeup" in name:
        return "scx_virt --no-wakeup"
    if "no-preempt" in name:
        return "scx_virt --no-preempt"
    if "no-yield" in name:
        return "scx_virt --no-yield"
    if "overcommit" in name:
        for key in ("eevdf", "cpuset", "fifo", "simple", "layered", "lavd",
                    "scx"):
            if name.endswith(key):
                return POLICY_NAMES[key]
    for key in ("eevdf", "cpuset", "fifo", "simple", "layered", "lavd",
                "scx"):
        if name.startswith(key):
            return POLICY_NAMES[key]
    for key in ("eevdf", "cpuset", "fifo", "simple", "layered", "lavd",
                "scx"):
        if key in name:
            return POLICY_NAMES[key]
    return name


def cell_of(path: Path) -> str:
    parent = path.parent.name
    if parent and parent not in {"measured", "results"}:
        return parent
    m = re.search(r"(\d+x)", path.name)
    if m:
        return m.group(1)
    if "overcommit" in path.name:
        return "overcommit"
    return "unknown"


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
    thr_iters = int(thr.group(1)) if thr else None
    spins = [int(value) for value in SPIN_RE.findall(log)]
    spin_iters = sum(spins) if spins else None
    guest_vms = len(re.findall(r"guest-init mode=", log))
    redis = REDIS_RE.findall(log)
    host_bench = path / "host-bench.txt"
    host_count = int(host_bench.read_text().strip()) if host_bench.exists() else ""
    host_agg_path = path / "host-agg.txt"
    host_agg = ""
    if host_agg_path.exists():
        text = host_agg_path.read_text(errors="replace").strip()
        match = re.search(r"(?:HOG_ITERS=)?(\d+)", text)
        if match:
            host_agg = int(match.group(1))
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
    status_path = path / "status"
    status = "ok" if (lat or spin_iters is not None or redis) else "no-guest-result"
    if status_path.exists():
        recorded = status_path.read_text(errors="replace").strip()
        if recorded:
            status = recorded
    row = {
        "run": path.name,
        "policy": policy_of(path),
        "load": cell_of(path),
        "vms": guest_vms if guest_vms else "",
        "p50": "",
        "p99": "",
        "p999": "",
        "max": "",
        "throughput": "",
        "spin_iters": spin_iters if spin_iters is not None else "",
        "thr_iters": thr_iters if thr_iters is not None else "",
        "host_bench": host_count,
        "host_agg": host_agg,
        "vcpu0_wait_ms": "",
        "vcpu1_wait_ms": "",
        "status": status,
    }
    if lat:
        row.update(
            p50=lat.group(2),
            p99=lat.group(3),
            p999=lat.group(4),
            max=lat.group(5),
        )
    if redis:
        row.update(
            p50=f"{max(float(r[3]) for r in redis):.3f}",
            p99=f"{max(float(r[5]) for r in redis):.3f}",
            max=f"{max(float(r[6]) for r in redis):.3f}",
            throughput=f"{max(float(r[0]) for r in redis):.3f}",
        )
    if spin_iters is not None:
        row["throughput"] = spin_iters
    elif thr_iters is not None:
        row["throughput"] = thr_iters
    for idx in (0, 1):
        tid = tids.get(idx)
        if tid in wait:
            row[f"vcpu{idx}_wait_ms"] = f"{wait[tid] / 1e6:.2f}"
    return row


def iqr(values: list[float]) -> tuple[float, float, float] | None:
    if not values:
        return None
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0], ordered[0], ordered[0]
    q = statistics.quantiles(ordered, n=4, method="inclusive")
    return statistics.median(ordered), q[0], q[2]


def mann_whitney_p(a: list[float], b: list[float]) -> float | None:
    if len(a) < 2 or len(b) < 2:
        return None
    u = 0.0
    for x in a:
        for y in b:
            if x > y:
                u += 1.0
            elif x == y:
                u += 0.5
    n1, n2 = len(a), len(b)
    mean = n1 * n2 / 2.0
    sigma = math.sqrt(n1 * n2 * (n1 + n2 + 1) / 12.0)
    if sigma == 0:
        return 1.0
    z = abs(u - mean) / sigma
    return math.erfc(z / math.sqrt(2.0))


def print_table(rows: list[dict]) -> None:
    for load in sorted({r["load"] for r in rows}):
        print(f"\n### {load}\n")
        unit = "ms" if load == "redis-loopback" else "µs"
        print(f"| Policy | VMs | p50 ({unit}) | p99 median ({unit}) | p99 IQR | "
              "p99 p vs EEVDF | "
              f"p999 ({unit}) | Spin iters | Thr iters | Host counter | Host agg | "
              "vCPU0 wait (ms) | vCPU1 wait (ms) | n |")
        print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        base_p99 = [
            float(r["p99"]) for r in rows
            if r["load"] == load and r["policy"] == "EEVDF" and r["p99"] != ""
        ]
        for policy in POLICY_ORDER:
            group = [r for r in rows if r["load"] == load and r["policy"] == policy]
            if not group:
                continue

            def vals(key):
                return [float(r[key]) for r in group if r[key] != ""]

            def med(key):
                values = vals(key)
                return statistics.median(values) if values else None

            def fmt(key, spec):
                value = med(key)
                return "—" if value is None else format(value, spec)

            p99_stats = iqr(vals("p99"))
            if p99_stats is None:
                p99_med = p99_iqr = "—"
            else:
                p99_med = format(p99_stats[0], ".2f")
                p99_iqr = f"{p99_stats[1]:.2f}–{p99_stats[2]:.2f}"
            if policy == "EEVDF" or not base_p99:
                p_value = "—"
            else:
                p = mann_whitney_p(base_p99, vals("p99"))
                p_value = "—" if p is None else f"{p:.3f}"

            print(
                f"| {policy} | {fmt('vms', '.0f')} | {fmt('p50', '.2f')} | "
                f"{p99_med} | {p99_iqr} | {p_value} | {fmt('p999', '.2f')} | "
                f"{fmt('spin_iters', '.3e')} | {fmt('thr_iters', '.3e')} | "
                f"{fmt('host_bench', '.0f')} | {fmt('host_agg', '.0f')} | "
                f"{fmt('vcpu0_wait_ms', '.2f')} | {fmt('vcpu1_wait_ms', '.2f')} | "
                f"{len(group)} |"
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
        fields = ["run", "policy", "load", "vms", "p50", "p99", "p999",
                  "max", "throughput", "spin_iters", "thr_iters",
                  "host_bench", "host_agg", "vcpu0_wait_ms", "vcpu1_wait_ms",
                  "status"]
        writer = csv.DictWriter(sys.stdout, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
