# scx_virt: Host-Side vCPU-Aware sched_ext for Host-Loaded Shared VMs

[![status: research prototype](https://img.shields.io/badge/status-research%20prototype-orange)](#scope-and-limitations)
[![kernel: Linux 6.12+ sched_ext](https://img.shields.io/badge/kernel-Linux%206.12%2B%20sched__ext-informational)](docs/design.md)
[![license: GPL-2.0-only](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)

## Overview

A host scheduler sees QEMU vCPU threads as ordinary runnable tasks. On a
host-loaded shared machine, that blindness lets host work occupy the pCPU of
a latency-sensitive vCPU and inflate guest tail latency. **scx_virt** is a
host-side **sched_ext** policy that (i) identifies QEMU vCPU threads by their
`CPU n/KVM` comm, with QMP validating TIDs and supplying the vCPU-to-pCPU
assignment, (ii) places each vCPU on a fixed pCPU through a local DSQ with a
500 µs slice and a preempt kick, and (iii) steers fully-affine host tasks away
from the pCPUs reserved for vCPUs. The policy isolates host placement without
modifying the guest kernel.

On a 2-vCPU Alpine guest under 4× unpinned host load, the prototype reduces
median guest p99 from **1821.88 µs** (EEVDF) to **172.43 µs** and p999 from
**5347.59 µs** to **555.42 µs**, while a tuned `scx_layered` vCPU layer reaches
**245.97 µs** and **1276.98 µs**.

![scx_virt system architecture](docs/figures/mechanism.svg)

## Summary of results

The current bare-metal Raspberry Pi 4 matrix is in
[`results/measured/2026-12-09-rpi4/`](results/measured/2026-12-09-rpi4/).
Five ABBA-interleaved runs cover the two-vCPU shared, light latency-only, Redis,
and one-/two-VM spinlock cells. The C1 medians are:

| Policy | p99 (µs) | Host counter |
|---|---:|---:|
| EEVDF | 3650.70 | 8,434,995 |
| cpuset | 352.11 | 4,430,568 |
| FIFO | 91.43 | 7,475,084 |
| `scx_layered` | 29823.20 | 6,408,074 |
| `scx_lavd` | 8901.94 | 6,712,255 |
| **`scx_virt`** | **101.78** | **8,249,382** |

The older WSL2 matrix remains below for historical comparison. It used a
2-vCPU guest, 16-pCPU host, 8 unpinned host `yes` hogs (4×), and a 10 s
measurement window. Values are medians over `n = 3` repetitions; per-run data
and min–max ranges are in
[`results/measured/2026-12-06-final/`](results/measured/2026-12-06-final/).

| Policy | p50 (µs) | p99 (µs) | p999 (µs) | Throughput (iterations) | vCPU0 wait (ms) | vCPU1 wait (ms) |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 110.89 | 1821.88 | 5347.59 | 8.462e9 | 213.39 | 17.53 |
| `scx_simple` | 106.88 | 14103.51 | 22852.69 | 8.915e9 | 378.24 | 134.06 |
| `scx_layered` vCPU layer | 115.03 | 245.97 | 1276.98 | 8.689e9 | 5.96 | 53.39 |
| **scx_virt** (500 µs) | **114.81** | **172.43** | **555.42** | **8.924e9** | **3.94** | 40.58 |

`vCPU0` carries the latency-sensitive 1 ms wakeup probe; `vCPU1` runs the
throughput loop. In this cell, `scx_virt` increases `vCPU1` wait to 40.58 ms
(versus 17.53 ms under EEVDF), and one `scx_virt` run exhibits a 22.1 ms p999
outlier (retained in the median). Throughput reports raw loop iterations over
the fixed 10 s window, and the `scx_layered` baseline uses a single tuned
configuration.

![Guest wakeup latency, vCPU runqueue wait, throughput, and load scaling](docs/figures/results.svg)

## Repository layout

```text
src/            sched_ext policy (BPF C) and userspace loaders
experiments/    guest image, A/B harness, trace capture, analysis
results/        expected sanity ranges and measured per-run evidence
figures/        reproducible LaTeX/TikZ/PGFPlots sources and render script
docs/           design, evaluation, related work, artifact guide, rendered SVGs
tests/          build/load, link, and public-tree checks
```

## Build and quick start

Requirements: Linux with `sched_ext`, `clang`, `bpftool`, `libbpf`,
`pkg-config`, and kernel BTF (`/sys/kernel/btf/vmlinux`). Regenerating the
vector figures additionally requires `pdflatex` and `pdftocairo`.

```bash
make          # builds build/scx_virt
make check    # shell, Python, link, and public-tree static checks
make figures  # compiles figures/*.tex into docs/figures/*.svg
```

Loading the scheduler and running the VM require root. See
[`docs/artifact-guide.md`](docs/artifact-guide.md) for guest image preparation,
QEMU/QMP setup, ftrace capture, and baseline builds.

## Reproduction and analysis

The minimal path builds the prototype and runs the `scx_virt` versus EEVDF
4× cell; the full path rebuilds the `scx_simple` and `scx_layered` baselines
and executes the overcommit negative test:

```bash
make
sudo make exp-smoke
```

To recompute the summary CSV and median table directly from the committed
measurements:

```bash
python3 experiments/summarize.py --table results/measured/2026-12-06-final/raw
```

## Documentation

- [`docs/design.md`](docs/design.md): problem model, policy, invariants, limits.
- [`docs/evaluation.md`](docs/evaluation.md): methodology, results, threats to validity.
- [`docs/related-work.md`](docs/related-work.md): EEVDF, sched_ext, and vCPU-aware baselines.
- [`docs/artifact-guide.md`](docs/artifact-guide.md): artifact evaluation and reproduction.
- [`results/measured/2026-12-06-final/README.md`](results/measured/2026-12-06-final/README.md): data dictionary and provenance.

## Scope and limitations

**Operating regime.** `scx_virt` assumes `m <= k < N`: each of the `m` guest
vCPUs maps to a dedicated reserved pCPU among `k`, while the remaining `N - k`
pCPUs absorb host work. Under true vCPU overcommit (`m > k`, evaluated with
4 vCPUs sharing 2 pCPUs), head-of-line local-DSQ insertion with preempt kicks
provides no rotation or service bound, stalling guest boot (`scx_layered`
degrades to 709.94 ms p99; EEVDF completes at 5.96 ms p99).

**Experimental envelope.** Measurements come from one WSL2 nested-KVM host
(Ryzen 7 5800H, 16 logical CPUs) with non-interleaved runs (`n = 3` at 4×,
`n = 1` at 1× and 2×), `taskset` host-load affinity, and one tuned
`scx_layered` configuration. Bare-metal interleaved reruns, cgroup cpuset
controls, host-side fairness, multi-VM isolation, and KVM exit phase splits
remain future work.

**System assumptions.** The loader relies on QEMU thread naming (`CPU n/KVM`)
and a static VM topology queried via QMP before attach. Dynamic vCPU hotplug
and other VMMs (such as crosvm or Cloud Hypervisor) require an alternative
classifier, such as cgroups or paravirtual scheduling hints.

## Citation

If you use this artifact, cite [`CITATION.cff`](CITATION.cff) or use:

```bibtex
@software{scx_virt2026,
  title  = {scx\_virt: Host-Side vCPU-Aware sched\_ext for Host-Loaded Shared VMs},
  author = {{scx\_virt contributors}},
  year   = {2026},
  url    = {https://github.com/trieu1162000/scx_virt}
}
```

## License

Source code is GPL-2.0-only; documentation is CC BY-SA 4.0. See
[`LICENSE`](LICENSE) and [`docs/LICENSE.md`](docs/LICENSE.md).
