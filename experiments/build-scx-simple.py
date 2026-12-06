#!/usr/bin/env python3
"""Build the upstream scx_simple example against the WSL kernel headers.

The WSL kernel's sched_ext API predates scx_bpf_task_set_dsq_vtime(), so the
example source is patched to write p->scx.dsq_vtime directly, then restored.
This produces a generic, non-vCPU-aware sched_ext baseline binary.
"""
import os
import pathlib
import subprocess

root = pathlib.Path("/lib/modules") / os.uname().release / "build/tools/sched_ext"
src = root / "scx_simple.bpf.c"
orig = src.read_text()
patched = orig.replace(
    "scx_bpf_task_set_dsq_vtime(p, p->scx.dsq_vtime + delta);",
    "p->scx.dsq_vtime = p->scx.dsq_vtime + delta;",
).replace(
    "scx_bpf_task_set_dsq_vtime(p, vtime_now);",
    "p->scx.dsq_vtime = vtime_now;",
)
try:
    src.write_text(patched)
    subprocess.run(["make", "scx_simple"], cwd=root, check=True)
    print(root / "build/bin/scx_simple")
finally:
    src.write_text(orig)
