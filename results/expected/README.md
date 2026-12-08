# Expected results

This file records what a successful reproduction should look like **before**
looking at a new machine's numbers. The measured values from the reference
testbed are in [`../measured/2026-12-06-final/`](../measured/2026-12-06-final/);
absolute values vary by machine.

## Qualitative expectations

| Claim | Experiment | Expected direction | Tolerance / caveat |
|---|---|---|---|
| Host work on a vCPU pCPU inflates guest tail latency | EEVDF 4× | p99 and vCPU0 wait materially higher than 1× | Testbed-dependent; WSL2 noise can be large |
| Generic sched_ext does not distinguish vCPUs | `scx_simple` 4× | p99 and vCPU0 wait at least as bad as EEVDF, often worse | `scx_simple` is not vCPU-aware |
| A tuned layered vCPU layer narrows the gap | `scx_layered` 4× | p99 well below EEVDF, above the prototype | Single tuned config |
| KVM wakeup credit changes overcommit latency | `scx_virt` 4 vCPU / 2 pCPU | collect p99 and boot completion against EEVDF and cpuset | Ten boots completed; p99 above controls |
| True overcommit remains a latency challenge | 4 vCPUs / 2 pCPUs | compare guest p99 and boot completion; keep the negative result | Negative result; do not present as solved |

## Quantitative sanity ranges (reference testbed)

These are broad ranges from the three 4× runs, not acceptance thresholds:

- `scx_virt` p99: 165–285 µs; p999: 542 µs–22.1 ms (one outlier).
- `scx_layered` p99: 220–271 µs.
- EEVDF p99: 498–2377 µs.
- `scx_simple` p99: 1.1–24.2 ms.
- `scx_virt` vCPU0 wait: 2.8–12.6 ms; EEVDF: 122–328 ms.
- `scx_virt` throughput: 8.70–9.02e9 iterations in 10 s.

A different host may produce different absolute values. The relative ordering
is the claim; if the ordering does not hold, report it and do not discard runs.

## What is not expected

- The prototype is not expected to improve vCPU1 wait; in the measured set it
  is worse than EEVDF (40.58 ms vs 17.53 ms).
- The prototype is not expected to work under true overcommit.
- No claim is made about host throughput, fairness, multi-VM isolation, or
  production readiness.
