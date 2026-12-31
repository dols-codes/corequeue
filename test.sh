#!/bin/sh
# Tests for corequeue, in folders of their own: never the real queue. Synthetic
# CPU and load figures, no real notification. About a minute, as it waits real
# seconds.
#
#   sh test.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
export COREQUEUE_CONFIG=/dev/null COREQUEUE_NICE=0
unset COREQUEUE COREQUEUE_HELD CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-test.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }

# The core budget, the menu, running alone, short jobs, the fast lane, moving a waiting job, stopping and holding, the history and installing have their own tests, run at the same time.
sh "$ROOT/test-budget.sh" >"$T/budget.out" 2>&1 & budget_tests=$!
sh "$ROOT/test-menu.sh" >"$T/menu.out" 2>&1 & menu_tests=$!
sh "$ROOT/test-alone.sh" >"$T/alone.out" 2>&1 & alone_tests=$!
sh "$ROOT/test-short.sh" >"$T/short.out" 2>&1 & short_tests=$!
sh "$ROOT/test-history.sh" >"$T/history.out" 2>&1 & history_tests=$!
sh "$ROOT/test-next.sh" >"$T/next.out" 2>&1 & next_tests=$!
sh "$ROOT/test-fast.sh" >"$T/fast.out" 2>&1 & fast_tests=$!
sh "$ROOT/test-controls.sh" >"$T/controls.out" 2>&1 & controls_tests=$!
sh "$ROOT/test-install.sh" >"$T/install.out" 2>&1 & install_tests=$!

# Common: no real notifications, no sampling pauses.
# The idle-CPU admission is off except in its own tests below.
export COREQUEUE_ADMIT_IDLE=0 COREQUEUE_TEST_CORES=10
export COREQUEUE_NOTIFY=1 COREQUEUE_TEST_CPU_GAP=0 COREQUEUE_LOAD_LIMIT=12 COREQUEUE_TEST_NOTIFY="$T/notify.sh"
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >>"%s/notified.txt"\n' "$T" >"$T/notify.sh"
chmod +x "$T/notify.sh"

# The status text for the ps samples in $1 (a file) at load $2.
status() {
  COREQUEUE_TEST_PS=$1 COREQUEUE_TEST_LOAD=$2 COREQUEUE_DIR="$T/slots" COREQUEUE_SLOTS=3 "$Q" status
}
names_app() { printf '%s\n' "$1" | grep -q '^warning: Builds are waiting'; }

mkdir -p "$T/slots"

# A browser at 80%, our jobs at 20%: under one core, never named.
printf '80.0 /Applications/Foo.app/Contents/MacOS/Foo\n20.0 /x/target/debug/cargo\n' >"$T/a.ps"
out=$(status "$T/a.ps" 20)
if names_app "$out"; then fail "an app at 80% was named: $out"; else ok "an app under 100% is not named"; fi

# 150% but our own jobs use more: not named.
printf '150.0 /Applications/Foo.app/Contents/MacOS/Foo\n300.0 /x/target/debug/rustc\n' >"$T/b.ps"
out=$(status "$T/b.ps" 20)
if names_app "$out"; then fail "an app at 150% beside 300% of our jobs was named: $out"; else ok "an app below our own jobs is not named"; fi

# 150% and our jobs at 20%: named.
printf '150.0 /Applications/Foo.app/Contents/MacOS/Foo\n20.0 /x/target/debug/rustc\n' >"$T/c.ps"
out=$(status "$T/c.ps" 20)
if names_app "$out" && printf '%s\n' "$out" | grep -q 'Foo is using 150%'; then ok "a full core and more than our jobs is named"; else fail "a 150% app was not named: $out"; fi

# 250% even beside heavier dev jobs: named (the two-core rule).
printf '250.0 /Applications/Foo.app/Contents/MacOS/Foo\n600.0 /x/target/debug/rustc\n' >"$T/d.ps"
out=$(status "$T/d.ps" 20)
if names_app "$out"; then ok "an app at 250% is named whatever our jobs use"; else fail "a 250% app was not named: $out"; fi

# One spike in three samples averages under a core: not named.
{ printf '270.0 /Applications/Foo.app/Contents/MacOS/Foo\n--\n'; printf '0.0 /Applications/Foo.app/Contents/MacOS/Foo\n--\n'; printf '0.0 /Applications/Foo.app/Contents/MacOS/Foo\n'; } >"$T/e.ps"
out=$(status "$T/e.ps" 20)
if names_app "$out"; then fail "a one-sample spike was named: $out"; else ok "a short spike is averaged away"; fi

# Steady 300% for every sample: named.
printf '300.0 /Applications/Foo.app/Contents/MacOS/Foo\n--\n300.0 /Applications/Foo.app/Contents/MacOS/Foo\n--\n300.0 /Applications/Foo.app/Contents/MacOS/Foo\n' >"$T/f.ps"
out=$(status "$T/f.ps" 20)
if names_app "$out"; then ok "a steady hog is named"; else fail "a steady 300% hog was not named: $out"; fi

# --- waiting jobs --------------------------------------------------------

sleep 300 &
holder_job=$!
pids="$pids $holder_job"
COREQUEUE_DIR="$T/slots" COREQUEUE_SLOTS=2 "$Q" take holder --pid "$holder_job" --dir "$T" >/dev/null

# Starts a waiter behind the held slot; prints its pid. Output in $T/wait.out.
start_waiter() {
  sleep 300 &
  job=$!
  pids="$pids $job"
  COREQUEUE_DIR="$T/slots" COREQUEUE_SLOTS=2 "$Q" take waiter --pid "$job" --dir "$T" >"$T/wait.out" 2>"$T/wait.err" &
  waiter=$!
  pids="$pids $waiter"
}
stop_waiter() { kill "$waiter" "$job" 2>/dev/null || :; wait "$waiter" 2>/dev/null || :; }

# (Two slots, one held: the waiter reaches the load wait.)
# A real hog, but the wait is short (under the default 60 s): no notification.
rm -f "$T/notified.txt" "$T/slots/notified"
printf '300.0 /Applications/Foo.app/Contents/MacOS/Foo\n20.0 /x/target/debug/rustc\n' >"$T/hog.ps"
export COREQUEUE_TEST_PS="$T/hog.ps" COREQUEUE_TEST_LOAD=30
COREQUEUE_NOTIFY_AFTER=60 start_waiter
sleep 5
stop_waiter
if [ -f "$T/notified.txt" ]; then fail "notified after a 5 s wait: $(cat "$T/notified.txt")"; else ok "no notification for a short wait"; fi
grep -q 'Foo is using' "$T/wait.err" && ok "the job's own output still says who is busy" || fail "no hog line in the job's output: $(cat "$T/wait.err")"

# The same hog after the wait passes the threshold: one notification, with the wait.
rm -f "$T/notified.txt" "$T/slots/notified"
COREQUEUE_NOTIFY_AFTER=3 start_waiter
sleep 8
stop_waiter
if [ -f "$T/notified.txt" ] && grep -q '^Builds have waited .*Foo is using 300% CPU' "$T/notified.txt" && [ "$(wc -l <"$T/notified.txt" | tr -d ' ')" = 1 ]; then
  ok "a real hog is notified once the wait is long enough, with how long"
else
  fail "expected one notification naming Foo and the wait; got: $(cat "$T/notified.txt" 2>/dev/null || echo none)"
fi

# Only our own jobs busy: no app named, and the output says it is waiting for our jobs.
rm -f "$T/notified.txt" "$T/slots/notified"
printf '20.0 /Applications/Foo.app/Contents/MacOS/Foo\n700.0 /x/target/debug/rustc\n' >"$T/own.ps"
COREQUEUE_TEST_PS="$T/own.ps" COREQUEUE_NOTIFY_AFTER=1 start_waiter
sleep 6
stop_waiter
if [ -f "$T/notified.txt" ]; then fail "notified though only our own jobs were busy: $(cat "$T/notified.txt")"; else ok "no notification when the load is our own jobs"; fi
if grep -q 'waiting for 1 other dev job' "$T/wait.err"; then ok "the output says it is waiting for our own jobs"; else fail "no own-jobs wording: $(cat "$T/wait.err")"; fi

# --- the admit gap ---------------------------------------------------------

# Two slots, one held, a job admitted a moment ago: the gap (20 s) applies when
# the load is near the limit, and not when it is well under it.
rm -rf "$T/slots2"
mkdir -p "$T/slots2"
sleep 300 &
j1=$!
pids="$pids $j1"
COREQUEUE_TEST_LOAD=1 COREQUEUE_DIR="$T/slots2" COREQUEUE_SLOTS=2 "$Q" take first --pid "$j1" --dir "$T" >/dev/null
sleep 300 &
j2=$!
pids="$pids $j2"
start=$(date +%s)
COREQUEUE_TEST_LOAD=1 COREQUEUE_ADMIT_GAP=20 COREQUEUE_DIR="$T/slots2" COREQUEUE_SLOTS=2 "$Q" take second --pid "$j2" --dir "$T" >/dev/null 2>&1
took=$(($(date +%s) - start))
if [ "$took" -lt 5 ]; then ok "no admit gap on an idle computer ($took s)"; else fail "the admit gap applied at load 1 ($took s)"; fi

# Load 10 of 12 (not under half): the second job waits out the gap, so a third
# started now is still waiting after 3 seconds.
rm -rf "$T/slots3"
mkdir -p "$T/slots3"
sleep 300 &
k1=$!
pids="$pids $k1"
COREQUEUE_TEST_LOAD=1 COREQUEUE_DIR="$T/slots3" COREQUEUE_SLOTS=3 "$Q" take first --pid "$k1" --dir "$T" >/dev/null
sleep 300 &
k2=$!
pids="$pids $k2"
COREQUEUE_TEST_LOAD=10 COREQUEUE_ADMIT_GAP=20 COREQUEUE_DIR="$T/slots3" COREQUEUE_SLOTS=3 "$Q" take second --pid "$k2" --dir "$T" >"$T/gap.out" 2>"$T/gap.err" &
gp=$!
pids="$pids $gp"
sleep 3
if kill -0 "$gp" 2>/dev/null; then ok "the admit gap still applies near the load limit"; else fail "a job was admitted inside the gap at load 10"; fi
kill "$gp" 2>/dev/null || :

# --- starting on measured idle CPU, over the load limit -----------------------

# Fresh slots dir: two slots, one held by a job. Ps samples in $1 (a file).
idle_setup() {
  rm -rf "$T/slotsi"
  mkdir -p "$T/slotsi"
  sleep 300 &
  hold=$!
  pids="$pids $hold"
  COREQUEUE_TEST_LOAD=1 COREQUEUE_DIR="$T/slotsi" COREQUEUE_SLOTS="${1:-2}" "$Q" take holder --pid "$hold" --dir "$T" >/dev/null
  rm -f "$T/slotsi/admitted"
}
# Seconds until a job is admitted under load 30 (limit 12), up to $2; "none" when not.
admit_time() {
  sleep 60 >/dev/null 2>&1 &
  jobp=$!
  pids="$pids $jobp"
  st=$(date +%s)
  COREQUEUE_TEST_PS=$1 COREQUEUE_TEST_LOAD=30 COREQUEUE_ADMIT_GAP=20 COREQUEUE_LOAD_WAIT_MAX=${3:-600} COREQUEUE_DIR="$T/slotsi" COREQUEUE_SLOTS="${4:-2}" "$Q" take tester --pid "$jobp" --dir "$T" >/dev/null 2>"$T/idle.err" &
  tp=$!
  pids="$pids $tp"
  n=0
  while kill -0 "$tp" 2>/dev/null && [ "$n" -lt "$2" ]; do sleep 1; n=$((n + 1)); done
  if kill -0 "$tp" 2>/dev/null; then kill "$tp" "$jobp" 2>/dev/null || :; echo none; else echo $(($(date +%s) - st)); fi
}
export COREQUEUE_ADMIT_IDLE=40

# 300% of 1,000%: 70% idle. Load 30 is over the limit, but the CPU has room.
printf '300.0 /Applications/Foo.app/Contents/MacOS/Foo\n' >"$T/idle70.ps"
idle_setup
r=$(admit_time "$T/idle70.ps" 8)
if [ "$r" != none ] && [ "$r" -lt 8 ]; then ok "over the load limit but 70% idle: started ($r s)"; else fail "not started on an idle CPU"; fi
grep -q 'CPU is 70% idle: starting' "$T/idle.err" && ok "it says why it started" || fail "no reason printed: $(cat "$T/idle.err")"

# 700% of 1,000%: 30% idle, under the 40% threshold: still waits.
printf '700.0 /Applications/Foo.app/Contents/MacOS/Foo\n' >"$T/idle30.ps"
idle_setup
r=$(admit_time "$T/idle30.ps" 6)
[ "$r" = none ] && ok "over the load limit and 30% idle: still waits" || fail "started at 30% idle ($r s)"

# Turned off (0): an idle CPU does not matter.
idle_setup
r=$(COREQUEUE_ADMIT_IDLE=0 admit_time "$T/idle70.ps" 6)
[ "$r" = none ] && ok "COREQUEUE_ADMIT_IDLE=0 keeps the old rule" || fail "started with the rule off ($r s)"

# The cap still ends the wait on a busy computer.
idle_setup
r=$(admit_time "$T/idle30.ps" 12 3)
if [ "$r" != none ] && [ "$r" -ge 3 ] && [ "$r" -lt 10 ]; then ok "the longest wait still ends it ($r s)"; else fail "cap: $r"; fi

# The slot count still holds: all slots taken, an idle CPU does not matter.
idle_setup 1
r=$(admit_time "$T/idle70.ps" 6 600 1)
[ "$r" = none ] && ok "no free slot: an idle CPU does not start it" || fail "started with no free slot ($r s)"

# The admit gap still follows a start: a job started a moment ago holds the next back.
idle_setup
touch "$T/slotsi/admitted"
r=$(admit_time "$T/idle70.ps" 4)
[ "$r" = none ] && ok "the admit gap still applies after a start" || fail "gap skipped ($r s)"

# What a job started is never named, whatever it is called: a job in Python here.
mkdir -p "$T/slotsp"
sleep 60 & own=$!; pids="$pids $own"
COREQUEUE_LOAD_LIMIT=0 COREQUEUE_DIR="$T/slotsp" COREQUEUE_SLOTS=2 "$Q" take "pictures" --pid "$own" --dir "$T" >/dev/null
printf '%s 1 0.0 /opt/Python\n900001 %s 1.0 /opt/Python\n900002 900001 480.0 /opt/Python\n' "$own" "$own" >"$T/child.ps"
own_status() { COREQUEUE_TEST_PS=$1 COREQUEUE_TEST_LOAD=20 COREQUEUE_DIR="$T/slotsp" COREQUEUE_SLOTS=2 "$Q" status; }
out=$(own_status "$T/child.ps")
if names_app "$out"; then fail "a running job's own program was named: $out"; else ok "what a running job started is not named"; fi
printf '%s 1 0.0 /opt/Python\n900003 1 480.0 /opt/Python\n' "$own" >"$T/child.ps"
out=$(own_status "$T/child.ps")
if names_app "$out"; then ok "the same program outside the jobs is"; else fail "a program outside the jobs was not named: $out"; fi

# A finished job is listed in done.tsv: start, end, seconds waited, label.
mkdir -p "$T/slotsd"
sleep 1 & job=$!
COREQUEUE_LOAD_LIMIT=0 COREQUEUE_DIR="$T/slotsd" COREQUEUE_SLOTS=1 "$Q" take "tree (test)" --pid "$job" --dir "$T" >/dev/null
wait "$job" || :
n=0; until [ -s "$T/slotsd/done.tsv" ] || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done
if grep -Eq '^[0-9]+	[0-9]+	[0-9]+	[^ ]+ \(tree \(test\)\)	/.*$' "$T/slotsd/done.tsv"; then ok "a finished job is listed"; else fail "done.tsv lacks the finished job"; fi

# The idle CPU, for sizing a job (corequeue idle): 300% of 1000% busy is 70% idle.
printf '300.0 /Applications/Foo.app/Contents/MacOS/Foo\n' >"$T/idle-cmd.ps"
r=$(COREQUEUE_TEST_PS="$T/idle-cmd.ps" COREQUEUE_DIR="$T/slots" COREQUEUE_SLOTS=1 "$Q" idle)
[ "$r" = 70 ] && ok "idle prints the idle CPU in percent" || fail "idle printed '$r', not 70"


# What `take` prints: how long it waited and the job's share of the cores.
export COREQUEUE_DIR="$T/slotsg" COREQUEUE_SLOTS=2 COREQUEUE_LOAD_LIMIT=0
sleep 300 & g1=$!; pids="$pids $g1"
sleep 300 & g2=$!; pids="$pids $g2"
[ "$("$Q" take one --pid "$g1" | tr '\n' ' ')" = "waited=0 cores=6 " ] && ok "alone: most of the cores" || fail "grant alone"
[ "$(COREQUEUE_BUDGET=0 "$Q" take two --pid "$g2" | grep cores)" = "cores=5" ] && ok "without a budget, beside one other: half the cores" || fail "grant beside another"
[ "$("$Q" count)" = 2 ] && ok "count" || fail "count: $("$Q" count)"
"$Q" list | grep -q "(one)	$ROOT\$" && ok "list names the job and its folder" || fail "list: $("$Q" list)"

# Both slots are taken, but a job inside one, or with the queue off, goes ahead.
COREQUEUE_HELD=1 "$Q" take inner --pid $$ >/dev/null && ok "a job inside a slot takes no second one" || fail "held"
COREQUEUE=0 "$Q" take off --pid $$ >/dev/null && ok "COREQUEUE=0 skips the queue" || fail "off"
[ "$("$Q" count)" = 2 ] && ok "neither took a slot" || fail "count after: $("$Q" count)"
kill "$g1" "$g2"; sleep 2

# `run` holds a slot for exactly as long as the command, and passes on its status.
r=0; out=$("$Q" run build -- sh -c '"$0" count; echo "$COREQUEUE_HELD"; exit 7' "$Q") || r=$?
[ "$r" = 7 ] && [ "$(echo $out)" = "1 1" ] && ok "run: one slot, and the command's own status" || fail "run: $r $out"
sleep 2
[ "$("$Q" count)" = 0 ] && ok "run frees its slot" || fail "run kept its slot"

# `lock` lets one job in at a time, also with the queue off or inside a slot,
# and ends when any of its pids does.
sleep 300 & l1=$!; pids="$pids $l1"
sleep 300 & l2=$!; pids="$pids $l2"
"$Q" lock shared first --pid "$$,$l1" >/dev/null
COREQUEUE=0 COREQUEUE_HELD=1 "$Q" lock shared second --pid "$l2" >"$T/lock.out" 2>/dev/null & lp=$!; pids="$pids $lp"
sleep 3
[ ! -s "$T/lock.out" ] && ok "a lock holds the second job back" || fail "two jobs in one lock"
[ "$("$Q" count)" = 0 ] && ok "a lock takes no slot" || fail "a lock took a slot"
kill "$l1"
wait "$lp" && ok "then lets it in" || fail "the lock never opened"

[ "$("$Q" --version)" = "corequeue $(sed -n "s/^my \$version = '\(.*\)';$/\1/p" "$Q")" ] && ok "says its version" || fail "version: $("$Q" --version)"
"$Q" --help | grep -q '^  run <what>' && ok "and explains its commands" || fail "help: $("$Q" --help)"

# Mistakes are errors, not silent waits.
for bad in "take" "take x" "lock ../x y --pid 1" "take x --pid me" "take x --nope" "run x" "next" "next nobody" "back 1.5-1"; do
  # shellcheck disable=SC2086 # split on purpose
  if "$Q" $bad >/dev/null 2>&1; then fail "accepted: $bad"; else ok "refused: $bad"; fi
done

# The settings window, on a Mac.
if [ "$(uname -s)" = Darwin ] && command -v swiftc >/dev/null; then
  mkdir -p "$T/app"
  cp "$ROOT/test-settings.swift" "$T/app/main.swift"
  printf '# mine\ndir=%s\nbudget=6\ncost shop / check = 2\n' "$T/app/q" >"$T/app/test.config"
  mkdir -p "$T/app/q"
  printf 'blog / build\t3 3 3 3\nblog / trial\t1\nshop / test\t2 2 2 2 2 2\nshop / unit\t2 2 2\nzoo / once\t1\n' >"$T/app/q/costs.tsv"
  swiftc -swift-version 5 "$T/app/main.swift" "$ROOT/SettingsWindow.swift" -o "$T/app/test"
  env -u COREQUEUE_DIR -u COREQUEUE_SLOTS -u COREQUEUE_LOAD_LIMIT -u COREQUEUE_NOTIFY -u COREQUEUE_NICE -u COREQUEUE_ADMIT_IDLE \
    COREQUEUE_BIN="$Q" COREQUEUE_CONFIG="$T/app/test.config" "$T/app/test" || failures=$((failures + 1))
fi

wait "$budget_tests" || failures=$((failures + 1))
cat "$T/budget.out"
wait "$menu_tests" || failures=$((failures + 1))
cat "$T/menu.out"
wait "$alone_tests" || failures=$((failures + 1))
cat "$T/alone.out"
wait "$short_tests" || failures=$((failures + 1))
cat "$T/short.out"
wait "$history_tests" || failures=$((failures + 1))
cat "$T/history.out"
wait "$next_tests" || failures=$((failures + 1))
cat "$T/next.out"
wait "$fast_tests" || failures=$((failures + 1))
cat "$T/fast.out"
wait "$controls_tests" || failures=$((failures + 1))
cat "$T/controls.out"
wait "$install_tests" || failures=$((failures + 1))
cat "$T/install.out"

if [ "$failures" -gt 0 ]; then
  echo "$failures failed" >&2
  exit 1
fi
echo "all passed"
