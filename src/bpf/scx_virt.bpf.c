// SPDX-License-Identifier: GPL-2.0-only
/*
 * scx_virt: host-side sched_ext policy that distinguishes QEMU/KVM vCPU
 * threads from other host tasks.
 *
 * Userspace gets the vCPU -> host TID mapping from QEMU's QMP
 * query-cpus-fast and inserts the TIDs into vcpu_tids. The BPF policy puts a
 * vCPU on its assigned pCPU's local DSQ and steers fully-affine host tasks to
 * the pCPUs not reserved for vCPUs. dispatch() prefers vCPUs.
 *
 * This is a research prototype for host-loaded shared VMs with spare pCPUs.
 * It does not claim to solve true vCPU overcommit.
 */
#include <scx_min.h>

char _license[] SEC("license") = "GPL";

#define VCPU_DSQ 0
#define HOST_DSQ 1
#define VCPU_SLICE_NS 500000
#define HOST_SLICE_NS 500000
#define MAX_VCPUS 64

/*
 * Namespace TID -> target pCPU. This map is for userspace validation and
 * reporting only. Do not classify a task by looking up this map from a
 * sched_ext callback: bpf_get_ns_current_pid_tgid() translates the *current*
 * task, not an arbitrary task_struct *p, and current is not guaranteed to be
 * the enqueued task.
 */
struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u32));
	__uint(max_entries, 4096);
} vcpu_tids SEC(".maps");

/*
 * QEMU vCPU index -> target pCPU. The policy classifies a task by its
 * "CPU n/KVM" comm and uses this map for the placement. The userspace VM
 * manager supplies the index -> pCPU assignment.
 */
struct {
	__uint(type, BPF_MAP_TYPE_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u32));
	__uint(max_entries, MAX_VCPUS);
} vcpu_pcpu SEC(".maps");

/* Number of pCPUs reserved for vCPUs; host tasks are steered above this. */
struct {
	__uint(type, BPF_MAP_TYPE_ARRAY);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u32));
	__uint(max_entries, 1);
} nr_reserved_pcpus SEC(".maps");

/* Debug aid: every TID that reaches ops.running. */
struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u8));
	__uint(max_entries, 8192);
} seen_pids SEC(".maps");

/*
 * PID namespace of the userspace loader: [0]=st_dev, [1]=st_ino of
 * /proc/self/ns/pid. QMP and /proc report PIDs in this namespace, while
 * p->pid is the global PID. bpf_get_ns_current_pid_tgid() translates.
 */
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
	__uint(max_entries, 16); /* see stat_inc() call sites */
} stats SEC(".maps");

/* vCPU runnable -> running delay, keyed by namespace TID. */
struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u64));
	__uint(max_entries, 4096);
} wait_start SEC(".maps");

/* Last scx_bpf_task_cpu() used for a vCPU, keyed by namespace TID. */
struct {
	__uint(type, BPF_MAP_TYPE_HASH);
	__uint(key_size, sizeof(u32));
	__uint(value_size, sizeof(u32));
	__uint(max_entries, 4096);
} vcpu_cpu SEC(".maps");

static void stat_inc(u32 idx)
{
	u64 *cnt = bpf_map_lookup_elem(&stats, &idx);

	if (cnt)
		(*cnt)++;
}

/* Translate the global p->pid into the loader's PID namespace. */
static u32 task_tid_in_ns(struct task_struct *p)
{
	struct bpf_pidns_info ns = {};
	u32 fallback = (u32)p->pid;
	u64 *dev, *ino;
	u32 zero = 0, one = 1;

	dev = bpf_map_lookup_elem(&ns_info, &zero);
	ino = bpf_map_lookup_elem(&ns_info, &one);
	if (dev && ino && *dev && *ino &&
	    !bpf_get_ns_current_pid_tgid(*dev, *ino, &ns, sizeof(ns)))
		return ns.pid;

	return fallback;
}

/*
 * Parse "CPU n/KVM". QEMU names vCPU threads this way when debug-threads=on
 * (and unconditionally in newer releases). Support two decimal digits so a
 * guest with 10-64 vCPUs is classified correctly.
 */
static __always_inline s32 vcpu_index(struct task_struct *p)
{
	char comm[16] = {};

	if (bpf_probe_read_kernel_str(comm, sizeof(comm), p->comm) < 0)
		return -1;
	if (comm[0] != 'C' || comm[1] != 'P' || comm[2] != 'U' ||
	    comm[3] != ' ' || comm[4] < '0' || comm[4] > '9')
		return -1;

	if (comm[5] >= '0' && comm[5] <= '9') {
		if (comm[6] != '/' || comm[7] != 'K' || comm[8] != 'V' ||
		    comm[9] != 'M')
			return -1;
		return (comm[4] - '0') * 10 + (comm[5] - '0');
	}
	if (comm[5] != '/' || comm[6] != 'K' || comm[7] != 'V' ||
	    comm[8] != 'M')
		return -1;
	return comm[4] - '0';
}

static bool is_vcpu_thread(struct task_struct *p)
{
	bool found = vcpu_index(p) >= 0;

	if (found)
		stat_inc(4);
	return found;
}

static bool vcpu_target(struct task_struct *p, u32 *target)
{
	s32 idx = vcpu_index(p);
	u32 key, *v;

	if (idx < 0 || idx >= MAX_VCPUS)
		return false;
	key = (u32)idx;
	v = bpf_map_lookup_elem(&vcpu_pcpu, &key);
	if (!v)
		return false;
	*target = *v;
	return true;
}

/*
 * Host tasks that are allowed to run anywhere are steered away from the
 * pCPUs assigned to vCPUs. This is the host-loaded shared-machine mechanism:
 * the vCPU set is small, the host load is malleable, and the scheduler can
 * keep host work off the CPUs that carry guest latency.
 *
 * Tasks with restricted affinity are not steered: the target may not be in
 * their cpus_mask, and an invalid local DSQ target disables the scheduler.
 */
static __always_inline bool target_allowed(struct task_struct *p, u32 cpu)
{
	/*
	 * A migration-disabled task cannot be moved to another CPU's local
	 * DSQ, even when its affinity mask allows it. sched_ext disables the
	 * policy if the insert is attempted from dispatch or enqueue.
	 */
	return !p->migration_disabled && bpf_cpumask_test_cpu(cpu, p->cpus_ptr);
}

static s32 host_target_cpu(struct task_struct *p)
{
	u32 zero = 0;
	u32 n = scx_bpf_nr_cpu_ids();
	u32 *nr = bpf_map_lookup_elem(&nr_reserved_pcpus, &zero);
	u32 reserved = (nr && *nr) ? *nr : 2;

	if (reserved >= n || p->nr_cpus_allowed != n || p->migration_disabled)
		return -1;
	return reserved + ((u32)p->pid % (n - reserved));
}

s32 BPF_STRUCT_OPS(scx_virt_select_cpu, struct task_struct *p, s32 prev_cpu,
		   u64 wake_flags)
{
	bool is_idle = false;
	s32 cpu;

	u32 target;
	s32 host_cpu;

	stat_inc(7);
	if (vcpu_target(p, &target) && target_allowed(p, target)) {
		stat_inc(8);
		return target;
	}

	host_cpu = host_target_cpu(p);
	if (host_cpu >= 0)
		return host_cpu;

	cpu = scx_bpf_select_cpu_dfl(p, prev_cpu, wake_flags, &is_idle);
	/*
	 * Deliberately do NOT insert directly into SCX_DSQ_LOCAL here.
	 *
	 * A direct insert from select_cpu() skips ops.enqueue() by design.
	 * For this instrumentation prototype, force every task through
	 * enqueue() so the vCPU/host classification and counters see every
	 * task. Production schedulers should still use the direct path for
	 * latency.
	 */
	(void)is_idle;
	return cpu;
}

void BPF_STRUCT_OPS(scx_virt_enqueue, struct task_struct *p, u64 enq_flags)
{
	stat_inc(11);

	if (is_vcpu_thread(p)) {
		u32 cpu, tid = task_tid_in_ns(p);

		stat_inc(0);
		if (!vcpu_target(p, &cpu) || !target_allowed(p, cpu)) {
			/*
			 * A QMP placement can disagree with the affinity the
			 * VM manager actually applied. Never insert into an
			 * invalid local DSQ: sched_ext would disable the
			 * policy. Fall back to the shared vCPU DSQ.
			 */
			scx_bpf_dsq_insert(p, VCPU_DSQ, VCPU_SLICE_NS, enq_flags);
		} else {
			bpf_map_update_elem(&vcpu_cpu, &tid, &cpu, BPF_ANY);
			/*
			 * Place the vCPU on its assigned local DSQ and
			 * preempt the current host task. A plain IDLE kick
			 * only helps when the target is already idle; under host CPU
			 * load the vCPU must be able to displace the host task immediately.
			 */
			scx_bpf_dsq_insert(p, SCX_DSQ_LOCAL_ON | cpu,
					   VCPU_SLICE_NS, SCX_ENQ_HEAD);
			scx_bpf_kick_cpu(cpu, SCX_KICK_PREEMPT);
		}
	} else {
		s32 host_cpu;

		stat_inc(1);
		host_cpu = host_target_cpu(p);
		if (host_cpu >= 0) {
			scx_bpf_dsq_insert(p, SCX_DSQ_LOCAL_ON | host_cpu,
					   HOST_SLICE_NS, enq_flags);
			scx_bpf_kick_cpu(host_cpu, SCX_KICK_IDLE);
			stat_inc(15);
		} else {
			scx_bpf_dsq_insert(p, HOST_DSQ, HOST_SLICE_NS, enq_flags);
		}
	}
}

void BPF_STRUCT_OPS(scx_virt_runnable, struct task_struct *p, u64 enq_flags)
{
	if (is_vcpu_thread(p)) {
		u32 tid = task_tid_in_ns(p);
		u64 now = scx_bpf_now();

		bpf_map_update_elem(&wait_start, &tid, &now, BPF_ANY);
	}
}

void BPF_STRUCT_OPS(scx_virt_running, struct task_struct *p)
{
	u32 tid = task_tid_in_ns(p);
	u8 one = 1;

	stat_inc(6);
	bpf_map_update_elem(&seen_pids, &tid, &one, BPF_ANY);
	if (is_vcpu_thread(p)) {
		u64 *start = bpf_map_lookup_elem(&wait_start, &tid);

		stat_inc(5);
		if (start) {
			u64 delta = scx_bpf_now() - *start;
			u64 *cnt, *sum, *max;
			u32 k;

			k = 12;
			cnt = bpf_map_lookup_elem(&stats, &k);
			if (cnt)
				(*cnt)++;
			k = 13;
			sum = bpf_map_lookup_elem(&stats, &k);
			if (sum)
				(*sum) += delta;
			k = 14;
			max = bpf_map_lookup_elem(&stats, &k);
			if (max && delta > *max)
				*max = delta;
			bpf_map_delete_elem(&wait_start, &tid);
		}
	}
}

void BPF_STRUCT_OPS(scx_virt_stopping, struct task_struct *p, bool runnable)
{
	stat_inc(9);
	if (is_vcpu_thread(p))
		stat_inc(10);
}

void BPF_STRUCT_OPS(scx_virt_dispatch, s32 cpu, struct task_struct *prev)
{
	if (scx_bpf_dsq_move_to_local(VCPU_DSQ))
		stat_inc(2);
	else if (scx_bpf_dsq_move_to_local(HOST_DSQ))
		stat_inc(3);
}

s32 BPF_STRUCT_OPS_SLEEPABLE(scx_virt_init)
{
	s32 ret;

	ret = scx_bpf_create_dsq(VCPU_DSQ, -1);
	if (ret)
		return ret;
	return scx_bpf_create_dsq(HOST_DSQ, -1);
}

SCX_OPS_DEFINE(scx_virt_ops,
	       .select_cpu = (void *)scx_virt_select_cpu,
	       .enqueue    = (void *)scx_virt_enqueue,
	       .dispatch   = (void *)scx_virt_dispatch,
	       .runnable   = (void *)scx_virt_runnable,
	       .running    = (void *)scx_virt_running,
	       .stopping   = (void *)scx_virt_stopping,
	       .init       = (void *)scx_virt_init,
	       .flags      = SCX_OPS_ENQ_LAST,
	       .name       = "scx_virt");
