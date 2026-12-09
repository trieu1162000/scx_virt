# Evaluation

## 1. Scope and method

Measurements use a Raspberry Pi 4 Model B with four cores, 4 GB RAM, a
six-core-class mainline 6.12 kernel with `sched_ext`, BTF, and KVM tracepoints,
and an Alpine ARM64 guest. The host uses the `performance` governor. Each cell
runs five ABBA-interleaved repetitions. Every run writes the guest log, host
counter, vCPU wait samples, scheduler log, and environment to
[`results/measured/2026-12-09-rpi4/`](../results/measured/2026-12-09-rpi4/).

`latprobe` provides a 1 ms guest wakeup thread and a guest throughput loop.
`--no-thr` removes the throughput loop for the light-latency cell. The Redis
cell runs `redis-server` on guest vCPU0 and `redis-benchmark` on guest vCPU1
over loopback. The host counter is a Python loop pinned to CPU2 for five
seconds; with cpuset it runs inside the host cgroup. Values are medians and
interquartile ranges; the Mann-Whitney p-value is a two-sided normal
approximation against EEVDF.

## 2. Two-vCPU shared cell

Two vCPUs on two pCPUs, four host hogs on CPUs 0–3.

| Policy | p50 (µs) | p99 median (µs) | p99 IQR (µs) | p99 p vs EEVDF | p999 (µs) | Host counter |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 73.44 | 3650.70 | 3617.72–3764.42 | — | 6829.59 | 8,434,995 |
| cpuset | 70.20 | 352.11 | 343.90–369.04 | 0.009 | 1618.33 | 4,430,568 |
| FIFO | 72.15 | 91.43 | 87.46–101.09 | 0.009 | 166.01 | 7,475,084 |
| scx_layered | 79.25 | 29823.20 | 27033.91–31964.52 | 0.009 | 95075.07 | 6,408,074 |
| scx_lavd | 3262.92 | 8901.94 | 8407.56–9131.42 | 0.009 | 18009.18 | 6,712,255 |
| scx_virt | 78.96 | 101.78 | 97.24–104.24 | 0.009 | 160.41 | 8,249,382 |
| scx_virt `--no-wakeup` | 78.83 | 98.09 | 97.94–98.26 | 0.009 | 159.43 | 8,128,304 |
| scx_virt cmax250 | 78.98 | 98.07 | 96.39–99.72 | 0.009 | 180.15 | 7,907,578 |
| scx_virt cmax1000 | 78.85 | 100.64 | 100.44–102.98 | 0.009 | 166.85 | 8,370,979 |

`scx_virt` reduces p99 by about 97% from EEVDF and matches the FIFO/cpuset
latency class. Its host counter is within 2.2% of EEVDF and 86% above cpuset.
The wakeup and credit-bound sweeps remain within a few microseconds, so the
default 500 µs credit is not a sharp optimum on this host.

## 3. Light-latency cell

The guest runs only the latency thread; the host load and pinning match the shared-2vcpu cell.

| Policy | p99 median (µs) | p99 IQR (µs) | Host counter |
|---|---:|---:|---:|
| EEVDF | 1773.35 | 1039.07–1993.17 | 8,716,482 |
| cpuset | 83.76 | 80.70–89.83 | 5,458,177 |
| FIFO | 87.80 | 87.44–88.81 | 8,721,489 |
| scx_layered | 13591.96 | 11900.79–18111.79 | 7,216,365 |
| scx_lavd | 8076.83 | 8070.87–8141.37 | 7,206,903 |
| scx_virt | 100.81 | 100.27–105.83 | 8,666,609 |

The result removes the guest throughput loop as a confounder. `scx_virt`
keeps p99 near 100 µs while preserving host capacity close to EEVDF.

## 4. Redis cell

The Redis cell uses loopback and the same two-vCPU pinning.

| Policy | p99 median (ms) | Redis requests/s | Host counter |
|---|---:|---:|---:|
| EEVDF | 15.34 | 103,600 | 7,589,077 |
| cpuset | 5.62 | 205,400 | 4,590,969 |
| FIFO | 5.55 | 205,400 | 7,063,385 |
| scx_layered | 37.50 | 155,700 | 6,479,185 |
| scx_lavd | 19.98 | 64,370 | 6,443,949 |
| scx_virt | 14.51 | 107,600 | 7,705,517 |

The cpuset and FIFO controls win when the host load is restricted away from
the vCPU pCPUs. `scx_virt` beats the other sched_ext policies and EEVDF, and
posts the highest host counter, 67.8% above cpuset. The remaining gap is the
designed trade-off: Redis saturates the guest vCPU pair, while the host load
still competes on the same pCPUs.

## 5. Overcommit cells

The four-vCPU overcommit cell is one four-vCPU guest on two pCPUs. The two-VM overcommit cell is two three-vCPU guests on two pCPUs. Values are guest spin iterations per ten seconds.

| Policy | 4v spin iterations | 4v host | 2vM spin iterations | 2vM host |
|---|---:|---:|---:|---:|
| EEVDF | 3.39e6 | 7,254,879 | 3.60e6 | 6,755,818 |
| cpuset | 2.98e6 | 4,497,816 | 3.53e6 | 4,300,615 |
| FIFO | timeout | 4,221,463 | timeout | 4,370,692 |
| scx_layered | 1.49e6 | 6,154,882 | 0.93e6 | 6,032,706 |
| scx_lavd | 1.60e6 | 2,824,296 | 0.92e6 | 2,910,135 |
| scx_virt | 3.62e6 | 5,954,396 | 3.77e6 | 3,003,150 |
| scx_virt `--no-yield` | 1.84e6 | 3,927,114 | 1.18e6 | 2,374,352 |

The directed-yield path lifts the four-vCPU cell to 1.97× the no-yield ablation and above EEVDF. In the two-VM cell it detects all six vCPUs and reaches 3.77e6 iterations, above EEVDF, cpuset, the upstream sched_ext baselines, and no-yield. FIFO does not
complete a guest under this contention; its run is a measured timeout, not a
missing sample.

## 6. Trace occupancy and BPF cost

Three-second traces use two vCPUs, two reserved pCPUs, and four host hogs.

| Policy | pCPU0 vCPU | pCPU1 vCPU | pCPU2 host | pCPU3 host |
|---|---:|---:|---:|---:|
| EEVDF | 87.7% | 71.0% | 100.0% | 99.8% |
| scx_layered | 64.6% | 71.5% | 99.8% | 99.6% |
| scx_lavd | 64.2% | 58.8% | 99.9% | 99.6% |
| scx_virt | 44.5% | 58.5% | 99.8% | 99.9% |

The scx_virt loader reports the following average BPF cost per call:

| Program | Calls | Average ns |
|---|---:|---:|
| `select_cpu` | 1,178 | 1,695 |
| `enqueue` | 239,286 | 658 |
| `running` | 239,888 | 460 |
| `stopping` | 239,884 | 607 |
| `yield` | 115,759 | 1,566 |
| `dispatch` | 239,715 | 3,604 |
| `kvm_load` | 143,875 | 387 |
| `kvm_wakeup` | 656 | 288 |

The counters cover the loader lifetime, not only the trace window; the table
therefore reports cost per call rather than a trace-only CPU percentage.

## 7. Limitations

- One Raspberry Pi 4, one guest image, one host load generator.
- FIFO overcommit cells are timeouts; they are not included as successful samples.
- Redis with cpuset or FIFO has lower guest latency because the host load is
  confined away from the vCPU pCPUs. `scx_virt` trades that isolation for
  higher host throughput and sched_ext-visible vCPU credit.
- Two-VM host capacity remains below EEVDF and cpuset even though guest
  throughput is higher. The four-core host has little spare capacity for
  directed-yield donation to close both gaps simultaneously.
- The trace occupancy is a three-second snapshot; it is not a full phase
  decomposition.
- Results do not establish production readiness, multi-tenant fairness, or
  behavior on larger hosts.

## 8. Reproduction

The matrix is stored under
[`results/measured/2026-12-09-rpi4/`](../results/measured/2026-12-09-rpi4/).
Per-cell summaries are regenerated with:

```bash
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/shared-2vcpu
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/latency-only
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/redis-loopback
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/overcommit-4v-spinlock
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/overcommit-2vm-spinlock
```

The three-second trace and BPF summaries are under
[`results/measured/2026-12-09-rpi4/trace-3s/`](../results/measured/2026-12-09-rpi4/trace-3s/).
