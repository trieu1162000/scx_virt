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

- [`scx_layered`](https://github.com/sched-ext/scx/tree/main/scheds/rust/scx_layered):
  configurable layers matched by `comm`, cgroup, or other predicates, with
  per-layer CPU ranges, slices, and preemption. It can approximate a vCPU
  partition with a `CommPrefix: CPU` layer, but it does not know the
  vCPU→pCPU assignment and its CPU range is dynamic.
- [`scx_lavd`](https://github.com/sched-ext/scx/tree/main/scheds/rust/scx_lavd):
  latency-criticality and virtual-deadline scheduling for interactive
  workloads. It boosts frequently waking tasks, not VM topology.
- [`scx_bpfland`](https://github.com/sched-ext/scx/tree/main/scheds/rust/scx_bpfland):
  a single-BPF-file interactive scheduler with a documented design; a useful
  example of the upstream code/documentation style.
- [`scx_simple`](https://github.com/sched-ext/scx-c-examples/tree/main/scheds/c):
  the minimal C example: one shared DSQ and weighted vtime. It has no vCPU
  class; the committed Raspberry Pi matrix does not include it.

The evaluated `scx_layered` configuration is a functional baseline: it can
match QEMU's `CPU n/KVM` comm and reserve CPUs, but it remains a layer policy.
Membership is by name, CPU allocation can grow and shrink, and the open host
layer may use reserved CPUs when they appear idle. `scx_virt` instead keeps
host tasks and vCPUs in one shared vtime DSQ and adds KVM-detected wakeup
credit and a boost queue. It does not consume a vCPU→pCPU map or steer host
tasks away from the vCPU pCPUs; the harness owns pinning.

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

**Google `pvsched` v3** defines a guest↔host scheduling interface. A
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

**Ishiguro et al.** study VM-agnostic KVM vCPU scheduling without guest
changes. Their Linux host patch observes vCPU spinning and applies
halt-polling-aware scheduling to reduce excessive vCPU run time; the VEE 2021
paper and TPDS 2023 extension evaluate VM-agnostic KVM deployments. This is
the closest host-only baseline for spinning vCPUs, while `scx_virt` targets
host-load preemption and directed-yield wakeups with sched_ext.

- VEE 2021: <https://doi.org/10.1145/3453933.3454020>
- TPDS 2023: <https://doi.org/10.1109/TPDS.2023.3297688>

**IBM preferred CPUs / steal governor** is a guest-side, reactive mechanism:
the guest observes steal time and shrinks a preferred-CPU mask, and wakeup,
tick, and load balance avoid non-preferred CPUs. It is a patch series, not
upstream, applies to the fair class, and does not use sched_ext.

**`sched/kvm`** is the closest non-sched_ext work: an EEVDF vCPU debooster
plus KVM IPI-aware directed yield, targeting vCPU jitter without guest
changes. The 2025 series is an out-of-tree patch set; the 2026 revision adds
semantics-aware directed yield for oversubscribed KVM. It overlaps the
directed-yield part of `scx_virt`, so novelty claims should be limited to the
open sched_ext implementation and measurement scope.

- Initial series: <https://lwn.net/Articles/1045932/>
- Directed-yield revision: <https://lwn.net/Articles/1077711/>

## 3. Positioning

| | `scx_virt` | ByteDance `vcpu_sched` | `pvsched` v3 | `scx_layered` vCPU layer |
|---|---|---|---|---|
| Signal | KVM load/wakeup hooks; `ops.yield` donation | KVM hints, C0 residency, RIP | guest driver: priority/`nice`/`kern_cs` | comm/cgroup match |
| Host mechanism | shared vtime DSQ, boost DSQ, local preempt path, directed-yield credit | slice adjustment, prompt dispatch, C0-aware selection | policy ops → `sched_setattr`, bounded boost | layer slice/preempt/CPU range |
| Guest/VMM change | none; no QMP on the scheduling path | KVM changes | guest driver + VMM device + host module | none |
| Regime | shared and overcommitted VMs on a host-loaded machine | fully allocated host, 1:1 pinned | overcommit / latency-sensitive shared VMs | general |
| Status | bare-metal RPi 4 prototype | talk only, no public code found | v3 in progress, not upstream | production, configurable |

`scx_virt` sits between `scx_layered` (no vCPU signals) and `pvsched` (rich
guest signals but a guest driver and VMM device). The Raspberry Pi matrix
measures the two-vCPU shared cells and the two-VM overcommit cell; it is not
an overcommit solution. See
[`evaluation.md`](evaluation.md#7-limitations) for the measured scope and
limitations.


## 4. Scope

The evaluated policy is an open host-only sched_ext baseline and empirical
study. `scx_layered` is one tuned configuration, not a general claim.
`vcpu_sched` remains a design-level comparison because no public code was
available. See
[`evaluation.md`](evaluation.md#7-limitations) for scope and limitations.


## 5. Future interface direction

A next step is to consume per-vCPU hints while retaining the shared-vtime and
directed-yield mechanisms. `pvsched` is one possible source for guest priority
and critical-section state. A cgroup-based classifier is a portability path
for VMMs other than QEMU.
