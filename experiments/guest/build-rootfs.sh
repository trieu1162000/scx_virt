#!/usr/bin/env bash
# Build a minimal Alpine rootfs image for local KVM experiments.
set -euo pipefail
cd "$(dirname "$0")"

arch=$(uname -m)
case "$arch" in
x86_64)
	alpine_arch=x86_64
	kernel_sha=8ce908a8cb28d55adcacacf8a16609fa400e07a8826f0084ae5b13b8cb91b9ab
	console_dev=ttyS0
	;;
aarch64)
	alpine_arch=aarch64
	kernel_sha=
	console_dev=ttyAMA0
	;;
*)
	echo "unsupported host architecture: $arch" >&2
	exit 1
	;;
esac

alpine_release=v3.22
alpine_root=alpine-minirootfs-3.22.0-${alpine_arch}.tar.gz
alpine_url="https://dl-cdn.alpinelinux.org/alpine/${alpine_release}/releases/${alpine_arch}/${alpine_root}"
kernel_url="https://dl-cdn.alpinelinux.org/alpine/${alpine_release}/releases/${alpine_arch}/netboot/vmlinuz-virt"

if [[ ! -f "$alpine_root" ]]; then
	curl -fsSL --max-time 300 "$alpine_url" -o "$alpine_root"
fi

if [[ ! -f vmlinuz-virt ]]; then
	curl -fsSL --max-time 300 "$kernel_url" -o vmlinuz-virt
fi
if [[ -n "$kernel_sha" ]]; then
	echo "$kernel_sha  vmlinuz-virt" | sha256sum -c -
else
	echo "guest kernel sha256: $(sha256sum vmlinuz-virt | cut -d' ' -f1)"
fi

rm -rf rootfs
mkdir rootfs
tar -xzf "$alpine_root" -C rootfs

# Redis and taskset are optional guest tools. Keep the install non-fatal so a
# disconnected build still produces a bootable rootfs.
if [[ "$(id -u)" -eq 0 ]] && command -v chroot >/dev/null 2>&1; then
	cp /etc/resolv.conf rootfs/etc/resolv.conf 2>/dev/null || true
	if ! chroot rootfs /sbin/apk add --no-cache redis util-linux \
		>/tmp/scx-rootfs-apk.log 2>&1; then
		echo "warning: redis/taskset install skipped; see /tmp/scx-rootfs-apk.log" >&2
	fi
fi

# Serial console for the QEMU console. Keep the default getty on tty1 too.
if ! grep -q "^${console_dev}:" rootfs/etc/inittab; then
	echo "${console_dev}::respawn:/sbin/getty -L ${console_dev} 115200 vt100" >>rootfs/etc/inittab
fi

cat >rootfs/etc/motd <<'EOF'
scx_virt guest
- use `yes`/`sh` loops for CPU load
- `ip addr` for network
EOF

if command -v mke2fs >/dev/null 2>&1; then
	truncate -s 512M rootfs.ext4
	mke2fs -q -t ext4 -d rootfs -F rootfs.ext4
	ls -lh rootfs.ext4
else
	echo "mke2fs not found; skipping rootfs.ext4 (initramfs is sufficient)"
fi
