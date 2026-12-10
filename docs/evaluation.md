# Evaluation

## 1. Scope and method

Measurements use a Raspberry Pi 4 Model B with four cores, 4 GB RAM, Linux
6.12.112 with `sched_ext`, BTF, and KVM tracepoints, and an Alpine ARM64 guest.
The policy is parameterized by the runtime host CPU count; this evaluated host
has `N=4`, and the BPF maps support CPU IDs below `MAX_CPUS=256`.
The host uses the `performance` governor. Each cell has five runs. The
committed run logs do not record a per-run interleaving order, and
`experiments/reproduce.sh` is a grouped subset rather than an ABBA
reconstruction. The matrix directory records the environment summary under
[`results/measured/2026-12-09-rpi4/`](../results/measured/2026-12-09-rpi4/).

`latprobe` provides a 1 ms guest wakeup thread and a guest throughput loop.
`--no-thr` removes the throughput loop for the light-latency cell. The Redis
cell runs `redis-server` on guest vCPU0 and `redis-benchmark` on guest vCPU1
over loopback. The host counter is an unpinned Python loop for five seconds;
with cpuset it runs inside the host cgroup. It is a single-thread proxy, not
aggregate host capacity. Values are medians and interquartile ranges; the
Mann-Whitney p-value is a two-sided normal approximation against EEVDF.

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
| scx_virt `--no-wakeup` | 2143.04 | 6990.29 | 6933.24–7060.48 | 0.009 | 7999.37 | 8,612,379 |
| scx_virt cmax250 | 78.98 | 98.07 | 96.39–99.72 | 0.009 | 180.15 | 7,907,578 |
| scx_virt cmax1000 | 78.85 | 100.64 | 100.44–102.98 | 0.009 | 166.85 | 8,370,979 |

`scx_virt` reduces p99 by about 97% from EEVDF, within 10 µs of FIFO and
3.5× below cpuset. The raw host counter is within 2.2% of EEVDF and 86% above
cpuset, but cpuset confines the counter to two host CPUs; the raw counter is
not a capacity comparison. The credit sweeps remain within a few
microseconds. `--no-wakeup` disables the full `SCX_ENQ_WAKEUP` credit, the
`select_cpu` idle boost, and the KVM wakeup tracepoint half-credit; it does
not disable directed-yield donation. The sweep is therefore a wakeup-credit
ablation, not a directed-yield ablation. Removing wakeup credit raises the
median p99 from 101.78 to 6990.29 µs, confirming that the default policy's
tail-latency result depends on the wakeup-credit path.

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
keeps p99 near 100 µs; the raw host counter remains close to EEVDF under the
same caveat as the shared cell.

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

cpuset and FIFO have lower p99 and higher request rate because the host load
is confined away from the vCPU pCPUs. `scx_virt` is slightly better than EEVDF
(14.51 vs 15.34 ms; 107,600 vs 103,600 requests/s), but loses to cpuset and
FIFO. Its raw host counter is the highest because the host load remains on all
four pCPUs; cpuset runs the counter on only two. Redis saturates the guest
vCPU pair, so this cell does not demonstrate a work-conservation advantage.

## 5. Overcommit cells

The four-vCPU overcommit cell is one four-vCPU guest on two pCPUs. The
two-VM overcommit cell is two three-vCPU guests on two pCPUs. The two-VM
iteration value is the median of the per-run sum of both guests; the vCPU
wait columns in `summary.csv` still cover one guest only. Values are guest
spin iterations per ten seconds.

| Policy | 4v spin iterations | 4v host | 2vM spin iterations | 2vM host |
|---|---:|---:|---:|---:|
| EEVDF | 3.39e6 | 7,254,879 | 7.17e6 | 6,755,818 |
| cpuset | 2.98e6 | 4,497,816 | 7.04e6 | 4,300,615 |
| FIFO | no guest result | 4,221,463 | no guest result | 4,370,692 |
| scx_layered | 1.49e6 | 6,154,882 | 1.89e6 | 6,032,706 |
| scx_lavd | 1.60e6 | 2,824,296 | 2.07e6 | 2,910,135 |
| scx_virt | 4.16e6 | 7,436,948 | 8.11e6 | 6,502,104 |
| scx_virt `--no-yield` | 1.84e6 | 3,927,114 | 2.39e6 | 2,374,352 |

The four-vCPU directed-yield result is 2.27× the no-yield ablation and above
EEVDF's median. The two-VM cell detects all six vCPUs and has a higher median
total than EEVDF; its five runs range from 7.32e6 to 8.16e6 and are all above
the EEVDF median. Its host counter is 6.50M versus 6.76M for EEVDF. FIFO
produced no guest result in five runs; the serial console stops during boot,
and the cause was not isolated.

## 6. Trace occupancy and BPF cost

Three-second traces use two vCPUs on pCPU0–1 and four host hogs across
all four pCPUs. The table reports both vCPU and host-hog occupancy for the
vCPU-pinned pCPUs; host hogs occupy pCPU2–3 almost completely.

| Policy | pCPU0 vCPU | pCPU0 hog | pCPU1 vCPU | pCPU1 hog | pCPU2 hog | pCPU3 hog |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 87.7% | 12.1% | 71.0% | 29.0% | 100.0% | 99.8% |
| scx_layered | 64.6% | 35.3% | 71.5% | 28.5% | 99.8% | 99.6% |
| scx_lavd | 64.2% | 35.7% | 58.8% | 41.2% | 99.9% | 99.6% |
| scx_virt | 44.5% | 55.1% | 58.5% | 41.1% | 99.8% | 99.9% |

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
therefore reports cost per call rather than a trace-only CPU percentage. The
occupancy table is one three-second snapshot and is not a phase
decomposition.

## 7. Limitations

- One four-core Raspberry Pi 4 (`N=4`), one Alpine ARM64 guest, one host load
  generator, and no x86_64, SMT, or multi-tenant run. The policy is
  parameterized by runtime `N`; `MAX_CPUS=256` is the current implementation
  bound.
- Five runs per cell; p-values use a normal approximation and sit at the
  minimum non-zero value for complete separation.
- The host counter is one unpinned Python thread, not aggregate capacity.
  cpuset confines the counter to two host CPUs and the other policies do not,
  so raw host-counter comparisons are not normalized by allowed CPU set.
- FIFO overcommit runs produced no guest result in five attempts; the serial
  console stops during boot. The cause was not isolated, and no successful
  FIFO overcommit sample is claimed.
- Trace occupancy is a three-second snapshot. The BPF table covers loader
  lifetime rather than the trace window. Raw trace files are not retained.
- Results do not establish production readiness, admission control,
  multi-tenant fairness, or behavior on larger hosts.

## 8. Re-analysis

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
`experiments/reproduce.sh` is a grouped subset and does not reproduce the
ABBA-style matrix; the per-cell commands are in the artifact guide.
