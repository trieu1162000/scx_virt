// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#define MAX_THREADS 8

static atomic_int lock;
static volatile int stop;
static unsigned long long total_ops;
static int ncpu;

static inline void cpu_relax(void)
{
#if defined(__aarch64__)
	asm volatile("wfe" ::: "memory");
#elif defined(__x86_64__)
	asm volatile("pause" ::: "memory");
#else
#error "spinlock.c needs an architecture-specific cpu_relax"
#endif
}

static void *worker(void *arg)
{
	long index = (long)arg;
	cpu_set_t set;
	unsigned long long ops = 0;

	CPU_ZERO(&set);
	CPU_SET(index % ncpu, &set);
	sched_setaffinity(0, sizeof(set), &set);

	while (!stop) {
		while (atomic_exchange_explicit(&lock, 1, memory_order_acquire)) {
			while (atomic_load_explicit(&lock, memory_order_relaxed))
				cpu_relax();
		}
		for (volatile int i = 0; i < 256; i++)
			;
		atomic_store_explicit(&lock, 0, memory_order_release);
		ops++;
	}
	__atomic_fetch_add(&total_ops, ops, __ATOMIC_RELAXED);
	return NULL;
}

int main(int argc, char **argv)
{
	pthread_t threads[MAX_THREADS];
	int seconds = argc > 1 ? atoi(argv[1]) : 10;
	int nthreads;

	ncpu = (int)sysconf(_SC_NPROCESSORS_ONLN);
	if (ncpu < 1)
		ncpu = 1;
	if (ncpu > MAX_THREADS)
		ncpu = MAX_THREADS;
	nthreads = ncpu * 2;
	if (nthreads > MAX_THREADS)
		nthreads = MAX_THREADS;

	for (long i = 0; i < nthreads; i++)
		pthread_create(&threads[i], NULL, worker, (void *)i);

	sleep(seconds);
	stop = 1;
	for (int i = 0; i < nthreads; i++)
		pthread_join(threads[i], NULL);

	printf("SPIN iterations=%llu cpus=%d seconds=%d\n", total_ops,
	       nthreads, seconds);
	return 0;
}
