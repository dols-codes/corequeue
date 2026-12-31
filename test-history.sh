#!/bin/sh
# Tests for the longer log, history.tsv, in a folder of its own, never the real
# queue. test.sh runs these too.
#
#   sh test-history.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-history.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*: $(cat "$H" 2>/dev/null)" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }
mkdir -p "$T/shop" "$T/q"
H=$T/q/history.tsv
export COREQUEUE_CONFIG="$T/config" COREQUEUE_DIR="$T/q" COREQUEUE_TEST_CORES=10 COREQUEUE_LOAD_LIMIT=0 COREQUEUE_NOTIFY=0 COREQUEUE_NICE=0
export COREQUEUE_MEASURE=1
printf 'cost shop / big = 9\ncost shop / next = 4\n' >"$T/config"
run() { name=$1; shift; "$Q" run "$name" --dir "$T/shop" -- "$@" 2>/dev/null || :; }
# Column $2 of the last line about job $1.
column() { awk -F'\t' -v j="shop ($1)" -v c="$2" '$4 == j { v = $c } END { print v }' "$H" 2>/dev/null; }
# Waits until job $1 has a line, 20 seconds at most.
logged() { n=0; until grep -q "shop ($1)" "$H" 2>/dev/null; do [ "$n" -lt 40 ] || return 1; sleep 0.5; n=$((n + 1)); done; }

# One old line, one recent: the next job to end drops the first.
now=$(date +%s)
printf '%s\t%s\t0\tshop (old)\n%s\t%s\t0\tshop (recent)\n' $((now - 40 * 86400)) $((now - 40 * 86400)) $((now - 5 * 86400)) $((now - 5 * 86400)) >"$H"

run big sleep 5 & big=$!; pids="$pids $big"
n=0; until [ "$("$Q" count)" = 1 ] || [ "$n" -ge 40 ]; do sleep 0.25; n=$((n + 1)); done
run next sleep 3
wait "$big"
logged big && logged next || fail "no line for a job"
[ "$(column big 12)" = 9 ] && [ "$(column next 12)" = 4 ] && ok "it says what each job was expected to use" || fail "expected cores"
case $(column next 13) in cores:[1-9]*) ok "and what it waited for" ;; *) fail "wait reasons: $(column next 13)" ;; esac
[ -z "$(column big 13)" ] && ok "a job that didn't wait has no reason" || fail "big waited: $(column big 13)"
[ -z "$(column big 14)" ] && ok "no memory unless it's turned on" || fail "memory was written"
! grep -q 'shop (old)' "$H" && grep -q 'shop (recent)' "$H" && ok "lines past their time go, others stay" || fail "trimming"

# A process that holds 200 MB, below the job's own.
COREQUEUE_MEMORY=1 run heavy sh -c 'perl -e '\''my $x = "x" x 200_000_000; sleep 4'\''; :'
logged heavy || fail "no line for heavy"
mb=$(column heavy 14)
[ "${mb:-0}" -ge 180 ] && [ "$mb" -le 600 ] && ok "with it on, the most the job held ($mb MB)" || fail "memory: '$mb'"

COREQUEUE_HISTORY=0 run hidden sleep 1
n=0; until grep -q 'shop (hidden)' "$T/q/done.tsv" || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done
! grep -q 'shop (hidden)' "$H" && ok "history=0 keeps nothing" || fail "history=0 wrote a line"
"$Q" set memory 1 && [ "$(env -u COREQUEUE_DIR "$Q" config | grep -c '^memory=1$')" = 1 ] && ok "memory can be set" || fail "set memory"
if "$Q" set memory yes 2>/dev/null; then fail "accepted memory=yes"; else ok "refused: memory=yes"; fi

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "history: all passed"
