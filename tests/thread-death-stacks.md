# Threads that die in calls give their stacks back

Runs against an installed Darling, with a guest program (`tests/thread-death-stacks.c`, built for Darling and given
by path):

```sh
DPREFIX=~/.darling PROGRAM=/path/in/the/prefix/thread-death-stacks tests/thread-death-stacks.sh   # DPREFIX defaults to ~/.darling
ITERATIONS=200 THREADS=12 MODES="kill exec both" SLACK=32 ...                                       # the defaults, but 100 iterations
```

Each iteration forks a child that starts 12 threads waiting in `mach_msg` receive, `semaphore_wait`,
`pthread_cond_wait`, `pthread_mutex_lock` on a held mutex, `sleep` and a pipe read, then SIGKILLs the child (`kill`),
or the child execs `/usr/bin/true` (`exec`), while they wait. The script counts darlingserver's 64 KiB anonymous
read-write mappings (its microthread stacks, each between guard pages) and its RSS from `/proc` before and after the
iterations, after a first round that brings up the permanent kernel runners and the stack cache, and fails when more
than `SLACK` stacks stay.

Each dying thread queued kernel async work twice (`notifyDead()`: the S2C wake-up, and the release). When no kernel
runner is free, `kernelAsync()` starts a temporary runner, which does one job and ends itself, and its own death
queued two jobs again. Three things went wrong with that:

- A temporary runner's continuation (`std::bind` of `kernelAsyncRunnerThreadWorker`) holds a reference on its own
  thread, and stayed in the thread once its context was disposed. `Thread::_dispose()` now drops the continuations.
- The runner ended itself through `currentThread()->terminate()`. `terminate()` never returns, so the shared pointer
  `currentThread()` returned stayed on the runner's stack, a second reference that was never dropped. It now goes
  through `currentThreadRaw()`.
- With two jobs per runner death, a burst of more deaths than there were free permanent runners (a process with a
  dozen threads killed) started more temporary runners in each round than in the one before, and the rounds kept
  going after the burst. A kernel thread has no S2C semaphores and no spawn bootstrap port, so its death now queues
  only its release.

Each leaked runner kept its `Thread` and the 64 KiB stack it ended on. `~Thread` also returns the stacks of calls
that interrupts saved, in case a thread dies inside an interrupt.

Measured on x86_64 with x86sim's merged Darling (darlingserver ca43a6f) and 100 iterations of 12 threads after the
first round:

| mode | before: stacks, RSS | after: stacks, RSS |
| ---- | ------------------- | ------------------ |
| kill | 571 -> 43 921, 21 MB -> 543 MB | 19 -> 27, 14.7 MB -> 14.9 MB |
| exec | 52 146 -> 175 150, 642 MB -> 2.1 GB | 21 -> 22, 14.9 MB -> 14.9 MB |
| both | 191 310 -> 392 298, 2.3 GB -> 3.7 GB | 19 -> 19, 14.9 MB -> 14.9 MB |

Before the fix the server grew by 92 000 stacks (820 MB) in 5 s during the last round, and was killed after it.
After it, 500 more iterations in `both` mode left the server at 19 stacks and 15.0 MB. With thread logging on, the
`kill` round of 1454 thread deaths took 44 238 temporary runner deaths when every death queued two jobs, and 1110
when a kernel thread's death queues one.
