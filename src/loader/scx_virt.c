// SPDX-License-Identifier: GPL-2.0-only
/*
 * Loader for scx_virt.
 *
 * vCPUs are discovered from KVM. There is no QMP file and no PID-namespace
 * translation on the scheduling path.
 */
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <stdint.h>

#include <linux/bpf.h>
#include <bpf/bpf.h>
#include <bpf/libbpf.h>

typedef uint64_t u64;
typedef uint32_t u32;

#include "scx_virt.skel.h"

static volatile sig_atomic_t stop;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static unsigned long long read_stat(struct scx_virt_bpf *skel, __u32 key)
{
	int ncpus = libbpf_num_possible_cpus();
	unsigned long long total = 0;
	__u64 *values;
	int i;

	if (ncpus <= 0)
		return 0;
	values = calloc((size_t)ncpus, sizeof(*values));
	if (!values)
		return 0;
	if (bpf_map_lookup_elem(bpf_map__fd(skel->maps.stats), &key, values)) {
		free(values);
		return 0;
	}
	for (i = 0; i < ncpus; i++)
		total += values[i];
	free(values);
	return total;
}

static void warn_existing_qemu(void)
{
	DIR *proc;
	struct dirent *entry;
	char path[512], comm[64];
	FILE *f;
	bool found = false;

	proc = opendir("/proc");
	if (!proc)
		return;
	while ((entry = readdir(proc))) {
		if (entry->d_name[0] < '0' || entry->d_name[0] > '9')
			continue;
		snprintf(path, sizeof(path), "/proc/%s/comm", entry->d_name);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (fgets(comm, sizeof(comm), f) &&
		    !strncmp(comm, "qemu-system-", 12)) {
			found = true;
			fclose(f);
			break;
		}
		fclose(f);
	}
	closedir(proc);
	if (found)
		fprintf(stderr,
			"WARN: qemu-system-* already running before scx_virt attach; "
			"vCPU detection may include pre-existing guests\n");
}

static void print_stats(struct scx_virt_bpf *skel)
{
	printf("detected=%llu wakeups=%llu kicks=%llu probe=%llu trace=%llu "
	       "sel=%llu enq=%llu credit_enq=%llu idle_sel=%llu "
	       "yield_calls=%llu yield_directed=%llu yield_donated=%llu "
	       "yield_kicks=%llu\n",
	       read_stat(skel, 0), read_stat(skel, 1), read_stat(skel, 2),
	       read_stat(skel, 3), read_stat(skel, 4), read_stat(skel, 5),
	       read_stat(skel, 6), read_stat(skel, 7), read_stat(skel, 8),
	       read_stat(skel, 9), read_stat(skel, 10), read_stat(skel, 11),
	       read_stat(skel, 12));
}

static void print_prog_stats(const char *name, struct bpf_program *prog)
{
	struct bpf_prog_info info = {};
	__u32 len = sizeof(info);
	int fd = bpf_program__fd(prog);

	if (fd < 0 || bpf_obj_get_info_by_fd(fd, &info, &len))
		return;
	printf("bpf_prog=%s run_cnt=%llu run_time_ns=%llu avg_ns=%llu\n",
	       name, (unsigned long long)info.run_cnt,
	       (unsigned long long)info.run_time_ns,
	       info.run_cnt ? (unsigned long long)(info.run_time_ns /
						   info.run_cnt) : 0);
}

static int parse_args(int argc, char **argv, __u64 *cmax, __u64 *slice,
		      bool *no_wakeup, bool *no_yield, bool *no_preempt,
		      bool *quiet)
{
	int i;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--cmax") && i + 1 < argc)
			*cmax = strtoull(argv[++i], NULL, 0);
		else if (!strcmp(argv[i], "--slice") && i + 1 < argc)
			*slice = strtoull(argv[++i], NULL, 0);
		else if (!strcmp(argv[i], "--no-wakeup"))
			*no_wakeup = true;
		else if (!strcmp(argv[i], "--no-yield"))
			*no_yield = true;
		else if (!strcmp(argv[i], "--no-preempt"))
			*no_preempt = true;
		else if (!strcmp(argv[i], "--quiet"))
			*quiet = true;
		else {
			fprintf(stderr, "usage: %s [--cmax ns] [--slice ns] "
				"[--no-wakeup] [--no-yield] [--no-preempt] "
				"[--quiet]\n", argv[0]);
			return -1;
		}
	}
	if (!*cmax || !*slice) {
		fprintf(stderr, "cmax and slice must be nonzero\n");
		return -1;
	}
	return 0;
}

int main(int argc, char **argv)
{
	struct scx_virt_bpf *skel;
	struct bpf_link *kprobe_link = NULL, *trace_link = NULL, *ops_link = NULL;
	__u64 cmax = 500000, slice = 2000000;
	bool no_wakeup = false;
	bool no_yield = false;
	bool no_preempt = false;
	bool quiet = false;
	struct sigaction sa = {};
	int err;

	if (parse_args(argc, argv, &cmax, &slice, &no_wakeup, &no_yield,
		       &no_preempt, &quiet))
		return 2;

	sa.sa_handler = on_signal;
	sigemptyset(&sa.sa_mask);
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);
	setvbuf(stdout, NULL, _IOLBF, 0);

	skel = scx_virt_bpf__open();
	if (!skel) {
		fprintf(stderr, "open skeleton failed: %s\n", strerror(errno));
		return 1;
	}
	skel->rodata->cmax_ns = cmax;
	skel->rodata->slice_ns = slice;
	skel->rodata->no_wakeup = no_wakeup;
	skel->rodata->no_yield = no_yield;
	skel->rodata->no_preempt = no_preempt;

	err = scx_virt_bpf__load(skel);
	if (err) {
		fprintf(stderr, "load failed: %s\n", strerror(-err));
		goto out;
	}

	warn_existing_qemu();
	kprobe_link = bpf_program__attach_kprobe(skel->progs.kvm_load, false,
						 "kvm_arch_vcpu_load");
	if (!kprobe_link || libbpf_get_error(kprobe_link)) {
		fprintf(stderr, "attach kvm_arch_vcpu_load failed: %s\n",
			strerror(errno));
		kprobe_link = NULL;
		err = 1;
		goto out;
	}
	trace_link = bpf_program__attach_tracepoint(skel->progs.kvm_wakeup,
						    "kvm", "kvm_vcpu_wakeup");
	if (!trace_link || libbpf_get_error(trace_link)) {
		fprintf(stderr, "attach kvm_vcpu_wakeup failed: %s\n",
			strerror(errno));
		trace_link = NULL;
		err = 1;
		goto out;
	}
	ops_link = bpf_map__attach_struct_ops(skel->maps.scx_virt_ops);
	if (!ops_link || libbpf_get_error(ops_link)) {
		fprintf(stderr, "attach struct_ops failed: %s\n", strerror(errno));
		ops_link = NULL;
		err = 1;
		goto out;
	}

	if (!quiet)
		printf("scx_virt running: cmax=%llu ns slice=%llu ns "
		       "no_wakeup=%d no_yield=%d no_preempt=%d\n",
		       (unsigned long long)cmax, (unsigned long long)slice,
		       no_wakeup, no_yield, no_preempt);
	while (!stop) {
		sleep(1);
		if (!quiet)
			print_stats(skel);
	}

	printf("summary: ");
	print_stats(skel);
	print_prog_stats("kvm_load", skel->progs.kvm_load);
	print_prog_stats("kvm_wakeup", skel->progs.kvm_wakeup);
	print_prog_stats("select_cpu", skel->progs.scx_virt_select_cpu);
	print_prog_stats("enqueue", skel->progs.scx_virt_enqueue);
	print_prog_stats("running", skel->progs.scx_virt_running);
	print_prog_stats("stopping", skel->progs.scx_virt_stopping);
	print_prog_stats("enable", skel->progs.scx_virt_enable);
	print_prog_stats("yield", skel->progs.scx_virt_yield);
	print_prog_stats("dispatch", skel->progs.scx_virt_dispatch);
	print_prog_stats("init_task", skel->progs.scx_virt_init_task);
	print_prog_stats("init", skel->progs.scx_virt_init);

out:
	if (ops_link)
		bpf_link__destroy(ops_link);
	if (trace_link)
		bpf_link__destroy(trace_link);
	if (kprobe_link)
		bpf_link__destroy(kprobe_link);
	scx_virt_bpf__destroy(skel);
	return err ? 1 : 0;
}
