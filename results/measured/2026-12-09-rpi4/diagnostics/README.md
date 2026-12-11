# Aggregate-load diagnostics

These are one-shot root-cause captures, not additional samples for the
five-run cells.

- `fifo-clean/`: four-vCPU FIFO overcommit on two pCPUs. `diag.txt` records
  `sched_rt_runtime_us=950000`, the timeout, and the empty guest serial log.
- `fifo-ps2/`: a sampled FIFO run. `sample.txt` shows four `SCHED_FIFO` 50
  vCPU threads, QEMU's `SCHED_OTHER` main/I/O threads, and the residual
  bandwidth left to CFS.
- `fifo-check-2v/`: two-vCPU FIFO control on two pCPUs. The guest boots and
  prints `CHECK_DONE`, isolating the failure to four-vCPU RT oversubscription.
- `layered-trace2/`: three-second `scx_layered` trace. `summary.txt` reports
  pCPU0 at 6.0% vCPU / 93.8% host hog and pCPU1 at 84.4% vCPU / 15.5% host
  hog. `scx_layered.json` is the evaluated layer config.
- `trace-bpf/scx/`: `scx_virt` trace with `kernel.bpf_stats_enabled=1`;
  `scx.log` contains the per-program BPF counters.
