#!/bin/sh
# Tests for stopping, holding and placing jobs, in a folder of its own, never the
# real queue. test.sh runs these too.
#
#   sh test-controls.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID CLAUDECODE 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-controls.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*: $("$Q" status)" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }
mkdir -p "$T/shop"
export COREQUEUE_TEST_CPU_GAP=0 COREQUEUE_CONFIG="$T/config" COREQUEUE_TEST_CORES=10
printf 'job_max=10\nmeasure=0\nnice=0\nload_limit=0\nnotify=0\n' >"$T/config"
echo 'cost shop / small = 1' >>"$T/config"
for job in long one two three four; do echo "cost shop / $job = 9" >>"$T/config"; done

# Starts a job; what it says goes to <job>.err, its exit status to <job>.status.
start() {
  sleep 300 & job=$!
  : >"$T/$1"; rm -f "$T/$1.status"
  { r=0; "$Q" take "$1" --pid "$job" --dir "$T/shop" >"$T/$1" 2>"$T/$1.err" || r=$?; echo "$r" >"$T/$1.status"; } & pids="$pids $job $!"
}
until_() { n=0; until "$@"; do [ "$n" -lt 60 ] || return 1; sleep 0.25; n=$((n + 1)); done; }
started() { [ -s "$T/$1" ]; }
soon() { until_ started "$1"; }
line() { "$Q" status | sed -n 's/^waiting: [0-9]*:* *//p' | sed 's/shop (\([a-z]*\))/\1/g'; }
is() { [ "$(line)" = "$1" ] && ok "$2" || fail "$2, not: $1"; }
no() { ! "$@" 2>/dev/null; }

# --- Stopping a running job: beside the rest, in a queue of its own.
(
  export COREQUEUE_DIR="$T/r"
  # A job with a child, and one below that which doesn't listen to TERM.
  cat >"$T/work" <<'J'
#!/bin/sh
dev=$1; what=$2; dir=$3; out=$4
"$dev" take "$what" --pid $$ --dir "$dir" >/dev/null || exit $?
sh -c 'trap "" TERM; echo $$ >"$1"; n=0; while [ $n -lt 60 ]; do sleep 1; n=$((n + 1)); done' sh "$out.child" &
echo began >>"$out"
n=0; while [ $n -lt 60 ]; do sleep 1; n=$((n + 1)); done
J
  chmod +x "$T/work"
  run() { "$T/work" "$Q" "$1" "$T/shop" "$T/$1.out" 2>>"$T/$1.err"; }
  (run "unit tests" || echo $? >"$T/unit.status") & pids="$pids $!"
  until_ test -e "$T/unit tests.out.child" || fail "the job never began"
  child=$(cat "$T/unit tests.out.child")
  no env CLAUDECODE=1 "$Q" stop "shop (unit tests)" && kill -0 "$child" && ok "a Claude session can't stop a job" || fail "stopped by a session"
  "$Q" stop "shop (unit tests)" && ok "a running job stops" || fail "stop"
  until_ test -e "$T/unit.status" && [ "$(cat "$T/unit.status")" = 143 ] && ok "its command ends as one that was stopped" || fail "status $(cat "$T/unit.status")"
  no kill -0 "$child" && ok "so does a process below it that didn't listen" || { fail "the child still runs"; kill -9 "$child"; }
  grep -q "the person at this computer stopped this job" "$T/unit tests.err" && ok "its session can read why" || fail "said: $(cat "$T/unit tests.err")"
  [ "$(cut -f 8 "$COREQUEUE_DIR/done.tsv")" = stopped ] && [ -n "$(cut -f 13 "$COREQUEUE_DIR/done.tsv")" ] && ok "the list says who stopped it" || fail "done: $(cat "$COREQUEUE_DIR/done.tsv")"
  r=0; run "unit tests" || r=$?
  [ "$r" = 130 ] && [ "$(grep -c "ask them first" "$T/unit tests.err")" = 2 ] && ok "it can't start again" || fail "started again: $r"
  r=0; CLAUDE_CODE_HOST_SESSION_ID=local_2 "$Q" run "unit tests" --dir "$T/shop" -- true 2>/dev/null || r=$?
  [ "$r" = 0 ] && ok "another session's can" || fail "another session: $r"
  "$Q" run "browser tests" --dir "$T/shop" -- true 2>/dev/null && ok "and so can another job" || fail "another job"
  no env CLAUDECODE=1 "$Q" allow "shop (unit tests)" && ok "a session can't allow it" || fail "allowed by a session"
  "$Q" allow "shop (unit tests)" && "$Q" run "unit tests" --dir "$T/shop" -- true 2>/dev/null && ok "until the person allows it" || fail "allow"
  # One that shouldn't end halfway.
  (run "release" || :) & pids="$pids $!"
  until_ test -e "$T/release.out.child" || fail "the release never began"
  no "$Q" stop "shop (release)" && kill -0 "$(cat "$T/release.out.child")" && ok "a release can't be stopped" || fail "stopped a release"
  kill -9 "$(cat "$T/release.out.child")"; pkill -f "$T/work" || :
  [ -z "$(find "$COREQUEUE_DIR" -name '.stop-*')" ] && ok "no notes are left there" || fail "notes left"
  exit "$failures"
) >"$T/running.out" 2>&1 & running=$!

# --- Waiting jobs.
export COREQUEUE_DIR="$T/q"
start long; long=$job; soon long || fail "long"
for name in one two three four; do start "$name"; until_ sh -c '"$1" status | grep -q "waiting: .*($2)"' sh "$Q" "$name"; sleep 0.1; done
is "one, two, three, four" "first come first served"
"$Q" before "shop (four)" "shop (two)" && is "one, four, two, three" "a job goes before another"
"$Q" before "shop (three)" "shop (one)" && is "three, one, four, two" "also to the front"
"$Q" last "shop (one)" && is "three, four, two, one" "or to the end"
"$Q" before "shop (two)" "shop (four)" && "$Q" before "shop (one)" "shop (four)" && is "three, two, one, four" "and between two that moved"
"$Q" back "shop (two)" && "$Q" back "shop (four)" && is "three, one, two, four" "one can go back to the place it had"
no "$Q" before "shop (two)" "shop (two)" && no "$Q" before "shop (two)" "shop (long)" && ok "not before itself or a running job" || fail "odd places"

"$Q" hold "shop (one)" && is "three, two, four, one" "a job on hold lets all others go first"
"$Q" status | grep -qx "on hold: shop (one)" && ok "the status says so" || fail "status"
grep -qx "on hold, others go first" "$T/q/queue/".why-99999* && ok "and the menu" || fail "why"
start small; soon small && ok "a new job goes ahead of it too" || fail "small"
"$Q" resume "shop (one)" && is "three, one, two, four" "then it gets its place back"

"$Q" stop "shop (three)" && is "one, two, four" "a waiting job leaves the line"
until_ test -e "$T/three.status" && [ "$(cat "$T/three.status")" = 130 ] && ! started three && ok "without starting" || fail "three: $(cat "$T/three.status")"
grep -q "ask them first" "$T/three.err" && ok "and says why" || fail "three said: $(cat "$T/three.err")"
start three; until_ test -e "$T/three.status" || fail "three waits again"
[ "$(cat "$T/three.status")" = 130 ] && ok "it can't join again" || fail "three joined again"
"$Q" stop "shop (four)" && "$Q" stop "shop (two)" && "$Q" hold "shop (one)" || fail "stop, hold"
kill "$long"; sleep 4
started one && fail "a job on hold started" || ok "on hold it doesn't start, also when nothing else runs"
"$Q" resume "shop (one)" && soon one && ok "until it may" || fail "resume"
[ -z "$(find "$T/q/queue" -name '.move-*' -o -name '.new-*')" ] && ok "no notes are left" || fail "notes left"

wait "$running" || failures=$((failures + 1))
grep -E '^(ok|FAIL)' "$T/running.out" || cat "$T/running.out"
if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "controls: all passed"
