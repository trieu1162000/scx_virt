# Expected results

This file records the qualitative ordering a reproduction should confirm.
Raw runs and medians from the reference host are under
[`../measured/2026-12-09-rpi4/`](../measured/2026-12-09-rpi4/).

| Claim | Experiment | Expected direction | Caveat |
|---|---|---|---|
| Host work on a vCPU pCPU inflates guest tail latency | shared 2-vCPU | EEVDF p99 and vCPU wait materially higher than `scx_virt` | host-load dependent |
| Generic sched_ext does not distinguish vCPUs | `scx_simple` | not measured in this matrix; do not infer a result | no Pi run |
| The evaluated layered vCPU layer is a functional baseline | `scx_layered` | one tuned configuration, much worse than EEVDF on this host | not a general layered result |
| `scx_virt` keeps the shared-cell p99 near 100 µs | shared 2-vCPU | p99 near 100 µs while the raw host counter stays near EEVDF | four-core Pi; counter not normalized |
| Directed yield changes overcommit throughput | 4-vCPU and 2-VM spinlock | `scx_virt` median exceeds no-yield and upstream sched_ext baselines; 2-VM runs are 7.3–8.2e6 | host counter below EEVDF but above cpuset |
| Redis saturation trades guest latency for host work | Redis loopback | cpuset and FIFO have lower p99 and higher request rate; `scx_virt` is slightly better than EEVDF | raw host counter is not capacity |

Values are medians; the two-VM iteration total is the sum of both guests.

Absolute values depend on the host. Keep negative results and report ordering
changes; do not re-label a failed run as a successful sample.
