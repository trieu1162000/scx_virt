#!/usr/bin/env bash
# One-command experiment driver for the public artifact.
#
# Usage:
#   ./experiments/reproduce.sh check
#   ./experiments/reproduce.sh smoke
#   ./experiments/reproduce.sh main
#   ./experiments/reproduce.sh trace
#   ./experiments/reproduce.sh overcommit
#   ./experiments/reproduce.sh all
#
# Environment:
#   OUT=...        output root (default: results/measured/<date>-local)
#   REPS=3         repetitions for the main cells
#   BUILD=1        build the scheduler before running (default: 1)
#   PROFILE=...    config under experiments/configs (default: main-cell;
#                  use rpi4-4c on Raspberry Pi 4)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT=${OUT:-$ROOT/results/measured/$(date +%F)-local}
REPS=${REPS:-3}
BUILD=${BUILD:-1}
PROFILE=${PROFILE:-main-cell}

# shellcheck disable=SC1090,SC1091
source "$SCRIPT_DIR/configs/${PROFILE}.env"

usage() {
	sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
	exit "${1:-0}"
}

need_root() {
	if [[ "$(id -u)" -ne 0 ]]; then
		echo "run as root (sched_ext, QEMU, ftrace)" >&2
		exit 1
	fi
}

guard_env() {
	mkdir -p "$OUT"
	"$SCRIPT_DIR/env-guard.sh" "$OUT/env.txt"
}

build_all() {
	[[ "$BUILD" == 1 ]] || return 0
	make -C "$ROOT" -j"$(nproc)"
	make -C "$ROOT" check
}

bin_or_default() {
	local var=$1 default=$2
	local value=${!var:-$default}
	printf '%s\n' "$value"
}

check_baselines() {
	local simple layered
	simple=$(bin_or_default SCX_SIMPLE_BIN "/lib/modules/$(uname -r)/build/tools/sched_ext/build/bin/scx_simple")
	layered=$(bin_or_default SCX_LAYERED_BIN "$ROOT/third_party/scx/target/release/scx_layered")
	[[ -x "$simple" ]] || {
		echo "missing scx_simple: $simple" >&2
		echo "build it with: python3 experiments/build-scx-simple.py" >&2
		exit 1
	}
	[[ -x "$layered" ]] || {
		echo "missing scx_layered: $layered" >&2
		echo "build it with: ./experiments/build-scx-layered.sh" >&2
		exit 1
	}
}

run_cell() {
	local policy=$1 load=$2 dir=$3
	echo "== $policy $load -> $dir"
	(
		cd "$ROOT"
		SMP="$SMP" VCPU_PCPUS="$VCPU_PCPUS" HOG_CPU="$HOG_CPU" HOGS="$HOGS" \
			PIN_MODE="${PIN_MODE:-distinct}" \
			./experiments/run-cell.sh "$policy" "$load" "$dir"
	)
}

trace_cell() {
	local policy=$1 dir=$2
	echo "== trace $policy -> $dir"
	(
		cd "$ROOT"
		SMP="$SMP" VCPU_PCPUS="$VCPU_PCPUS" HOG_CPU="$HOG_CPU" HOGS="$HOGS" \
			TRACE_SECS="$TRACE_SECS" BOOT_WAIT="$BOOT_WAIT" \
			./experiments/trace-cell.sh "$policy" "$dir"
	)
}

summarize() {
	local dir=$1
	python3 "$SCRIPT_DIR/summarize.py" "$dir" >"$dir/summary.csv"
	python3 "$SCRIPT_DIR/summarize.py" --table "$dir" | tee "$dir/summary.md"
}

cmd=${1:-help}
case "$cmd" in
check)
	build_all
	;;
smoke)
	need_root
	build_all
	guard_env
	mkdir -p "$OUT/smoke"
	run_cell eevdf 4x "$OUT/smoke/eevdf-4x-r1"
	run_cell scx 4x "$OUT/smoke/scx-4x-r1"
	summarize "$OUT/smoke"
	;;
main)
	need_root
	build_all
	guard_env
	check_baselines
	mkdir -p "$OUT/main"
	for policy in eevdf scx simple layered; do
		for r in $(seq 1 "$REPS"); do
			run_cell "$policy" 4x "$OUT/main/$policy-4x-r$r"
		done
	done
	summarize "$OUT/main"
	;;
trace)
	need_root
	build_all
	guard_env
	check_baselines
	mkdir -p "$OUT/trace"
	for policy in eevdf scx layered; do
		trace_cell "$policy" "$OUT/trace/$policy"
	done
	for policy in eevdf scx layered; do
		if [[ -f "$OUT/trace/$policy/trace.txt" ]]; then
			python3 "$SCRIPT_DIR/analyze-trace.py" "$OUT/trace/$policy/trace.txt" --all \
				>"$OUT/trace/$policy/summary.txt"
		fi
	done
	;;
overcommit)
	need_root
	build_all
	guard_env
	check_baselines
	mkdir -p "$OUT/overcommit"
	for policy in eevdf scx layered; do
		(
			export SMP=4 PIN_MODE=share
			run_cell "$policy" 4x "$OUT/overcommit/$policy-4v-2p"
		)
	done
	;;
all)
	"$0" main
	"$0" trace
	"$0" overcommit
	;;
help | -h | --help)
	usage 0
	;;
*)
	echo "unknown command: $cmd" >&2
	usage 2
	;;
esac

if [[ "$cmd" != help && "$cmd" != -h && "$cmd" != --help ]]; then
	echo
	echo "output: $OUT"
fi
