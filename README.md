# scx_virt: Host-Side vCPU-Aware sched_ext for Host-Loaded Shared VMs

**Nhat-Trieu Huynh-Pham** — LG Electronics Development Vietnam

**Project page:** <https://trieu1162000.github.io/scx_virt/> ·
**Artifact:** this repository

[![status: research prototype](https://img.shields.io/badge/status-research%20prototype-orange)](#scope-and-limitations)
[![license: GPL-2.0-only](https://img.shields.io/badge/license-GPL--2.0--only-blue)](LICENSE)

## Abstract

A host scheduler sees QEMU vCPU threads as ordinary tasks. On a host-loaded
shared machine, that blindness lets host work occupy the pCPU of a
latency-sensitive vCPU and inflate guest tail latency. We present **scx_virt**,
a small host-side **sched_ext** policy that (i) identifies QEMU vCPU threads
by their `CPU n/KVM` comm, with QMP used to validate TIDs and supply the
vCPU→pCPU assignment, (ii) places each vCPU on a fixed pCPU through a local DSQ
with a 500 µs slice and a preempt kick, and (iii) steers fully-affine host tasks
away from the pCPUs reserved for vCPUs. The policy is deliberately narrow: it
tests whether host placement alone can move the tail without changing the guest
kernel.

On a 2-vCPU Alpine guest under 4× unpinned host load, the prototype reduces
median guest p99 from **1821.88 µs** (EEVDF) to **172.43 µs** and p999 from
**5347.59 µs** to **555.42 µs**, while a tuned `scx_layered` vCPU layer reaches
**245.97 µs** / **1276.98 µs**. The result is **local WSL2/nested-KVM
evidence**: three repetitions, one workload, one layered configuration, and no
bare-metal validation. True 4-vCPU/2-pCPU overcommit stalls guest boot and is
**not** solved. The contribution is scoped to host-loaded shared VMs with spare
pCPUs.

## Headline result

2-vCPU guest, 16-pCPU WSL2 host, 8 unpinned host `yes` hogs (4×), 10 s
measurement. Values are medians of three runs; per-run data and ranges are in
[`results/measured/2026-12-06-final/`](results/measured/2026-12-06-final/).

| Policy | p50 (µs) | p99 (µs) | p999 (µs) | Throughput (iterations) | vCPU0 wait (ms) | vCPU1 wait (ms) |
|---|---:|---:|---:|---:|---:|---:|
| EEVDF | 110.89 | 1821.88 | 5347.59 | 8.462e9 | 213.39 | 17.53 |
| `scx_simple` | 106.88 | 14103.51 | 22852.69 | 8.915e9 | 378.24 | 134.06 |
| `scx_layered` vCPU layer | 115.03 | 245.97 | 1276.98 | 8.689e9 | 5.96 | 53.39 |
| **scx_virt** (500 µs) | **114.81** | **172.43** | **555.42** | **8.924e9** | **3.94** | 40.58 |

`vCPU0` is the latency-sensitive vCPU (1 ms wakeup probe); `vCPU1` is the
throughput vCPU. **scx_virt does not improve vCPU1 wait** in this cell — 40.58 ms
versus 17.53 ms under EEVDF — and that trade-off is part of the result, not a
hidden detail. Throughput counts loop iterations over the fixed 10 s window,
not a normalized rate. The `scx_layered` baseline is one tuned configuration,
not an exhaustive search for its best configuration.

## Repository layout

```text
src/            sched_ext policy (BPF C) and userspace loaders
experiments/    guest image, A/B harness, trace capture, analysis
results/        expected sanity ranges and measured per-run evidence
docs/           design, evaluation, related work, artifact guide
tests/          build/load and documentation checks
```

## Build

Requirements: Linux with sched_ext, clang, bpftool, libbpf, pkg-config, and
kernel BTF (`/sys/kernel/btf/vmlinux`).

```bash
make          # builds build/scx_virt and build/vcpu_vtime
make check    # shell/Python static checks
```

Loading the scheduler and running the VM require root. The artifact guide
explains the guest image, QEMU, QMP, ftrace, and baseline setup.

## Reproduction

Start with [`docs/artifact-guide.md`](docs/artifact-guide.md). The minimal path
builds the prototype and runs the `scx_virt` versus EEVDF cell; the full path
rebuilds the `scx_simple` and `scx_layered` baselines and the overcommit
negative test.

```bash
make
sudo make exp-smoke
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
- Only three repetitions at 4×; 1× and 2× are single runs. Tail percentiles are
  noisy, and the per-run spread is reported in `results/`.
- The host-load control is task affinity, not a full cgroup cpuset isolation.
- Only one tuned `scx_layered` configuration is compared.
- Host throughput/fairness, multi-VM isolation, and guest-side phase splits are
  not measured.
- True vCPU overcommit (4 vCPUs on 2 pCPUs) fails: the guest does not boot
  under `scx_virt`, and `scx_layered` also degrades badly. This is a scope
  boundary, not a solved case.
- The prototype is not production code: it assumes a cooperative VM manager,
  QEMU thread naming/QMP, and a host with spare pCPUs.

## Citation

See [`CITATION.cff`](CITATION.cff). The artifact is a research prototype; the
numbers above are local measurements, not a published performance claim.

## License

Source code is GPL-2.0-only; documentation is CC BY-SA 4.0. See
[`LICENSE`](LICENSE) and [`docs/LICENSE.md`](docs/LICENSE.md).
