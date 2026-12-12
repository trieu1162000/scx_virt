// SPDX-License-Identifier: GPL-2.0-only
/*
 * Fixed-work host hog. One process per hog; SIGTERM stops the loop and
 * prints the iteration count so the runner can sum aggregate host capacity.
 */
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static volatile sig_atomic_t stop;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

int main(void)
{
	unsigned long long iterations = 0;
	struct sigaction sa = {};

	sa.sa_handler = on_signal;
	sigemptyset(&sa.sa_mask);
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
	setvbuf(stdout, NULL, _IOLBF, 0);

	while (!stop)
		iterations++;

	printf("HOG_ITERS=%llu\n", iterations);
	return 0;
}
