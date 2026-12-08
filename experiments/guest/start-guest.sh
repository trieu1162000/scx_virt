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

# Always start from a clean QEMU instance. A stale QMP socket can return TIDs
# from a previous VM while the new QEMU is already running.
pkill -TERM -f 'qemu-system-' 2>/dev/null || true
sleep 1
pkill -KILL -f 'qemu-system-' 2>/dev/null || true
rm -f guest.log qemu.pid qmp.sock

# The comma is part of QEMU's -name value, not an array separator.
# shellcheck disable=SC2054
qemu_args=(
	-name scx-virt,debug-threads=on
	"${qemu_machine[@]}"
	-smp "${SMP:-2}" -m 1024
	-kernel vmlinuz-virt -initrd initramfs.cpio.gz
	-append "console=$console ${GUEST_APPEND:-}"
	-display none -serial file:guest.log
	-qmp unix:qmp.sock,server=on,wait=off
	-daemonize -pidfile qemu.pid -no-reboot
)
[[ -n "${QEMU_PAUSE:-}" ]] && qemu_args+=(-S)
"$qemu_bin" "${qemu_args[@]}"
sleep 2

[[ -s qemu.pid ]] || { echo "QEMU did not write qemu.pid" >&2; exit 1; }
qpid=$(cat qemu.pid)
kill -0 "$qpid" 2>/dev/null || { echo "QEMU $qpid is not running" >&2; exit 1; }
[[ -S qmp.sock ]] || { echo "QMP socket was not created" >&2; exit 1; }
echo "$qpid"
