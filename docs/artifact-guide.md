# Artifact guide

This repository is the artifact for `scx_virt`. It contains the scheduler, the
guest image builder, the A/B harness, the trace capture, the measured data, and
the analysis scripts. There is no separate artifact bundle.

**Artifact status:** research prototype. The reported numbers are local
WSL2/nested-KVM measurements, not a published performance claim. The guide
targets the *Functional* badge: a reviewer can build the policy, load it, run
one cell, and inspect the result. A full *Reproduced* run requires a host with
`sched_ext`, KVM, and enough spare pCPUs; the overcommit case is a documented
negative result.

## 1. Claims and experiments

| Claim | Experiment | Command | Expected result |
|---|---|---|---|
| C1: host work on a vCPU pCPU inflates tail latency | EEVDF 4× vs `scx_virt` | `make exp-smoke` | EEVDF p99/vCPU0 wait materially higher than `scx_virt` |
| C2: generic sched_ext does not close the gap | `scx_simple` 4× | `make exp-main` | p99 at least as bad as EEVDF |
| C3: a tuned layered vCPU layer narrows the gap | `scx_layered` 4× | `make exp-main` | p99 below EEVDF, above `scx_virt` |
| C4: fixed placement + host steering improves the tail | `scx_virt` 4× | `make exp-smoke` / `make exp-main` | p99/p999 and vCPU0 wait below layered; throughput flat |
| C5: true overcommit is unsolved | 4 vCPU / 2 pCPU | `make exp-overcommit` | `scx_virt` stalls guest boot; layered degrades |

The quantitative sanity ranges are in
[`../results/expected/README.md`](../results/expected/README.md). The reference measurement set is in
[`../results/measured/2026-12-06-final/`](../results/measured/2026-12-06-final/).

## 2. Test environment

The reported measurements were collected on this stack:

| Layer | Configuration |
|---|---|
| L0 | Windows 11 build 26300.9974, Hyper-V virtualization |
| L1 | WSL2 Ubuntu 26.04.1 LTS, kernel 6.18.54.1-microsoft-standard-WSL2+, 16 logical CPUs (AMD Ryzen 7 5800H, 8C/16T), 1 NUMA node |
| L2 | Alpine 6.12.115-virt guest, 2 vCPUs, 1 GiB RAM, QEMU 10.2.1 |
| Toolchain | clang 21.1.8, bpftool 7.7.0, libbpf 1.6.3, pkg-config |
| Host scheduler | `CONFIG_SCHED_CLASS_EXT=y`; `/sys/kernel/sched_ext/state` present |
| Guest workload | `latprobe` 10 s: 1 ms absolute wakeup on vCPU0, CPU-bound loop on vCPU1 |

Nested KVM is L2 on top of L1; the Windows host is uncontrolled. This is why
the results are scoped to this testbed. The exact recorded environment is in
[`../results/measured/2026-12-06-final/env.txt`](../results/measured/2026-12-06-final/env.txt).

## 3. Resource budget

| Step | Approximate time | Disk |
|---|---:|---:|
| `make` + `make check` | < 2 min | < 20 MB |
| Guest rootfs + kernel download | 1–3 min (network) | ~100 MB |
| `make exp-smoke` (2 cells) | 3–5 min | < 10 MB |
| `make exp-main` (12 cells) | 5–10 min | ~5 MB |
| `make exp-trace` (3 cells) | 2–4 min | ~50 MB temporary ftrace buffers |
| `make exp-overcommit` (3 cells) | 3–5 min | < 10 MB |
| `scx_layered` baseline build | 5–20 min (Rust release) | ~1–2 GB in `third_party/` |

All runs need root. The guest image needs `gcc` for the static `latprobe`
binary, `cpio`, `gzip`, `qemu-system-x86_64`, and `curl`.

## 4. Host setup

Install the build and VM dependencies on the L1 host. On Debian/Ubuntu:

```bash
sudo apt update
sudo apt install -y clang llvm libbpf-dev libelf-dev zlib1g-dev \
  bpftool pkg-config qemu-system-x86 make gcc cpio gzip curl python3
```

Check the kernel prerequisites:

```bash
test -e /sys/kernel/sched_ext/state && cat /sys/kernel/sched_ext/state
test -r /sys/kernel/btf/vmlinux && echo BTF-ok
test -e /dev/kvm && echo KVM-ok
```

The kernel config fragment is [`../kernel.config`](../kernel.config). If
`sched_ext` is missing, the build still succeeds but the scheduler cannot load.

## 5. Build

```bash
make          # build/scx_virt and build/vcpu_vtime
make check    # shellcheck/bash -n/py_compile; no root required
```

The build is deliberately small: BPF C compiled with clang, skeletons generated
with bpftool, and two C loaders linked against libbpf. `vmlinux.h` is generated
from the running kernel's BTF and is not committed.

## 6. Guest image

```bash
cd experiments/guest
./build-rootfs.sh          # Alpine minirootfs + pinned vmlinuz-virt
./build-initramfs.sh init-latprobe.sh
cd ../..
```

`build-rootfs.sh` verifies the SHA-256 of the netboot kernel used for the
reported runs. `build-initramfs.sh` builds a static `latprobe` and packs the
initramfs. The QEMU launch is in `experiments/guest/start-guest.sh`.

## 7. Minimal functional test

```bash
sudo make exp-smoke
```

This builds the policy, boots the guest, pins the vCPUs, runs EEVDF and
`scx_virt` at 4× load, and prints a summary table. It writes
`results/measured/<date>-local/smoke/`. Expected: both cells print a `LAT` and
`THR` line; `scx_virt` should show a much lower p99 and vCPU0 wait than EEVDF
on a host with spare pCPUs.

If the guest does not boot or QEMU cannot open `/dev/kvm`, fix the host setup
before running the full matrix.

## 8. Full experiments

```bash
# Build the optional baselines first.
python3 experiments/build-scx-simple.py   # patches the kernel tree in place
./experiments/build-scx-layered.sh        # pinned scx v1.1.5, Rust toolchain

sudo make exp-main        # 4 policies x 3 reps at 4x
sudo make exp-trace       # EEVDF, scx_virt, layered placement traces
sudo make exp-overcommit  # 4 vCPU / 2 pCPU negative test
```

`exp-main` writes one directory per run under
`results/measured/<date>-local/main/`, then `summary.csv` and `summary.md`.
`exp-trace` writes ftrace windows and per-policy occupancy summaries.
`exp-overcommit` is expected to fail for `scx_virt`; the driver continues and
keeps the raw logs.

To use a different output root:

```bash
sudo OUT=/tmp/scx-virt-runs REPS=5 make exp-main
```

## 9. Expected results and tolerance

See [`../results/expected/README.md`](../results/expected/README.md). The
ordering is the claim; absolute values depend on the host. The reference medians
and per-run ranges are in
[`../results/measured/2026-12-06-final/README.md`](../results/measured/2026-12-06-final/README.md).
Do not rewrite the expected file to match a different machine; report the
measured value and the deviation.

## 10. Analysis

```bash
# One run.
python3 experiments/analyze-cell.py results/measured/<date>-local/main/scx-4x-r1

# Recompute the table from committed data.
python3 experiments/summarize.py --table results/measured/2026-12-06-final/raw

# Trace occupancy.
python3 experiments/analyze-trace.py <trace-dir>/trace.txt --all
```

## 11. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `scheduler binary not executable` | baseline not built or wrong path | run the baseline build; set `SCX_SIMPLE_BIN` / `SCX_LAYERED_BIN` |
| `scx_virt failed to attach` | `sched_ext` disabled, or policy rejected | check `dmesg`, `/sys/kernel/sched_ext/state`, and the verifier log |
| `QMP TID ... expected CPU n/KVM` | stale QEMU/QMP socket or thread naming | `start-guest.sh` removes stale files; use QEMU 10.2+ with `debug-threads=on` |
| guest does not boot | no `/dev/kvm`, missing kernel/initramfs, or `SMP` too high | check `experiments/guest/guest.log`; rebuild the image |
| ftrace is empty | tracing not mounted or permissions | run as root; check `/sys/kernel/tracing` |
| overcommit `scx_virt` hangs | known negative result | use the negative test; do not treat it as a solved case |

## 12. Cleanup

```bash
sudo pkill -x scx_virt
sudo pkill -f qemu-system-x86
cat /sys/kernel/sched_ext/state
```

The harness has an `EXIT` trap that kills QEMU, the scheduler, and hogs. If a
run is interrupted with `SIGKILL`, clean up manually.

## 13. Limitations

- Local WSL2/nested-KVM evidence only; no bare-metal or cloud run.
- Three 4× repetitions; no significance test.
- One tuned `scx_layered` configuration.
- No cgroup cpuset control; host load uses task affinity.
- No multi-VM fairness, host throughput, or guest-side phase split.
- QEMU-specific discovery (QMP and `CPU n/KVM`); crosvm/Cloud Hypervisor need a
  different classifier.
- True overcommit is not supported.

The full threats-to-validity discussion is in
[`evaluation.md`](evaluation.md).

## 14. License and citation

Code is GPL-2.0-only; documentation is CC BY-SA 4.0. See
[`../LICENSE`](../LICENSE) and [`../CITATION.cff`](../CITATION.cff). For an
archival DOI, create a GitHub release and archive it with Zenodo; the
repository alone is not an ACM “Available” artifact.
