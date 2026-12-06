#!/usr/bin/env bash
# Create host CPU contention while the guest is running, then load the
# scx_virt policy. This forces vCPU threads through enqueue/dispatch.
#
# Usage: ./host-load.sh [seconds] [hogs]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TIDS="$ROOT/experiments/guest/vcpu_tids.txt"
BIN="$ROOT/build/scx_virt"

secs=${1:-8}
hogs=${2:-$(nproc)}
pids=()
cleanup() {
	if ((${#pids[@]})); then
		kill "${pids[@]}" 2>/dev/null || true
		wait "${pids[@]}" 2>/dev/null || true
	fi
}
trap cleanup EXIT

if [[ ! -s "$TIDS" ]]; then
	echo "$TIDS missing; start the guest and run qmp-cpus.py" >&2
	exit 1
fi

for _ in $(seq 1 "$hogs"); do
	yes >/dev/null &
	pids+=("$!")
done
sleep 1
set +e
timeout -s INT "$secs" "$BIN" "$TIDS"
rc=$?
set -e
cat /sys/kernel/sched_ext/state
if [[ "$rc" -ne 0 && "$rc" -ne 124 && "$rc" -ne 130 ]]; then
	exit "$rc"
fi
