#!/usr/bin/env bash
# Test whether a known host task is seen by the scx_virt classifier.
# A `yes` process is a normal SCHED_OTHER task; if running() does not see it,
# the instrumentation/PID mapping is wrong, not the vCPU-specific path.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BIN="$ROOT/build/scx_virt"
GUEST="$ROOT/experiments/guest"

yes >/dev/null &
pid=$!
hogs=()
cleanup() {
	kill "$pid" 2>/dev/null || true
	if ((${#hogs[@]})); then kill "${hogs[@]}" 2>/dev/null || true; fi
}
trap cleanup EXIT
for _ in $(seq 1 16); do
	yes >/dev/null &
	hogs+=("$!")
done
printf '0 %s\n' "$pid" >"$GUEST/test_tids.txt"
echo "known yes pid=$pid (plus 16 hogs)"
sleep 1
timeout -s INT 4 "$BIN" "$GUEST/test_tids.txt" || true
cat /sys/kernel/sched_ext/state
