#!/usr/bin/env bash
# Copyright (C) 2026 Lubos Dolezel
# Checks when darlingserver's main loop looks for the next call instead of sleeping, through the voluntary context
# switches of its main thread (one per sleep in epoll_wait):
# - calls that come back to back: it keeps looking, so it sleeps for fewer than half of the calls;
# - isolated calls (one every 2 ms, with a usleep in between): it sleeps after each one (at least one sleep a
#   round; two where the usleep makes a call of its own);
# - with DSERVER_SPIN_US=0 given to the launcher it never looks: about one sleep for every back-to-back call;
# - it only looks while calls come fast: isolated calls cost the server no more CPU than with DSERVER_SPIN_US=0
#   (within 8 us a round), while with DSERVER_SPIN_MIN_BATCHES=0 (look after every call, the old rule) each round
#   costs at least 12 us more, the window it spent looking. The CPU of a round is that of "isolated 1100" less that
#   of "isolated 100", so the program's own start-up cancels out.
# Needs an installed Darling and a guest program that makes the calls: darling-xnu's darling/tests/dserver-rpc-spin.c
# built for the guest (it takes "burst <n>" and "isolated <n>").
# Usage: DPREFIX=<prefix> tests/server-spin.sh <host path of dserver-rpc-spin>
#        (restarts the prefix's container; `darling` must be on PATH)
set -uo pipefail
prefix=${DPREFIX:-$HOME/.darling}
prog=/Volumes/SystemRoot$(realpath "$1")
failed=0

server_pid() {
    ps -eo pid=,args= | awk -v p="$prefix" '$2 == "darlingserver" && $3 == p { print $1 }'
}

sleeps() {
    awk '/^voluntary_ctxt_switches/ { print $2 }' "/proc/$1/status"
}

# the CPU time of all of the server's threads, in ns
cpu_ns() {
    cat /proc/"$1"/task/*/schedstat 2>/dev/null | awk '{ t += $1 } END { print t + 0 }'
}

# round_ns: the server's CPU for one isolated round (1000 rounds, start-up cancelled out), in ns
round_ns() {
    local pid c0 c1 c2
    pid=$(server_pid)
    [[ -n $pid ]] || { echo 0; return; }
    c0=$(cpu_ns "$pid")
    darling shell "$prog" isolated 100 </dev/null >/dev/null 2>&1
    c1=$(cpu_ns "$pid")
    darling shell "$prog" isolated 1100 </dev/null >/dev/null 2>&1
    c2=$(cpu_ns "$pid")
    echo $(( ((c2 - c1) - (c1 - c0)) / 1000 ))
}

# check <label> <mode> <n> <awk condition on the sleeps per call, as r>
check() {
    local label=$1 mode=$2 n=$3 cond=$4 pid before after
    pid=$(server_pid)
    if [[ -z $pid ]]; then
        echo "FAIL: no darlingserver for $prefix"
        failed=1
        return
    fi
    before=$(sleeps "$pid")
    darling shell "$prog" "$mode" "$n" </dev/null >/dev/null 2>&1
    after=$(sleeps "$pid")
    if awk -v r="$(( after - before ))" -v n="$n" "BEGIN { r = r / n; exit !($cond) }"; then
        echo "PASS: $label: $(( after - before )) sleeps for $n calls"
    else
        echo "FAIL: $label: $(( after - before )) sleeps for $n calls"
        failed=1
    fi
}

darling shutdown >/dev/null 2>&1
darling shell /bin/echo up </dev/null >/dev/null 2>&1
check "back to back" burst 20000 "r < 0.5"
check "isolated" isolated 1000 "r >= 0.9"
darling shutdown >/dev/null 2>&1

DSERVER_SPIN_US=0 darling shell /bin/echo up </dev/null >/dev/null 2>&1
check "back to back, DSERVER_SPIN_US=0" burst 20000 "r >= 0.9"
off=$(round_ns)
darling shutdown >/dev/null 2>&1

darling shell /bin/echo up </dev/null >/dev/null 2>&1
default=$(round_ns)
darling shutdown >/dev/null 2>&1

DSERVER_SPIN_MIN_BATCHES=0 darling shell /bin/echo up </dev/null >/dev/null 2>&1
always=$(round_ns)
darling shutdown >/dev/null 2>&1

d=$(( default - off )) a=$(( always - off ))
if (( d < 8000 )); then
    echo "PASS: isolated rounds cost the server $(( d )) ns more than with DSERVER_SPIN_US=0 ($off ns a round)"
else
    echo "FAIL: isolated rounds cost the server $(( d )) ns more than with DSERVER_SPIN_US=0 ($off ns a round)"
    failed=1
fi
if (( a >= 12000 )); then
    echo "PASS: DSERVER_SPIN_MIN_BATCHES=0: isolated rounds cost $a ns more (it looks after every call)"
else
    echo "FAIL: DSERVER_SPIN_MIN_BATCHES=0: isolated rounds cost $a ns more (expected the ~20 us window)"
    failed=1
fi
exit $failed
