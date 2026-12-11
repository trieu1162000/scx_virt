#!/usr/bin/env bash
# Start the workload guest in the background with serial output to guest.log.
set -euo pipefail
cd "$(dirname "$0")"

arch=$(uname -m)
case "$arch" in
x86_64)
	qemu_bin=qemu-system-x86_64
	qemu_machine=(-accel kvm -cpu max)
	console=ttyS0
	;;
aarch64)
	qemu_bin=qemu-system-aarch64
	qemu_machine=(-M "virt,gic-version=${GIC_VERSION:-2}" -accel kvm -cpu host)
	console=ttyAMA0
	;;
*)
	echo "unsupported host architecture: $arch" >&2
	exit 1
	;;
esac

vm_suffix=${VM_IDX:+-$VM_IDX}
guest_log=guest${vm_suffix}.log
pid_file=qemu${vm_suffix}.pid
qmp_sock=qmp${vm_suffix}.sock

# Clean only this VM's stale QEMU PID if the PID file still points at a QEMU
# process. Never kill every QEMU process on the host.
if [[ -z "${VM_IDX:-}" || "${VM_IDX}" == 0 ]] && [[ -s "$pid_file" ]]; then
	old_pid=$(cat "$pid_file")
	if [[ "$old_pid" =~ ^[0-9]+$ ]] && kill -0 "$old_pid" 2>/dev/null; then
		old_cmd=$(tr '\0' ' ' <"/proc/$old_pid/cmdline" 2>/dev/null || true)
		if [[ "$old_cmd" == *qemu-system-* ]]; then
			kill -TERM "$old_pid" 2>/dev/null || true
			for _ in $(seq 1 10); do
				kill -0 "$old_pid" 2>/dev/null || break
				sleep 0.1
			done
			kill -KILL "$old_pid" 2>/dev/null || true
		fi
	fi
fi
rm -f "$guest_log" "$pid_file" "$qmp_sock"

# The comma is part of QEMU's -name value, not an array separator.
# shellcheck disable=SC2054
qemu_args=(
	-name "scx-virt${vm_suffix},debug-threads=on"
	"${qemu_machine[@]}"
	-smp "${SMP:-2}" -m 1024
	-kernel vmlinuz-virt -initrd "${GUEST_INITRD:-initramfs.cpio.gz}"
	-append "console=$console ${GUEST_APPEND:-}"
	-display none -serial "file:$guest_log"
	-qmp "unix:$qmp_sock,server=on,wait=off"
	-daemonize -pidfile "$pid_file" -no-reboot
)
[[ -n "${QEMU_PAUSE:-}" ]] && qemu_args+=(-S)
"$qemu_bin" "${qemu_args[@]}"
sleep 2

[[ -s "$pid_file" ]] || { echo "QEMU did not write $pid_file" >&2; exit 1; }
qpid=$(cat "$pid_file")
kill -0 "$qpid" 2>/dev/null || { echo "QEMU $qpid is not running" >&2; exit 1; }
[[ -S "$qmp_sock" ]] || { echo "QMP socket $qmp_sock was not created" >&2; exit 1; }
echo "$qpid"
