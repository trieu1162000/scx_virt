#!/usr/bin/env bash
# Start the workload guest in the background with serial output to guest.log.
set -euo pipefail
cd "$(dirname "$0")"

# Always start from a clean QEMU instance. The old harness left stale
# qmp.sock files behind, so query-cpus-fast could return TIDs from a previous
# VM while the new QEMU was already running. That silently invalidated vCPU
# classification and pinning.
pkill -TERM -f 'qemu-system-x86' 2>/dev/null || true
sleep 1
pkill -KILL -f 'qemu-system-x86' 2>/dev/null || true
rm -f guest.log qemu.pid qmp.sock

# The comma is part of QEMU's -name value, not an array separator.
# shellcheck disable=SC2054
qemu_args=(
	-name scx-virt,debug-threads=on
	-accel kvm -cpu max -smp "${SMP:-2}" -m 1024
	-kernel vmlinuz-virt -initrd initramfs.cpio.gz
	-append "console=ttyS0"
	-display none -serial file:guest.log
	-qmp unix:qmp.sock,server=on,wait=off
	-daemonize -pidfile qemu.pid -no-reboot
)
[[ -n "${QEMU_PAUSE:-}" ]] && qemu_args+=(-S)
qemu-system-x86_64 "${qemu_args[@]}"
sleep 2

[[ -s qemu.pid ]] || { echo "QEMU did not write qemu.pid" >&2; exit 1; }
qpid=$(cat qemu.pid)
kill -0 "$qpid" 2>/dev/null || { echo "QEMU $qpid is not running" >&2; exit 1; }
[[ -S qmp.sock ]] || { echo "QMP socket was not created" >&2; exit 1; }
echo "$qpid"
