/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * scx_min.h — the smallest useful sched_ext BPF header.
 *
 * Everything here is intentionally explicit:
 *
 *   - vmlinux.h comes from the *running* kernel's BTF. It contains
 *     struct sched_ext_ops, struct task_struct, the scx_* enums and the
 *     scx_bpf_* kfunc prototypes. The small SCX_LEGACY_612 shim maps the
 *     6.12 dispatch/consume names to the 6.13+ names.
 *   - BPF_STRUCT_OPS places a function in the struct_ops section that
 *     libbpf's skeleton loader knows how to connect to sched_ext_ops.
 *   - SCX_OPS_DEFINE creates the BPF_MAP_TYPE_STRUCT_OPS map itself.
 *
 * The main policy and its BPF maps are described in docs/design.md.
 */
#ifndef __SCX_MIN_H
#define __SCX_MIN_H

#include "vmlinux.h"

#include <bpf/bpf_helpers.h>
#include <bpf/bpf_tracing.h>

/*
 * Linux 6.12 exposes scx_bpf_dispatch()/scx_bpf_consume(); 6.13+ exposes
 * scx_bpf_dsq_insert()/scx_bpf_dsq_move_to_local(). Build with
 * -DSCX_LEGACY_612 when compiling against a 6.12 BTF.
 */
#ifdef SCX_LEGACY_612
#define scx_bpf_dsq_insert scx_bpf_dispatch
#define scx_bpf_dsq_insert_vtime scx_bpf_dispatch_vtime
#define scx_bpf_dsq_move_to_local scx_bpf_consume
#define scx_bpf_dsq_move scx_bpf_dispatch_from_dsq
#define scx_bpf_now() bpf_ktime_get_ns()
#endif

/*
 * A non-sleepable struct_ops callback. The section name must match the
 * callback name in struct sched_ext_ops; libbpf uses it to build the
 * struct_ops relocation table.
 */
#define BPF_STRUCT_OPS(name, args...) \
	SEC("struct_ops/" #name)      \
	BPF_PROG(name, ##args)

/*
 * A sleepable struct_ops callback (ops.init is the common one).
 * sched_ext calls these from process context where sleeping is allowed.
 */
#define BPF_STRUCT_OPS_SLEEPABLE(name, args...) \
	SEC("struct_ops.s/" #name)            \
	BPF_PROG(name, ##args)

/*
 * Define the struct_ops map. The variable name becomes the map name, which
 * is what userspace passes to bpf_map__attach_struct_ops().
 *
 * We deliberately use the classic ".struct_ops" section rather than
 * ".struct_ops.link": one scheduler instance is enough for this prototype and
 * the classic form makes the attach step explicit in userspace.
 */
#define SCX_OPS_DEFINE(name, ...)     \
	SEC(".struct_ops")            \
	struct sched_ext_ops name = { \
		__VA_ARGS__,          \
	}

/* Small readability helpers used by the BPF policies. */
#define SCX_DSQ_LOCAL_ON_CPU(cpu) (SCX_DSQ_LOCAL_ON | (u64)(cpu))
#define time_before(a, b) ((s64)((a) - (b)) < 0)

/* Iterator argument for scx_bpf_dsq_move() inside bpf_for_each(). */
#ifndef BPF_FOR_EACH_ITER
#define BPF_FOR_EACH_ITER (&___it)
#endif

#ifndef NULL
#define NULL ((void *)0)
#endif

#endif /* __SCX_MIN_H */
