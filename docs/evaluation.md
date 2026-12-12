# Evaluation

## 1. Scope and method

Measurements use a Raspberry Pi 4 Model B with four cores, 4 GB RAM, Linux
6.12.112 with `sched_ext`, BTF, and KVM tracepoints, and an Alpine ARM64 guest.
The policy is parameterized by the runtime host CPU count; this evaluated host
has `N=4`, and the BPF maps support CPU IDs below `MAX_CPUS=256`.
The host uses the `performance` governor. The primary matrix uses five runs per
cell and an aggregate C host hog (`experiments/host-hog.c`): four processes
run until `SIGTERM`, and the runner sums their loop counts into
`host-agg.txt`. The count covers the guest execution window. The older
single-thread Python counter remains in `host-bench.txt`; it is not the
capacity comparison used below.

The primary five-run results are under
[`results/measured/2026-12-09-rpi4/shared-2vcpu/`](../results/measured/2026-12-09-rpi4/shared-2vcpu/),
[`overcommit-4v-spinlock/`](../results/measured/2026-12-09-rpi4/overcommit-4v-spinlock/),
and [`asymmetric-2vm/`](../results/measured/2026-12-09-rpi4/asymmetric-2vm/).
The earlier `yes`-hog cells are preserved under
[`legacy-yes/`](../results/measured/2026-12-09-rpi4/legacy-yes/). The committed
run logs do not record a per-run interleaving order, and
`experiments/reproduce.sh` is a grouped subset rather than an ABBA
reconstruction. Values are medians and interquartile ranges; the Mann-Whitney
p-value is a two-sided normal approximation against EEVDF.

`latprobe` provides a 1 ms guest wakeup thread and a guest throughput loop.
`--no-thr` removes the throughput loop for the light-latency cell. The Redis
cell runs `redis-server` on guest vCPU0 and `redis-benchmark` on guest vCPU1
over loopback. The asymmetric cell runs two 2-vCPU guests on pCPU0-1: VM0 runs
`latprobe` and VM1 runs the guest spinlock stress, with four host hogs allowed
on pCPU0-3. For `cpuset`, the host hogs are confined to pCPU2-3.

## 2. Two-vCPU shared cell

Two vCPUs on two pCPUs, four host hogs on CPUs 0-3.

| Policy | p50 (µs) | p99 median (µs) | p99 IQR (µs) | p99 p vs EEVDF | p999 (µs) | Host agg |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 71.18 | 3955.18 | 3702.50–4385.44 | — | 7482.05 | 38,573,585,818 |
| cpuset | 70.07 | 352.53 | 351.50–361.70 | 0.009 | 1749.38 | 21,742,787,590 |
| FIFO | 70.38 | 90.03 | 87.68–91.05 | 0.009 | 164.46 | 33,742,094,599 |
| `scx_layered` | 78.86 | 16893.70 | 12330.48–33235.09 | 0.009 | 65679.96 | 34,911,899,360 |
| `scx_lavd` | 3607.28 | 7969.98 | 7963.33–7980.81 | 0.009 | 9022.48 | 40,390,146,696 |
| **`scx_virt`** | **77.85** | **94.17** | **93.22–97.94** | **0.009** | **127.61** | **39,054,217,775** |
| `scx_virt --no-wakeup` | 2701.28 | 6990.02 | 6940.87–7697.28 | 0.009 | 8004.59 | 39,897,621,289 |
| `scx_virt --no-preempt` | 2027.00 | 4006.61 | 3993.92–4006.90 | 0.754 | 6990.46 | 39,432,184,597 |

`scx_virt` reduces p99 by about 97.6% from EEVDF and is within 4 µs of FIFO.
Its aggregate host count is 1.2% above EEVDF. `cpuset` confines the same four
host processes to two pCPUs, so its lower host aggregate (56% of EEVDF) is not
a same-CPU-set capacity comparison; it is the static-isolation oracle.
`--no-wakeup` raises p99 to 6990.02 µs, and `--no-preempt` raises it to
4006.61 µs. The latter removes the direct local preempt path but retains the
boost DSQ, so it is an ablation of preemption rather than of all wakeup credit.
The `--no-preempt` p-value against EEVDF is not significant in this sample.

## 3. Light-latency and Redis cells

The light-latency cell (`--no-thr`) and Redis loopback cell retain the earlier
five-run set; they were not rerun with `host-hog`.

| Policy | Light p99 (µs) | Redis p99 (ms) | Redis requests/s |
|---|---:|---:|---:|
| EEVDF | 1773.35 | 15.34 | 103,600 |
| cpuset | 83.76 | 5.62 | 205,400 |
| FIFO | 87.80 | 5.55 | 205,400 |
| `scx_layered` | 13591.96 | 37.50 | 155,700 |
| `scx_lavd` | 8076.83 | 19.98 | 64,370 |
| **`scx_virt`** | **100.81** | **14.51** | **107,600** |

The light-latency result removes the guest throughput loop as a confounder.
The Redis cell saturates the guest vCPU pair. `cpuset` and FIFO win that cell
because the host load is confined away from the vCPU pCPUs; `scx_virt` keeps
host work on all four pCPUs and therefore does not demonstrate a
work-conservation advantage there.

## 4. Four-vCPU overcommit cell

One four-vCPU guest on two pCPUs; four host hogs on pCPU0-3. Values are guest
spin iterations per ten seconds. The no-yield row disables directed yield.

| Policy | 4v spin iterations | Host agg |
|---|---:|---:|
| EEVDF | 3,952,000 | 35,517,550,930 |
| cpuset | 2,931,000 | 23,176,733,938 |
| **`scx_virt`** | **4,169,000** | **32,190,043,107** |
| `scx_virt --no-yield` | 1,854,000 | 31,870,900,575 |

The directed-yield path raises guest spin progress 2.25× above the no-yield
ablation and 5.5% above EEVDF. The host aggregate is 9.4% below EEVDF, so the
guest gain is not free host capacity. The earlier FIFO, layered, and lavd rows
remain in `legacy-yes/overcommit-4v-spinlock/`; they are not mixed into this
five-run table.

## 5. Asymmetric two-VM cell

Two 2-vCPU guests share pCPU0-1. VM0 runs `latprobe` (wakeup latency plus a
creditless CPU-bound `THR` loop); VM1 runs the spinlock stress. Four host hogs
are allowed on pCPU0-3. The p99 is VM0 wakeup latency; the two progress
columns are VM1 spin iterations and VM0 `THR` iterations.

| Policy | p99 median (µs) | p99 IQR (µs) | p99 p vs EEVDF | VM1 spin (×10^6) | VM0 THR (×10^6) | Host agg |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 19837.40 | 11964.48–26230.83 | — | 3.340 | 747.5 | 29,965,897,996 |
| cpuset | 75024.90 | 19694.90–105458.89 | 0.175 | 3.403 | 713.3 | 21,547,737,876 |
| **`scx_virt`** | **4022.30** | **3509.83–7062.57** | **0.028** | **4.184** | **312.8** | **32,526,573,124** |

`scx_virt` lowers the latency p99 by 4.9× relative to EEVDF and 18.7× relative
to cpuset. It also raises VM1 spin progress by 25.3% over EEVDF and 22.9% over
cpuset, while raising host aggregate by 8.5%. The cost is the creditless
CPU-bound loop on VM0's vCPU1: `THR` falls 58% because that loop receives no
wakeup credit. This is the real trade-off: the policy protects VM0 wakeup
latency and improves VM1 lock progress, but CPU-bound work without a vCPU
wakeup hint loses share. The cpuset control does not isolate the two guests
from each other; both remain on pCPU0-1, and its p99 is worse than EEVDF.

## 6. Root-cause diagnostics

### FIFO four-vCPU overcommit

The FIFO cell sets all four vCPU threads to `SCHED_FIFO` priority 50. The
host's `/proc/sys/kernel/sched_rt_runtime_us` is 950000 with a 1000000 µs
period. During the failing run, QEMU's main thread remained `SCHED_OTHER`
(about 4.4% CPU in the sampled window), the I/O thread was `SCHED_OTHER` and
idle, and the four vCPU threads were `SCHED_FIFO` 50. Two vCPUs consumed the
RT budget on the two available pCPUs; the remaining two vCPU threads were
sleeping, and the guest serial log stayed empty. A 2-vCPU FIFO check on the
same image and host boots and prints `CHECK_DONE`. The failure is therefore
RT oversubscription and throttling of the four-vCPU cell, with QEMU's CFS
main/I/O threads starved of the residual bandwidth, not a broken guest image.
The evidence is in
[`diagnostics/fifo-clean/`](../results/measured/2026-12-09-rpi4/diagnostics/fifo-clean/)
and [`diagnostics/fifo-ps2/`](../results/measured/2026-12-09-rpi4/diagnostics/fifo-ps2/).

### `scx_layered` shared cell

The evaluated configuration places `CPU*` threads in a `Grouped` layer with
`cpus_range_frac=[0.5, 0.5]` and puts everything else in an `Open` host layer.
A three-second trace shows pCPU0 at 6.0% vCPU / 93.8% host hog and pCPU1 at
84.4% vCPU / 15.5% host hog. The host layer is not excluded from the vCPU
pCPUs, and the grouped layer does not reserve a stable pair for both vCPUs;
the latency vCPU therefore loses to host work on pCPU0. This is a placement
and sharing effect, not a lack of vCPU detection. The trace and layer config
are under
[`diagnostics/layered-trace2/`](../results/measured/2026-12-09-rpi4/diagnostics/layered-trace2/).

## 7. Trace occupancy and BPF cost

The committed `trace-3s` snapshot predates the aggregate-load matrix. It uses two vCPUs on
pCPU0-1 and four host hogs across all four pCPUs. The table reports vCPU and
host-hog occupancy for the vCPU-pinned pCPUs.

| Policy | pCPU0 vCPU | pCPU0 hog | pCPU1 vCPU | pCPU1 hog | pCPU2 hog | pCPU3 hog |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 87.7% | 12.1% | 71.0% | 29.0% | 100.0% | 99.8% |
| `scx_layered` | 64.6% | 35.3% | 71.5% | 28.5% | 99.8% | 99.6% |
| `scx_lavd` | 64.2% | 35.7% | 58.8% | 41.2% | 99.9% | 99.6% |
| `scx_virt` | 44.5% | 55.1% | 58.5% | 41.1% | 99.8% | 99.9% |

The aggregate-load loader reports the following average BPF cost per call with
`kernel.bpf_stats_enabled=1`:

| Program | Calls | Average ns |
|---|---:|---:|
| `select_cpu` | 1,022 | 1,389 |
| `enqueue` | 27,637 | 832 |
| `running` | 28,118 | 363 |
| `stopping` | 28,114 | 547 |
| `yield` | 8 | 2,143 |
| `dispatch` | 16,591 | 986 |
| `kvm_load` | 38,988 | 255 |
| `kvm_wakeup` | 12,402 | 205 |

The counters cover the loader lifetime, not only the trace window; the table
therefore reports cost per call rather than a trace-only CPU percentage.
Occupancy is a three-second snapshot and is phase-sensitive. The older trace
and BPF table are retained under `trace-3s/` for provenance; the aggregate-load matrix BPF
trace is in `diagnostics/trace-bpf/`.

## 8. Limitations

- One four-core Raspberry Pi 4 (`N=4`), one Alpine ARM64 guest, one host load
  generator, and no x86_64, SMT, or multi-tenant run. The policy is
  parameterized by runtime `N`; `MAX_CPUS=256` is the current implementation
  bound.
- Five runs per cell; p-values use a normal approximation and sit at the
  minimum non-zero value for complete separation. The no-preempt comparison
  is not significant.
- `host-agg` is the sum of four host-hog process counters over the guest
  window. It is not normalized by allowed CPU set or frequency. `cpuset`
  confines the hogs to two pCPUs, so its raw aggregate is not directly
  comparable to the all-pCPU policies.
- The shared and overcommit cells use four host hogs; the asymmetric cell
  uses the same four hogs while both guests share pCPU0-1.
- FIFO overcommit produces no guest result. The diagnostic isolates RT
  oversubscription and QEMU main/I/O starvation; no successful FIFO
  overcommit sample is claimed.
- Trace occupancy is a three-second snapshot. The BPF table covers loader
  lifetime rather than the trace window. The committed `trace-3s` occupancy
  predates the aggregate-load matrix; the layered and FIFO diagnostics are separate snapshots.
- Results do not establish production readiness, admission control,
  multi-tenant fairness, or behavior on larger hosts.

## 9. Re-analysis

The primary five-run matrix is stored under
[`results/measured/2026-12-09-rpi4/`](../results/measured/2026-12-09-rpi4/).
Per-cell summaries are regenerated with:

```bash
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/shared-2vcpu
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/overcommit-4v-spinlock
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/asymmetric-2vm
```

The earlier `yes`-hog cells are under `legacy-yes/`; they are not mixed into
the primary five-run summaries. `experiments/reproduce.sh` is a grouped subset and does
not reproduce the full matrix; the per-cell commands are in the artifact
guide.
