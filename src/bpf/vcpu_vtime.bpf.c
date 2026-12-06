// SPDX-License-Identifier: GPL-2.0-only
/*
 * Host-side weighted vtime prototype.
 *
 * vCPU threads get 3x the weight of ordinary host tasks. Unlike the strict
 * scx_virt prototype, this keeps a single vtime-ordered DSQ, so host tasks
 * still make progress and we can measure the latency/throughput trade-off.
 */
#include <scx_min.h>

char _license[] SEC("license") = "GPL";

#define SHARED_DSQ 0
#define VCPU_WEIGHT 300
#define HOST_WEIGHT 100
#define SLICE_NS 4000000 /* 4ms */

struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u8));
	__uint(max_entries, 4096);
} vcpu_tids SEC(".maps");

struct {
	__uint(type, BPF_MAP_TYPE_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u64));
	__uint(max_entries, 2);
} ns_info SEC(".maps");

struct {
	__uint(type, BPF_MAP_TYPE_PERCPU_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u64));
	__uint(max_entries, 4);
} stats SEC(".maps");

static u64 vtime_now;

static void stat_inc(u32 idx)
{
	u64 *v = bpf_map_lookup_elem(&stats, &idx);

	if (v)
		(*v)++;
}

/*
 * Safe here because vcpu_vtime calls this only from ops.stopping(), where
 * current == p; callbacks such as ops.enqueue() do not guarantee current == p.
 */
static bool is_vcpu_thread(struct task_struct *p)
{
	struct bpf_pidns_info ns = {};
	u64 *dev, *ino;
	u32 zero = 0, one = 1;
	u32 fallback = (u32)p->pid;
	u32 tid = fallback;

	dev = bpf_map_lookup_elem(&ns_info, &zero);
	ino = bpf_map_lookup_elem(&ns_info, &one);
	if (dev && ino && *dev && *ino &&
	    !bpf_get_ns_current_pid_tgid(*dev, *ino, &ns, sizeof(ns)))
		tid = ns.pid;

	return bpf_map_lookup_elem(&vcpu_tids, &tid) != NULL;
}

static u64 clamp_vtime(struct task_struct *p)
{
	u64 vtime = p->scx.dsq_vtime;

	if (time_before(vtime, vtime_now - SLICE_NS))
		vtime = vtime_now - SLICE_NS;
	return vtime;
}

s32 BPF_STRUCT_OPS(vcpu_vtime_select_cpu, struct task_struct *p, s32 prev_cpu,
		   u64 wake_flags)
{
	bool idle = false;

	return scx_bpf_select_cpu_dfl(p, prev_cpu, wake_flags, &idle);
}

void BPF_STRUCT_OPS(vcpu_vtime_enqueue, struct task_struct *p, u64 enq_flags)
{
	stat_inc(0);
	scx_bpf_dsq_insert_vtime(p, SHARED_DSQ, SLICE_NS, clamp_vtime(p),
				 enq_flags);
}

void BPF_STRUCT_OPS(vcpu_vtime_dispatch, s32 cpu, struct task_struct *prev)
{
	if (scx_bpf_dsq_move_to_local(SHARED_DSQ))
		stat_inc(1);
}

void BPF_STRUCT_OPS(vcpu_vtime_running, struct task_struct *p)
{
	if (time_before(vtime_now, p->scx.dsq_vtime))
		vtime_now = p->scx.dsq_vtime;
}

void BPF_STRUCT_OPS(vcpu_vtime_stopping, struct task_struct *p, bool runnable)
{
	u32 weight = is_vcpu_thread(p) ? VCPU_WEIGHT : HOST_WEIGHT;
	u64 used = p->scx.slice < SLICE_NS ? SLICE_NS - p->scx.slice : 0;

	p->scx.dsq_vtime += used * 100 / weight;
}

void BPF_STRUCT_OPS(vcpu_vtime_enable, struct task_struct *p)
{
	p->scx.dsq_vtime = vtime_now;
}

s32 BPF_STRUCT_OPS_SLEEPABLE(vcpu_vtime_init)
{
	return scx_bpf_create_dsq(SHARED_DSQ, -1);
}

SCX_OPS_DEFINE(vcpu_vtime_ops,
	       .select_cpu = (void *)vcpu_vtime_select_cpu,
	       .enqueue    = (void *)vcpu_vtime_enqueue,
	       .dispatch   = (void *)vcpu_vtime_dispatch,
	       .running    = (void *)vcpu_vtime_running,
	       .stopping   = (void *)vcpu_vtime_stopping,
	       .enable     = (void *)vcpu_vtime_enable,
	       .init       = (void *)vcpu_vtime_init,
	       .name       = "vcpu_vtime");
