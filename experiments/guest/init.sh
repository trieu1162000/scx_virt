#!/bin/sh
# Unified guest init for boot checks, latency, Redis, and spinlock cells.
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sys /sys 2>/dev/null || true
mount -t devtmpfs dev /dev 2>/dev/null || true
mkdir -p /tmp /run
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

mode=$(cat /init.mode 2>/dev/null || echo latprobe)
echo "guest-init mode=$mode cpus=$(grep -c ^processor /proc/cpuinfo)"

case "$mode" in
check)
	echo "scx_virt kernel check"
	uname -a
	for f in \
		/sys/kernel/sched_ext/state \
		/sys/kernel/btf/vmlinux \
		/sys/kernel/tracing/events/kvm/kvm_vcpu_wakeup/enable \
		/dev/kvm; do
		if [ -e "$f" ]; then echo "ok: $f"; else echo "missing: $f"; fi
	done
	[ -r /sys/kernel/sched_ext/state ] &&
		echo "sched_ext=$(cat /sys/kernel/sched_ext/state)"
	[ -r /sys/kernel/btf/vmlinux ] &&
		echo "btf=$(wc -c </sys/kernel/btf/vmlinux) bytes"
	echo "CHECK_DONE"
	;;
interactive)
	echo "scx_virt guest: initramfs shell"
	exec /bin/sh
	;;
latprobe)
	sleep 2
	latprobe_args=$(cat /latprobe.args 2>/dev/null || true)
	# The args file intentionally contains whitespace-separated flags.
	# shellcheck disable=SC2086
	/latprobe $latprobe_args 10
	echo "guest-latprobe done"
	;;
redis)
	ip link set lo up 2>/dev/null || true
	taskset -c 0 /usr/bin/redis-server --save "" --appendonly no \
		--bind 127.0.0.1 --port 6379 --protected-mode no \
		>/tmp/redis-server.log 2>&1 &
	rpid=$!
	sleep 1
	taskset -c 1 /usr/bin/redis-benchmark -h 127.0.0.1 -p 6379 \
		-n 500000 -c 50 -P 16 -t set,get --csv --precision 3
	echo "REDIS_BENCH_DONE"
	kill "$rpid" 2>/dev/null || true
	;;
spinlock)
	sleep 2
	/spinlock 10
	echo "SPINLOCK_DONE"
	;;
*)
	echo "unknown guest mode: $mode" >&2
	;;
esac

sync
poweroff -f 2>/dev/null || reboot -f 2>/dev/null || true
