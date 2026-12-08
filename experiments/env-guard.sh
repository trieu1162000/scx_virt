#!/usr/bin/env bash
# Check that the host is ready for a latency measurement.
#
# On Raspberry Pi 4: active cooling, performance governor, and no throttling.
# On other hosts: reports what it can and skips the Pi-specific checks.
set -euo pipefail

out=${1:-}

fail=0
warn() { echo "WARN: $*" >&2; }
bad() { echo "FAIL: $*" >&2; fail=1; }

arch=$(uname -m)
echo "host: arch=$arch kernel=$(uname -r) nproc=$(nproc)"

if [[ -e /dev/kvm ]]; then echo "kvm: ok"; else bad "/dev/kvm is missing"; fi
if [[ -r /sys/kernel/btf/vmlinux ]]; then echo "btf: ok"; else bad "kernel BTF is missing"; fi
if [[ -e /sys/kernel/sched_ext/state ]]; then echo "sched_ext: ok"; else bad "sched_ext is missing"; fi
if [[ -e /sys/kernel/sched_ext/state ]]; then
	echo "sched_ext state: $(cat /sys/kernel/sched_ext/state)"
fi
if [[ -e /sys/kernel/sched_ext/root/ops ]]; then
	echo "sched_ext ops: $(cat /sys/kernel/sched_ext/root/ops)"
fi

trace=/sys/kernel/tracing
[[ -d "$trace" ]] || trace=/sys/kernel/debug/tracing
if [[ -e "$trace/events/kvm/kvm_vcpu_wakeup" ]]; then
	echo "kvm tracepoint: ok"
else
	warn "kvm_vcpu_wakeup tracepoint is missing"
fi

gov=/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
if [[ -r "$gov" ]]; then
	echo "governor: $(cat "$gov")"
	[[ "$(cat "$gov")" == "performance" ]] || warn "governor is not performance"
fi

if command -v vcgencmd >/dev/null 2>&1; then
	if throttled=$(vcgencmd get_throttled 2>/dev/null); then
		echo "$throttled"
		[[ "$throttled" == "throttled=0x0" ]] || warn "Raspberry Pi reports throttling"
	fi
fi
for zone in /sys/class/thermal/thermal_zone*/temp; do
	[[ -r "$zone" ]] || continue
	raw=$(cat "$zone")
	echo "temp $zone: $((raw / 1000)) C"
	((raw / 1000 < 75)) || warn "temperature is at or above 75 C"
done

if [[ -n "$out" ]]; then
	{
		echo "arch: $arch"
		echo "kernel: $(uname -r)"
		echo "nproc: $(nproc)"
		echo "governor: $(cat "$gov" 2>/dev/null || echo unknown)"
		echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	} >"$out"
fi

if ((fail)); then
	echo "environment guard failed" >&2
	exit 1
fi
echo "environment guard: ok"
