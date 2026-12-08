# experiments: guest, harness, and analysis

The harness runs one A/B cell at a time: boot an Alpine guest with `latprobe`,
pin its vCPUs, start host load, load the selected host scheduler, and collect
guest latency, throughput, vCPU wait, and (optionally) an ftrace window.

## Quick start

From the repository root, as root:

```bash
make
cd experiments/guest && ./build-rootfs.sh   # downloads Alpine minirootfs once
cd ../..
SMP=2 HOG_CPU=0-15 HOGS=8 VCPU_PCPUS=2 \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt-scx
python3 experiments/analyze-cell.py /tmp/scx-virt-scx
```

For EEVDF use `run-cell.sh eevdf 4x ...`. For the baselines, build them first
(see below) or point the environment variables at existing binaries.

## Files

```text
run-cell.sh          one A/B cell (EEVDF, scx, vtime, simple, central, layered)
trace-cell.sh        one cell with a 3 s ftrace window
gen-layered-config.py generate the scx_layered vCPU-layer JSON for this host
analyze-cell.py      summarize one output directory
analyze-trace.py     per-pCPU occupancy from trace.txt
monitor-vcpu.py      sample vCPU schedstat wait/run and migrations
build-scx-simple.py  build the upstream scx_simple example (kernel tree)
build-scx-layered.sh clone and build pinned scx_layered v1.1.5
configs/             environment profiles; layered JSON is generated at run time
guest/               Alpine initramfs, latprobe, QEMU/QMP helpers
tools/               manual host-load and classifier debugging helpers
```

## Profiles

The driver sources one environment file from `configs/`. The default is
`main-cell`; on a Raspberry Pi 4 use `rpi4-4c`:

```bash
PROFILE=rpi4-4c sudo -E ./experiments/reproduce.sh smoke
```

The RPi 4 profile places a 2-vCPU guest on CPUs 0-1 and host load on CPUs
2-3. `experiments/env-guard.sh` checks sched_ext, BTF, the KVM wakeup
tracepoint, the CPU governor, temperature, and throttling before a run.

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `SMP` | 2 | guest vCPUs |
| `VCPU_PCPUS` | 2 | host pCPUs reserved for vCPUs (`k`) |
| `HOGS` | `2 × load` | number of host `yes` hogs |
| `HOG_CPU` | `0-1` | affinity of the hogs; main cell uses `0-15` |
| `PIN_MODE` | `distinct` | `share` maps all vCPUs to CPUs `0..k-1` |
| `SCX_SIMPLE_BIN` | kernel tree | `scx_simple` binary |
| `SCX_LAYERED_BIN` | `third_party/scx/target/release/scx_layered` | `scx_layered` binary |
| `SCX_CENTRAL_BIN` | kernel tree | `scx_central` binary |

## Output

Each run directory contains:

```text
vcpu_tids.txt    QMP (vCPU index, host TID)
affinity.txt     taskset/pinning evidence
guest.log        serial console, including LAT/THR lines
monitor.csv      sampled schedstat wait/run per vCPU
monitor.txt      monitor summary
scx.log          scheduler loader output
ps.txt           QEMU thread snapshot
```

`analyze-cell.py` prints the LAT/THR lines and per-vCPU wait/run/migration
summary.

## Baselines

```bash
# Generic upstream sched_ext example (patches the kernel tree in place).
python3 experiments/build-scx-simple.py

# Pinned scx_layered v1.1.5 (clone is ignored by git).
./experiments/build-scx-layered.sh
```

`gen-layered-config.py` computes the vCPU layer fraction from `nproc` and
`VCPU_PCPUS`; the reported `scx_layered` result uses one configuration, not a search
for its best parameters. See [`../docs/evaluation.md`](../docs/evaluation.md)
for the methodology and limitations.

## Trace capture

```bash
SMP=2 HOG_CPU=0-15 HOGS=8 VCPU_PCPUS=2 TRACE_SECS=3 BOOT_WAIT=5 \
  ./experiments/trace-cell.sh eevdf /tmp/scx-virt-trace-eevdf
python3 experiments/analyze-trace.py /tmp/scx-virt-trace-eevdf/trace.txt --all
```

KVM tracepoints emit no events under WSL2 nested KVM; the host
`sched_switch` trace is the usable signal. The analyzer classifies by
`CPU n/KVM` comm because ftrace uses the initial PID namespace.
