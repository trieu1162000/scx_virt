// SPDX-License-Identifier: GPL-2.0-only
/*
 * Guest latency/throughput probe for the prototype evaluation.
 *
 * - one 1 ms periodic wakeup thread pinned to vCPU 0
 * - one CPU-bound throughput thread pinned to vCPU 1
 * - two CPU hogs pinned to vCPU 2 and 3 (if present)
 *
 * The wakeup thread records how late it woke up relative to an absolute
 * CLOCK_MONOTONIC deadline. That is the guest-visible scheduling latency.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define MAX_SAMPLES 200000
#define MAX_CPUS 64

static volatile int stop;
static uint64_t samples[MAX_SAMPLES];
static int nr_samples;
static uint64_t thr_iterations;

static void pin_cpu(int cpu)
{
	cpu_set_t set;

	CPU_ZERO(&set);
	CPU_SET(cpu, &set);
	if (sched_setaffinity(0, sizeof(set), &set))
		fprintf(stderr, "sched_setaffinity(%d): %s\n", cpu,
			strerror(errno));
}

static int ncpus(void)
{
	long n = sysconf(_SC_NPROCESSORS_ONLN);

	return n > 0 ? (int)n : 1;
}

static void *latency_thread(void *arg)
{
	long period_ns = (long)arg;
	struct timespec next;
	int n = 0;

	pin_cpu(0);
	clock_gettime(CLOCK_MONOTONIC, &next);

	while (!stop && n < MAX_SAMPLES) {
		next.tv_nsec += period_ns;
		while (next.tv_nsec >= 1000000000L) {
			next.tv_nsec -= 1000000000L;
			next.tv_sec++;
		}

		if (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next, NULL))
			break;

		struct timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		int64_t late_ns = (int64_t)(now.tv_sec - next.tv_sec) * 1000000000LL +
				  (now.tv_nsec - next.tv_nsec);
		if (late_ns < 0)
			late_ns = 0;
		samples[n++] = (uint64_t)late_ns;
	}
	nr_samples = n;
	return NULL;
}

static void *throughput_thread(void *arg)
{
	(void)arg;
	pin_cpu(1);
	volatile uint64_t x = 1;
	uint64_t n = 0;

	while (!stop) {
		for (int i = 0; i < 10000; i++)
			x = x * 6364136223846793005ULL + 1;
		n += 10000;
	}
	thr_iterations = n;
	return NULL;
}

static void *hog_thread(void *arg)
{
	int cpu = (int)(intptr_t)arg;
	volatile uint64_t x = 1;

	pin_cpu(cpu);
	while (!stop)
		x = x * 2862933555777941757ULL + 3037000493ULL;
	return NULL;
}

static int cmp_u64(const void *a, const void *b)
{
	uint64_t x = *(const uint64_t *)a;
	uint64_t y = *(const uint64_t *)b;

	return (x > y) - (x < y);
}

static void report(void)
{
	qsort(samples, nr_samples, sizeof(samples[0]), cmp_u64);
#define PCT(p) (nr_samples ? samples[(nr_samples - 1) * (p) / 100] / 1000.0 : 0.0)
#define PCTM(p) (nr_samples ? samples[(nr_samples - 1) * (p) / 1000] / 1000.0 : 0.0)
	printf("LAT n=%d p50_us=%.2f p99_us=%.2f p999_us=%.2f max_us=%.2f\n",
	       nr_samples, PCT(50), PCT(99), PCTM(999),
	       nr_samples ? samples[nr_samples - 1] / 1000.0 : 0.0);
	printf("THR iterations=%llu\n", (unsigned long long)thr_iterations);
}

int main(int argc, char **argv)
{
	int duration = 10;
	int no_thr = 0;
	int cpus = ncpus();
	pthread_t lat, thr, hogs[2];
	int have_thr;
	int nr_hogs = 0;
	int i;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--no-thr"))
			no_thr = 1;
		else
			duration = atoi(argv[i]);
	}
	if (duration <= 0)
		duration = 10;
	have_thr = cpus > 1 && !no_thr;

	printf("latprobe start duration=%ds cpus=%d\n", duration, cpus);
	pthread_create(&lat, NULL, latency_thread, (void *)1000000L);
	if (have_thr)
		pthread_create(&thr, NULL, throughput_thread, NULL);
	for (int i = 0; i < 2 && i + 2 < cpus && i + 2 < MAX_CPUS; i++) {
		pthread_create(&hogs[i], NULL, hog_thread,
			       (void *)(intptr_t)(i + 2));
		nr_hogs++;
	}

	sleep(duration);
	stop = 1;
	pthread_join(lat, NULL);
	if (have_thr)
		pthread_join(thr, NULL);
	for (int i = 0; i < nr_hogs; i++)
		pthread_join(hogs[i], NULL);

	report();
	printf("LATPROBE_DONE\n");
	fflush(stdout);
	return 0;
}
