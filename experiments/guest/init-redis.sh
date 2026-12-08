#!/bin/sh
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sys /sys 2>/dev/null || true
mount -t devtmpfs dev /dev 2>/dev/null || true
mkdir -p /tmp /run
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ip link set lo up 2>/dev/null || true
echo "guest-redis start cpus=$(grep -c ^processor /proc/cpuinfo)"
taskset -c 0 /usr/bin/redis-server --save "" --appendonly no \
	--bind 127.0.0.1 --port 6379 --protected-mode no \
	>/tmp/redis-server.log 2>&1 &
rpid=$!
sleep 1
taskset -c 1 /usr/bin/redis-benchmark -h 127.0.0.1 -p 6379 \
	-n 500000 -c 50 -P 16 -t set,get --csv --precision 3
echo "REDIS_BENCH_DONE"
kill "$rpid" 2>/dev/null || true
sync
poweroff -f 2>/dev/null || reboot -f 2>/dev/null || true
