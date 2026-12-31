#!/bin/sh
# Tests for what the queue makes of short jobs, in a folder of its own, never the
# real queue. test.sh runs these too. "Short" is under 6 seconds here.
#
#   sh test-short.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
if [ "$(uname -s)" != Darwin ]; then echo "short: skipped, only a Mac says whether a job passed"; exit 0; fi
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-short.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*: $("$Q" costs) / $("$Q" status)" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }
mkdir -p "$T/shop"
export COREQUEUE_CONFIG="$T/config" COREQUEUE_DIR="$T/q" COREQUEUE_TEST_CORES=10 COREQUEUE_LOAD_LIMIT=0 COREQUEUE_NOTIFY=0 COREQUEUE_NICE=0
export COREQUEUE_MEASURE=1 COREQUEUE_TEST_MIN_RUN=6
printf 'cost shop / big = 9\ncost shop / huge = 12\nmeasure=1\n' >"$T/config"
run() { name=$1; shift; "$Q" run "$name" --dir "$T/shop" -- "$@" 2>/dev/null || :; }
cost() { "$Q" costs | awk -F'\t' -v k="shop / $1" '$2 == k { print $1 "|" $3 }'; }
# Starts job $1 for a process of its own; its answer in $T/$2.
start() { sleep 300 & job=$!; pids="$pids $job"; : >"$T/$2"; "$Q" take "$1" --pid "$job" --dir "$T/shop" >"$T/$2" 2>"$T/$2.err" & pids="$pids $!"; }
soon() { n=0; until [ -s "$T/$1" ]; do [ "$n" -lt "$2" ] || return 1; sleep 0.5; n=$((n + 1)); done; }

run pictures sleep 2 & a=$!
run broken sh -c 'sleep 2; exit 1' & b=$!
run stopped sh -c 'sleep 2; kill -TERM $$' & c=$!
wait "$a" "$b" "$c"
n=0; until [ "$(wc -l <"$COREQUEUE_DIR/done.tsv")" -ge 3 ] && [ -n "$(cost pictures)" ] || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done 2>/dev/null
[ "$(cost pictures)" = "1|short in 1 run" ] && ok "a short job that passed counts for 1 core" || fail "pictures"
[ "$(cost broken)$(cost stopped)" = "" ] && ok "one that failed or was stopped teaches nothing" || fail "broken or stopped"
[ "$(COREQUEUE_MEASURE=0 "$Q" costs | grep -c pictures)" = 0 ] && ok "without measuring it isn't used" || fail "measure=0"

# 9 of 10 cores are taken: a new job waits, the short one fits.
start big big; soon big 20; big=$job
start pictures again; soon again 10 && ok "it starts beside a big job" || fail "the short job waited"
again=$job
start unknown new; sleep 3
[ ! -s "$T/new" ] && ok "a job never seen before still waits for its room" || fail "the unknown job started"
kill "$job" "$big" "$again"
sleep 2

# Short once, heavy the next time. What it uses is written here by hand, so a busy
# computer doesn't change the outcome; test-budget.sh measures real processes.
sleep 300 & heavy=$!; pids="$pids $heavy"
COREQUEUE_MEASURE=60 COREQUEUE_TEST_USED=5 "$Q" take pictures --pid "$heavy" --dir "$T/shop" >/dev/null 2>&1
"$Q" status | grep -q '^cores: 1 of 10' && ok "it starts as a small job" || fail "heavy run's start"
echo "$(sed -n 's/.* id=\([^ ]*\).*/\1/p' "$COREQUEUE_DIR/slot-1") 5.0" >"$COREQUEUE_DIR/use-1"
start huge more; sleep 3
"$Q" status | grep -q '^cores: 5 of 10' && [ ! -s "$T/more" ] && ok "once it uses 5 cores it counts for 5, and the next job waits" || fail "heavy run counted wrong"
kill "$heavy"
n=0; until cost pictures | grep -q measured || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done
[ "$(cost pictures)" = "5|measured in 1 run" ] && ok "and its next run counts for 5 from the start" || fail "after the heavy run"
soon more 10 && kill "$job"
before=$(cost pictures)
run pictures sleep 1; sleep 2
[ "$(cost pictures)" = "$before" ] && ok "another short run doesn't make it small again" || fail "small again"

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "short: all passed"
