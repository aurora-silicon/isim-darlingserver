#!/usr/bin/env bash
# Copyright (C) 2026 DjDeveloperr
# Checks that darlingserver gives back the microthread stacks and threads of processes killed (or exec'd) while many
# of their threads wait in calls. Needs an installed Darling and tests/thread-death-stacks.c built for Darling.
# Usage: DPREFIX=<prefix> PROGRAM=<the built program, a path inside the prefix> tests/thread-death-stacks.sh
#   ITERATIONS (default 100), THREADS (12), MODES ("kill exec both"), SLACK (stacks allowed to stay, 32)
set -uo pipefail
prefix=${DPREFIX:-$HOME/.darling}
: "${PROGRAM:?PROGRAM: tests/thread-death-stacks.c built for Darling, a path inside the prefix}"
export DPREFIX=$prefix
iterations=${ITERATIONS:-100}
threads=${THREADS:-12}
slack=${SLACK:-32}

timeout 60 darling shell /bin/echo up </dev/null >/dev/null 2>&1
server=$(pgrep -nf "darlingserver $(realpath "$prefix") ")
if [[ -z $server ]]; then
	echo "FAIL: no darlingserver for $prefix"
	exit 1
fi

# 64 KiB anonymous read-write mappings: the microthread stacks (each between guard pages)
stacks() {
	awk '$2 == "rw-p" && $6 == "" { split($1, a, "-"); if (strtonum("0x" a[2]) - strtonum("0x" a[1]) == 65536) n++ } END { print n + 0 }' "/proc/$server/maps"
}
rss() {
	awk '/^VmRSS/ { print $2 }' "/proc/$server/status"
}
run() {
	timeout 600 darling shell "$PROGRAM" "$@" </dev/null 2>&1 | grep '^thread-death-stacks '
}

failed=0
for mode in ${MODES:-kill exec both}; do
	# a first round brings up the permanent kernel runners and the stack cache
	run 10 "$threads" "$mode" >/dev/null
	sleep 2
	s0=$(stacks) r0=$(rss)
	if [[ -z $(run "$iterations" "$threads" "$mode") ]]; then
		echo "FAIL: $mode: no result line (the server may have ended)"
		failed=1
		continue
	fi
	sleep 2
	s1=$(stacks) r1=$(rss)
	line="$mode: $iterations iterations of $threads threads: stacks $s0 -> $s1, RSS $r0 -> $r1 KiB"
	if (( s1 - s0 > slack )); then
		echo "FAIL: $line"
		failed=1
	else
		echo "PASS: $line"
	fi
done
if ! timeout 15 darling shell /bin/echo up </dev/null >/dev/null 2>&1; then
	echo "FAIL: the server does not answer afterwards"
	failed=1
fi
exit $failed
