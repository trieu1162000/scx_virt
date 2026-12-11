#!/usr/bin/env bash
# Build a bootable initramfs from the Alpine minirootfs. This avoids
# loading virtio and ext4 kernel modules for local experiments.
#
# Usage: GUEST_MODE=<check|interactive|latprobe|redis|spinlock> \
#        [INITRAMFS_OUT=initramfs.cpio.gz] ./build-initramfs.sh
set -euo pipefail
cd "$(dirname "$0")"

if [[ ! -d rootfs ]]; then
	echo "rootfs/ missing; run build-rootfs.sh first" >&2
	exit 1
fi

mode=${GUEST_MODE:-latprobe}
if [[ ! -f init.sh ]]; then
	echo "init.sh not found" >&2
	exit 1
fi
cp init.sh rootfs/init
printf '%s\n' "$mode" >rootfs/init.mode
chmod 755 rootfs/init

# Static probes so they run in the minimal Alpine initramfs.
if [[ -f latprobe.c ]]; then
	gcc -O2 -static -pthread latprobe.c -o latprobe
	cp latprobe rootfs/latprobe
	chmod 755 rootfs/latprobe
fi
printf '%s\n' "${LATPROBE_ARGS:-}" >rootfs/latprobe.args
if [[ -f spinlock.c ]]; then
	gcc -O2 -static -pthread spinlock.c -o spinlock
	cp spinlock rootfs/spinlock
	chmod 755 rootfs/spinlock
fi

out=${INITRAMFS_OUT:-initramfs.cpio.gz}
guest_dir=$PWD
cd rootfs
find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9 >"$guest_dir/$out"
cd "$guest_dir"
ls -lh "$out"
