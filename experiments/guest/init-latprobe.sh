#!/bin/sh
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sys /sys 2>/dev/null || true
mount -t devtmpfs dev /dev 2>/dev/null || true
mkdir -p /tmp /run
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

echo "guest-latprobe start cpus=$(grep -c ^processor /proc/cpuinfo)"
sleep 2
/latprobe 10
echo "guest-latprobe done"
sync
poweroff -f 2>/dev/null || reboot -f 2>/dev/null || true
