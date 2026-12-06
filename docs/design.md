# Design

## 1. Problem

A KVM host runs each guest vCPU as a host task (a QEMU thread named
`CPU n/KVM`). To the host scheduler, that thread is indistinguishable from any
other runnable task. When a host workload is allowed to run on the pCPU that
carries a latency-sensitive vCPU, the vCPU cannot execute guest code until the
host task yields or is preempted. The guest observes this as vCPU runnable
wait; a periodic guest workload observes it as tail latency.

The problem is not guest scheduling. The guest may run EEVDF, a real-time
policy, or its own sched_ext policy; it cannot schedule a vCPU that the host is
not running. The prototype therefore targets **host placement** only.

## 2. System model and scope

- Host: `N` pCPUs, of which `k` are reserved for vCPUs. The remaining
  `N - k` pCPUs carry host work.
- Guest: one VM with `m` vCPUs, each pinned to a reserved pCPU. The evaluated
  configuration is `m = k = 2`, `N = 16`.
- Host load: unpinned CPU-bound tasks that are allowed to run on any pCPU.
- Latency source: a periodic guest thread on vCPU0; throughput source: a
  CPU-bound guest thread on vCPU1.

The scope is a **host-loaded shared machine with spare pCPUs**. The policy
does not claim to solve true overcommit (`m > k`); that case is measured as a
negative result in [`evaluation.md`](evaluation.md).

## 3. Design goals and non-goals

Goals:

1. Recognize vCPU threads without guest cooperation or guest kernel changes.
2. Keep a vCPU on its assigned pCPU and let it preempt host work immediately.
3. Keep fully-affine host tasks off the reserved pCPUs.
4. Respect task affinity: never insert a task into a local DSQ whose CPU is
   outside its `cpus_mask`.
5. Remain small enough to audit and reproduce.

Non-goals:

- Load balancing vCPUs across pCPUs, gang scheduling, or SMT awareness.
- Tracking guest priority, locks, IPIs, or paravirtual hints.
- Multi-VM fairness or admission control.
- Production deployment, hotplug beyond the sched_ext `hotplug_seq` handshake,
  or support for non-QEMU VMMs.
- Solving `m > k` overcommit.

## 4. Mechanism

### 4.1 vCPU identification

The policy identifies a vCPU thread by its `CPU n/KVM` comm. This is the path
used in all reported measurements. The parser handles two-digit indices for
10–64 vCPUs.

`QMP query-cpus-fast` supplies `(vCPU index, host TID)` pairs. The harness
validates every TID against `/proc/<tid>/comm`; the loader uses the QMP index
to fill `vcpu_pcpu` with `index mod k` and keeps `vcpu_tids` for reporting. The
QMP TID map is **not** used as a BPF task key:

> `bpf_get_ns_current_pid_tgid()` translates the *current* task, not an
> arbitrary `task_struct *p`. sched_ext callbacks do not guarantee that
> `current == p`, so using the helper inside `enqueue(p)` can map a vCPU to
> another vCPU's TID. That produced `CPU 1/KVM -> pCPU0` in testing and
> disabled the policy with an invalid local-DSQ target.

The loader initializes all 64 `vcpu_pcpu` entries to `i mod k` before attach,
so the comm fallback works even if the QMP file is empty. The harness is
responsible for rejecting stale QMP sockets and mismatched TIDs.

### 4.2 Fixed vCPU placement

Each vCPU index `i` is assigned to pCPU `i mod k`. Before inserting into a
local DSQ, the policy checks `bpf_cpumask_test_cpu(target, p->cpus_ptr)`. A
mismatch between the QMP assignment and the affinity the VM manager actually
applied falls back to the shared vCPU DSQ; inserting into an invalid local DSQ
would disable the scheduler. On the valid path, the vCPU is inserted at the
head of the target pCPU's local DSQ (`SCX_DSQ_LOCAL_ON | cpu`) with a 500 µs
slice, followed by `scx_bpf_kick_cpu(cpu, SCX_KICK_PREEMPT)`. The preempt kick
is important: an idle kick only helps if the target is already idle, which is
not the interesting case when host work occupies the pCPU.

### 4.3 Host-task steering

For a host task with full affinity (`p->nr_cpus_allowed == N`), the policy
chooses a pCPU in `[k, N)` using `k + (pid mod (N - k))` and inserts the task
into that CPU's local DSQ with a 500 µs slice. Tasks with restricted affinity
fall back to a shared host DSQ, and the default `select_cpu` path is used. This
avoids inserting into a local DSQ whose CPU is not in the task's affinity mask;
such an invalid target can disable the scheduler.

### 4.4 Dispatch order

`dispatch(cpu)` drains the vCPU DSQ first, then the shared host DSQ. The
prototype intentionally does **not** insert directly into `SCX_DSQ_LOCAL` from
`select_cpu()`, so every task passes through `enqueue()` for classification and
counters. Production schedulers should use the direct path for latency; this is
an instrumentation trade-off, documented here rather than hidden.

## 5. Implementation

```text
src/bpf/scx_virt.bpf.c      policy: classification, enqueue, dispatch, counters
src/loader/scx_virt.c       QMP TID map, PID namespace, attach/detach, counters
src/bpf/vcpu_vtime.bpf.c    weighted-vtime comparison prototype
src/loader/vcpu_vtime.c     loader for the comparison prototype
```

Key BPF maps:

| Map | Key → value | Purpose |
|---|---|---|
| `vcpu_tids` | namespace TID → target pCPU | QMP validation/reporting; **not** used for BPF classification |
| `vcpu_pcpu` | vCPU index → target pCPU | comm placement; initialized `i mod k` for 0–63 |
| `nr_reserved_pcpus` | 0 → `k` | first host pCPU and host-steering bound |
| `ns_info` | 0/1 → `st_dev`/`st_ino` | reporting/wait PID-namespace translation |
| `wait_start` | namespace TID → timestamp | runnable-to-running wait accounting |
| `stats` | index → per-CPU counter | instrumentation only |

The loader reads `/sys/kernel/sched_ext/hotplug_seq`, loads the skeleton,
fills the maps, records the loader's PID namespace, and attaches the struct
ops. It unloads on `SIGINT`/`SIGTERM`. The `vcpu_vtime` prototype keeps a
single vtime-ordered DSQ and gives vCPUs 3× weight; it is retained as a
comparison, not as the main policy.

## 6. Invariants and safety

1. A vCPU is only placed on a pCPU in `[0, k)`, and `k < N`.
2. A host task is only steered when its affinity is the full CPU set.
3. No task, including a vCPU, enters a local DSQ on a CPU outside its affinity
   mask. vCPUs with a QMP/affinity mismatch use the shared vCPU DSQ.
4. The policy does not create a DSQ per pCPU; it uses the built-in local DSQs,
   so hotplug handling is delegated to sched_ext's hotplug sequence.
5. If the QMP map is empty, the comm fallback may classify no task; the policy
   then behaves as a host-only placement policy. It does not abort the guest.

The loader reads the QMP file and fills `vcpu_pcpu` before attaching. The
current implementation assumes a static VM topology. Changing `k`, the
vCPU-to-pCPU mapping, or the VM's vCPU count while the policy is attached is not
supported; restart the loader.

## 7. Failure modes

- **True overcommit (`m > k`)**: multiple vCPUs share a pCPU and the current
  fixed-placement policy does not provide a fair rotation or a bounded boost.
  The evaluated 4-vCPU/2-pCPU case stalls guest boot.
- **Wrong TIDs or stale QMP**: the harness validates `/proc/<tid>/comm` before
  attach and aborts on a mismatch. A stale QMP socket is removed by
  `start-guest.sh`.
- **QEMU without thread names**: the comm classifier fails, so the policy
  cannot identify vCPUs even though QMP still supplies the placement. Start
  QEMU with `-name ...,debug-threads=on` (QEMU 11+ names threads
  unconditionally).
- **Host saturation**: if the host has no spare pCPUs, steering host tasks to
  `[k, N)` can overload the remaining CPUs. The prototype does not implement a
  fairness or admission-control mechanism.

## 8. Parameters

| Parameter | Default | Meaning |
|---|---:|---|
| `VCPU_PCPUS` | 2 | number of pCPUs reserved for vCPUs (`k`) |
| vCPU slice | 500 µs | local-DSQ slice for vCPU threads |
| host slice | 500 µs | local-DSQ slice for steered host tasks |
| `HOGS` | `2 × load` | number of host `yes` hogs |
| `HOG_CPU` | `0-1` | affinity mask for hogs; the main cell uses `0-15` |
| `PIN_MODE` | `distinct` | `share` maps all vCPUs to CPUs `0..k-1` for overcommit tests |

## 9. Relationship to existing schedulers

`scx_simple` uses one shared vtime DSQ and has no vCPU class. `scx_layered` can
match `CPU` threads and reserve a grouped CPU set, but its vCPU layer is
dynamically sized and its open host layer may still use reserved CPUs when they
look idle. `scx_virt` adds fixed per-vCPU placement, a short preemptible vCPU
path, and explicit steering of fully-affine host tasks. It is not the first
host-side sched_ext vCPU scheduler; ByteDance's `vcpu_sched` and the `pvsched`
line of work target related problems. See [`related-work.md`](related-work.md)
for the positioning and its limits.
