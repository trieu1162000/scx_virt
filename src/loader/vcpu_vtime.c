// SPDX-License-Identifier: GPL-2.0-only
/* Loader for the weighted-vtime prototype. */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <bpf/bpf.h>
#include <bpf/libbpf.h>

#include "vcpu_vtime.skel.h"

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

static int load_tids(struct vcpu_vtime_bpf *skel, const char *path)
{
	FILE *f = fopen(path, "r");
	char line[128];
	int nr = 0;

	if (!f) {
		fprintf(stderr, "open %s: %s\n", path, strerror(errno));
		return -1;
	}
	while (fgets(line, sizeof(line), f)) {
		unsigned int a = 0, b = 0, tid;
		unsigned char one = 1;

		if (sscanf(line, "%u %u", &a, &b) < 1)
			continue;
		tid = b ? b : a;
		if (!bpf_map_update_elem(bpf_map__fd(skel->maps.vcpu_tids), &tid,
					 &one, BPF_ANY))
			nr++;
	}
	fclose(f);
	return nr;
}

static unsigned long long read_stat(struct vcpu_vtime_bpf *skel, __u32 key,
				    int ncpus)
{
	unsigned long long *vals = calloc(ncpus, sizeof(*vals));
	unsigned long long total = 0;

	if (!vals)
		return 0;
	if (!bpf_map_lookup_elem(bpf_map__fd(skel->maps.stats), &key, vals)) {
		for (int i = 0; i < ncpus; i++)
			total += vals[i];
	}
	free(vals);
	return total;
}

int main(int argc, char **argv)
{
	struct vcpu_vtime_bpf *skel;
	struct bpf_link *link;
	struct stat st;
	__u32 k0 = 0, k1 = 1;
	unsigned long long dev, ino;
	int ncpus, nr;

	if (argc != 2) {
		fprintf(stderr, "usage: %s <vcpu-tids-file>\n", argv[0]);
		return 2;
	}
	setvbuf(stdout, NULL, _IOLBF, 0);
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);

	skel = vcpu_vtime_bpf__open();
	if (!skel) {
		fprintf(stderr, "open failed: %s\n", strerror(errno));
		return 1;
	}
	skel->struct_ops.vcpu_vtime_ops->hotplug_seq = read_seq();
	if (vcpu_vtime_bpf__load(skel)) {
		fprintf(stderr, "load failed\n");
		vcpu_vtime_bpf__destroy(skel);
		return 1;
	}
	nr = load_tids(skel, argv[1]);
	if (nr < 0) {
		vcpu_vtime_bpf__destroy(skel);
		return 1;
	}
	if (stat("/proc/self/ns/pid", &st)) {
		fprintf(stderr, "stat pidns failed\n");
		vcpu_vtime_bpf__destroy(skel);
		return 1;
	}
	dev = (unsigned long long)st.st_dev;
	ino = (unsigned long long)st.st_ino;
	bpf_map_update_elem(bpf_map__fd(skel->maps.ns_info), &k0, &dev, BPF_ANY);
	bpf_map_update_elem(bpf_map__fd(skel->maps.ns_info), &k1, &ino, BPF_ANY);

	link = bpf_map__attach_struct_ops(skel->maps.vcpu_vtime_ops);
	if (!link) {
		fprintf(stderr, "attach failed: %s\n", strerror(errno));
		vcpu_vtime_bpf__destroy(skel);
		return 1;
	}
	ncpus = libbpf_num_possible_cpus();
	printf("vcpu_vtime running: %d vcpu tids, pidns %llu/%llu\n", nr, dev, ino);
	while (!stop) {
		sleep(1);
		printf("enq=%llu disp=%llu\n", read_stat(skel, 0, ncpus),
		       read_stat(skel, 1, ncpus));
	}
	bpf_link__destroy(link);
	vcpu_vtime_bpf__destroy(skel);
	printf("unloaded\n");
	return 0;
}
