#!/bin/sh
# Tests for the fast lane: a job known to be short starts right away, one at a
# time. In a folder of its own, never the real queue. test.sh runs these too.
#
#   sh test-fast.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-fast.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*: $("$Q" status)" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }
mkdir -p "$T/shop" "$T/q"
export COREQUEUE_CONFIG="$T/config" COREQUEUE_DIR="$T/q" COREQUEUE_TEST_CORES=10
printf 'job_max=10\nmeasure=0\nnice=0\nload_limit=0\nnotify=0\ncost shop / long = 9\ncost shop / big = 8\n' >"$T/config"

# Earlier runs of job $1, by how long each took and how it ended: "12 passed".
now=$(date +%s)
ran() {
  name=$1; shift
  echo "cost shop / $name = 3" >>"$T/config"
  for run in "$@"; do
    printf '%s\t%s\t0\tshop (%s)\t%s\t3\t6\t%s\tmain\tc\tshop\tshop: Cart\n' $((now - 5000)) $((now - 5000 + ${run% *})) "$name" "$T/shop" "${run#* }"
  done >>"$T/q/done.tsv"
}
p="15 passed"
ran quick "$p" "$p" "$p"
ran second "$p" "$p" "$p"
ran new "$p" "$p"
ran failing "$p" "$p" "5 failed" "5 stopped"
ran mixed "$p" "$p" "$p" "$p" "$p" "$p" "$p" "$p" "90 passed"
ran mostly "$p" "$p" "$p" "$p" "$p" "$p" "$p" "$p" "90 passed" "$p"
ran stuck "$p" "$p" "$p" "$p" "90 failed"
ran lately "90 passed" "90 passed" "$p" "$p" "$p" "$p" "$p" "$p" "$p" "$p" "$p" "$p"

# Starts a job for a process of its own.
start() {
  name=$1; shift; sleep 300 & job=$!
  echo "$job" >"$T/$name.pid"; : >"$T/$name"
  "$Q" take "$name" --pid "$job" --dir "$T/shop" "$@" >"$T/$name" 2>/dev/null & pids="$pids $job $!"
}
started() { [ -s "$T/$1" ]; }
soon() { n=0; until started "$1"; do [ "$n" -lt 40 ] || return 1; sleep 0.5; n=$((n + 1)); done; }
# Ends a job, running or waiting, and waits until its place is free.
end() {
  kill "$(cat "$T/$1.pid")"; n=0
  while "$Q" status | grep -q "($1)"; do [ "$n" -lt 40 ] || { fail "$1 didn't end"; return 0; }; sleep 0.5; n=$((n + 1)); done
}
# Whether job $1 takes the lane beside what runs now, within some seconds.
lane() { start "$1"; sleep 2; r=1; if started "$1"; then r=0; fi; end "$1"; return $r; }

# Which jobs are known to be short: beside the other tests, in a queue of its own.
mkdir "$T/r"; cp "$T/q/done.tsv" "$T/r/"; cp "$T/config" "$T/config-r"
(
  T=$T/r Q=$Q; export COREQUEUE_DIR="$T" COREQUEUE_CONFIG="$T/../config-r"; mkdir -p "$T/shop"
  trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done' EXIT
  start long; soon long || fail "long, for the rules"
  lane new && fail "a job with two runs took the lane" || ok "two earlier runs are too few"
  lane failing && fail "failed runs counted" || ok "short runs that failed or were stopped don't count"
  lane mixed && fail "1 long run of 9" || ok "one long run in fewer than ten is too many"
  lane stuck && fail "a long failed run" || ok "a long run counts when it failed too"
  lane mostly && ok "one long run in ten is allowed" || fail "mostly"
  lane lately && ok "only the last ten count" || fail "lately"
  "$Q" set fast 10; sleep 1
  lane quick && fail "fast=10" || ok "the limit can be changed"
  "$Q" set fast 0; sleep 1
  lane quick && fail "fast=0" || ok "0 turns it off"
  exit "$failures"
) >"$T/rules.out" 2>&1 & rules=$!

start long; soon long || fail "long"
start big; sleep 1
start quick
soon quick && ! started big && ok "a job known to be short starts beside a big one, ahead of the line" || fail "quick"
[ "$(sed -n 's/^cores=//p' "$T/quick")" = 3 ] && ok "with the cores it normally uses" || fail "quick's cores: $(cat "$T/quick")"
"$Q" status | grep -q '^cores: 12 of 10' && ok "and it counts for them" || fail "count"
start second; sleep 3
started second && fail "two at once" || ok "one at a time"
end quick
soon second && ok "the next one starts when it ends" || fail "second"
end second

"$Q" next "shop (big)"
lane quick && fail "ahead of the one that was put first" || ok "it never goes ahead of a job that was put first"
"$Q" back "shop (big)"
start measure --alone; sleep 1
lane quick && fail "ahead of one that waits to run alone" || ok "nor of one that waits to run alone"
end big; end long
soon measure || fail "measure"
lane quick && fail "beside one that runs alone" || ok "nor does it start beside one that runs alone"
end measure

# A busy computer holds back other jobs, and there is room for both.
echo 'cost shop / long = 2' >>"$T/config"
export COREQUEUE_LOAD_LIMIT=5 COREQUEUE_TEST_LOAD=50 COREQUEUE_ADMIT_IDLE=0
start long; soon long || fail "long, again"
start new; start quick
soon quick && ! started new && ok "a busy computer doesn't hold it back" || fail "load"

wait "$rules" || failures=$((failures + 1))
grep -E '^(ok|FAIL)' "$T/rules.out"
if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "fast: all passed"
