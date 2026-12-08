#!/bin/sh
# Minimal initramfs init that validates the kernel features needed by scx_virt.
mount -t proc proc /proc 2>/dev/null || true
mount -t sysfs sys /sys 2>/dev/null || true
mount -t devtmpfs dev /dev 2>/dev/null || true
mkdir -p /tmp /run
mount -t tmpfs tmpfs /tmp 2>/dev/null || true

echo "scx_virt kernel check"
uname -a
for f in \
	/sys/kernel/sched_ext/state \
	/sys/kernel/btf/vmlinux \
	/sys/kernel/tracing/events/kvm/kvm_vcpu_wakeup/enable \
	/dev/kvm; do
	if [ -e "$f" ]; then
		echo "ok: $f"
	else
		echo "missing: $f"
	fi
done
[ -r /sys/kernel/sched_ext/state ] && echo "sched_ext=$(cat /sys/kernel/sched_ext/state)"
[ -r /sys/kernel/btf/vmlinux ] && echo "btf=$(wc -c </sys/kernel/btf/vmlinux) bytes"

echo "CHECK_DONE"
sync
poweroff -f 2>/dev/null || reboot -f 2>/dev/null || true
