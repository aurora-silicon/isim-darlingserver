// Copyright (C) 2026 DjDeveloperr
// Threads that die inside blocking calls, many at a time (tests/thread-death-stacks.sh). Each iteration forks a child
// that starts `threads` threads blocked in mach_msg receive, semaphore_wait, pthread_cond_wait, pthread_mutex_lock,
// sleep and a pipe read (a plain Linux syscall, as a control); then the parent SIGKILLs the child (kill), or the child
// execs /usr/bin/true (exec), while they wait. `both` alternates. Prints one line, then exits:
//   thread-death-stacks <iterations> <threads> <mode>
// Usage: thread-death-stacks [iterations=100] [threads=12] [kill|exec|both]
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER, held = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cv = PTHREAD_COND_INITIALIZER;
static semaphore_t sem;
static int pipefd[2];
static int ready_w;

static void* blocker(void* arg) {
	int kind = (int)(long)arg % 6;
	char c = 'r';
	write(ready_w, &c, 1);
	switch (kind) {
	case 0: {
		mach_port_t port;
		mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
		struct { mach_msg_header_t h; char body[64]; mach_msg_trailer_t t; } msg;
		mach_msg(&msg.h, MACH_RCV_MSG, 0, sizeof(msg), port, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
		break;
	}
	case 1:
		semaphore_wait(sem);
		break;
	case 2:
		pthread_mutex_lock(&mu);
		pthread_cond_wait(&cv, &mu);
		break;
	case 3:
		pthread_mutex_lock(&held);
		break;
	case 4:
		sleep(1000);
		break;
	case 5:
		read(pipefd[0], &c, 1);
		break;
	}
	return NULL;
}

static void child(int threads, int doexec) {
	semaphore_create(mach_task_self(), &sem, SYNC_POLICY_FIFO, 0);
	pipe(pipefd);
	pthread_mutex_lock(&held);
	for (int t = 0; t < threads; t++) {
		pthread_t th;
		pthread_create(&th, NULL, blocker, (void*)(long)t);
	}
	// let the last threads enter their calls
	usleep(20000);
	if (doexec) {
		char c = 'x';
		write(ready_w, &c, 1);
		execl("/usr/bin/true", "true", (char*)NULL);
		_exit(127);
	}
	for (;;)
		pause();
}

int main(int argc, char** argv) {
	int iters = argc > 1 ? atoi(argv[1]) : 100;
	int threads = argc > 2 ? atoi(argv[2]) : 12;
	const char* mode = argc > 3 ? argv[3] : "kill";
	for (int i = 0; i < iters; i++) {
		int doexec = !strcmp(mode, "exec") || (!strcmp(mode, "both") && (i & 1));
		int rp[2];
		pipe(rp);
		pid_t pid = fork();
		if (pid == 0) {
			close(rp[0]);
			ready_w = rp[1];
			child(threads, doexec);
		}
		close(rp[1]);
		// wait until every thread has started (and, for exec, the child is about to exec)
		char buf[64];
		int need = threads + (doexec ? 1 : 0), got = 0;
		while (got < need) {
			ssize_t n = read(rp[0], buf, sizeof(buf));
			if (n <= 0)
				break;
			got += (int)n;
		}
		close(rp[0]);
		if (!doexec) {
			usleep(30000);
			kill(pid, SIGKILL);
		}
		int st;
		waitpid(pid, &st, 0);
	}
	printf("thread-death-stacks %d %d %s\n", iters, threads, mode);
	return 0;
}
