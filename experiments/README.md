# experiments: runner, guest, and analysis

The runner starts one or more guest cells, pins vCPUs, applies host load,
loads the selected host scheduler, and records latency, throughput, vCPU wait,
and host counter data. `LATPROBE_ARGS=--no-thr` selects the latency-only probe;
`NR_VMS=2 PIN_MODE=share` selects the two-VM mode.

## Quick start

```bash
make
cd experiments/guest && ./build-rootfs.sh && cd ../..
sudo GUEST_MODE=latprobe SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/shared-2vcpu/scx-r1
python3 experiments/summarize.py --table /tmp/scx-virt/shared-2vcpu
```

## Files

```text
run-cell.sh          one or more guest cells (EEVDF, cpuset, FIFO, scx, simple, layered, lavd)
trace-cell.sh        one cell with a three-second ftrace window
summarize.py         medians, IQR, and rank-sum p-values
analyze-trace.py     per-pCPU occupancy from trace.txt
monitor-vcpu.py      sample vCPU schedstat wait/run and migrations
build-scx-simple.py  build the upstream scx_simple example
build-scx-layered.sh build pinned scx_layered
configs/             rpi4-4c.env and cloudlab-32c.env
guest/               Alpine rootfs, init.sh, latprobe, spinlock, QMP helper
```

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `SMP` | 2 | guest vCPUs |
| `VCPU_PCPUS` | 2 | host pCPUs reserved for vCPUs |
| `HOGS` | `2 × load` | host `yes` hogs |
| `HOG_CPU` | `0-1` | hog affinity |
| `PIN_MODE` | `distinct` | `share` maps vCPUs to `0..k-1` |
| `GUEST_MODE` | `latprobe` | `check`, `latprobe`, `redis`, `spinlock`, `interactive` |
| `NR_VMS` | 1 | number of guest VMs |
| `SCX_LAYERED_BIN` | `third_party/scx/...` | layered binary |
| `SCX_LAVD_BIN` | `third_party/scx/...` | lavd binary |

## Output

Each run directory contains `vcpu_tids.txt`, `affinity.txt`, `guest.log`,
`monitor.csv`, `status`, and `host-bench.txt`; sched_ext runs also write
`scx.log`. The loader prints per-program BPF call counts and average runtime
when `kernel.bpf_stats_enabled=1`.

## Trace capture

```bash
sudo SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 TRACE_SECS=3 \
  ./experiments/trace-cell.sh eevdf /tmp/scx-virt/trace-3s/eevdf
python3 experiments/analyze-trace.py \
  /tmp/scx-virt/trace-3s/eevdf/trace.txt --all
```

Trace occupancy uses `sched_switch`, `sched_waking`, and the KVM wakeup
tracepoint. The analyzer classifies QEMU vCPU threads by their `CPU n/KVM`
comm because ftrace uses the initial PID namespace.
