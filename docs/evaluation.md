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

The host load is created with `taskset` affinity, not a full cgroup cpuset
isolation. The `scx_layered` baseline uses one tuned configuration:
`CommPrefix: CPU`, `Grouped` with two reserved CPUs, 500 µs slice, preempt;
the host layer is `Open`. The configuration is in
[`experiments/configs/scx_layered-vcpu.json`](../experiments/configs/scx_layered-vcpu.json).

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

At 2× the p50 **regresses** from 62.67 µs to 119.74 µs while p99 improves.
That trade-off is visible here and is not hidden by the 4× summary table.

![Guest latency, vCPU wait, throughput, and load scaling](figures/results.svg)

## 5. Trace evidence

The 1 s placement trace shows EEVDF leaving a host `yes` hog on CPU0 for 3.5%
of the window; vCPU0 gets 71.2%, idle 14.3%, and other 11.1%. Under `scx_virt`,
CPU0 has 0% host-hog time and the eight hogs are assigned to CPUs 4–11. The 3 s
steady trace confirms the placement: under `scx_virt`, hogs own CPUs 7 and
9–14 at ~100%, while CPU0 is idle 91.1% and has 0% host-hog time. Under
`scx_layered`, CPU0 has 26.7% vCPU and no host-hog time; its residual host load
is spread over CPUs 2–15.

This evidence supports the mechanism (host placement), not a general claim
about all sched_ext policies. Full traces are not included in the repository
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
so the guest makes no forward progress. This is a hard scope boundary, not a
result to omit. Any claim about "overcommitted VMs" would be false for this
prototype.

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
22.1 ms p999 outlier in one run is an example. Throughput is a raw loop count,
not a normalized rate. vCPU wait comes from `schedstat` sampling and may miss
short waits. The guest has no steal-time or KVM trace split because KVM
tracepoints emit no events under this nested setup.

**Baseline fairness.** `scx_layered` is evaluated with one tuned configuration,
not an exhaustive parameter search. `scx_simple` is a generic example, not a
vCPU-aware baseline. The comparison is therefore a scoped system comparison,
not a general ranking across configurations.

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

Until those are done, the artifact should be read as a **trace-driven
feasibility study with a negative overcommit result**, not a final performance
evaluation.
