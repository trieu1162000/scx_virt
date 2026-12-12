#!/usr/bin/env bash
# Run one evaluation cell: one or more guests, host CPU load, and the
# selected host scheduler (EEVDF, scx_virt, or an upstream sched_ext baseline).
#
# Usage:
#   ./run-cell.sh <eevdf|cpuset|fifo|scx|simple|central|layered|lavd> <1x|2x|4x> <outdir>
#
# Environment:
#   SMP=2                  guest vCPUs
#   VCPU_PCPUS=2           host pCPUs reserved for vCPUs
#   HOG_CPU=0-15           host CPUs eligible for the background hogs
#   HOGS=8                 number of host-hog processes
#   HOST_BENCH_SECS=0      optional single-thread host counter duration
#   SCX_VIRT_ARGS=         extra arguments for the scx_virt loader
#   GUEST_MODE=latprobe    guest mode: check, interactive, latprobe, redis, spinlock
#   VM_MODES="latprobe spinlock"
#                          per-VM guest modes for asymmetric multi-VM cells
#   NR_VMS=1               number of guest VMs (2 for multi-VM overcommit)
#   PIN_MODE=distinct      "distinct" = vCPU i -> pCPU i; "share" = vCPUs 0..1
#   SCX_SIMPLE_BIN=...     path to scx_simple
#   SCX_LAYERED_BIN=...    path to scx_layered
#   SCX_CENTRAL_BIN=...    path to scx_central
#   SCX_LAVD_BIN=...       path to scx_lavd
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD="$ROOT/build"
GUEST="$SCRIPT_DIR/guest"

usage="usage: $0 <eevdf|cpuset|fifo|scx|simple|central|layered|lavd> <1x|2x|4x> <outdir>"
policy=${1:?$usage}
load=${2:?$usage}
out=${3:?$usage}
mkdir -p "$out"

SMP=${SMP:-2}
VCPU_PCPUS=${VCPU_PCPUS:-2}
NR_VMS=${NR_VMS:-1}
PIN_MODE=${PIN_MODE:-distinct}
scx_virt_args=()
vm_modes=()
if [[ -n "${VM_MODES:-}" ]]; then
	read -r -a vm_modes <<<"$VM_MODES"
	if ((${#vm_modes[@]} != NR_VMS)); then
		echo "VM_MODES has ${#vm_modes[@]} entries, NR_VMS=$NR_VMS" >&2
		exit 2
	fi
fi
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
	echo "distinct pinning requires SMP == VCPU_PCPUS (got SMP=$SMP, VCPU_PCPUS=$VCPU_PCPUS)" >&2
	echo "use PIN_MODE=share for overcommit tests" >&2
	exit 2
fi

case "$policy" in
eevdf | cpuset | fifo | scx | simple | central | layered | lavd) ;;
*)
	echo "unknown policy: $policy" >&2
	exit 2
	;;
esac
case "$load" in
1x) mult=1 ;;
2x) mult=2 ;;
4x) mult=4 ;;
*)
	echo "unknown load: $load" >&2
	exit 2
	;;
esac

if [[ "$(id -u)" -ne 0 ]]; then
	echo "run as root (sched_ext, QEMU, and ftrace need privileges)" >&2
	exit 1
fi

hogs=()
hog_files=()
qpids=()
guest_logs=()
cg=/sys/fs/cgroup/scx-virt-host
cleanup() {
	if [[ -n "${spid:-}" ]]; then kill "$spid" 2>/dev/null || true; fi
	if ((${#qpids[@]})); then
		kill "${qpids[@]}" 2>/dev/null || true
	fi
	if [[ -n "${qpid:-}" ]]; then kill "$qpid" 2>/dev/null || true; fi
	if ((${#hogs[@]})); then
		kill "${hogs[@]}" 2>/dev/null || true
	fi
	if [[ -n "${monpid:-}" ]]; then kill "$monpid" 2>/dev/null || true; fi
	if [[ -n "${bpid:-}" ]]; then kill "$bpid" 2>/dev/null || true; fi
	rmdir "$cg" 2>/dev/null || true
}
trap cleanup EXIT

stop_hogs() {
	local total=0 file count
	if ((${#hogs[@]})); then
		kill "${hogs[@]}" 2>/dev/null || true
		for file in "${hogs[@]}"; do
			wait "$file" 2>/dev/null || true
		done
		hogs=()
	fi
	for file in "${hog_files[@]}"; do
		count=$(sed -n 's/^HOG_ITERS=//p' "$file" 2>/dev/null | tail -1)
		if [[ "$count" =~ ^[0-9]+$ ]]; then
			total=$((total + count))
		fi
	done
	printf '%s\n' "$total" >"$out/host-agg.txt"
}

for pidfile in "$GUEST"/qemu*.pid; do
	qpid_old=$(cat "$pidfile" 2>/dev/null || true)
	if [[ "$qpid_old" =~ ^[0-9]+$ ]] && kill -0 "$qpid_old" 2>/dev/null; then
		old_cmd=$(tr '\0' ' ' <"/proc/$qpid_old/cmdline" 2>/dev/null || true)
		if [[ "$old_cmd" == *qemu-system-* ]]; then
			kill "$qpid_old" 2>/dev/null || true
		fi
	fi
done
for _ in $(seq 1 30); do
	[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == disabled ]] && break
	sleep 0.1
done
if [[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" != disabled ]]; then
	echo "sched_ext is busy; refusing to kill an unrelated scheduler" >&2
	exit 1
fi

scheduler_started=0
if [[ "$policy" == scx ]]; then
	"$BUILD/scx_virt" "${scx_virt_args[@]}" >"$out/scx.log" 2>&1 &
	spid=$!
	for _ in $(seq 1 300); do
		[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == enabled ]] && break
		sleep 0.1
	done
	if [[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" != enabled ]]; then
		echo "scx failed to attach before guest start" >&2
		cat "$out/scx.log" >&2
		exit 1
	fi
	scheduler_started=1
fi

if [[ "$policy" == layered || "$policy" == lavd ]]; then
	if [[ "$policy" == layered ]]; then
		bin=${SCX_LAYERED_BIN:-$ROOT/third_party/scx/target/release/scx_layered}
		layered_config "$out/scx_layered.json"
		bin_args=("f:$out/scx_layered.json")
	else
		bin=${SCX_LAVD_BIN:-$ROOT/third_party/scx/target/release/scx_lavd}
		bin_args=()
	fi
	[[ -x "$bin" ]] || {
		echo "scheduler binary not executable: $bin" >&2
		exit 1
	}
	VCPU_PCPUS="$VCPU_PCPUS" "$bin" "${bin_args[@]}" >"$out/scx.log" 2>&1 &
	spid=$!
	for _ in $(seq 1 300); do
		[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == enabled ]] && break
		sleep 0.1
	done
	if [[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" != enabled ]]; then
		echo "$policy failed to attach before guest start" >&2
		cat "$out/scx.log" >&2
		exit 1
	fi
	scheduler_started=1
fi

# Build the guest image and probe on first use.
if [[ ! -d "$GUEST/rootfs" || ! -f "$GUEST/vmlinuz-virt" ]]; then
	(cd "$GUEST" && ./build-rootfs.sh)
fi
if ((NR_VMS > 1 && ${#vm_modes[@]})); then
	for ((vm = 0; vm < NR_VMS; vm++)); do
		(cd "$GUEST" && GUEST_MODE="${vm_modes[$vm]}" \
			INITRAMFS_OUT="initramfs-vm$vm.cpio.gz" \
			./build-initramfs.sh >/dev/null)
	done
else
	(cd "$GUEST" && GUEST_MODE="${GUEST_MODE:-latprobe}" \
		./build-initramfs.sh >/dev/null)
fi
if ((NR_VMS > 1)); then
	: >"$out/vcpu_tids.txt"
	for ((vm = 0; vm < NR_VMS; vm++)); do
		guest_initrd=initramfs.cpio.gz
		if ((${#vm_modes[@]})); then
			guest_initrd=initramfs-vm$vm.cpio.gz
		fi
		(cd "$GUEST" && VM_IDX="$vm" SMP="$SMP" QEMU_PAUSE=1 \
			GUEST_INITRD="$guest_initrd" \
			./start-guest.sh >/dev/null)
		qpid=$(cat "$GUEST/qemu-$vm.pid")
		qpids+=("$qpid")
		guest_logs+=("$GUEST/guest-$vm.log")
		sleep 1
		python3 "$GUEST/qmp.py" cpus "$GUEST/qmp-$vm.sock" \
			>"$out/vcpu_tids-$vm.txt"
		cat "$out/vcpu_tids-$vm.txt" >>"$out/vcpu_tids.txt"
		while read -r cpu tid _; do
			comm=$(cat "/proc/$tid/comm" 2>/dev/null || true)
			if [[ "$comm" != "CPU $cpu/KVM" ]]; then
				echo "VM $vm QMP TID $tid is '$comm', expected 'CPU $cpu/KVM'" >&2
				exit 1
			fi
		done <"$out/vcpu_tids-$vm.txt"
	done
	for ((vm = 0; vm < NR_VMS; vm++)); do
		python3 "$GUEST/qmp.py" cont "$GUEST/qmp-$vm.sock" >/dev/null
	done
	cat "$out/vcpu_tids.txt"
	while read -r _cpu tid _; do
		taskset -pc "0-$((VCPU_PCPUS - 1))" "$tid" >>"$out/affinity.txt" 2>&1
		grep Cpus_allowed_list "/proc/$tid/status" >>"$out/affinity.txt" 2>&1 || true
	done <"$out/vcpu_tids.txt"
else
	(cd "$GUEST" && SMP="$SMP" QEMU_PAUSE=1 \
		GUEST_INITRD="${GUEST_INITRD:-initramfs.cpio.gz}" \
		./start-guest.sh >/dev/null)
	qpid=$(cat "$GUEST/qemu.pid")
	qpids=("$qpid")
	guest_logs=("$GUEST/guest.log")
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

	# QEMU resets vCPU affinity when the VM starts, so continue first and pin after.
	python3 "$GUEST/qmp.py" cont "$GUEST/qmp.sock" >/dev/null

	# Default: 1:1 pin each vCPU to a distinct pCPU.
	# PIN_MODE=share: put every vCPU on CPUs 0-1 (M:N, for 4-vCPU tests).
	while read -r cpu tid _; do
		if [[ "$PIN_MODE" == "share" ]]; then
			taskset -pc "0-$((VCPU_PCPUS - 1))" "$tid" >>"$out/affinity.txt" 2>&1
		else
			taskset -pc "$cpu" "$tid" >>"$out/affinity.txt" 2>&1
		fi
		grep Cpus_allowed_list "/proc/$tid/status" >>"$out/affinity.txt" 2>&1 || true
	done <"$out/vcpu_tids.txt"
fi

# The cpuset control confines host load to the pCPUs that are not reserved for
# vCPUs. It is the static-isolation oracle for the EEVDF comparison.
if [[ "$policy" == cpuset ]]; then
	host_first=$VCPU_PCPUS
	host_last=$(($(nproc) - 1))
	if ((host_first > host_last)); then
		echo "cpuset control needs at least one host pCPU" >&2
		exit 2
	fi
	mkdir -p "$cg"
	echo "+cpuset" >/sys/fs/cgroup/cgroup.subtree_control 2>/dev/null || true
	echo "$host_first-$host_last" >"$cg/cpuset.cpus"
	echo 0 >"$cg/cpuset.mems" 2>/dev/null || true
fi

if [[ "$policy" == fifo ]]; then
	while read -r _cpu tid _; do
		chrt -f -p 50 "$tid" >>"$out/chrt.txt" 2>&1
	done <"$out/vcpu_tids.txt"
fi

# Host load. Default: 2/4/8 hogs on CPUs 0-1. The Pi profile overrides this
# to HOG_CPU=0-3 and HOGS=4. Each process reports HOG_ITERS on SIGTERM; the
# runner sums the per-hog counts into host-agg.txt.
hog_cpu=${HOG_CPU:-0-1}
hog_n=${HOGS:-$((2 * mult))}
host_hog=$BUILD/host-hog
if ((hog_n > 0)) && [[ ! -x "$host_hog" ]]; then
	echo "host-hog binary missing: $host_hog (run make)" >&2
	exit 1
fi
for i in $(seq 1 "$hog_n"); do
	hog_file="$out/hog-$i.txt"
	hog_files+=("$hog_file")
	taskset -c "$hog_cpu" "$host_hog" >"$hog_file" 2>&1 &
	pid=$!
	hogs+=("$pid")
	if [[ "$policy" == cpuset ]]; then
		echo "$pid" >"$cg/cgroup.procs"
	fi
done

if [[ "$scheduler_started" -eq 0 && "$policy" != eevdf && "$policy" != cpuset && "$policy" != fifo ]]; then
	case "$policy" in
	scx) bin="$BUILD/scx_virt" ;;
		simple) bin=${SCX_SIMPLE_BIN:-/lib/modules/$(uname -r)/build/tools/sched_ext/build/bin/scx_simple} ;;
	layered) bin=${SCX_LAYERED_BIN:-$ROOT/third_party/scx/target/release/scx_layered} ;;
	central) bin=${SCX_CENTRAL_BIN:-/lib/modules/$(uname -r)/build/tools/sched_ext/build/bin/scx_central} ;;
	esac
	if [[ ! -x "$bin" ]]; then
		echo "scheduler binary not executable: $bin" >&2
		exit 1
	fi

	case "$policy" in
	scx) bin_args=("${scx_virt_args[@]}") ;;
	simple) bin_args=() ;;

	central) bin_args=(-c "${CENTRAL_CPU:-15}") ;;
	esac

	if [[ "$policy" == central ]]; then
		VCPU_PCPUS=${VCPU_PCPUS:-2} taskset -c "${CENTRAL_CPU:-15}" \
			"$bin" "${bin_args[@]}" >"$out/scx.log" 2>&1 &
	else
		VCPU_PCPUS=${VCPU_PCPUS:-2} "$bin" "${bin_args[@]}" >"$out/scx.log" 2>&1 &
	fi
	spid=$!
	for _ in $(seq 1 300); do
		[[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" == enabled ]] && break
		sleep 0.1
	done
	if [[ "$(cat /sys/kernel/sched_ext/state 2>/dev/null)" != enabled ]]; then
		echo "$policy failed to attach" >&2
		cat "$out/scx.log" >&2
		exit 1
	fi
	ps -L -o pid,tid,psr,pcpu,comm -p "$qpid" >"$out/ps.txt" 2>&1 || true
fi

if [[ "${HOST_BENCH_SECS:-0}" -gt 0 ]]; then
	python3 -c 'import sys,time
end = time.monotonic() + float(sys.argv[1])
n = 0
while time.monotonic() < end:
	n += 1
print(n)' "$HOST_BENCH_SECS" >"$out/host-bench.txt" 2>&1 &
	bpid=$!
	if [[ "$policy" == cpuset ]]; then
		echo "$bpid" >"$cg/cgroup.procs"
	fi
fi

python3 "$SCRIPT_DIR/monitor-vcpu.py" "$out/vcpu_tids.txt" 20 "$out/monitor.csv" \
	>"$out/monitor.txt" 2>&1 &
monpid=$!

# Wait for all guests to finish (latprobe ~10 s + boot + 2 s).
guest_timeout=0
for _ in $(seq 1 60); do
	all_dead=1
	for qpid_i in "${qpids[@]}"; do
		if kill -0 "$qpid_i" 2>/dev/null; then
			all_dead=0
			break
		fi
	done
	((all_dead)) && break
	sleep 1
done
((all_dead)) || guest_timeout=1

: >"$out/guest.log"
for guest_log_i in "${guest_logs[@]}"; do
	cat "$guest_log_i" >>"$out/guest.log" 2>/dev/null || true
done
if ((guest_timeout)); then
	printf 'timeout\n' >"$out/status"
elif grep -qE 'LAT n=|SPIN iterations=|Redis|THR iterations=' "$out/guest.log"; then
	printf 'ok\n' >"$out/status"
else
	printf 'no-guest-result\n' >"$out/status"
fi
stop_hogs
kill "$monpid" 2>/dev/null || true
if [[ -n "${spid:-}" ]]; then
	kill "$spid" 2>/dev/null || true
	for _ in $(seq 1 20); do
		kill -0 "$spid" 2>/dev/null || break
		sleep 0.1
	done
	kill -9 "$spid" 2>/dev/null || true
fi
if ((${#hogs[@]})); then kill "${hogs[@]}" 2>/dev/null || true; fi
sleep 1
cat /sys/kernel/sched_ext/state
