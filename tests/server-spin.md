# When the main loop looks for the next call

Runs against an installed Darling (it restarts the prefix's container four times) and needs darling-xnu's
`darling/tests/dserver-rpc-spin.c` built for the guest:

```sh
DPREFIX=~/.darling tests/server-spin.sh <host path of the dserver-rpc-spin binary>
```

It counts the voluntary context switches of darlingserver's main thread (one per sleep in `epoll_wait`) while the
program makes 20000 calls back to back, then 1000 calls 2 ms apart, and again 20000 back-to-back calls with
`DSERVER_SPIN_US=0` given to the launcher. The loop must sleep for fewer than half of the back-to-back calls, at least
once per isolated round (twice where the usleep makes a call of its own), and about once per call with
`DSERVER_SPIN_US=0`. The last check also fails when the launcher does not pass `DSERVER_SPIN_US` on to the server.

Then it measures the server's CPU for one isolated round (1000 rounds of `isolated 1100` less those of
`isolated 100`, so the program's start-up cancels out) in three containers: with `DSERVER_SPIN_US=0`, with the
defaults and with `DSERVER_SPIN_MIN_BATCHES=0`. The server only looks while calls come fast (64 batches of calls in
this and the previous ~17 ms), so with the defaults an isolated round must cost under 8 us more than without looking;
with `DSERVER_SPIN_MIN_BATCHES=0` it looks after every call, as it used to, and a round costs at least 12 us more
(the 20 us window). That check also fails when the launcher does not pass `DSERVER_SPIN_MIN_BATCHES` on.
