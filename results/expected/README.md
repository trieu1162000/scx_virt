# Expected results

This file records the qualitative ordering a reproduction should confirm.
Raw runs and medians from the reference host are under
[`../measured/2026-12-09-rpi4/`](../measured/2026-12-09-rpi4/).

| Claim | Experiment | Expected direction | Caveat |
|---|---|---|---|
| Host work on a vCPU pCPU inflates guest tail latency | shared 2-vCPU | EEVDF p99 and vCPU wait materially higher than `scx_virt` | host-load dependent |
| Generic sched_ext does not distinguish vCPUs | `scx_simple` | p99 at least as bad as EEVDF | not vCPU-aware |
| A tuned layered vCPU layer narrows the gap | `scx_layered` | p99 below EEVDF, above `scx_virt` | one tuned config |
| KVM wakeup credit lowers shared-cell latency | `scx_virt` | p99 near 100 µs while host counter stays near EEVDF | four-core Pi |
| Directed yield changes overcommit throughput | 4-vCPU and 2-VM spinlock | `scx_virt` beats no-yield and upstream sched_ext | host capacity below EEVDF/cpuset |
| Redis saturation trades guest latency for host capacity | Redis loopback | cpuset wins p99; `scx_virt` posts the highest host counter | designed trade-off |

Absolute values depend on the host. Keep negative results and report ordering
changes rather than discarding runs.
