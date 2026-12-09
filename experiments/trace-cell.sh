#!/usr/bin/env bash
# Trace one evaluation cell with ftrace: host vCPU scheduling + KVM entry/exit.
#
# Usage:
#   ./trace-cell.sh <eevdf|scx|simple|layered|lavd> <outdir>
#
# Environment:
#   SMP=2 HOG_CPU=0-15 HOGS=8 VCPU_PCPUS=2 TRACE_SECS=3 BOOT_WAIT=5
#
# The trace window starts BOOT_WAIT seconds after QEMU is continued, i.e. after
# the guest has booted and latprobe has started. This avoids filling the ring
# buffer with boot noise.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD="$ROOT/build"
GUEST="$SCRIPT_DIR/guest"

usage="usage: $0 <eevdf|scx|simple|layered|lavd> <outdir>"
policy=${1:?$usage}
out=${2:?$usage}
mkdir -p "$out"
[[ "$(id -u)" -eq 0 ]] || {
	echo "run as root" >&2
	exit 1
}
TR=/sys/kernel/tracing
trace_secs=${TRACE_SECS:-3}
boot_wait=${BOOT_WAIT:-5}
hog_cpu=${HOG_CPU:-0-1}
hog_n=${HOGS:-2}
SMP=${SMP:-2}
VCPU_PCPUS=${VCPU_PCPUS:-2}
PIN_MODE=${PIN_MODE:-distinct}
scx_virt_args=()
layered_config() {
	python3 - "$VCPU_PCPUS" "$(nproc)" "$1" <<'PYCFG'
import json, sys
vcpus, cpus, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
frac = vcpus / cpus
config = [
    {"name": "vcpu", "comment": f"vCPU threads get {vcpus}/{cpus} pCPUs",
     "matches": [[{"CommPrefix": "CPU"}]],
     "kind": {"Grouped": {"util_range": [0.0, 1.0],
              "cpus_range_frac": [frac, frac], "slice_us": 500,
              "preempt": True, "growth_algo": "CpuSetSpread"}}},
    {"name": "host", "comment": "host load and everything else",
     "matches": [[]], "kind": {"Open": {"slice_us": 500}}},
]
open(out, "w").write(json.dumps(config, indent=2) + "\n")
PYCFG
}

if [[ -n "${SCX_VIRT_ARGS:-}" ]]; then
	read -r -a scx_virt_args <<<"$SCX_VIRT_ARGS"
fi
if [[ "$PIN_MODE" == distinct && "$SMP" -ne "$VCPU_PCPUS" ]]; then
	echo "distinct pinning requires SMP == VCPU_PCPUS" >&2
	echo "use PIN_MODE=share for overcommit tests" >&2
	exit 2
fi

hogs=()
cleanup() {
	if [[ -n "${spid:-}" ]]; then kill "$spid" 2>/dev/null || true; fi
	pkill -x scx_virt 2>/dev/null || true
	pkill -x scx_simple 2>/dev/null || true
	pkill -x scx_layered 2>/dev/null || true
	pkill -x scx_lavd 2>/dev/null || true
	if [[ -n "${qpid:-}" ]]; then kill "$qpid" 2>/dev/null || true; fi
	if ((${#hogs[@]})); then kill "${hogs[@]}" 2>/dev/null || true; fi
}
trap cleanup EXIT

pkill -x scx_virt 2>/dev/null || true
pkill -x scx_simple 2>/dev/null || true
pkill -x scx_layered 2>/dev/null || true
for _ in $(seq 1 30); do
	[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == disabled ]] && break
	sleep 0.1
done

scheduler_started=0
if [[ "$policy" == scx ]]; then
	VCPU_PCPUS="$VCPU_PCPUS" "$BUILD/scx_virt" "${scx_virt_args[@]}" \
		>"$out/scx.log" 2>&1 &
	spid=$!
	scheduler_started=1
elif [[ "$policy" == layered ]]; then
	SCX_LAYERED_BIN=${SCX_LAYERED_BIN:-$ROOT/third_party/scx/target/release/scx_layered}
	layered_config "$out/scx_layered.json"
	"$SCX_LAYERED_BIN" "f:$out/scx_layered.json" >"$out/scx.log" 2>&1 &
	spid=$!
	scheduler_started=1
elif [[ "$policy" == lavd ]]; then
	SCX_LAVD_BIN=${SCX_LAVD_BIN:-$ROOT/third_party/scx/target/release/scx_lavd}
	"$SCX_LAVD_BIN" >"$out/scx.log" 2>&1 &
	spid=$!
	scheduler_started=1
fi
if [[ "$scheduler_started" -eq 1 ]]; then
	for _ in $(seq 1 300); do
		[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == enabled ]] && break
		sleep 0.1
	done
	[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == enabled ]] || {
		cat "$out/scx.log" >&2
		exit 1
	}
fi

if [[ ! -d "$GUEST/rootfs" || ! -f "$GUEST/vmlinuz-virt" ]]; then
	(cd "$GUEST" && ./build-rootfs.sh)
fi
if [[ ! -f "$GUEST/initramfs.cpio.gz" ]]; then
	(cd "$GUEST" && GUEST_MODE=latprobe ./build-initramfs.sh >/dev/null)
fi
(cd "$GUEST" && SMP="$SMP" QEMU_PAUSE=1 ./start-guest.sh >/dev/null)
qpid=$(cat "$GUEST/qemu.pid")
echo "$qpid" >"$out/qpid"
sleep 1
python3 "$GUEST/qmp.py" cpus "$GUEST/qmp.sock" >"$out/vcpu_tids.txt"
cat "$out/vcpu_tids.txt"
while read -r cpu tid _; do
	comm=$(cat "/proc/$tid/comm" 2>/dev/null || true)
	if [[ "$comm" != "CPU $cpu/KVM" ]]; then
		echo "QMP TID $tid is '$comm', expected 'CPU $cpu/KVM'" >&2
		exit 1
	fi
done <"$out/vcpu_tids.txt"

# QEMU resets vCPU affinity when the VM starts. Continue first, pin, then load
# the scheduler and host load.
python3 "$GUEST/qmp.py" cont "$GUEST/qmp.sock" >/dev/null
while read -r cpu tid _; do
	if [[ "$PIN_MODE" == "share" ]]; then
		taskset -pc "0-$((VCPU_PCPUS - 1))" "$tid" >>"$out/affinity.txt" 2>&1
	else
		taskset -pc "$cpu" "$tid" >>"$out/affinity.txt" 2>&1
	fi
	grep Cpus_allowed_list "/proc/$tid/status" >>"$out/affinity.txt" 2>&1 || true
done <"$out/vcpu_tids.txt"

for _ in $(seq 1 "$hog_n"); do
	taskset -c "$hog_cpu" yes >/dev/null &
	hogs+=("$!")
done

if [[ "$scheduler_started" -eq 0 ]]; then
	case "$policy" in
	simple)
		SCX_SIMPLE_BIN=${SCX_SIMPLE_BIN:-/lib/modules/$(uname -r)/build/tools/sched_ext/build/bin/scx_simple}
		"$SCX_SIMPLE_BIN" >"$out/scx.log" 2>&1 &
		spid=$!
		;;
	eevdf) ;;
	*)
		echo "unknown policy: $policy" >&2
		exit 2
		;;
	esac
fi

# Let the guest boot and start latprobe, then capture a quiet window.
sleep "$boot_wait"

kill -0 "$qpid" 2>/dev/null || {
	echo "QEMU $qpid exited before trace window" >&2
	exit 1
}
ps -L -o pid,tid,psr,comm -p "$qpid" >"$out/ps-before-trace.txt" 2>&1 || true
while read -r cpu tid _; do
	comm=$(cat "/proc/$tid/comm" 2>/dev/null || true)
	if [[ "$comm" != "CPU $cpu/KVM" ]]; then
		echo "vCPU TID $tid changed to '$comm' before trace" >&2
		exit 1
	fi
done <"$out/vcpu_tids.txt"

# ftrace's common_pid is in the initial PID namespace, while QMP and /proc
# report TIDs in the loader's namespace. They are *not* interchangeable, so
# tracing by QMP TID filters nothing. Trace all sched switches and classify
# QEMU vCPU threads by their "CPU n/KVM" comm in the analyzer.
echo 0 >"$TR/tracing_on"
echo >"$TR/trace"
echo mono >"$TR/trace_clock"
echo 32768 >"$TR/buffer_size_kb"
: >"$TR/set_event_pid"
[[ -e "$TR/set_event_notrace_pid" ]] && : >"$TR/set_event_notrace_pid"
# A disabled subsystem parent silently suppresses child events. Enable the
# parents, then switch every child off and re-enable only the tracepoints we
# need. This avoids tracing all sched/KVM events.
echo 1 >"$TR/events/sched/enable"
[[ -e "$TR/events/kvm/enable" ]] && echo 1 >"$TR/events/kvm/enable"
# Turn off every child except the wanted tracepoints. Do not turn the wanted
# children off and back on: if the last enabled child is disabled, the
# subsystem parent flips to 0 and subsequent child enables are ignored.
trace_dirs=("$TR/events/sched")
[[ -d "$TR/events/kvm" ]] && trace_dirs+=("$TR/events/kvm")
find "${trace_dirs[@]}" -mindepth 2 -maxdepth 2 \
	-name enable \
	! -path "*/sched_switch/enable" \
	! -path "*/sched_waking/enable" \
	! -path "*/kvm_entry/enable" \
	! -path "*/kvm_exit/enable" \
	! -path "*/kvm_vcpu_wakeup/enable" \
	! -path "*/kvm_halt_poll_ns/enable" \
	! -path "*/kvm_apic_ipi/enable" \
	! -path "*/kvm_apic_accept_irq/enable" \
	-exec sh -c 'echo 0 >"$1"' _ {} \;
echo 0 >"$TR/events/sched/sched_switch/filter"
echo 0 >"$TR/events/sched/sched_waking/filter"
printf 'trace setup: switch=%s waking=%s entry=%s exit=%s sched_parent=%s kvm_parent=%s\n' \
	"$(cat "$TR/events/sched/sched_switch/enable" 2>/dev/null || echo n/a)" \
	"$(cat "$TR/events/sched/sched_waking/enable" 2>/dev/null || echo n/a)" \
	"$(cat "$TR/events/kvm/kvm_entry/enable" 2>/dev/null || echo n/a)" \
	"$(cat "$TR/events/kvm/kvm_exit/enable" 2>/dev/null || echo n/a)" \
	"$(cat "$TR/events/sched/enable" 2>/dev/null || echo n/a)" \
	"$(cat "$TR/events/kvm/enable" 2>/dev/null || echo n/a)"

echo 1 >"$TR/tracing_on"
sleep "$trace_secs"
echo 0 >"$TR/tracing_on"
for ev in sched/sched_switch sched/sched_waking \
	kvm/kvm_entry kvm/kvm_exit \
	kvm/kvm_vcpu_wakeup kvm/kvm_halt_poll_ns \
	kvm/kvm_apic_ipi kvm/kvm_apic_accept_irq; do
	[[ -e "$TR/events/$ev/enable" ]] && echo 0 >"$TR/events/$ev/enable"
done
cp "$TR/trace" "$out/trace.txt"
cp "$GUEST/guest.log" "$out/guest.log" 2>/dev/null || true
echo 0 >"$TR/events/enable"
echo 0 >"$TR/events/sched/sched_switch/filter" 2>/dev/null || true
echo 0 >"$TR/events/sched/sched_waking/filter" 2>/dev/null || true
echo "trace lines: $(wc -l <"$out/trace.txt")"
echo "policy state: $(cat /sys/kernel/sched_ext/state)"
