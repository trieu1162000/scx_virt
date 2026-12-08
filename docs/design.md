# Design

## 1. Problem

A KVM host runs each guest vCPU as a host task. To the host scheduler, that
task is indistinguishable from any other runnable task. When host work occupies
the pCPU that carries a latency-sensitive vCPU, the vCPU cannot execute guest
code until the host task yields or is preempted. The guest observes this as
vCPU runnable wait; a periodic guest workload observes it as tail latency.

The guest may run EEVDF, a real-time policy, or its own sched_ext policy; it
cannot schedule a vCPU that the host is not running. The prototype targets
host scheduling of vCPU tasks. It does not modify the guest kernel or the VMM.

## 2. System model and scope

- Host: `N` pCPUs. The test harness pins each vCPU to a pCPU and runs
  unpinned CPU-bound host tasks around it.
- Guest: one VM with `m` vCPUs. The evaluated configurations are `m = 2` with
  two vCPU pCPUs, and `m = 4` overlapped on two vCPU pCPUs.
- Latency source: a periodic guest thread on vCPU0; throughput source: a
  CPU-bound guest thread on vCPU1.
- Host load: `yes` processes, controlled by `HOGS` and `HOG_CPU`.

The policy does not reserve pCPUs; pinning belongs to the harness. It also does
not claim to solve true overcommit (`m > k`). The four-vCPU/two-pCPU runs test
whether the policy keeps the guest bootable and measure the latency cost of
the current credit path.

## 3. Design goals and non-goals

Goals:

1. Recognize vCPU tasks from KVM activity without guest cooperation, QMP
   metadata, or thread-name parsing.
2. Give a waking vCPU a bounded scheduling credit while charging actual run
   time against it.
3. Keep host tasks and vCPUs in one vtime-ordered DSQ so the policy has a
   fair-share fallback when credit is exhausted.
4. Respect task affinity when selecting an idle CPU.
5. Remain small enough to audit and reproduce.

Non-goals:

- Load balancing vCPUs across pCPUs, gang scheduling, or SMT awareness.
- Tracking guest priority, locks, IPIs, or paravirtual hints.
- Multi-VM fairness or admission control.
- Production deployment, dynamic topology updates, or hotplug beyond the
  sched_ext handshake.
- Solving `m > k` overcommit.

## 4. Mechanism

### 4.1 vCPU identification

The loader attaches a kprobe to `kvm_arch_vcpu_ioctl_run` and a tracepoint to
`kvm/kvm_vcpu_wakeup` before the guest starts. A task that enters KVM_RUN is
marked as a vCPU in `BPF_MAP_TYPE_TASK_STORAGE`. The tracepoint runs with the
vCPU task as `current` and marks the same task when it wakes from a KVM halt.
The loader does not read QMP data or translate PID namespaces.

The attach order matters. A vCPU already inside KVM_RUN before the hooks attach
is invisible until it next exits and re-enters. Starting the loader before
QEMU closes that gap for the initial vCPU threads.

### 4.2 Wakeup credit

A sleep wakeup grants full credit on the scheduling path:

```text
if (is_vcpu && (enq_flags & SCX_ENQ_WAKEUP))
    credit = cmax_ns
```

The `kvm_vcpu_wakeup` tracepoint handles halt-poll wakeups and grants half
credit only when `valid && !waited`:

```text
if (!no_wakeup && valid && !waited)
    credit = cmax_ns / 2
```

The tracepoint overwrites the credit rather than adding to it, so a wakeup
does not create an unbounded boost.

`ops.enqueue()` handles a credited vCPU ahead of the fair-share queue:

```text
vtime = max(vtime_now - credit, 0)
slice = min(credit, slice_ns)
p->scx.dsq_vtime = vtime
insert into the shared DSQ with vtime
```

`ops.enable()` initializes each task at `vtime_now`. Host tasks and uncredited
vCPUs enter the shared DSQ at `p->scx.dsq_vtime`, clamped to at least
`vtime_now`. A credited vCPU therefore sorts ahead of ordinary tasks.

The policy keeps a per-pCPU state: idle, running uncredited, or running
credited. A wakeup enqueue sends a preempt kick only when the target pCPU is
running an uncredited task. An idle target or a target already running a
credited vCPU does not receive a preempt kick. The host fallback also looks for
an idle CPU in the task affinity mask and sends an idle kick when one exists.

### 4.3 Runtime accounting

`ops.running()` records the start timestamp and advances `vtime_now` when the
task's vtime is newer. It marks the pCPU as running credited when the running
task is a vCPU with remaining credit, and running uncredited otherwise.

`ops.stopping()` clears the pCPU state and charges the elapsed run time:

```text
p->scx.dsq_vtime += delta_ns * 100 / weight
credit = max(credit - delta_ns, 0)
```

The next wakeup therefore starts with no more than `cmax_ns` of credit, and a
vCPU that runs longer than its credit returns to fair sharing.

### 4.4 Dispatch and idle path

`ops.select_cpu()` calls `scx_bpf_select_cpu_dfl()` with
`SCX_OPS_KEEP_BUILTIN_IDLE`. When the default path reports an idle CPU, a vCPU
receives full wakeup credit and the task is inserted into the local DSQ for the
fast path; otherwise it reaches `enqueue()`. `ops.dispatch()` consumes the
shared DSQ. `ops.init()` creates DSQ 0 with `scx_bpf_create_dsq()`.

The prototype does not implement `ops.yield()`.

## 5. Implementation

```text
src/bpf/scx_virt.bpf.c      policy: KVM detection, vtime credit, shared DSQ
src/loader/scx_virt.c       KVM hook attach, struct_ops attach/detach, counters
src/bpf/vcpu_vtime.bpf.c    weighted-vtime comparison prototype
src/loader/vcpu_vtime.c     loader for the comparison prototype
```

Key BPF maps:

| Map | Key → value | Purpose |
|---|---|---|
| `task_storage` | task → `struct task_ctx` | vCPU flag, wakeup credit, run start |
| `cpu_state` | pCPU → `u8` | idle, running uncredited, or running credited |
| `stats` | index → `u64` | detector, wakeup, enqueue, and kick counters |

The default build produces `build/scx_virt`. Its loader attaches the KVM hooks,
then the struct_ops map, and unloads on `SIGINT`/`SIGTERM`. The
`vcpu_vtime` comparison loader is built explicitly with
`make build/vcpu_vtime`.

## 6. Invariants and safety

1. vCPU identity comes only from KVM hooks. The loader must start them before
   the guest starts so every vCPU enters KVM_RUN while they are attached.
2. Every task enters the shared vtime DSQ. The idle fast path is the only local
   DSQ insertion, after `scx_bpf_select_cpu_dfl()` reports an idle CPU.
3. Wakeup credit is bounded by `cmax_ns` and consumed by measured run time; an
   uncredited vCPU falls back to the fair-share vtime clamp.
4. The policy does not read QMP, translate PID namespaces, or assign fixed
   vCPU-to-pCPU placement.
5. The policy assumes a stable VM topology while attached. Changing the vCPU
   count or CPU affinity requires restarting the loader.

## 7. Failure modes

- **Late attach**: a vCPU already inside KVM_RUN when the hooks attach is not
  observed until it next exits and re-enters KVM_RUN. Loading the policy before
  the guest avoids this gap.
- **Preempt-heavy wakeups**: a wakeup enqueue still sends a preempt kick when
  the target pCPU runs an uncredited task. With host hogs on the vCPU pCPUs,
  the kick count stays close to the wakeup count. In single runs, latprobe p99
  was 3.68 ms for two vCPUs (EEVDF 4.23 ms, cpuset 0.33 ms) and 4.66 ms for
  four vCPUs on two pCPUs (EEVDF 5.27 ms, cpuset 5.12 ms).
- **Host saturation**: the policy does not steer host tasks away from vCPU
  pCPUs. Host work can collide with a vCPU, leaving the shared vtime order to
  resolve the conflict.
- **Prototype scope**: no dynamic topology updates, admission control, or
  production hardening.

## 8. Parameters

| Parameter | Default | Meaning |
|---|---:|---|
| `cmax_ns` | 500 µs | maximum wakeup credit |
| `slice_ns` | 2 ms | shared-DSQ slice |
| `HOGS` | `2 × load` | number of host `yes` hogs |
| `HOG_CPU` | `0-1` | harness affinity mask for hogs |
| `PIN_MODE` | `distinct` | harness vCPU pinning; `share` enables overcommit |

The `VCPU_PCPUS` environment variable belongs to the harness pinning layer, not
to the BPF policy.

## 9. Relationship to existing schedulers

`scx_simple` uses one shared vtime DSQ and has no vCPU class. `scx_layered` can
match `CPU` threads and reserve a grouped CPU set, but its vCPU layer is
dynamically sized and its open host layer may still use reserved CPUs when they
look idle. `scx_virt` adds KVM-detected wakeup credit to a shared vtime DSQ. It
is not the first host-side sched_ext vCPU scheduler; ByteDance's `vcpu_sched`
and the `pvsched` line of work target related problems. See
[`related-work.md`](related-work.md) for the positioning and its limits.
