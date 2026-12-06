#!/usr/bin/env bash
# Generate vmlinux.h from the BTF of the *running* kernel.
# This keeps the object CO-RE friendly: the struct layouts and kfunc
# prototypes match the kernel that will actually load the scheduler.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${1:-$ROOT/build/vmlinux.h}"

if [[ ! -r /sys/kernel/btf/vmlinux ]]; then
	echo "error: /sys/kernel/btf/vmlinux not found; need CONFIG_DEBUG_INFO_BTF=y" >&2
	exit 1
fi

mkdir -p "$(dirname "$OUT")"
bpftool btf dump file /sys/kernel/btf/vmlinux format c >"$OUT.tmp"
mv "$OUT.tmp" "$OUT"
echo "generated $OUT ($(wc -l <"$OUT") lines)"
