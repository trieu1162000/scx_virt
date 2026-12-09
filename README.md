# scx_virt: Host-Side vCPU-Aware sched_ext

[![status: research prototype](https://img.shields.io/badge/status-research%20prototype-orange)](#scope-and-limitations)
[![kernel: Linux 6.12+ sched_ext](https://img.shields.io/badge/kernel-Linux%206.12%2B%20sched__ext-informational)](docs/design.md)
[![license: GPL-2.0-only](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)

## Overview

A host scheduler sees QEMU vCPU threads as ordinary runnable tasks. Under
host load, host work can occupy a vCPU's pCPU and inflate guest tail latency.
`scx_virt` is a host-side sched_ext policy that:

- detects vCPUs from `kvm_arch_vcpu_load` and `kvm/kvm_vcpu_wakeup`;
- grants a bounded wakeup credit and tracks actual run time;
- orders credited vCPUs through a boost DSQ and a direct local preempt path;
- forwards KVM directed-yield hints through `ops.yield(from, to)`.

The policy requires no guest kernel change, VMM metadata, or new kernel ABI.

![scx_virt system architecture](docs/figures/mechanism.svg)

## Measurements

The Raspberry Pi 4 matrix uses five ABBA-interleaved runs per cell. Raw logs,
host counters, summaries, and environment data are under
[`results/measured/2026-12-09-rpi4/`](results/measured/2026-12-09-rpi4/).

Two-vCPU shared cell:

| Policy | p99 median (µs) | Host counter |
|---|---:|---:|
| EEVDF | 3650.70 | 8,434,995 |
| cpuset | 352.11 | 4,430,568 |
| FIFO | 91.43 | 7,475,084 |
| `scx_layered` | 29823.20 | 6,408,074 |
| `scx_lavd` | 8901.94 | 6,712,255 |
| **`scx_virt`** | **101.78** | **8,249,382** |

Two-VM spinlock cell:

| Policy | Guest iterations | Host counter |
|---|---:|---:|
| EEVDF | 3.60e6 | 6,755,818 |
| cpuset | 3.53e6 | 4,300,615 |
| `scx_layered` | 0.93e6 | 6,032,706 |
| `scx_lavd` | 0.92e6 | 3,135,648 |
| **`scx_virt`** | **3.77e6** | **3,003,150** |
| `scx_virt --no-yield` | 1.18e6 | 2,374,352 |

The two-VM cell shows the trade-off: `scx_virt` wins guest spin throughput
but gives up host capacity relative to EEVDF and cpuset. The Redis cell
reaches 14.5 ms p99 and 107,600 requests/s; cpuset reaches 5.6 ms and 205,400
requests/s with a lower host counter. FIFO does not complete the spinlock
cells and is reported as a timeout.

## Repository layout

```text
src/            sched_ext policy and userspace loader
experiments/    guest image, runner, trace harness, and summaries
results/        curated Raspberry Pi measurements and expected ranges
figures/        LaTeX/TikZ/PGFPlots sources and render script
docs/           design, evaluation, related work, and artifact guide
tests/          link, build/load, and public-tree checks
```

## Build

Requirements: Linux with sched_ext, clang, bpftool, libbpf, pkg-config, and
kernel BTF (`/sys/kernel/btf/vmlinux`). Rendering figures also needs
`pdflatex` and `pdftocairo`.

```bash
make          # builds build/scx_virt
make check    # shell, Python, link, and public-tree checks
make figures  # compiles figures/*.tex into docs/figures/*.svg
```

Loading the scheduler and running the VM require root. See
[`docs/artifact-guide.md`](docs/artifact-guide.md).

## Reproduction

The runner selects a guest mode through `GUEST_MODE`:

```bash
sudo GUEST_MODE=latprobe SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 \
  ./experiments/run-cell.sh scx 4x results/measured/2026-12-09-rpi4/shared-2vcpu/run
python3 experiments/summarize.py --table results/measured/2026-12-09-rpi4/shared-2vcpu
```

For the full matrix, use the environment profiles under
`experiments/configs/` and [`experiments/reproduce.sh`](experiments/reproduce.sh).

## Documentation

- [`docs/design.md`](docs/design.md): policy, data structures, and invariants.
- [`docs/evaluation.md`](docs/evaluation.md): Raspberry Pi matrix and limits.
- [`docs/related-work.md`](docs/related-work.md): EEVDF, sched_ext, and vCPU-aware baselines.
- [`docs/artifact-guide.md`](docs/artifact-guide.md): build, guest image, and runner.
- [`results/measured/2026-12-09-rpi4/`](results/measured/2026-12-09-rpi4/): raw runs and summaries.

## Scope and limitations

Measurements come from one four-core Raspberry Pi 4, one guest image, and one
host load generator. The two-vCPU shared and four-vCPU overcommit cells show
the wakeup-credit and directed-yield gains. The two-VM cell keeps both guests
running but gives up host capacity. FIFO does not complete the spinlock cells.
The prototype does not implement admission control, multi-tenant fairness,
dynamic topology updates, or a guarantee of simultaneous guest and host
throughput in overcommit.

## Citation and license

If you use this artifact, cite [`CITATION.cff`](CITATION.cff). Source code is
GPL-2.0-only; documentation is CC BY-SA 4.0. See [`LICENSE`](LICENSE) and
[`docs/LICENSE.md`](docs/LICENSE.md).
