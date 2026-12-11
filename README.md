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

The primary matrix uses five runs per cell and four C host-hog processes. The
runner sums their iteration counts into `host-agg.txt`; this is an aggregate
host-capacity signal, not the older single-thread counter. Raw logs and
per-run tables are under
[`results/measured/2026-12-09-rpi4/`](results/measured/2026-12-09-rpi4/).
The run logs do not record a per-run interleaving order, and the public
`reproduce.sh` driver covers a smaller grouped subset.

### Shared 2-vCPU

| Policy | p99 median (µs) | Host agg |
|---|---:|---:|
| EEVDF | 3955.18 | 38,573,585,818 |
| cpuset | 352.53 | 21,742,787,590 |
| FIFO | 90.03 | 33,742,094,599 |
| `scx_layered` | 16893.70 | 34,911,899,360 |
| `scx_lavd` | 7969.98 | 40,390,146,696 |
| **`scx_virt`** | **94.17** | **39,054,217,775** |
| `scx_virt --no-wakeup` | 6990.02 | 39,897,621,289 |
| `scx_virt --no-preempt` | 4006.61 | 39,432,184,597 |

`scx_virt` is 3.7× lower than cpuset and within 4 µs of FIFO on p99. Its host
aggregate is 1.2% above EEVDF. `cpuset` confines the same host work to two
pCPUs, so its lower aggregate is not a same-CPU-set capacity comparison.
`--no-wakeup` raises p99 to 6990.02 µs; `--no-preempt` raises it to
4006.61 µs while retaining the boost DSQ.

### Overcommit spinlock

Four-vCPU values are guest spin iterations per ten seconds. The no-yield row
disables directed yield.

| Policy | 4v/2p iterations | Host agg |
|---|---:|---:|
| EEVDF | 3.952e6 | 35,517,550,930 |
| cpuset | 2.931e6 | 23,176,733,938 |
| **`scx_virt`** | **4.169e6** | **32,190,043,107** |
| `scx_virt --no-yield` | 1.854e6 | 31,870,900,575 |

The directed-yield path raises the 4v median above EEVDF and 2.25× above the
no-yield ablation. The host aggregate is 9.4% below EEVDF, so the guest gain
is not free host capacity. The earlier FIFO, layered, and lavd rows remain in
`legacy-yes/overcommit-4v-spinlock/`.

### Asymmetric 2-VM

Two 2-vCPU guests share pCPU0-1: VM0 runs `latprobe`; VM1 runs spinlock.
Four host hogs are allowed on pCPU0-3.

| Policy | p99 median (µs) | VM1 spin (×10^6) | VM0 THR (×10^6) | Host agg |
|---|---:|---:|---:|---:|
| EEVDF | 19837.40 | 3.340 | 747.5 | 29,965,897,996 |
| cpuset | 75024.90 | 3.403 | 713.3 | 21,547,737,876 |
| **`scx_virt`** | **4022.30** | **4.184** | **312.8** | **32,526,573,124** |

`scx_virt` lowers latency p99 by 4.9× vs EEVDF and 18.7× vs cpuset. It raises
VM1 spin progress 25.3% vs EEVDF and 22.9% vs cpuset, and raises host
aggregate 8.5%. The cost is VM0's creditless CPU-bound `THR` loop, which falls
58%. The cpuset control leaves both guests on pCPU0-1, so it does not isolate
the guests from each other in this cell.

### Light latency and Redis

The light-latency cell (`--no-thr`) has p99 medians: EEVDF 1773.35 µs,
cpuset 83.76 µs, FIFO 87.80 µs, `scx_layered` 13591.96 µs,
`scx_lavd` 8076.83 µs, and `scx_virt` 100.81 µs. Redis loopback has p99
/requests: EEVDF 15.34 ms/103,600, cpuset 5.62/205,400, FIFO 5.55/205,400,
`scx_layered` 37.50/155,700, `scx_lavd` 19.98/64,370, and `scx_virt`
14.51/107,600. cpuset and FIFO win the saturated Redis cell by confining host
load away from the vCPU pCPUs; `scx_virt` keeps more host work on those pCPUs.

`host-agg` is the sum of four host-hog process counters over the guest
window, not absolute capacity. cpuset confines the hogs to two host CPUs,
while the other policies do not. See
[`docs/evaluation.md`](docs/evaluation.md#8-limitations) for the complete
limitations and the FIFO/`scx_layered` root-cause notes.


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
[`docs/evaluation.md`](docs/evaluation.md#8-limitations) for the complete
limitations and non-production scope.

## Citation and license

If you use this artifact, cite [`CITATION.cff`](CITATION.cff). Source code is
GPL-2.0-only; documentation is CC BY-SA 4.0. See [`LICENSE`](LICENSE) and
[`docs/LICENSE.md`](docs/LICENSE.md).
