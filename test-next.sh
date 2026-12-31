#!/bin/sh
# Tests for moving a waiting job, in a folder of its own, never the real queue.
# test.sh runs these too. With COREQUEUE_OLD naming an older copy of corequeue,
# the jobs that stay behind use that one: they have to let a moved job go first.
#
#   sh test-next.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
OLD=${COREQUEUE_OLD:-$Q}
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-next.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*: $("$Q" status)" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }
mkdir -p "$T/shop"
export COREQUEUE_CONFIG="$T/config" COREQUEUE_DIR="$T/q" COREQUEUE_TEST_CORES=10
printf 'job_max=10\nmeasure=0\nnice=0\nload_limit=0\nnotify=0\ncost shop / long = 9\ncost shop / small = 1\n' >"$T/config"
for job in one two three; do echo "cost shop / $job = 8" >>"$T/config"; done

# Starts a job with corequeue $1, called $2; its process in $job.
start() {
  sleep 300 & job=$!
  : >"$T/$2"
  "$1" take "$2" --pid "$job" --dir "$T/shop" >"$T/$2" 2>/dev/null & pids="$pids $job $!"
}
started() { [ -s "$T/$1" ]; }
soon() { n=0; until started "$1"; do [ "$n" -lt 40 ] || return 1; sleep 0.5; n=$((n + 1)); done; }
line() { "$Q" status | sed -n 's/^waiting: [0-9]*:* *//p' | sed 's/shop (\([a-z]*\))/\1/g'; }
is() { [ "$(line)" = "$1" ] && ok "$2" || fail "$2, not: $1"; }

start "$Q" long; long=$job; soon long
start "$OLD" one; sleep 1
start "$Q" two; sleep 1
start "$Q" three; three=$job; sleep 1
is "one, two, three" "first come first served"
"$Q" next "shop (three)" && is "three, one, two" "a job moves to the top"
"$Q" next "shop (two)" && is "two, three, one" "the one moved last is first"
"$Q" next "shop (two)" && is "two, three, one" "moving it again changes nothing"
"$Q" back "shop (two)" && is "three, one, two" "one goes back to its place"
grep -qx "needs 8 cores, 1 free" "$T/q/queue/".why-0* && ok "it says what it waits for" || fail "why"

# One core is free: a small job would take it.
start "$OLD" small; sleep 4
started small && fail "a small job went ahead of the one that was moved" || ok "nothing goes ahead of it"
"$Q" back "shop (three)" && soon small && ok "put back, a small job may go ahead again" || fail "small never started"

"$Q" next "shop (three)"
kill -0 "$long" && [ "$("$Q" list | grep -c '(long)')" = 1 ] && ok "the running job goes on" || fail "the running job"
"$Q" next "shop (long)" 2>/dev/null && fail "moved a running job" || ok "a running job can't move"
kill "$long"
soon three && ok "it starts when there is room" || fail "three never started"
sleep 3
started one || started two && fail "another one started too" || ok "and only that one"
is "one, two" "the others keep their order"
kill "$three"
soon one && ok "then the next in line" || fail "one never started"
[ -z "$(find "$T/q/queue" -name '.move-*' -o -name '.new-*')" ] && ok "no notes are left" || fail "notes left"

# A job that waited since before the update can't be asked.
sed 's/ since=[0-9.]*//' "$T/q/queue/"[0-9]* >"$T/ticket" && cat "$T/ticket" >"$(echo "$T/q/queue/"[0-9]*)"
"$Q" next "shop (two)" 2>&1 | grep -q "before corequeue was updated" && ok "one from an older copy says it can't move" || fail "older copy"

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "next: all passed"
