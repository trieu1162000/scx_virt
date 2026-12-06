# Related work and positioning

## 1. Baseline scheduling policies

**EEVDF** is the Linux fair-share scheduler since 6.6. It gives each task a
virtual deadline from its weight and eligible virtual time, and selects the
earliest eligible deadline. It is work-conserving and per-task: it has no
concept of a vCPU or of a VM's latency class. The EEVDF paper is
Stoica and Abdel-Wahab, *Earliest Eligible Virtual Deadline First* (1996).
Linux implementation: `kernel/sched/fair.c`.

**sched_ext** is the extensible scheduler class merged in Linux 6.12. It runs
a BPF `struct_ops` policy in kernel context and falls back to the fair class if
the policy stalls or errors. The kernel documentation defines the callback
contract, DSQ semantics, and the local-DSQ rule used by this prototype:
<https://docs.kernel.org/scheduler/sched-ext.html>.

The upstream scheduler collection is <https://github.com/sched-ext/scx>. The
policies most relevant here are:

- [`scx_layered`](https://github.com/sched-ext/scx/tree/main/scheds/rust/scx_layered)
  — configurable layers matched by `comm`, cgroup, or other predicates, with
  per-layer CPU ranges, slices, and preemption. It can approximate a vCPU
  partition with a `CommPrefix: CPU` layer, but it does not know the
  vCPU→pCPU assignment and its CPU range is dynamic.
- [`scx_lavd`](https://github.com/sched-ext/scx/tree/main/scheds/rust/scx_lavd)
  — latency-criticality and virtual-deadline scheduling for interactive
  workloads. It boosts frequently waking tasks, not VM topology.
- [`scx_bpfland`](https://github.com/sched-ext/scx/tree/main/scheds/rust/scx_bpfland)
  — a single-BPF-file interactive scheduler with a documented design; a useful
  example of the upstream code/documentation style.
- [`scx_simple`](https://github.com/sched-ext/scx-c-examples/tree/main/scheds/c)
  — the minimal C example: one shared DSQ and weighted vtime. It has no vCPU
  class and is used here as the generic sched_ext baseline.

`scx_layered` is the strongest drop-in baseline in this study because it can
match QEMU's `CPU n/KVM` comm and reserve CPUs. It remains a layer policy:
membership is by name, CPU allocation can grow and shrink, and the open host
layer may still use reserved CPUs when they appear idle. `scx_virt` instead
consumes an explicit vCPU→pCPU map and steers fully-affine host tasks away from
the reserved set.

## 2. vCPU-aware and paravirtual scheduling

**ByteDance `vcpu_sched`** (KVM Forum 2026) is the closest prior art: a
host-side sched_ext policy for fully allocated hosts with 1:1 vCPU:pCPU
pinning. It uses C0 residency, KVM pending-event and guest-busy hints, and
schedule-out RIP checks to adjust slices and dispatch vCPUs promptly. The talk
reports vCPU scheduling delays up to the millisecond range and notes that
strict vCPU priority can starve host tasks. No public repository or patch
series was available at the time of writing; the comparison is therefore
design-level, not numerical.

- Talk: <https://pretalx.com/kvm-forum-2026/talk/AWM8WP>
- Slides: <https://pretalx.com/media/kvm-forum-2026/submissions/AWM8WP/resources/Scaling_CP_XWB7JBM.pptx>

**Google `pvsched` v3** is a guest↔host scheduling interface, not a policy. A
guest driver publishes per-vCPU intent (`sched_policy`, `nice`, `rt_prio`,
`kern_cs`) in a shared page; a virtual PCI device carries the pages to the
host; a `virt/pvsched` framework attaches to KVM tracepoints and dispatches to
a policy implementing `pvsched_policy_ops` (module or BPF struct_ops). The
policy applies `sched_setattr` with a bounded boost and a throttle/cooldown.
It targets overcommit and latency-sensitive shared VMs but requires a guest
driver and a VMM device, and is not upstream.

- Kernel tree: <https://github.com/pvsched/linux>
- Design: <https://github.com/pvsched/linux/blob/pvsched-v3-7.1/Documentation/virt/kvm/pvsched-v3.rst>
- QEMU device: <https://github.com/pvsched/qemu/tree/pvsched-v3>
- BPF policy: <https://github.com/pvsched/bpf-policy>
- LPC 2026: <https://lpc.events/event/20/contributions/2482>

**IBM preferred CPUs / steal governor** is a guest-side, reactive mechanism:
the guest observes steal time and shrinks a preferred-CPU mask, and wakeup,
tick, and load balance avoid non-preferred CPUs. It is upstream and documented
in `Documentation/scheduler/sched-paravirt.rst`, applies to the fair class, and
does not use sched_ext.

**Tencent `sched/kvm`** (LWN, November 2025) is an adjacent non-sched_ext
approach: an EEVDF vCPU debooster plus KVM IPI-aware directed yield. It targets
vCPU jitter without guest changes. It is a patch series, not a merged feature.

## 3. Positioning

| | `scx_virt` | ByteDance `vcpu_sched` | `pvsched` v3 | `scx_layered` vCPU layer |
|---|---|---|---|---|
| Signal | `CPU n/KVM` comm; QMP validates TIDs and supplies vCPU→pCPU; affinity check | KVM hints, C0 residency, RIP | guest driver: priority/`nice`/`kern_cs` | comm/cgroup match |
| Host mechanism | fixed pCPU local DSQ, 500 µs slice, preempt kick; host steering to `N−k` pCPUs | slice adjustment, prompt dispatch, C0-aware selection | policy ops → `sched_setattr`, bounded boost | layer slice/preempt/CPU range |
| Guest/VMM change | none; QEMU-specific discovery | KVM changes | guest driver + VMM device + host module | none |
| Regime | host-loaded shared VM with spare pCPUs | fully allocated host, 1:1 pinned | overcommit / latency-sensitive shared VMs | general |
| Status | local prototype, WSL2/nested KVM | talk only, no public code found | v3 in progress, not upstream | production, configurable |

The defensible framing is:

> `scx_virt` is a host-only, VMM-metadata-driven **partition** policy. It turns
> an externally supplied vCPU→pCPU assignment into a sched_ext placement
> decision without guest cooperation, KVM changes, or a new ABI.

It sits between `scx_layered` (no vCPU topology) and `pvsched` (rich guest
signals, but a guest driver and VMM device). It is **not** an overcommit
solution, and it is not the first host-side sched_ext vCPU scheduler.

## 4. What this work does not claim

- It does not claim novelty over `vcpu_sched`; that work has no public code, so
  only a design comparison is possible.
- It does not claim that `scx_layered` is generally worse. The evaluated
  layered configuration is one tuned point, and layered has a much larger
  tuning space.
- It does not claim a new kernel interface or guest cooperation. The QMP map is
  a userspace VMM interface.
- It does not claim production readiness or multi-tenant fairness.
- It does not claim to solve true vCPU overcommit; the 4-vCPU/2-pCPU case is a
  measured failure.

## 5. Future interface direction

A natural extension is to replace the QMP metadata with `pvsched` hints: the
policy could consume per-vCPU priority and critical-section state while
retaining the fixed-placement and host-steering mechanism. That would make
`scx_virt` a policy behind the `pvsched` interface rather than a competitor to
it. A cgroup-based classifier is the obvious portability path for VMMs other
than QEMU.
