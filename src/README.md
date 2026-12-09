# src: host-side vCPU-aware sched_ext policy

```text
bpf/scx_virt.bpf.c     policy: KVM detection, wakeup credit, boost DSQ, yield
loader/scx_virt.c      hook attach, struct_ops attach, counters
include/scx_min.h      minimal sched_ext/kfunc definitions
scripts/gen-vmlinux.sh generate vmlinux.h from the running kernel BTF
```

Build from the repository root:

```bash
make
```

The default build produces `build/scx_virt`. Its loader attaches the KVM
detection hooks before the struct_ops map and does not read QMP files or
`VCPU_PCPUS`. See [`../docs/design.md`](../docs/design.md).

The code is a research prototype, not a production scheduler. It assumes a
static VM topology while the loader is attached.
