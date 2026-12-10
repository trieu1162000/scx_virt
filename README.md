# scx_virt: Host-Side vCPU-Aware sched_ext

[![status: research prototype](https://img.shields.io/badge/status-research%20prototype-orange)](#scope-and-limitations)
[![kernel: Linux 6.12+ sched_ext](https://img.shields.io/badge/kernel-Linux%206.12%2B%20sched__ext-informational)](docs/design.md)
[![license: GPL-2.0-only](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)

## Overview

A host scheduler sees QEMU vCPU threads as ordinary runnable tasks. Under
host load, host work can occupy a vCPU's pCPU and inflate guest tail latency.
This repository is an open host-only sched_ext baseline and empirical study.
The `scx_virt` policy:

- detects vCPUs from `kvm_arch_vcpu_load` and `kvm/kvm_vcpu_wakeup`;
- grants a bounded wakeup credit and tracks actual run time;
- orders credited vCPUs through a boost DSQ and a direct local preempt path;
- forwards KVM directed-yield hints through `ops.yield(from, to)`.

The policy requires no guest kernel change, VMM metadata, or new kernel ABI.
It is not a complete overcommit solution; the evaluation reports the
isolation, throughput, and host-capacity boundaries.

![scx_virt system architecture](docs/figures/mechanism.svg)

## Measurements

The matrix uses five runs per cell. Values are medians of the committed
summaries; raw logs and per-run tables are under
[`results/measured/2026-12-09-rpi4/`](results/measured/2026-12-09-rpi4/).
The run logs do not record a per-run interleaving order, and the public
`experiments/reproduce.sh` driver covers a smaller grouped subset.

Two-vCPU shared cell:

| Policy | p99 median (µs) | Host counter |
|---|---:|---:|
| EEVDF | 3650.70 | 8,434,995 |
| cpuset | 352.11 | 4,430,568 |
| FIFO | 91.43 | 7,475,084 |
| `scx_layered` | 29823.20 | 6,408,074 |
| `scx_lavd` | 8901.94 | 6,712,255 |
| **`scx_virt`** | **101.78** | **8,249,382** |

Two-VM spinlock cell (median of the sum of both guests):

| Policy | Guest iterations | Host counter |
|---|---:|---:|
| EEVDF | 7.17e6 | 6,755,818 |
| cpuset | 7.04e6 | 4,300,615 |
| `scx_layered` | 1.89e6 | 6,032,706 |
| `scx_lavd` | 2.07e6 | 2,910,135 |
| **`scx_virt`** | **8.11e6** | **6,502,104** |
| `scx_virt --no-yield` | 2.39e6 | 2,374,352 |

The five `scx_virt` runs range from 7.32e6 to 8.16e6 iterations, all above
the EEVDF median. Its host counter is below EEVDF but above cpuset. The Redis cell reaches
14.51 ms p99 and 107,600 requests/s; cpuset reaches 5.62 ms and 205,400
requests/s. The raw host counter is a single-thread loop, not aggregate host
capacity. FIFO runs produced no guest result in the overcommit cells.

Four-vCPU spinlock cell:

| Policy | SPIN iterations | Host counter |
|---|---:|---:|
| EEVDF | 3.39e6 | 7,254,879 |
| **`scx_virt`** | **4.16e6** | **7,436,948** |
| `scx_virt --no-yield` | 1.84e6 | 3,927,114 |

The directed-yield path raises the four-vCPU median above EEVDF and 2.27×
above the no-yield ablation. The wakeup-credit ablation on the shared cell
raises p99 from **101.78 µs** to **6990.29 µs**, showing that the default
latency result depends on the wakeup-credit path.

## Repository layout

```text
src/            sched_ext policy and userspace loader
experiments/    guest image, runner, trace harness, and summaries
results/        curated Raspberry Pi measurements and expected ordering
figures/        local figure render script; SVGs live in docs/figures
docs/           design, evaluation, related work, and artifact guide
docs/figures/   rendered SVG figures
tests/          link, build/load, and public-tree checks
```

## Build

Requirements: Linux with sched_ext, clang, bpftool, libbpf, pkg-config, and
kernel BTF (`/sys/kernel/btf/vmlinux`).

```bash
make          # builds build/scx_virt
make check    # shell, Python, link, and public-tree checks
```

The build detects whether the generated BTF uses the pre-6.13 sched_ext
kfunc names and defines `SCX_LEGACY_612` automatically. `LEGACY=1` or
`LEGACY=0` overrides detection for a known BTF.

Loading the scheduler and running the VM require root. See
[`docs/artifact-guide.md`](docs/artifact-guide.md).

## Reproduction

The runner selects a guest mode through `GUEST_MODE`:

```bash
sudo GUEST_MODE=latprobe SMP=2 VCPU_PCPUS=2 HOG_CPU=0-3 HOGS=4 \
  ./experiments/run-cell.sh scx 4x /tmp/scx-virt/shared-2vcpu/scx-r1
python3 experiments/summarize.py --table /tmp/scx-virt/shared-2vcpu
```

For the committed matrix, use the environment profiles under
`experiments/configs/` and the per-cell commands in
[`docs/artifact-guide.md`](docs/artifact-guide.md). `reproduce.sh` is a
grouped subset, not a full ABBA reconstruction.

## Documentation

- [`docs/design.md`](docs/design.md): policy, data structures, and invariants.
- [`docs/evaluation.md`](docs/evaluation.md): Raspberry Pi matrix and limits.
- [`docs/related-work.md`](docs/related-work.md): EEVDF, sched_ext, and vCPU-aware baselines.
- [`docs/artifact-guide.md`](docs/artifact-guide.md): build, guest image, and runner.
- [`results/measured/2026-12-09-rpi4/`](results/measured/2026-12-09-rpi4/): raw runs and summaries.

## Scope and limitations

The policy uses the runtime host CPU count `N`; the measured host is a
four-core Raspberry Pi 4 (`N=4`), and the BPF maps support CPU IDs below
`MAX_CPUS=256`. The measured scope is one guest image and one host load
generator. See
[`docs/evaluation.md`](docs/evaluation.md#7-limitations) for the complete
limitations and non-production scope.

## Citation and license

If you use this artifact, cite [`CITATION.cff`](CITATION.cff). Source code is
GPL-2.0-only; documentation is CC BY-SA 4.0. See [`LICENSE`](LICENSE) and
[`docs/LICENSE.md`](docs/LICENSE.md).
