#!/usr/bin/env python3
"""Generate the scx_layered vCPU-layer config for this host.

The vCPU layer reserves k pCPUs out of nproc; cpus_range_frac is k/nproc.
The old static 0.125 was correct only on a 16-pCPU WSL host.
"""
import argparse
import json
import os
import sys


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--vcpus", type=int, default=int(os.environ.get("VCPU_PCPUS", 2)))
    parser.add_argument("--cpus", type=int, default=os.cpu_count() or 1)
    args = parser.parse_args()
    if args.cpus <= 0 or args.vcpus <= 0 or args.vcpus >= args.cpus:
        print("need 0 < vcpus < cpus", file=sys.stderr)
        return 2
    frac = args.vcpus / args.cpus
    config = [
        {
            "name": "vcpu",
            "comment": f"QEMU vCPU threads get {args.vcpus}/{args.cpus} pCPUs",
            "matches": [[{"CommPrefix": "CPU"}]],
            "kind": {
                "Grouped": {
                    "util_range": [0.0, 1.0],
                    "cpus_range_frac": [frac, frac],
                    "slice_us": 500,
                    "preempt": True,
                    "growth_algo": "CpuSetSpread",
                }
            },
        },
        {
            "name": "host",
            "comment": "host load and everything else",
            "matches": [[]],
            "kind": {"Open": {"slice_us": 500}},
        },
    ]
    json.dump(config, sys.stdout, indent=2)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
