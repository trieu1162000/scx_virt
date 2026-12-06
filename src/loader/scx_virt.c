// SPDX-License-Identifier: GPL-2.0-only
/*
 * Loader for the scx_virt feasibility scheduler.
 *
 * Input: a text file with QMP query-cpus-fast output lines:
 *     cpu-index thread-id arch
 *
 * Example:
 *     python3 experiments/guest/qmp-cpus.py qmp.sock > vcpu_tids.txt
 *     sudo ./build/scx_virt vcpu_tids.txt
 */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <bpf/bpf.h>
#include <bpf/libbpf.h>

#include "scx_virt.skel.h"

#define MAX_VCPUS 64

static volatile sig_atomic_t stop;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static unsigned long long read_seq(void)
{
	FILE *f = fopen("/sys/kernel/sched_ext/hotplug_seq", "r");
	unsigned long long v = 0;

	if (f) {
		if (fscanf(f, "%llu", &v) != 1)
			v = 0;
		fclose(f);
	}
	return v;
}

static unsigned long long read_stat(struct scx_virt_bpf *skel, __u32 key,
				    int nr_cpus)
{
	unsigned long long *vals;
	unsigned long long total = 0;
	int i, ret;

	vals = calloc(nr_cpus, sizeof(*vals));
	if (!vals)
		return 0;
	ret = bpf_map_lookup_elem(bpf_map__fd(skel->maps.stats), &key, vals);
	if (!ret) {
		for (i = 0; i < nr_cpus; i++)
			total += vals[i];
	}
	free(vals);
	return total;
}

static void report_vcpu_seen(struct scx_virt_bpf *skel)
{
	__u32 key = 0, next;
	unsigned char one;
	int seen = 0, total = 0;

	while (!bpf_map_get_next_key(bpf_map__fd(skel->maps.vcpu_tids), &key,
				     &next)) {
		total++;
		if (!bpf_map_lookup_elem(bpf_map__fd(skel->maps.seen_pids),
					 &next, &one))
			seen++;
		key = next;
	}
	printf("vcpu_seen_map=%d/%d\n", seen, total);
}

static void report_vcpu_cpus(struct scx_virt_bpf *skel)
{
	__u32 key = 0, next, cpu;
	int first = 1;

	printf("vcpu_cpu:");
	while (!bpf_map_get_next_key(bpf_map__fd(skel->maps.vcpu_tids), &key,
				     &next)) {
		if (!bpf_map_lookup_elem(bpf_map__fd(skel->maps.vcpu_cpu),
					 &next, &cpu)) {
			printf("%s%u->%u", first ? "" : " ", next, cpu);
			first = 0;
		}
		key = next;
	}
	printf("\n");
}

static unsigned int reserved_pcpus(void)
{
	char *env = getenv("VCPU_PCPUS");
	unsigned int nr = env ? (unsigned int)atoi(env) : 2;
	long online = sysconf(_SC_NPROCESSORS_ONLN);

	if (!nr)
		nr = 2;
	if (online > 0 && nr >= (unsigned int)online) {
		fprintf(stderr, "VCPU_PCPUS=%u leaves no host pCPU (%ld online)\n",
			nr, online);
		return 0;
	}
	return nr;
}

static int load_tids(struct scx_virt_bpf *skel, const char *path)
{
	FILE *f = fopen(path, "r");
	char line[128];
	int nr = 0;
	unsigned int nr_pcpus = reserved_pcpus();

	if (!nr_pcpus)
		return -1;
	if (!f) {
		fprintf(stderr, "open %s: %s\n", path, strerror(errno));
		return -1;
	}

	/*
	 * The comm fallback uses vcpu_pcpu even when the QMP map is empty.
	 * BPF arrays are zero-filled, so initialize every index explicitly;
	 * otherwise vCPUs 1.. would all target pCPU 0.
	 */
	for (__u32 i = 0; i < MAX_VCPUS; i++) {
		__u32 target = i % nr_pcpus;

		bpf_map_update_elem(bpf_map__fd(skel->maps.vcpu_pcpu), &i,
				    &target, BPF_ANY);
	}

	while (fgets(line, sizeof(line), f)) {
		unsigned int idx, tid, target;

		/* QMP query-cpus-fast: "cpu-index thread-id arch". */
		if (sscanf(line, "%u %u", &idx, &tid) < 2)
			continue;
		/* Map vCPU index onto the experiment's reserved pCPUs. */
		target = idx % nr_pcpus;
		if (bpf_map_update_elem(bpf_map__fd(skel->maps.vcpu_tids), &tid,
					&target, BPF_ANY)) {
			fprintf(stderr, "update tid %u failed: %s\n", tid,
				strerror(errno));
		} else {
			bpf_map_update_elem(bpf_map__fd(skel->maps.vcpu_pcpu),
					    &idx, &target, BPF_ANY);
			nr++;
		}
	}
	fclose(f);
	return nr;
}

int main(int argc, char **argv)
{
	struct bpf_link *link;
	struct scx_virt_bpf *skel;
	int nr_cpus, nr_tids, err;
	struct sigaction sa = {};

	if (argc != 2) {
		fprintf(stderr, "usage: %s <vcpu-tids-file>\n", argv[0]);
		return 2;
	}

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

	skel->struct_ops.scx_virt_ops->hotplug_seq = read_seq();

	err = scx_virt_bpf__load(skel);
	if (err) {
		fprintf(stderr, "load failed: %s\n", strerror(-err));
		scx_virt_bpf__destroy(skel);
		return 1;
	}

	nr_tids = load_tids(skel, argv[1]);
	if (nr_tids < 0) {
		scx_virt_bpf__destroy(skel);
		return 1;
	}
	{
		__u32 zero = 0;
		unsigned int nr_pcpus = reserved_pcpus();

		if (!nr_pcpus) {
			scx_virt_bpf__destroy(skel);
			return 1;
		}
		bpf_map_update_elem(bpf_map__fd(skel->maps.nr_reserved_pcpus),
				    &zero, &nr_pcpus, BPF_ANY);
		printf("loaded %d vCPU thread ids (reserved pCPUs: %u)\n",
		       nr_tids, nr_pcpus);
	}
	{
		__u32 key = 0, next, target;
		int first = 1;

		printf("vcpu_targets:");
		while (!bpf_map_get_next_key(bpf_map__fd(skel->maps.vcpu_tids),
					     &key, &next)) {
			if (!bpf_map_lookup_elem(bpf_map__fd(skel->maps.vcpu_tids),
						 &next, &target)) {
				printf("%s%u->%u", first ? "" : " ", next,
				       target);
				first = 0;
			}
			key = next;
		}
		printf("\n");
	}

	/*
	 * QMP and /proc report PIDs in this namespace; p->pid in BPF is the
	 * global PID. Tell the policy how to translate.
	 */
	{
		struct stat st;
		__u32 k0 = 0, k1 = 1;
		unsigned long long dev, ino;

		if (stat("/proc/self/ns/pid", &st)) {
			fprintf(stderr, "stat pidns failed: %s\n", strerror(errno));
			scx_virt_bpf__destroy(skel);
			return 1;
		}
		dev = (unsigned long long)st.st_dev;
		ino = (unsigned long long)st.st_ino;
		bpf_map_update_elem(bpf_map__fd(skel->maps.ns_info), &k0, &dev,
				    BPF_ANY);
		bpf_map_update_elem(bpf_map__fd(skel->maps.ns_info), &k1, &ino,
				    BPF_ANY);
		printf("pidns dev=%llu ino=%llu\n", dev, ino);
	}

	link = bpf_map__attach_struct_ops(skel->maps.scx_virt_ops);
	if (!link) {
		fprintf(stderr, "attach failed: %s\n", strerror(errno));
		scx_virt_bpf__destroy(skel);
		return 1;
	}

	nr_cpus = libbpf_num_possible_cpus();
	if (nr_cpus <= 0) {
		fprintf(stderr, "libbpf_num_possible_cpus failed\n");
		bpf_link__destroy(link);
		scx_virt_bpf__destroy(skel);
		return 1;
	}

	printf("scx_virt running; Ctrl-C to unload\n");
	while (!stop) {
		sleep(1);
		report_vcpu_seen(skel);
		report_vcpu_cpus(skel);
		unsigned long long wn = read_stat(skel, 12, nr_cpus);
		unsigned long long ws = read_stat(skel, 13, nr_cpus);
		unsigned long long wm = read_stat(skel, 14, nr_cpus);
		printf("vwait_n=%llu vwait_avg_ns=%llu vwait_max_ns=%llu kick_host=%llu\n",
		       wn, wn ? ws / wn : 0, wm,
		       read_stat(skel, 15, nr_cpus));
		printf("enq=%llu vcpu_enq=%llu host_enq=%llu vcpu_disp=%llu host_disp=%llu | sel=%llu sel_vcpu=%llu run=%llu run_vcpu=%llu stop=%llu stop_vcpu=%llu seen=%llu\n",
		       read_stat(skel, 11, nr_cpus),
		       read_stat(skel, 0, nr_cpus),
		       read_stat(skel, 1, nr_cpus),
		       read_stat(skel, 2, nr_cpus),
		       read_stat(skel, 3, nr_cpus),
		       read_stat(skel, 7, nr_cpus),
		       read_stat(skel, 8, nr_cpus),
		       read_stat(skel, 6, nr_cpus),
		       read_stat(skel, 5, nr_cpus),
		       read_stat(skel, 9, nr_cpus),
		       read_stat(skel, 10, nr_cpus),
		       read_stat(skel, 4, nr_cpus));
	}

	bpf_link__destroy(link);
	scx_virt_bpf__destroy(skel);
	printf("unloaded\n");
	return 0;
}
