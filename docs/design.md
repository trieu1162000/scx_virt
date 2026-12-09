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

The policy does not reserve pCPUs; pinning belongs to the harness. The C3a
and C3b runs test overcommit (`m > k`) and keep both guests bootable. The
directed-yield path closes the guest-throughput gap to EEVDF, cpuset, and the
upstream sched_ext baselines in the two-VM cell, while host capacity remains
below EEVDF and cpuset.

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
- Guaranteeing both guest and host throughput in `m > k`; the two-VM cell
  beats EEVDF on guest spin throughput but not on host capacity.

## 4. Mechanism

### 4.1 vCPU identification

The loader attaches a kprobe to `kvm_arch_vcpu_load` and a tracepoint to
`kvm/kvm_vcpu_wakeup` before the guest starts. A task that loads a vCPU is
marked as a vCPU in `BPF_MAP_TYPE_TASK_STORAGE`. The tracepoint runs with the
vCPU task as `current` and marks the same task when it wakes from a KVM halt.
The loader does not read QMP data or translate PID namespaces.

The attach order matters. A vCPU already loaded before the hooks attach is
invisible until it next loads. Starting the loader before QEMU closes that gap
for the initial vCPU threads.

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

`ops.enqueue()` handles a credited vCPU outside the fair-share queue:

```text
vtime = max(vtime_now - credit, 0)
slice = min(credit, slice_ns)
p->scx.dsq_vtime = vtime
```

On a wakeup whose target pCPU is running an uncredited task and whose CPU is
in the task affinity mask, the vCPU is inserted at the head of
`SCX_DSQ_LOCAL_ON_CPU(cpu)` and the target receives a preempt kick. Every other
credited vCPU is inserted into `BOOST_DSQ`, a FIFO DSQ. Host tasks and
uncredited vCPUs enter `SHARED_DSQ` at `p->scx.dsq_vtime`, clamped to at least
`vtime_now`.

`ops.enable()` initializes each task at `vtime_now`. The policy keeps a per-pCPU
state: idle, running uncredited, or running credited. The direct preempt path
requires `SCX_ENQ_WAKEUP`, an uncredited target, and affinity for the target.
An idle target or a target already running a credited vCPU does not receive a
preempt kick. The host fallback also looks for an idle CPU in the task affinity
mask and sends an idle kick when one exists.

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
fast path; otherwise it reaches `enqueue()`. `ops.dispatch()` consumes
`BOOST_DSQ` before `SHARED_DSQ`. `ops.init()` creates both DSQs with
`scx_bpf_create_dsq()`.

### 4.5 Directed yield

`--no-yield` preserves the default yield behavior: `from->scx.slice` becomes
zero and the callback returns false. With a `to` task and both tasks marked as
vCPUs, the callback clears the donor's slice and credit, adds
`slice_ns / 2` to the donor's vtime, gives the receiver `cmax_ns`, marks it
`yield_urgent`, sets the receiver pCPU's `cpu_urgent` flag, and kicks that pCPU
when it is not running a credited vCPU.

An urgent receiver enters `BOOST_DSQ` at its head. Only a CPU whose
`cpu_urgent` flag is set scans `SHARED_DSQ`; it examines at most sixteen head
entries, moves the first urgent task whose affinity includes the current CPU to
the local DSQ, and clears the flag. When an urgent receiver starts,
`ops.running()` clears the task flag and the pCPU flag. The loader exposes
`yield_calls`, `yield_directed`, `yield_donated`, and `yield_kicks`.

## 5. Implementation

```text
src/bpf/scx_virt.bpf.c      policy: KVM detection, vtime credit, yield donation
src/loader/scx_virt.c       KVM hook attach, struct_ops attach/detach, counters
src/bpf/vcpu_vtime.bpf.c    weighted-vtime comparison prototype
src/loader/vcpu_vtime.c     loader for the comparison prototype
```

Key BPF maps:

| Map | Key → value | Purpose |
|---|---|---|
| `task_storage` | task → `struct task_ctx` | vCPU flag, wakeup credit, run start |
| `cpu_state` | pCPU → `u8` | idle, running uncredited, or running credited |
| `cpu_urgent` | pCPU → `u8` | a yield receiver targets this pCPU |
| `stats` | index → `u64` | detector, wakeup, enqueue, kick, and yield counters |

The default build produces `build/scx_virt`. Its loader attaches the KVM hooks,
then the struct_ops map, and unloads on `SIGINT`/`SIGTERM`. With
`kernel.bpf_stats_enabled=1`, the loader prints per-program call counts and
average runtime for the KVM hooks and scheduler callbacks. The
`vcpu_vtime` comparison loader is built explicitly with
`make build/vcpu_vtime`.

## 6. Invariants and safety

1. vCPU identity comes only from KVM hooks. The loader must start them before
   the guest starts so every vCPU enters KVM_RUN while they are attached.
2. Credited vCPUs use `BOOST_DSQ` unless a wakeup admits them directly to the
   target local DSQ. Host tasks and uncredited vCPUs use `SHARED_DSQ`.
3. Wakeup credit is bounded by `cmax_ns` and consumed by measured run time; an
   uncredited vCPU falls back to the fair-share vtime clamp.
4. The policy does not read QMP, translate PID namespaces, or assign fixed
   vCPU-to-pCPU placement.
5. Directed yield only donates between vCPU tasks. The urgent scan is bounded
   to sixteen queue entries, runs only on pCPUs with `cpu_urgent` set, and only
   moves a task whose affinity includes the dispatching CPU.
6. The policy assumes a stable VM topology while attached. Changing the vCPU
   count or CPU affinity requires restarting the loader.

## 7. Failure modes

- **Late attach**: a vCPU already loaded when the hooks attach is not observed
  until it next loads. Loading the policy before the guest avoids this gap.
- **Preempt-heavy wakeups**: a wakeup enqueue still sends a preempt kick when
  the target pCPU runs an uncredited task. With host hogs on the vCPU pCPUs,
  the kick count stays close to the wakeup count. The direct local insertion
  keeps latprobe p99 at 96 µs for two vCPUs and 102 µs for four vCPUs on two
  pCPUs in the clean runs, compared with 4.23/5.27 ms for EEVDF.
- **Host throughput**: the optional counter measured 8.39 M iterations for
  `scx_virt` and 5.27 M for cpuset in the two-vCPU cell, and 7.29 M versus
  5.93 M in the four-vCPU overcommit cell, over the same five-second window.
- **Yield donation**: under a four-vCPU/two-pCPU spinlock stress, the full
  policy produced 0.78 M directed donations and 4.17 M guest iterations in
  10 s. `--no-yield` produced no donations and 1.86 M iterations. With
  `paravirt_spinlocks=off`, the full policy produced 0.80 M donations and
  4.19 M iterations.
- **Multi-VM gap**: with two three-vCPU guests on two pCPUs, `scx_virt`
  completes all runs and detects all six vCPUs. It reaches 3.77e6 spin
  iterations, above EEVDF, cpuset, `scx_layered`, `scx_lavd`, and
  `--no-yield`. Its host counter remains below EEVDF and cpuset, so the
  four-core host still lacks spare capacity for both objectives.
- **Host saturation**: the policy does not steer host tasks away from vCPU
  pCPUs. Host work can collide with a vCPU, leaving the shared vtime order to
  resolve the conflict.
- **Prototype scope**: no dynamic topology updates, admission control, or
  production hardening.

## 8. Parameters

| Parameter | Default | Meaning |
|---|---:|---|
| `cmax_ns` | 500 µs | maximum wakeup credit |
| `slice_ns` | 2 ms | boost and shared queue slice |
| `HOGS` | `2 × load` | number of host `yes` hogs |
| `HOG_CPU` | `0-3` | harness affinity mask for hogs |
| `PIN_MODE` | `distinct` | harness vCPU pinning; `share` enables overcommit |
| `HOST_BENCH_SECS` | 0 | optional host counter duration |
| `--no-yield` | off | disable directed-yield donation |
| `NR_VMS` | 1 | number of guest VMs in the harness |

The `VCPU_PCPUS` environment variable belongs to the harness pinning layer, not
to the BPF policy.

## 9. Relationship to existing schedulers

`scx_simple` uses one shared vtime DSQ and has no vCPU class. `scx_layered` can
match `CPU` threads and reserve a grouped CPU set, but its vCPU layer is
dynamically sized and its open host layer may still use reserved CPUs when they
look idle. `scx_virt` adds KVM-detected wakeup credit and a boost queue to a
shared vtime DSQ. It
is not the first host-side sched_ext vCPU scheduler; ByteDance's `vcpu_sched`
and the `pvsched` line of work target related problems. See
[`related-work.md`](related-work.md) for the positioning and its limits.
