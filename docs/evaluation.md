# Evaluation

## 1. Questions

1. Does host blindness produce a measurable guest tail-latency gap versus
   EEVDF on this testbed?
2. Do generic and tuned upstream sched_ext policies close that gap?
3. What does a host-side fixed-placement and host-steering policy add, and
   where does it fail?
4. Does the policy survive true vCPU overcommit?

## 2. Testbed

| Component | Configuration |
|---|---|
| Host | WSL2 on Windows, AMD Ryzen 7 5800H (8C/16T), 16 logical pCPUs |
| Host kernel | 6.18.54.1-microsoft-standard-WSL2+ (sched_ext enabled) |
| Virtualization | nested KVM (`/dev/kvm`), QEMU 10.2.1 |
| Guest | Alpine 6.12.115-virt, 2 vCPUs, 1 GiB RAM, initramfs |
| vCPU placement | vCPU0 → pCPU0, vCPU1 → pCPU1, pinned after QEMU continues |
| Guest workload | `latprobe`: 1 ms absolute wakeup on vCPU0; CPU-bound loop on vCPU1; 10 s |
| Host load | 8 unpinned `yes` hogs allowed on all 16 pCPUs (4× cell) |
| Repetitions | 3 at 4×; 1 at 1× and 2× |
| Baseline sched_ext | `scx_simple`; `scx_layered` v1.1.5, commit `4df025e` |

The host load is controlled with `taskset` affinity (without cgroup cpusets). The `scx_layered` baseline uses one tuned configuration:
`CommPrefix: CPU`, `Grouped` with two reserved CPUs, 500 µs slice, preempt;
the host layer is `Open`. The configuration is in
`experiments/gen-layered-config.py`, which computes the vCPU fraction from
`nproc` and `VCPU_PCPUS`.

`scx_simple` was built from the WSL kernel's `tools/sched_ext` tree and patched
only for the older `dsq_vtime` API exposed by that kernel. The `scx_virt`
policy and the loaders are built from this repository.

## 3. Metrics

- **Guest latency**: absolute wakeup lateness of the 1 ms periodic thread,
  reported as p50/p99/p999 over the 10 s run.
- **Throughput**: loop iterations completed by the vCPU1 thread in the same
  10 s window. Values are raw iteration counts, not normalized rates.
- **vCPU wait**: accumulated `/proc/<tid>/schedstat` runqueue wait for each
  vCPU host thread over the run, sampled every 10 ms.
- **Trace occupancy**: share of `sched_switch` time on a pCPU by task class
  (`CPU n/KVM`, `yes`, idle, other) during a 3 s trace window.

## 4. Main result (4×, median of 3)

| Policy | p50 (µs) | p99 (µs) | p999 (µs) | Throughput | vCPU0 wait (ms) | vCPU1 wait (ms) |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 110.89 | 1821.88 | 5347.59 | 8.462e9 | 213.39 | 17.53 |
| `scx_simple` | 106.88 | 14103.51 | 22852.69 | 8.915e9 | 378.24 | 134.06 |
| `scx_layered` | 115.03 | 245.97 | 1276.98 | 8.689e9 | 5.96 | 53.39 |
| **scx_virt** | **114.81** | **172.43** | **555.42** | **8.924e9** | **3.94** | 40.58 |

Relative to EEVDF, the median run changes are p99 −90.5%, p999 −89.6%,
throughput +5.5%, vCPU0 wait −98.2%. Relative to the tuned `scx_layered`
baseline, p99 is −29.9%, p999 −56.5%, throughput +2.7%, vCPU0 wait −33.9%,
and vCPU1 wait −24.0%. These percentages are descriptive statistics over three
runs, not significance tests.

### Per-run spread

The medians hide substantial run-to-run variance. Ranges over the three 4×
runs:

| Policy | p99 range (µs) | p999 range (µs) | Throughput range | vCPU0 wait range (ms) |
|---|---:|---:|---:|---:|
| EEVDF | 497.81–2376.52 | 2441.14–5489.97 | 8.461–8.550e9 | 122.35–328.13 |
| `scx_simple` | 1109.63–24231.62 | 13840.27–62364.00 | 8.820–8.956e9 | 270.10–781.12 |
| `scx_layered` | 219.93–270.51 | 1182.82–2341.88 | 8.644–8.817e9 | 2.74–14.71 |
| `scx_virt` | 165.89–285.35 | 541.77–22117.51 | 8.703–9.019e9 | 2.84–12.62 |

One `scx_virt` run has a 22.1 ms p999 outlier. The median still uses all three
runs; the outlier is not discarded. EEVDF's p99 spans a factor of 4.8 across
only three runs, which is the main reason the result must be treated as
local-only evidence.

### 1× and 2× cells (single run)

| Load | Policy | p50 (µs) | p99 (µs) | p999 (µs) | Throughput | vCPU0 wait (ms) |
|---|---|---:|---:|---:|---:|---:|
| 1× | EEVDF | 107.37 | 266.40 | 2090.88 | 9.603e9 | 52.29 |
| 1× | scx_virt | 104.56 | 168.76 | 297.38 | 9.856e9 | 5.84 |
| 2× | EEVDF | 62.67 | 360.02 | 2323.16 | 9.266e9 | 69.78 |
| 2× | scx_virt | 119.74 | 224.09 | 595.19 | 9.582e9 | 3.09 |

At 2×, `p50` regresses from 62.67 µs to 119.74 µs while `p99` drops from 360.02 µs to 224.09 µs.

![Guest wakeup latency, vCPU wait, throughput, and load scaling](figures/results.svg)

## 5. Trace evidence

The 1 s placement trace shows EEVDF leaving a host `yes` hog on CPU0 for 3.5%
of the window; vCPU0 gets 71.2%, idle 14.3%, and other 11.1%. Under `scx_virt`,
CPU0 has 0% host-hog time and the eight hogs are assigned to CPUs 4–11. The 3 s
steady trace confirms the placement: under `scx_virt`, hogs own CPUs 7 and
9–14 at ~100%, while CPU0 is idle 91.1% and has 0% host-hog time. Under
`scx_layered`, CPU0 has 26.7% vCPU and no host-hog time; its residual host load
is spread over CPUs 2–15.

These traces verify the host-placement mechanism on this testbed. Full traces are not included in the repository
because they are large; the per-policy summaries are in
[`results/measured/2026-12-06-final/traces/`](../results/measured/2026-12-06-final/traces/), and
the trace harness can regenerate them.

![Per-pCPU host-hog occupancy and true overcommit boundary](figures/trace.svg)

## 6. Negative result: true overcommit

4-vCPU guest, all vCPUs pinned to 2 pCPUs, 8 unpinned host hogs:

| Policy | p99 (µs) | p999 (µs) | Throughput | vCPU0 wait (ms) | Outcome |
|---|---:|---:|---:|---:|---|
| EEVDF | 5956.06 | 8042.53 | 5.758e9 | 824.46 | completes |
| `scx_virt` | — | — | — | 9683.77 | guest boot stalls; ~7M vCPU enqueues |
| `scx_layered` | 709935.44 | 797529.10 | 4.902e9 | 8879.21 | completes but degrades badly |

`scx_virt` is **not usable** in this configuration. The fixed-placement policy
does not rotate multiple vCPUs sharing one pCPU or bound their boosted service,
so the guest makes no forward progress. The prototype is therefore restricted
to regimes where `m <= k`.

## 7. Interpretation

The data support three scoped observations:

1. On this testbed, host work landing on a vCPU pCPU is associated with a large
   guest p99 gap versus EEVDF.
2. Generic `scx_simple` does not close the gap; a tuned `scx_layered` vCPU
   layer narrows it substantially.
3. Fixed vCPU placement plus host-task steering improves p99/p999 and vCPU0
   wait over the tuned layered configuration in this cell, with throughput flat
   or slightly higher. It does not improve vCPU1 wait and it fails true
   overcommit.

They do **not** support claims about production readiness, all workloads, other
hosts, multi-VM fairness, or superiority over `scx_layered` in general.

## 8. Threats to validity

**Internal validity.** Three repetitions at 4× and one at 1×/2×; no confidence
intervals or significance tests. Runs are not ABBA-interleaved, so treatment
order and host noise may confound the result. EEVDF's p99 varies by 4.8× across
three runs. One `scx_virt` p999 outlier is 22.1 ms.

**External validity.** One host (WSL2 nested KVM on a Ryzen 7 5800H), one guest
image, one synthetic workload, one VM. Results may not transfer to bare metal,
other CPU topologies, NUMA, SMT, or real cloud workloads.

**Construct validity.** Latency is measured by a 1 ms absolute timer inside the
guest, not by an application-level frame deadline. A long stall can produce
catch-up samples in the next periods, which can over-weight that stall; the
22.1 ms p999 outlier in one run is an example. Throughput is a raw 10 s loop
count. vCPU wait comes from `schedstat` sampling and may miss
short waits. The guest has no steal-time or KVM trace split because KVM
tracepoints emit no events under this nested setup.

**Baseline fairness.** `scx_layered` is evaluated with one tuned configuration,
not an exhaustive parameter search. `scx_simple` is a generic example, not a
vCPU-aware baseline. Results compare these specific configurations.

**Conclusion validity.** The mechanism is supported by trace occupancy and
vCPU0 wait, but the experiment does not isolate the contribution of each of the
three mechanisms (classification, fixed local DSQ + preempt, host steering).
An ablation is future work.

## 9. What would change the conclusion

- A bare-metal host with controlled frequency, no Hyper-V noise, and ABBA
  interleaving over at least 5–10 repetitions.
- A full cgroup cpuset control that moves all non-VM host tasks off the vCPU
  pCPUs under EEVDF, to test whether static isolation alone explains the latency reduction.
- A broader `scx_layered` tuning search and a vCPU-aware upstream baseline.
- Multi-VM fairness and host-throughput measurements.
- A guest-side and KVM-side phase split on bare metal.
- An ablation of classification, placement, and steering.

These measurements establish a local, trace-driven feasibility study with a
documented overcommit failure.

## 10. Raspberry Pi 4 five-run matrix

The 2026-12-09 matrix on the four-core Raspberry Pi 4 used ABBA-interleaved
five-run groups. Raw logs, host counters, and per-cell summaries are in
[`results/measured/2026-12-09-rpi4/`](../results/measured/2026-12-09-rpi4/).

### C1: two-vCPU shared

| Policy | p99 median (µs) | p99 IQR (µs) | Host counter | Guest iterations |
|---|---:|---:|---:|---:|
| EEVDF | 3650.70 | 3617.72–3764.42 | 8,434,995 | 9.78e8 |
| cpuset | 352.11 | 343.90–369.04 | 4,430,568 | 1.29e9 |
| FIFO | 91.43 | 87.46–101.09 | 7,475,084 | 1.29e9 |
| scx_layered | 29823.20 | 27033.91–31964.52 | 6,408,074 | 9.80e8 |
| scx_lavd | 8901.94 | 8407.56–9131.42 | 6,712,255 | 7.05e8 |
| scx_virt | 101.78 | 97.24–104.24 | 8,249,382 | 9.29e8 |
| scx_virt --no-wakeup | 98.09 | 97.94–98.26 | 8,128,304 | 9.60e8 |
| scx_virt cmax250 | 98.07 | 96.39–99.72 | 7,907,578 | 9.25e8 |
| scx_virt cmax1000 | 100.64 | 100.44–102.98 | 8,370,979 | 9.26e8 |

### C2: light latency-only guest

The guest probe runs without the CPU1 throughput thread.

| Policy | p99 median (µs) | p99 IQR (µs) | Host counter |
|---|---:|---:|---:|
| EEVDF | 1773.35 | 1039.07–1993.17 | 8,716,482 |
| cpuset | 83.76 | 80.70–89.83 | 5,458,177 |
| FIFO | 87.80 | 87.44–88.81 | 8,721,489 |
| scx_layered | 13591.96 | 11900.79–18111.79 | 7,216,365 |
| scx_lavd | 8076.83 | 8070.87–8141.37 | 7,206,903 |
| scx_virt | 100.81 | 100.27–105.83 | 8,666,609 |

### C2 Redis

The Redis cell runs `redis-server` on guest vCPU0 and `redis-benchmark` on
guest vCPU1 over loopback.

| Policy | p99 median (ms) | Redis requests/s | Host counter |
|---|---:|---:|---:|
| EEVDF | 15.34 | 103,600 | 7,589,077 |
| cpuset | 5.62 | 205,400 | 4,590,969 |
| FIFO | 5.55 | 205,400 | 7,063,385 |
| scx_layered | 37.50 | 155,700 | 6,479,185 |
| scx_lavd | 19.98 | 64,370 | 6,443,949 |
| scx_virt | 14.51 | 107,600 | 7,705,517 |

### C3: spinlock overcommit

C3a is one four-vCPU guest on two pCPUs. C3b is two three-vCPU guests on two
pCPUs. Values are guest spin iterations per ten seconds.

| Policy | C3a iterations | C3a host counter | C3b iterations | C3b host counter |
|---|---:|---:|---:|---:|
| EEVDF | 3.17e6 | 7,577,653 | 3.61e6 | 7,001,221 |
| cpuset | 3.02e6 | 4,431,555 | 3.50e6 | 4,171,713 |
| FIFO | timeout | 4,653,338 | timeout | 4,386,052 |
| scx_layered | 1.46e6 | 6,498,051 | 1.14e6 | 3,027,379 |
| scx_lavd | 2.01e6 | 5,588,265 | 1.34e6 | 3,135,648 |
| scx_virt | 4.19e6 | 6,920,853 | 2.06e6 | 3,439,391 |
| scx_virt --no-yield | 1.90e6 | 7,248,640 | 1.16e6 | 2,383,577 |

`scx_virt` beats the upstream sched_ext baselines and the no-yield ablation in
both overcommit cells. In C3b it remains below EEVDF and cpuset, so the
directed-yield path does not close the two-VM gap on this four-core host.

### W4: three-second ftrace windows

The trace harness ran with two vCPUs, two reserved pCPUs, four host hogs, and
a three-second window. Per-CPU occupancy:

| Policy | pCPU0 vCPU | pCPU1 vCPU | pCPU2 host | pCPU3 host |
|---|---:|---:|---:|---:|
| EEVDF | 87.7% | 71.0% | 100.0% | 99.8% |
| `scx_layered` | 64.6% | 71.5% | 99.8% | 99.6% |
| `scx_lavd` | 64.2% | 58.8% | 99.9% | 99.6% |
| `scx_virt` | 51.6% | 50.8% | 99.9% | 99.9% |

The scx_virt BPF runtime counters from the loader were:

| Program | Calls | Average ns |
|---|---:|---:|
| `select_cpu` | 1,290 | 1,515 |
| `enqueue` | 367,710 | 453 |
| `running` | 368,454 | 321 |
| `stopping` | 368,450 | 437 |
| `yield` | 179,886 | 921 |
| `dispatch` | 368,394 | 2,778 |
| `kvm_load` | 207,857 | 291 |
| `kvm_wakeup` | 844 | 260 |

The counters cover the loader lifetime rather than only the three-second trace
window; the table therefore reports average cost per call. Trace summaries are
under `results/measured/2026-12-09-rpi4/W4/`.
