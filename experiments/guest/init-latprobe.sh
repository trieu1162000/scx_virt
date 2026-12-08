#!/bin/sh
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sys /sys 2>/dev/null || true
mount -t devtmpfs dev /dev 2>/dev/null || true
mkdir -p /tmp /run
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

echo "guest-latprobe start cpus=$(grep -c ^processor /proc/cpuinfo)"
sleep 2
latprobe_args=$(cat /latprobe.args 2>/dev/null || true)
# The args file intentionally contains zero or more whitespace-separated flags.
# shellcheck disable=SC2086
/latprobe $latprobe_args 10
echo "guest-latprobe done"
sync
poweroff -f 2>/dev/null || reboot -f 2>/dev/null || true
