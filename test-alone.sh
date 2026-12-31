#!/bin/sh
# Tests for jobs that run alone, in folders of their own, never the real queue.
# test.sh runs these too. With COREQUEUE_OLD naming an older copy of corequeue,
# also that jobs it queued keep out of the way.
#
#   sh test-alone.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-alone.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/shop"
export COREQUEUE_TEST_CORES=10 COREQUEUE_LOAD_LIMIT=0 COREQUEUE_NOTIFY=0 COREQUEUE_NICE=0 COREQUEUE_MEASURE=0

# One queue: a small job runs, the one that wants to run alone waits for it, and
# another small one comes after. $1 names the case, $2 is the copy of corequeue
# the small jobs use, $3 is the budget, the rest goes to the one that runs alone.
order() {
  name=$1 small=$2 budget=$3
  shift 3
  D=$T/$name
  mkdir -p "$D"
  export COREQUEUE_DIR="$D/q" COREQUEUE_CONFIG="$D/config"
  printf 'cost shop / lint = 1\nbudget=%s\n' "$budget" >"$D/config"
  pids=
  trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done' EXIT
  fail() { echo "FAIL: $name: $1: $("$Q" status)"; }
  ok() { echo "ok: $name: $1"; }
  # Starts a job with corequeue $1, answer in $2; its process in $job.
  start() {
    with=$1 out=$D/$2
    shift 2
    sleep 300 & job=$!
    pids="$pids $job"
    : >"$out"
    "$with" take "$@" --pid "$job" --dir "$T/shop" >"$out" 2>"$out.err" & pids="$pids $!"
  }
  soon() { n=0; until [ -s "$D/$1" ]; do [ "$n" -lt 30 ] || return 1; sleep 0.5; n=$((n + 1)); done; }
  if [ $# = 0 ]; then "$Q" set "alone shop / load test" 1; fi
  start "$small" first lint; first=$job; soon first
  start "$Q" quiet "load test" "$@"; quiet=$job
  sleep 2
  start "$small" next lint
  sleep 4
  [ ! -s "$D/quiet" ] && [ ! -s "$D/next" ] && ok "it waits, and a small job stays behind it" || fail "started beside a running job"
  "$Q" status | grep -q '^alone: shop (load test) waits to run alone$' && ok "status says so" || fail "status"
  grep -q '^runs alone, after the job running now$' "$D/q/queue/".why-* && ok "and why" || fail "why"
  kill "$first"
  soon quiet && sleep 4 && [ ! -s "$D/next" ] && ok "then nothing starts beside it" || fail "not alone"
  "$Q" status | grep -q '^alone: shop (load test) runs alone' && ok "status says that too" || fail "status"
  kill "$quiet"
  soon next && ok "the next one starts after it" || fail "the next one never started"
}
(order flag "$Q" 10 --alone) >"$T/1.out" 2>&1 &
(order setting "$Q" 0) >"$T/2.out" 2>&1 &
[ -z "${COREQUEUE_OLD:-}" ] || (order older-copy "$COREQUEUE_OLD" 10 --alone) >"$T/3.out" 2>&1 &
wait
{
  cat "$T"/[123].out
  COREQUEUE_CONFIG=/dev/null COREQUEUE_DIR="$T/held" COREQUEUE_HELD=1 "$Q" take x --alone --pid $$ --dir "$T/shop" 2>&1 | grep -q "can't run alone" &&
    echo "ok: inside another job it says it can't" || echo "FAIL: held and alone"
} >"$T/all" 
grep -E '^(ok|FAIL)' "$T/all"
want=13; [ -z "${COREQUEUE_OLD:-}" ] || want=19
[ "$(grep -c '^ok' "$T/all")" = "$want" ] || { cat "$T/all" >&2; echo "failed" >&2; exit 1; }
echo "alone: all passed"
