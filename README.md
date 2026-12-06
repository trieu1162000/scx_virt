# scx_virt: Host-Side vCPU-Aware sched_ext for Host-Loaded Shared VMs

[![status: research prototype](https://img.shields.io/badge/status-research%20prototype-orange)](#scope-and-limitations)
[![kernel: Linux 6.12+ sched_ext](https://img.shields.io/badge/kernel-Linux%206.12%2B%20sched__ext-informational)](docs/design.md)
[![license: GPL-2.0-only](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)

## Overview

A host scheduler sees QEMU vCPU threads as ordinary runnable tasks. On a
host-loaded shared machine, that blindness lets host work occupy the pCPU of
a latency-sensitive vCPU and inflate guest tail latency. **scx_virt** is a
host-side **sched_ext** policy that (i) identifies QEMU vCPU threads by their
`CPU n/KVM` comm, with QMP used to validate TIDs and supply the vCPU-to-pCPU
assignment, (ii) places each vCPU on a fixed pCPU through a local DSQ with a
500 µs slice and a preempt kick, and (iii) steers fully-affine host tasks away
from the pCPUs reserved for vCPUs. The policy is deliberately narrow: it tests
whether host placement alone can reduce guest tail latency without modifying
the guest kernel.

On a 2-vCPU Alpine guest under 4× unpinned host load, the prototype reduces
median guest p99 from **1821.88 µs** (EEVDF) to **172.43 µs** and p999 from
**5347.59 µs** to **555.42 µs**, while a tuned `scx_layered` vCPU layer reaches
**245.97 µs** / **1276.98 µs**. The evidence is **local WSL2/nested-KVM**:
three repetitions at 4×, one synthetic workload, one layered configuration, and
no bare-metal validation. True 4-vCPU/2-pCPU overcommit stalls guest boot and
is **not** solved; the contribution is scoped to host-loaded shared VMs with
spare pCPUs.

![scx_virt system architecture](docs/figures/mechanism.svg)

## Summary of results

2-vCPU guest, 16-pCPU WSL2 host, 8 unpinned host `yes` hogs (4×), 10 s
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
throughput loop. **scx_virt does not improve vCPU1 wait** in this cell
(40.58 ms versus 17.53 ms under EEVDF), and one `scx_virt` run exhibits a
22.1 ms p999 outlier (retained in the median). Throughput counts raw loop
iterations over the fixed 10 s window rather than a normalized rate. The
`scx_layered` baseline represents one tuned configuration rather than an
exhaustive parameter search, and true 4-vCPU/2-pCPU overcommit remains an
unsolved negative result.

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
make          # builds build/scx_virt and build/vcpu_vtime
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

- [`docs/design.md`](docs/design.md) — problem model, policy, invariants, limits.
- [`docs/evaluation.md`](docs/evaluation.md) — methodology, results, threats to validity.
- [`docs/related-work.md`](docs/related-work.md) — EEVDF, sched_ext, and vCPU-aware baselines.
- [`docs/artifact-guide.md`](docs/artifact-guide.md) — artifact evaluation and reproduction.
- [`results/measured/2026-12-06-final/README.md`](results/measured/2026-12-06-final/README.md) — data dictionary and provenance.

## Scope and limitations

- Evidence is local WSL2/nested-KVM only; a bare-metal, interleaved rerun is
  required before any general performance claim.
- Only three repetitions at 4× (`n = 3`); 1× and 2× are single runs (`n = 1`).
  Tail percentiles are noisy, and per-run spreads are reported in `results/`.
- Host-load isolation relies on task affinity rather than cgroup cpusets.
- Only one tuned `scx_layered` configuration is compared.
- Host throughput/fairness, multi-VM isolation, and guest-side phase splits are
  not measured.
- True vCPU overcommit (4 vCPUs on 2 pCPUs) fails: the guest does not boot
  under `scx_virt`, and `scx_layered` degrades severely.
- The prototype is not production code: it assumes a cooperative VM manager,
  QEMU thread naming/QMP, and a host with spare pCPUs.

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

The artifact is a research prototype; the numbers above are local WSL2
measurements rather than a general performance claim.

## License

Source code is GPL-2.0-only; documentation is CC BY-SA 4.0. See
[`LICENSE`](LICENSE) and [`docs/LICENSE.md`](docs/LICENSE.md).
