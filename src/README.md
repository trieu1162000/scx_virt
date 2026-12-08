# src: host-side vCPU-aware sched_ext policy

```text
bpf/scx_virt.bpf.c     main policy: KVM detection, vtime credit, shared DSQ
bpf/vcpu_vtime.bpf.c    weighted-vtime comparison prototype
loader/scx_virt.c      KVM hook attach, struct_ops attach/detach, counters
loader/vcpu_vtime.c     loader for the comparison prototype
include/scx_min.h       minimal sched_ext/kfunc definitions used by the BPF code
scripts/gen-vmlinux.sh  generate vmlinux.h from the running kernel's BTF
```

Build from the repository root:

```bash
make
```

The default build produces `build/scx_virt`. Its loader attaches the KVM
detection hooks before the struct_ops map and does not read QMP files or
`VCPU_PCPUS`. The `vcpu_vtime` comparison loader is built explicitly with
`make build/vcpu_vtime`. The main policy is described in
[`../docs/design.md`](../docs/design.md).

The code is a research prototype, not a production scheduler. It assumes a
static VM topology and a cooperative VM manager.
