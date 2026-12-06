#!/usr/bin/env bash
# Load smoke test: build, attach the policy with an empty vCPU map, and verify
# that sched_ext accepts it. This does not boot a guest.
#
# Requirements: root, sched_ext enabled, kernel BTF.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/build/scx_virt"

if [[ "$(id -u)" -ne 0 ]]; then
	echo "run as root" >&2
	exit 1
fi
if [[ ! -e /sys/kernel/sched_ext/state ]]; then
	echo "sched_ext is not available on this kernel" >&2
	exit 1
fi
if [[ "$(cat /sys/kernel/sched_ext/state)" != "disabled" ]]; then
	echo "another sched_ext policy is active: $(cat /sys/kernel/sched_ext/state)" >&2
	exit 1
fi

make -C "$ROOT" -j"$(nproc)" >/dev/null
tmp=$(mktemp)
trap 'rm -f "$tmp" "$tmp.log"' EXIT

set +e
timeout -s INT 2 "$BIN" "$tmp" >"$tmp.log" 2>&1
rc=$?
set -e
cat "$tmp.log"
if ! grep -q "scx_virt running" "$tmp.log"; then
	echo "scheduler did not reach the running state" >&2
	exit 1
fi
if [[ "$(cat /sys/kernel/sched_ext/state)" != "disabled" ]]; then
	echo "scheduler did not unload cleanly: $(cat /sys/kernel/sched_ext/state)" >&2
	exit 1
fi
if [[ "$rc" -ne 0 && "$rc" -ne 124 && "$rc" -ne 130 ]]; then
	echo "unexpected loader exit code: $rc" >&2
	exit "$rc"
fi
echo "smoke: ok"
