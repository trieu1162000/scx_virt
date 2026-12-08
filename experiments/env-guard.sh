#!/usr/bin/env bash
# Check that the host is ready for a latency measurement.
#
# On Raspberry Pi 4: active cooling, performance governor, and no throttling.
# Mainline 6.12 needs CONFIG_BCM2711_THERMAL for the SoC sensor, not
# bcm2835_thermal; vcgencmd also needs the downstream vcio driver. Report those
# two environment probes as warnings when the mainline kernel lacks them.
set -euo pipefail

out=${1:-}
model=$(tr -d '\0' </proc/device-tree/model 2>/dev/null || true)
is_pi=false
[[ "$model" == *"Raspberry Pi"* ]] && is_pi=true

fail=0
warn() { echo "WARN: $*" >&2; }
bad() { echo "FAIL: $*" >&2; fail=1; }

arch=$(uname -m)
echo "host: arch=$arch kernel=$(uname -r) nproc=$(nproc)"
[[ -n "$model" ]] && echo "model: $model"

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
	if $is_pi; then
		bad "kvm_vcpu_wakeup tracepoint is missing"
	else
		warn "kvm_vcpu_wakeup tracepoint is missing"
	fi
fi

gov=/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
if [[ -r "$gov" ]]; then
	echo "governor: $(cat "$gov")"
	if [[ "$(cat "$gov")" != "performance" ]]; then
		if $is_pi; then
			bad "governor is not performance"
		else
			warn "governor is not performance"
		fi
	fi
fi

if $is_pi; then
	if command -v vcgencmd >/dev/null 2>&1; then
		if throttled=$(vcgencmd get_throttled 2>/dev/null); then
			echo "$throttled"
			[[ "$throttled" == "throttled=0x0" ]] || bad "Raspberry Pi reports throttling"
		else
			warn "vcgencmd get_throttled unavailable (mainline kernel lacks vcio)"
		fi
	else
		warn "vcgencmd is missing on Raspberry Pi (mainline kernel lacks vcio)"
	fi
fi

seen_temp=false
for zone in /sys/class/thermal/thermal_zone*/temp; do
	[[ -r "$zone" ]] || continue
	raw=$(cat "$zone")
	seen_temp=true
	echo "temp $zone: $((raw / 1000)) C"
	if ((raw / 1000 >= 75)); then
		if $is_pi; then
			bad "temperature is at or above 75 C"
		else
			warn "temperature is at or above 75 C"
		fi
	fi
done
if $is_pi && ! $seen_temp; then
	warn "no readable thermal zone (mainline kernel needs CONFIG_BCM2711_THERMAL)"
fi

if [[ -n "$out" ]]; then
	{
		echo "arch: $arch"
		echo "model: ${model:-unknown}"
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
