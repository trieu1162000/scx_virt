// SPDX-License-Identifier: GPL-2.0-only
/*
 * scx_virt: host-side vCPU-aware sched_ext policy.
 *
 * vCPUs are discovered from KVM, not from a QMP file or a thread-name
 * convention. A kprobe marks the task that enters kvm_arch_vcpu_load(); the
 * kvm_vcpu_wakeup tracepoint identifies the halted vCPU task and grants a
 * bounded vtime credit. A credited vCPU uses a boost DSQ, with a direct local
 * insertion when a wakeup finds an uncredited target CPU. Credit is consumed
 * by actual run time, so a saturated vCPU falls back to ordinary fair sharing
 * without a synthetic refill.
 *
 * This research prototype uses the kprobe and tracepoint as its only vCPU
 * classification inputs; it does not require a guest or VMM change.
 */
#include <scx_min.h>

char _license[] SEC("license") = "GPL";

#define SHARED_DSQ 0
#define BOOST_DSQ 1
#define MAX_CPUS 256

const volatile u64 cmax_ns = 500000;
const volatile u64 slice_ns = 2000000;
const volatile bool no_wakeup = false;
const volatile bool no_yield = false;
const volatile bool no_preempt = false;

struct task_ctx {
	u8 is_vcpu;
	u8 yield_urgent;
	u64 credit_ns;
	u64 run_start_ns;
};

struct {
	__uint(type, BPF_MAP_TYPE_TASK_STORAGE);
	__uint(map_flags, BPF_F_NO_PREALLOC);
	__type(key, int);
	__type(value, struct task_ctx);
} task_storage SEC(".maps");

enum cpu_sched_state {
	CPU_STATE_IDLE = 0,
	CPU_STATE_UNCREDITED = 1,
	CPU_STATE_CREDITED = 2,
};

struct {
	__uint(type, BPF_MAP_TYPE_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u8));
	__uint(max_entries, MAX_CPUS);
} cpu_state SEC(".maps");

struct {
	__uint(type, BPF_MAP_TYPE_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u8));
	__uint(max_entries, MAX_CPUS);
} cpu_urgent SEC(".maps");

/* 0: detected vCPUs, 1: valid wakeups, 2: preempt kicks, 3: probe hits,
 * 4: trace hits, 5: select calls, 6: enqueues, 7: credit enqueues,
 * 8: idle selects, 9: yield calls, 10: directed yields, 11: donated
 * yields, 12: yield kicks.
 */
struct {
	__uint(type, BPF_MAP_TYPE_PERCPU_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u64));
	__uint(max_entries, 16);
} stats SEC(".maps");

static u64 vtime_now;

static __always_inline void vtime_now_advance(u64 value)
{
	u64 old = *(volatile u64 *)&vtime_now;

	if (time_before(old, value))
		__sync_val_compare_and_swap(&vtime_now, old, value);
}

static void stat_inc(u32 idx)
{
	u64 *v = bpf_map_lookup_elem(&stats, &idx);

	if (v)
		(*v)++;
}

static __always_inline u64 min_u64(u64 a, u64 b)
{
	return a < b ? a : b;
}

static __always_inline struct task_ctx *task_ctx_of(struct task_struct *p)
{
	return bpf_task_storage_get(&task_storage, p, 0, 0);
}

static __always_inline struct task_ctx *task_ctx_get(struct task_struct *p)
{
	return bpf_task_storage_get(&task_storage, p, 0,
				    BPF_LOCAL_STORAGE_GET_F_CREATE);
}

static __always_inline u8 cpu_state_get(s32 cpu)
{
	u32 key;
	u8 *v;

	if (cpu < 0 || cpu >= MAX_CPUS)
		return CPU_STATE_IDLE;
	key = (u32)cpu;
	v = bpf_map_lookup_elem(&cpu_state, &key);
	return v ? *v : CPU_STATE_IDLE;
}

static __always_inline void set_cpu_state(s32 cpu, u8 value)
{
	u32 key;

	if (cpu < 0 || cpu >= MAX_CPUS)
		return;
	key = (u32)cpu;
	bpf_map_update_elem(&cpu_state, &key, &value, BPF_ANY);
}

static __always_inline u8 cpu_urgent_get(s32 cpu)
{
	u32 key;
	u8 *v;

	if (cpu < 0 || cpu >= MAX_CPUS)
		return 0;
	key = (u32)cpu;
	v = bpf_map_lookup_elem(&cpu_urgent, &key);
	return v ? *v : 0;
}

static __always_inline void set_cpu_urgent(s32 cpu, u8 value)
{
	u32 key;

	if (cpu < 0 || cpu >= MAX_CPUS)
		return;
	key = (u32)cpu;
	bpf_map_update_elem(&cpu_urgent, &key, &value, BPF_ANY);
}

s32 BPF_STRUCT_OPS(scx_virt_init_task, struct task_struct *p,
		   struct scx_init_task_args *args)
{
	struct task_ctx *tctx;

	(void)args;
	tctx = bpf_task_storage_get(&task_storage, p, 0,
				   BPF_LOCAL_STORAGE_GET_F_CREATE);
	if (!tctx)
		return -12;
	tctx->is_vcpu = 0;
	tctx->yield_urgent = 0;
	tctx->credit_ns = 0;
	tctx->run_start_ns = 0;
	return 0;
}

void BPF_STRUCT_OPS(scx_virt_enable, struct task_struct *p)
{
	p->scx.dsq_vtime = vtime_now;
}

SEC("kprobe/kvm_arch_vcpu_load")
int kvm_load(struct pt_regs *regs)
{
	struct task_struct *p = (struct task_struct *)bpf_get_current_task_btf();
	struct task_ctx *tctx;

	(void)regs;
	stat_inc(3);
	tctx = task_ctx_get(p);
	if (!tctx)
		return 0;
	if (!tctx->is_vcpu) {
		tctx->is_vcpu = 1;
		stat_inc(0);
	}
	return 0;
}

/* Tracepoint payload after the 8-byte common trace_entry. */
struct kvm_wakeup_args {
	u64 pad;
	u64 ns;
	bool waited;
	bool valid;
};

SEC("tracepoint/kvm/kvm_vcpu_wakeup")
int kvm_wakeup(struct kvm_wakeup_args *args)
{
	struct task_struct *p = (struct task_struct *)bpf_get_current_task_btf();
	struct task_ctx *tctx;

	stat_inc(4);
	tctx = task_ctx_get(p);
	if (!tctx)
		return 0;
	if (!tctx->is_vcpu) {
		tctx->is_vcpu = 1;
		stat_inc(0);
	}
	if (args->valid) {
		stat_inc(1);
		if (!no_wakeup && !args->waited)
			tctx->credit_ns = cmax_ns / 2;
	}
	return 0;
}

s32 BPF_STRUCT_OPS(scx_virt_select_cpu, struct task_struct *p, s32 prev_cpu,
		   u64 wake_flags)
{
	struct task_ctx *tctx = task_ctx_of(p);
	bool is_idle = false;
	s32 cpu;

	stat_inc(5);
	cpu = scx_bpf_select_cpu_dfl(p, prev_cpu, wake_flags, &is_idle);
	if (is_idle) {
		stat_inc(8);
		if (!no_wakeup && tctx && tctx->is_vcpu && !tctx->credit_ns)
			tctx->credit_ns = cmax_ns;
		{
			u64 slice = slice_ns;

			if (tctx && tctx->is_vcpu && tctx->credit_ns)
				slice = min_u64(tctx->credit_ns, slice_ns);
			scx_bpf_dsq_insert(p, SCX_DSQ_LOCAL, slice, 0);
		}
	}
	return cpu;
}

void BPF_STRUCT_OPS(scx_virt_enqueue, struct task_struct *p, u64 enq_flags)
{
	struct task_ctx *tctx = task_ctx_of(p);
	u64 vtime;

	stat_inc(6);
	if (!tctx) {
		scx_bpf_dsq_insert_vtime(p, SHARED_DSQ, slice_ns, vtime_now,
					 enq_flags);
		return;
	}

	if (tctx->is_vcpu && (enq_flags & SCX_ENQ_WAKEUP) && !no_wakeup)
		tctx->credit_ns = cmax_ns;

	if (tctx->is_vcpu && tctx->yield_urgent) {
		u64 slice = tctx->credit_ns ? min_u64(tctx->credit_ns,
						       slice_ns) : slice_ns;
		u64 vtime = vtime_now > tctx->credit_ns ?
				    vtime_now - tctx->credit_ns : 0;

		p->scx.dsq_vtime = vtime;
		scx_bpf_dsq_insert(p, BOOST_DSQ, slice, SCX_ENQ_HEAD);
		return;
	}

	if (tctx->is_vcpu && tctx->credit_ns) {
		u64 slice = min_u64(tctx->credit_ns, slice_ns);
		s32 cpu = scx_bpf_task_cpu(p);

		stat_inc(7);

		vtime = vtime_now > tctx->credit_ns ? vtime_now - tctx->credit_ns : 0;
		p->scx.dsq_vtime = vtime;
		if (!no_preempt && (enq_flags & SCX_ENQ_WAKEUP) && cpu >= 0 &&
		    cpu_state_get(cpu) == CPU_STATE_UNCREDITED &&
		    bpf_cpumask_test_cpu(cpu, p->cpus_ptr)) {
			scx_bpf_dsq_insert(p, SCX_DSQ_LOCAL_ON_CPU(cpu), slice,
					   SCX_ENQ_HEAD);
			scx_bpf_kick_cpu(cpu, SCX_KICK_PREEMPT);
			stat_inc(2);
			return;
		}
		scx_bpf_dsq_insert(p, BOOST_DSQ, slice, enq_flags);
		return;
	}

	/* Fair-share fallback for host tasks and uncredited vCPUs. */
	vtime = p->scx.dsq_vtime;
	if (time_before(vtime, vtime_now))
		vtime = vtime_now;
	p->scx.dsq_vtime = vtime;
	scx_bpf_dsq_insert_vtime(p, SHARED_DSQ, slice_ns, vtime, enq_flags);

	{
		s32 idle = scx_bpf_pick_idle_cpu(p->cpus_ptr, 0);

		if (idle >= 0)
			scx_bpf_kick_cpu(idle, SCX_KICK_IDLE);
	}
}

void BPF_STRUCT_OPS(scx_virt_running, struct task_struct *p)
{
	struct task_ctx *tctx = task_ctx_of(p);
	s32 cpu = scx_bpf_task_cpu(p);

	if (!tctx) {
		set_cpu_state(cpu, CPU_STATE_UNCREDITED);
		return;
	}
	if (tctx->yield_urgent) {
		tctx->yield_urgent = 0;
		set_cpu_urgent(cpu, 0);
	}
	tctx->run_start_ns = scx_bpf_now();
	vtime_now_advance(p->scx.dsq_vtime);
	set_cpu_state(cpu, (tctx->is_vcpu && tctx->credit_ns) ?
			    CPU_STATE_CREDITED : CPU_STATE_UNCREDITED);
}

void BPF_STRUCT_OPS(scx_virt_stopping, struct task_struct *p, bool runnable)
{
	struct task_ctx *tctx = task_ctx_of(p);
	u64 delta, weight;
	s32 cpu = scx_bpf_task_cpu(p);

	(void)runnable;
	set_cpu_state(cpu, CPU_STATE_IDLE);
	if (!tctx)
		return;
	delta = scx_bpf_now() - tctx->run_start_ns;
	weight = p->scx.weight ? p->scx.weight : 100;
	p->scx.dsq_vtime += delta * 100 / weight;
	tctx->credit_ns = tctx->credit_ns > delta ? tctx->credit_ns - delta : 0;
}

bool BPF_STRUCT_OPS(scx_virt_yield, struct task_struct *from,
		    struct task_struct *to)
{
	struct task_ctx *from_ctx, *to_ctx;
	s32 from_cpu, target_cpu;

	stat_inc(9);
	if (to)
		stat_inc(10);
	if (no_yield || !to) {
		from->scx.slice = 0;
		return false;
	}

	from_ctx = task_ctx_of(from);
	to_ctx = task_ctx_of(to);
	if (!from_ctx || !to_ctx || !from_ctx->is_vcpu ||
	    !to_ctx->is_vcpu || from == to) {
		from->scx.slice = 0;
		return false;
	}

	from->scx.slice = 0;
	from_ctx->credit_ns = 0;
	from->scx.dsq_vtime += slice_ns / 2;
	to_ctx->credit_ns = cmax_ns;
	to_ctx->yield_urgent = 1;

	from_cpu = scx_bpf_task_cpu(from);
	target_cpu = scx_bpf_task_cpu(to);
	if (from_cpu >= 0 && bpf_cpumask_test_cpu((u32)from_cpu, to->cpus_ptr))
		set_cpu_urgent(from_cpu, 1);
	set_cpu_urgent(target_cpu, 1);
	if (target_cpu >= 0 &&
	    cpu_state_get(target_cpu) != CPU_STATE_CREDITED) {
		scx_bpf_kick_cpu(target_cpu, SCX_KICK_PREEMPT);
		stat_inc(12);
	}
	stat_inc(11);
	return true;
}

static __always_inline bool dispatch_urgent(s32 cpu)
{
	struct task_struct *p;
	u32 scanned = 0;

	bpf_for_each(scx_dsq, p, SHARED_DSQ, 0) {
		struct task_ctx *tctx;

		if (scanned >= 16)
			break;
		scanned++;
		tctx = task_ctx_of(p);
		if (!tctx || !tctx->yield_urgent)
			continue;
		if (!bpf_cpumask_test_cpu((u32)cpu, p->cpus_ptr))
			continue;
		if (p->migration_disabled && scx_bpf_task_cpu(p) != cpu)
			continue;
		if (!scx_bpf_dsq_move(BPF_FOR_EACH_ITER, p,
				      SCX_DSQ_LOCAL_ON_CPU(cpu), 0))
			continue;
		tctx->yield_urgent = 0;
		set_cpu_urgent(cpu, 0);
		return true;
	}
	set_cpu_urgent(cpu, 0);
	return false;
}

void BPF_STRUCT_OPS(scx_virt_dispatch, s32 cpu, struct task_struct *prev)
{
	(void)prev;
	if (cpu_urgent_get(cpu) && dispatch_urgent(cpu))
		return;
	if (scx_bpf_dsq_move_to_local(BOOST_DSQ))
		return;
	if (scx_bpf_dsq_move_to_local(SHARED_DSQ))
		return;
}

s32 BPF_STRUCT_OPS_SLEEPABLE(scx_virt_init)
{
	s32 ret;

	ret = scx_bpf_create_dsq(SHARED_DSQ, -1);
	if (ret)
		return ret;
	return scx_bpf_create_dsq(BOOST_DSQ, -1);
}

SCX_OPS_DEFINE(scx_virt_ops,
	       .select_cpu = (void *)scx_virt_select_cpu,
	       .enqueue    = (void *)scx_virt_enqueue,
	       .dispatch   = (void *)scx_virt_dispatch,
	       .running    = (void *)scx_virt_running,
	       .stopping   = (void *)scx_virt_stopping,
	       .enable     = (void *)scx_virt_enable,
	       .yield      = (void *)scx_virt_yield,
	       .init_task  = (void *)scx_virt_init_task,
	       .init       = (void *)scx_virt_init,
	       .flags      = SCX_OPS_KEEP_BUILTIN_IDLE,
	       .name       = "scx_virt");
