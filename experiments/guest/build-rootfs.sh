#!/usr/bin/env bash
# Build a minimal Alpine rootfs image for local KVM experiments.
set -euo pipefail
cd "$(dirname "$0")"

if [[ ! -f minirootfs.tar.gz ]]; then
	curl -fsSL --max-time 120 \
		https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/alpine-minirootfs-3.22.0-x86_64.tar.gz \
		-o minirootfs.tar.gz
fi

# The measured runs used this exact netboot kernel. Keep the hash check so a
# later Alpine point release cannot silently change the guest kernel.
KERNEL_SHA256=8ce908a8cb28d55adcacacf8a16609fa400e07a8826f0084ae5b13b8cb91b9ab
if [[ ! -f vmlinuz-virt ]]; then
	curl -fsSL --max-time 120 \
		https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/netboot/vmlinuz-virt \
		-o vmlinuz-virt
fi
echo "$KERNEL_SHA256  vmlinuz-virt" | sha256sum -c -

rm -rf rootfs
mkdir rootfs
tar -xzf minirootfs.tar.gz -C rootfs

# Serial console for -nographic. Keep the default getty on tty1 too.
if ! grep -q '^ttyS0:' rootfs/etc/inittab; then
	echo 'ttyS0::respawn:/sbin/getty -L ttyS0 115200 vt100' >>rootfs/etc/inittab
fi

# A few tools useful for scheduling experiments. If the image is rebuilt
# without network, these may be absent; the shell and busybox still work.
cat >rootfs/etc/motd <<'EOF'
scx-virt-paper guest
- use `yes`/`sh` loops for CPU load
- `ip addr` for network
EOF

truncate -s 512M rootfs.ext4
mke2fs -q -t ext4 -d rootfs -F rootfs.ext4
ls -lh rootfs.ext4
