# Artifact guide

The artifact contains the `scx_virt` sched_ext policy, its userspace loader,
the guest image builder, the Raspberry Pi runner, trace capture, and the
curated measurement set.

## 1. Requirements

- Linux 6.12+ with `CONFIG_SCHED_CLASS_EXT`, KVM, BTF, and KVM tracepoints.
- `clang`, `bpftool`, `libbpf`, `pkg-config`, `qemu-system-aarch64` on the
  Raspberry Pi 4 host.
- Root access for QEMU, sched_ext, and ftrace.

Check the host:

```bash
test -e /sys/kernel/sched_ext/state && cat /sys/kernel/sched_ext/state
test -r /sys/kernel/btf/vmlinux && echo BTF-ok
test -e /dev/kvm && echo KVM-ok
test -e /sys/kernel/tracing/events/kvm/kvm_vcpu_wakeup/enable
```

Set the CPU governor to `performance` before measurements.

## 2. Build

```bash
make
make check
python3 tests/check-public.py
```

`make` generates `build/scx_virt.skel.h` from the running kernel BTF and links
`build/scx_virt`. It selects the 6.12 sched_ext compatibility shim when the
generated BTF lacks the current dsq kfuncs; `LEGACY=1` and `LEGACY=0` force
the choice. The loader attaches the two KVM hooks before the struct_ops map.

## 3. Guest image

```bash
cd experiments/guest
./build-rootfs.sh
GUEST_MODE=latprobe ./build-initramfs.sh
```

`GUEST_MODE` selects one mode in `init.sh`:

- `check`: verify sched_ext, BTF, KVM, and the wakeup tracepoint.
- `latprobe`: latency thread on vCPU0 and throughput loop on vCPU1.
- `redis`: Redis server on vCPU0 and `redis-benchmark` on vCPU1.
- `spinlock`: architecture-independent spinlock stress (`wfe` on aarch64, `pause` on x86_64) on all guest vCPUs.
- `interactive`: initramfs shell.

The guest rootfs includes `latprobe`, `spinlock`, Redis, and `taskset`.

## 4. One cell

```bash
sudo GUEST_MODE=latprobe SMP=2 VCPU_PCPUS=2 \
  HOG_CPU=0-3 HOGS=4 \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/shared-2vcpu/scx-r1
```

For two VMs:

```bash
sudo GUEST_MODE=spinlock SMP=3 NR_VMS=2 VCPU_PCPUS=2 PIN_MODE=share \
  HOG_CPU=0-3 HOGS=4 \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/overcommit-2vm-spinlock/scx-r1
```

Wakeup-credit and directed-yield ablations use the loader arguments:

```bash
sudo GUEST_MODE=latprobe SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 \
  SCX_VIRT_ARGS="--quiet --no-wakeup" \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/shared-2vcpu/scx-no-wakeup-r1

sudo GUEST_MODE=latprobe SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 \
  SCX_VIRT_ARGS="--quiet --no-preempt" \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/shared-2vcpu/scx-no-preempt-r1

sudo GUEST_MODE=spinlock SMP=4 VCPU_PCPUS=2 PIN_MODE=share HOG_CPU=0-3 HOGS=4 \
  SCX_VIRT_ARGS="--quiet --no-yield" \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/overcommit-4v-spinlock/scx-no-yield-r1
```

For the asymmetric two-VM cell, build one initramfs per VM:

```bash
sudo SMP=2 VCPU_PCPUS=2 NR_VMS=2 VM_MODES="latprobe spinlock" \
  PIN_MODE=share HOG_CPU=0-3 HOGS=4 \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/asymmetric-2vm/scx-r1
```

Each run writes:

```text
vcpu_tids.txt   QMP vCPU index and host TID
affinity.txt    pinning evidence
guest.log       serial console
monitor.csv     sampled schedstat wait/run
host-agg.txt    sum of HOG_ITERS across host-hog processes
hog-*.txt       per-hog HOG_ITERS counters
host-bench.txt  optional single-thread host counter
status          ok, timeout, or no-guest-result
scx.log         sched_ext loader output and BPF runtime counters
```

## 5. Profiles and traces

Profiles are in `experiments/configs/`:

- `rpi4-4c.env`: four-core Raspberry Pi 4.
- `cloudlab-32c.env`: 32-core x86_64 CloudLab host.

The trace harness runs a three-second window:

```bash
sudo SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 TRACE_SECS=3 \
  ./experiments/trace-cell.sh scx /tmp/scx-virt/trace-3s/scx
python3 experiments/analyze-trace.py /tmp/scx-virt/trace-3s/scx/trace.txt --all
```

## 6. Analysis

```bash
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/shared-2vcpu
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/overcommit-4v-spinlock
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/asymmetric-2vm
```

`summarize.py` reports medians, p25–p75 IQR, `host_agg`, and a two-sided
Mann-Whitney normal approximation against EEVDF. Raw logs and per-run
summaries are kept under `results/measured/2026-12-09-rpi4/`; the earlier
`yes`-hog cells are under `legacy-yes/`.

## 7. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `scheduler binary not executable` | baseline missing or wrong path | build the baseline or set `SCX_LAYERED_BIN` / `SCX_LAVD_BIN` |
| `scx_virt failed to attach` | sched_ext disabled or verifier error | inspect `dmesg` and `scx.log` |
| guest does not boot | no KVM, missing image, or invalid `SMP` | check `/dev/kvm` and `guest.log` |
| trace is empty | tracing not mounted or no permission | run as root and check `/sys/kernel/tracing` |
| FIFO spinlock cell does not finish | four FIFO vCPU threads oversubscribe two pCPUs; QEMU CFS main/I/O threads are starved and serial output stalls | retain as `no-guest-result`; do not call it a successful sample |

## 8. Scope

The measured scope is one four-core Raspberry Pi 4 with one guest image and
one host load generator. See
[`evaluation.md`](evaluation.md#8-limitations) for the canonical limitations;
this guide does not restate them.
