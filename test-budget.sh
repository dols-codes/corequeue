#!/bin/sh
# Tests for corequeue's core budget: what fits beside what, overtaking, the
# measured cores, and priority. In a folder of its own, never the real queue.
# test.sh runs these too.
#
#   sh test-budget.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-budget.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }

mkdir -p "$T/shop"
export COREQUEUE_CONFIG="$T/config" COREQUEUE_TEST_CORES=10 COREQUEUE_LOAD_LIMIT=0 COREQUEUE_NOTIFY=0
cat >"$COREQUEUE_CONFIG" <<'C'
# What the jobs in these tests use.
cost shop / check = 5
cost shop / browser tests = 4
cost shop / lint = 1
cost shop / huge = 30
measure=0
nice=0
C

# A fresh queue.
fresh() { export COREQUEUE_DIR="$T/q$1"; mkdir -p "$COREQUEUE_DIR"; }
# Starts job $1; its process in $job, its answer in $T/$2.
start() {
  sleep 300 & job=$!
  pids="$pids $job"
  : >"$T/$2"
  "$Q" take "$1" --pid "$job" --dir "$T/shop" >"$T/$2" 2>"$T/$2.err" & pids="$pids $!"
}
cores() { sed -n 's/^cores=//p' "$T/$1"; }
# Waits up to $2 seconds for the answer in $1.
soon() { n=0; until [ -s "$T/$1" ]; do [ "$n" -lt "$2" ] || return 1; sleep 0.5; n=$((n + 1)); done; }

# 5 + 4 fit in 10, 1 more fits, and then it is full.
fresh 1
start check a; soon a 10; check=$job
start "browser tests" b; soon b 10; browsers=$job
[ "$(cores a) $(cores b)" = "6 5" ] && ok "a job may use what the others leave, up to job_max" || fail "given: $(cores a) $(cores b)"
start lint c; soon c 10 && ok "a small job fits beside two others" || fail "no room for 1 of 10"
start lint d
sleep 3
[ ! -s "$T/d" ] && ok "a full budget holds the next job back" || fail "started over the budget"
grep -q 'this job uses about 1, and 10 of 10 are in use' "$T/d.err" && ok "it says what it waits for" || fail "message: $(cat "$T/d.err")"
"$Q" status | grep -q '^cores: 10 of 10 in use: shop (check) 5, ' && ok "status shows the cores" || fail "status: $("$Q" status)"
"$Q" list | grep -q "^shop (check)	$T/shop\$" || "$Q" list | grep -q "^shop (check)	.*/shop\$" && ok "list stays: name, tab, folder" || fail "list: $("$Q" list)"

# A big job waits its turn, and starts with half of what it uses.
start "browser tests" e
sleep 2.5
kill "$job" "$browsers"
soon d 10 && ok "a freed core goes to the first in line" || fail "the waiter never started"
start check f; soon f 10
[ "$(cores f)" = 3 ] && ok "the first in line starts with less, from half of what it uses" || fail "squeeze: $(cores f)"

# Overtaking: a small job passes one that can't start, but not for ever.
fresh 2
start check a; soon a 10
start check b; soon b 10; second=$job
[ "$(cores b)" = 5 ] || fail "second check: $(cores b)"
kill "$second"; sleep 2
start "browser tests" b2; soon b2 10
start "browser tests" c; sleep 2.5
start lint d
soon d 10 && [ ! -s "$T/c" ] && ok "a small job passes a big one that has no room" || fail "overtaking"
fresh 3
start check a; soon a 10; start "browser tests" b; soon b 10
export COREQUEUE_OVERTAKE=2
start "browser tests" c; sleep 3
start lint d; sleep 3
unset COREQUEUE_OVERTAKE
[ ! -s "$T/d" ] && ok "but not one that has waited long enough" || fail "overtook a job past its limit"

# More than the whole budget: alone it starts, and nothing beside it does.
fresh 4
start huge a; soon a 10 && ok "a job bigger than the budget still starts alone" || fail "huge never started"
start lint b; sleep 2.5
[ ! -s "$T/b" ] && ok "and has the budget to itself" || fail "started beside a job that fills the budget"

# Two at the same moment never share the last room.
fresh 5
start check a; soon a 10
start "browser tests" b; start "browser tests" c; sleep 4
[ "$("$Q" count)" = 2 ] && ok "two waiters never take the same room" || fail "count: $("$Q" count)"

# The settings.
[ "$(COREQUEUE_BUDGET=50% "$Q" config | sed -n 's/^budget=//p')" = 5 ] && ok "a percentage budget" || fail "percentage"
from() { COREQUEUE_BUDGET_COMMAND=$1 "$Q" config 2>/dev/null | sed -n 's/^budget=//p'; }
[ "$(from 'echo 7') $(from false) $(from 'echo no') $(from 'echo 99')" = "7 10 10 10" ] && ok "budget_command, and what happens when it fails" || fail "command: $(from 'echo 7') $(from false) $(from 'echo no') $(from 'echo 99')"
[ "$(COREQUEUE_BUDGET=3 from 'echo 7')" = 3 ] && ok "COREQUEUE_BUDGET wins from the command" || fail "environment"
[ "$(COREQUEUE_BUDGET=0 "$Q" config | sed -n 's/^slots=//p')" = 3 ] && ok "budget=0 counts slots only" || fail "budget=0"

# Changing them: one line, the rest as it was.
printf '# mine\nbudget_command=echo 3\nslots=2\ncost shop / check = 5' >"$T/set"
change() { COREQUEUE_CONFIG="$T/set" "$Q" "$@" 2>"$T/set.err"; }
change set budget 6.5; change set slots 4; change set "cost shop / check" 2; change set nice 5; change unset nice
[ "$(cat "$T/set")" = "$(printf '# mine\nslots=4\ncost shop / check=2\nbudget=6.5')" ] && ok "set and unset change one line" || fail "set: $(cat "$T/set")"
[ "$(change costs)" = "2	shop / check	set in the settings" ] && ok "a job's cores can be set" || fail "costs: $(change costs)"
for bad in "nice 30" "budget many" "slots 0" "nope 1" "notify 2"; do
  # shellcheck disable=SC2086 # split on purpose
  if change set $bad; then fail "accepted: set $bad"; else ok "refused: set $bad"; fi
done
change set "cost a
nice=1" 2 && fail "accepted a second line" || ok "refused: a name with a line break"

# A waiting job follows a change.
fresh 9
cp "$COREQUEUE_CONFIG" "$T/live"
# (Exported: a variable before a function call outlives the call in sh.)
export COREQUEUE_CONFIG="$T/live"
"$Q" set budget 5
start check a; soon a 10
start "browser tests" b; sleep 2.5
[ ! -s "$T/b" ] || fail "started without room"
"$Q" set budget 9
export COREQUEUE_CONFIG="$T/config"
soon b 12 && ok "a waiting job follows a changed budget" || fail "the waiter kept the old budget"

# Measured: one busy process, started by the job and then left by its parent.
fresh 6
git -C "$T" init -q main && git -C "$T/main" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x && git -C "$T/main" worktree add -q "$T/tree-b" 2>/dev/null
cat >"$T/busy.sh" <<'B'
sh -c 'sh -c "echo \$\$ >\"\$0\"; exec perl -e \"\\\$e = time + 14; 1 while time < \\\$e\"" "$0" & sleep 3' "$1"
sleep 7
B
COREQUEUE_MEASURE=1 COREQUEUE_TEST_MIN_RUN=5 COREQUEUE_NICE=7 "$Q" run burn --dir "$T/tree-b" -- sh "$T/busy.sh" "$T/busy.pid" & burn=$!
pids="$pids $burn"
sleep 7
[ "$(ps -o nice= -p "$(cat "$T/busy.pid")" | tr -d ' ')" = 7 ] && ok "a job runs at the set priority" || fail "nice: $(ps -o nice= -p "$(cat "$T/busy.pid")")"
wait "$burn"; sleep 3
used=$("$Q" costs | sed -n 's/^\([0-9.]*\)	main \/ burn	measured in 1 run$/\1/p')
case $used in 0.[3-9] | 1 | 1.[01]) ok "it measures the job ($used cores), under the main repository's name" ;; *) fail "measured '$used': $("$Q" costs)" ;; esac
grep -Eq '^[0-9]+	[0-9]+	0	tree-b \(burn\)	[^	]*/tree-b	[0-9.]+	6	(passed)?	tree-b	[0-9a-f]+	main	$' "$COREQUEUE_DIR/done.tsv" && ok "and lists it with the run" || fail "done.tsv: $(cat "$COREQUEUE_DIR/done.tsv")"
kill "$(cat "$T/busy.pid")" 2>/dev/null || :

# Many short processes, two levels down: the measured cores agree with the
# system's own count of the CPU they took.
cat >"$T/short.pl" <<'P'
my $end = time + 9;
while (time < $end) { system('sh', '-c', 'perl -e "1 for 1..2000000"; true') }
my (undef, undef, $u, $s) = times;
open(my $fh, '>', $ARGV[0]); printf {$fh} "%.2f\n", ($u + $s) / 9;
P
COREQUEUE_MEASURE=2 COREQUEUE_TEST_MIN_RUN=5 "$Q" run short --dir "$T/shop" -- perl "$T/short.pl" "$T/short.cpu"
n=0; until "$Q" costs | grep -q '	shop / short	' || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done
used=$("$Q" costs | sed -n 's/^\([0-9.]*\)	shop \/ short	.*/\1/p')
awk -v a="${used:-0}" -v b="$(cat "$T/short.cpu")" 'BEGIN { exit !(b > 0.2 && a > b - 0.2 && a < b + 0.2) }' && ok "short processes count too (measured $used, really $(cat "$T/short.cpu"))" || fail "short processes: measured '$used', really $(cat "$T/short.cpu")"

# Learning with less than job_max: the first run replaces the guess, and a
# later one that used most of what it got doesn't lower the figure.
one_core() { COREQUEUE_JOB_MAX=2 COREQUEUE_TEST_USED=$1 "$Q" run single --dir "$T/shop" -- true; sleep 2; }
costs_of() { sed -n "s/^shop \/ $1	\([0-9. ]*\).*/\1/p" "$COREQUEUE_DIR/costs.tsv"; }
fresh 8
sleep 300 & big=$!; pids="$pids $big"
"$Q" take huge --pid "$big" --dir "$T/shop" >/dev/null
sed 's/cores=10.0/cores=9.0/' "$COREQUEUE_DIR/slot-1" >"$T/slot"; cat "$T/slot" >"$COREQUEUE_DIR/slot-1"
one_core 0.9
[ "$(costs_of single)" = 0.9 ] && ok "the first run replaces the guess" || fail "first run learned '$(costs_of single)'"
printf 'shop / single\t1.8\n' >"$COREQUEUE_DIR/costs.tsv"
one_core 0.9
[ "$(costs_of single)" = "1.8 1.8" ] && ok "a run held to 1 core doesn't lower 1.8" || fail "learned '$(costs_of single)'"
one_core 0.3
[ "$(costs_of single)" = "1.8 1.8 0.3" ] && ok "one that left most of its core unused does" || fail "learned '$(costs_of single)'"

# Jobs that don't run any more are forgotten when another one ends.
now=$(date +%s); days() { echo $((now - $1 * 86400)); }
{ printf 'shop / once, 2 days ago\t2\t%s\nshop / once, 4 days ago\t2\t%s\n' "$(days 2)" "$(days 4)"
  printf 'shop / often, 29 days ago\t2 2 2\t%s\nshop / often, 31 days ago\t2 2 2\t%s\n' "$(days 29)" "$(days 31)"
  printf 'shop / no date\t2\nshop / single\t1.8\t%s\n' "$(days 1)"; } >"$COREQUEUE_DIR/costs.tsv"
"$Q" run "single" --dir "$T/shop" -- true 2>/dev/null
n=0; until [ "$(sed -n 's/^shop \/ single	1.8	//p' "$COREQUEUE_DIR/costs.tsv")" -ge "$now" ] || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done
[ "$n" -lt 40 ] && ok "a run too short to measure still counts as a run" || fail "single: $(cat "$COREQUEUE_DIR/costs.tsv")"
[ "$(cut -f1 "$COREQUEUE_DIR/costs.tsv" | sed 's/^shop . //' | paste -sd '|' -)" = "no date|often, 29 days ago|once, 2 days ago|single" ] && ok "old jobs are forgotten, one-off ones sooner" || fail "kept: $(cat "$COREQUEUE_DIR/costs.tsv")"
awk -v at="$(days 1)" 'BEGIN { for (i = 1; i <= 600; i++) printf "shop / job %d\t1 1 1\t%d\n", i, at + i }' >"$COREQUEUE_DIR/costs.tsv"
echo 'shop / single	1.8	'"$now" >>"$COREQUEUE_DIR/costs.tsv"
"$Q" run "single" --dir "$T/shop" -- true 2>/dev/null
n=0; until [ "$(wc -l <"$COREQUEUE_DIR/costs.tsv")" -le 500 ] || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done
[ "$(wc -l <"$COREQUEUE_DIR/costs.tsv" | tr -d ' ')" = 500 ] && grep -q '^shop / job 600	' "$COREQUEUE_DIR/costs.tsv" && ! grep -q '^shop / job 1	' "$COREQUEUE_DIR/costs.tsv" && ok "and never more than 500 are kept" || fail "kept $(wc -l <"$COREQUEUE_DIR/costs.tsv")"

# Processes the job started before it asked get the priority too.
sleep 300 & early=$!; pids="$pids $early"
sh -c 'sleep 300 & echo $! >"$1"; wait' x "$T/child.pid" & parent=$!; pids="$pids $parent"
sleep 1
COREQUEUE_NICE=5 "$Q" take lint --pid "$parent" --dir "$T/shop" >/dev/null
child=$(cat "$T/child.pid"); pids="$pids $child"
[ "$(ps -o nice= -p "$child" | tr -d ' ') $(ps -o nice= -p "$early" | tr -d ' ')" = "5 $(ps -o nice= -p $$ | tr -d ' ')" ] && ok "so does what it started earlier, and nothing else" || fail "early child"

# A job that uses more than it counts for takes up that much.
fresh 7
start lint a; soon a 10
id=$(sed -n 's/.* id=\([^ ]*\).*/\1/p' "$COREQUEUE_DIR/slot-1")
echo "$id 7.5" >"$COREQUEUE_DIR/use-1"
"$Q" status | grep -q '^cores: 7.5 of 10' && ok "a job over its figure counts for what it uses" || fail "over: $("$Q" status)"
echo "other-1 9" >"$COREQUEUE_DIR/use-1"
"$Q" status | grep -q '^cores: 1 of 10' && ok "an earlier job's figure is ignored" || fail "stale use"

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "budget: all passed"
