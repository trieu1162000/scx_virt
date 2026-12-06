# Measured results: 2026-12-06-final

This directory is the curated measurement set behind the summary tables in the
top-level README and `docs/evaluation.md`.

## Provenance

- Testbed: WSL2 nested KVM, 16 logical pCPUs, AMD Ryzen 7 5800H, host kernel
  `6.18.54.1-microsoft-standard-WSL2+`, QEMU 10.2.1.
- Guest: Alpine 6.12.115-virt, 2 vCPUs, 1 GiB RAM.
- Host load: 8 unpinned `yes` hogs allowed on CPUs 0–15 (4× cell).
- Policies: EEVDF, `scx_simple`, `scx_layered` v1.1.5
  (`4df025e63d5005306ac78443f9ed2230d1d4e502`), and the prototype.
- Repetitions: 3 at 4×; 1 at 1× and 2×; one overcommit negative test.
- Full traces are omitted (they are 5–8 MB each); the per-policy trace summaries
  are in `traces/`, and `experiments/trace-cell.sh` regenerates them.

The evaluated binary was named `vcpu_host` in the original run directories and
raw `scx.log` files. The public artifact builds the same policy as `scx_virt`;
`summary.csv` is derived by `experiments/summarize.py` and uses the new policy
names, while the raw evidence keeps its original names for provenance.

## Files

```text
summary.csv     derived one-row-per-run table (p50/p99/p999/max, throughput, waits)
env.txt         host/guest/QEMU/kernel versions recorded at run time
raw/<run>/      guest.log, monitor.csv, monitor.txt, affinity, scx.log, ps, TIDs
traces/         ftrace occupancy summaries
```

`guest.log` contains the raw `LAT`/`THR` lines. `monitor.csv` contains sampled
`/proc/<tid>/schedstat` deltas and the CPU observed for each vCPU. The
`vcpu_tids.txt` file maps QEMU vCPU index to host TID for that run.

## Reproduce the table from the committed data

```bash
python3 experiments/summarize.py results/measured/2026-12-06-final/raw
python3 experiments/summarize.py --table results/measured/2026-12-06-final/raw
```

The first command emits a CSV; the second emits the median table grouped by
load. `experiments/summarize.py` reads only these files.

## Caveats

- The medians are descriptive statistics over three runs at 4×; they are not a
  significance test.
- EEVDF p99 varies by 4.8× across the three 4× runs; the full range is in
  `summary.csv` and `docs/evaluation.md`.
- One prototype run has a 22.1 ms p999 outlier; it is kept in the median.
- The 1× and 2× cells are single runs.
- The overcommit cell is a negative result: the prototype stalls guest boot.
