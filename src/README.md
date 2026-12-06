# src: host-side vCPU-aware sched_ext policy

```text
bpf/scx_virt.bpf.c     main policy: classification, local DSQ, host steering
bpf/vcpu_vtime.bpf.c    weighted-vtime comparison prototype
loader/scx_virt.c      QMP TID map, PID namespace, attach/detach, counters
loader/vcpu_vtime.c     loader for the comparison prototype
include/scx_min.h       minimal sched_ext/kfunc definitions used by the BPF code
scripts/gen-vmlinux.sh  generate vmlinux.h from the running kernel's BTF
```

Build from the repository root:

```bash
make
```

The build produces `build/scx_virt` and `build/vcpu_vtime`. Both loaders take
a QMP `query-cpus-fast` file (`cpu-index thread-id arch`) and use
`VCPU_PCPUS` to reserve the first `k` pCPUs. The main policy is described in
[`../docs/design.md`](../docs/design.md).

The code is a research prototype, not a production scheduler. It assumes a
static VM topology and a cooperative VM manager.
