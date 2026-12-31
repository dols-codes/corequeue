#!/bin/sh
# Tests for what the queue writes down for the menu bar app, and for what the
# app makes of it. In a folder of its own, never the real queue. test.sh runs
# these too. The app's part needs a Mac with Apple's command line tools.
#
#   sh test-menu.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
Q=$ROOT/corequeue
unset COREQUEUE COREQUEUE_HELD COREQUEUE_BUDGET CLAUDE_CODE_HOST_SESSION_ID CLAUDECODE 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-menu.XXXXXX")
pids=
trap 'for p in $pids; do kill "$p" 2>/dev/null || :; done; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }

export COREQUEUE_CONFIG="$T/config" COREQUEUE_DIR="$T/q" COREQUEUE_TEST_CORES=10
cat >"$COREQUEUE_CONFIG" <<'C'
cost shop / check = 9
cost shop / browser tests = 4
cost shop / quick = 0.2
cost shop / lint = 0.2
cost shop / types = 0.2
measure=0
nice=0
load_limit=0
notify=0
C
git -C "$T" init -q -b main shop
git -C "$T/shop" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
git -C "$T/shop" worktree add -q -b new-cart "$T/shop-cart"
git -C "$T/shop" worktree add -q -b faster-pages "$T/slot-7"
git -C "$T/slot-7" -c user.name=t -c user.email=t@t commit -q --allow-empty -m y
commit=$(git -C "$T/slot-7" rev-parse HEAD)
git -C "$T/slot-7" checkout -q --detach

# What corequeue finds out about the work a job is for: the title of the Claude
# session that started it.
export COREQUEUE_TEST_SESSIONS="$T/claude app"
mkdir -p "$COREQUEUE_TEST_SESSIONS/a/b"
git -C "$T/shop" remote add origin https://example.com/someone/corner-store.git
titled() { # <session> <what its file holds>: the title its job gets
  [ -z "$2" ] || printf '%s' "$2" >"$COREQUEUE_TEST_SESSIONS/a/b/$1.json"
  CLAUDE_CODE_HOST_SESSION_ID=$1 COREQUEUE_DIR="$T/titles" "$Q" run "$1" --dir "$T/shop-cart" -- true 2>/dev/null
  n=0; until grep -q "($1)" "$T/titles/done.tsv" 2>/dev/null || [ "$n" -ge 40 ]; do sleep 0.25; n=$((n + 1)); done
  awk -F'\t' -v job="($1)" 'index($4, job) { print $12 }' "$T/titles/done.tsv"
}
title_is() { got=$(titled "$1" "$2"); [ "$got" = "$3" ] && ok "$4" || fail "$4: '$got'"; }
title_is local_1 '{"spawn":{"title":"not this"},"title":"Shop: a cart that\u2019s \"faster\""}' 'Shop: a cart that’s "faster"' "a job gets its session's title"
title_is local_2 '{"title":"Corner Store: new cart"}' "Corner Store: new cart" "which may name the project as its repository does"
title_is local_3 '{"title":"Faster\n\tcart"}' "shop: Faster cart" "or gets the project in front, on one line"
title_is local_4 '{"title":"Local session (from a project)"}' "" "a session without a title yet gives none"
title_is local_5 '{"title":' "" "nor does a file that can't be read"
title_is local_6 '{"title":["a"]}' "" "or that looks different"
title_is local_7 "" "" "or that isn't there"
title_is ../local_1 "" "" "or an id that isn't one"
awk -F'\t' '$4 ~ /local_3/ { print $15 }' "$T/titles/history.tsv" | grep -qx "shop: Faster cart" && ok "the longer log has it too" || fail "history: $(cat "$T/titles/history.tsv")"

# How jobs end. Each is given by its pid, as scripts do: the queue isn't its parent.
ends() {
  # It goes on until all three have their turn, on a slow computer too, but never
  # more than a minute or so: they have to fit beside each other.
  sh -c "n=0; until [ -e '$T/go' ] || [ \$n -ge 300 ]; do sleep 0.2; n=\$((n + 1)); done; $2" & job=$!
  "$Q" take "$1" --pid "$job" --dir "$T/shop-cart" >/dev/null 2>&1
}
mkdir -p "$COREQUEUE_DIR"
ends "quick" "exit 0" & a=$!
ends "lint" "exit 3" & b=$!
ends "types" 'kill -TERM $$' & c=$!
wait "$a" "$b" "$c"
: >"$T/go"
"$Q" run "docs" --dir "$T/shop" -- sh -c 'exit 1' || :
n=0; until [ "$(wc -l <"$COREQUEUE_DIR/done.tsv")" -ge 4 ] || [ "$n" -ge 40 ]; do sleep 0.5; n=$((n + 1)); done 2>/dev/null
ended() { awk -F'\t' -v job="($1)" 'index($4, job) { print $8 "|" $9 "|" $11 }' "$COREQUEUE_DIR/done.tsv"; }
if [ "$(uname -s)" = Darwin ]; then
  [ "$(ended quick)" = "passed|new-cart|shop" ] && ok "a job that ended well passed, with its branch and project" || fail "quick: $(ended quick)"
  [ "$(ended lint)" = "failed|new-cart|shop" ] && ok "an exit status that isn't 0 failed" || fail "lint: $(ended lint)"
  [ "$(ended types)" = "stopped|new-cart|shop" ] && ok "a signal stopped it" || fail "types: $(ended types)"
  [ "$(ended docs)" = "failed|main|shop" ] && ok "the same for a job around a command" || fail "docs: $(ended docs)"
else
  [ "$(ended quick)" = "|new-cart|shop" ] && ok "no word on how it ended where the system doesn't say" || fail "quick: $(ended quick)"
fi

# Two jobs that don't fit beside each other, and one behind them. The first
# checks one commit, on no branch.
hold() { sleep 300 2>>"$T/said" & job=$!; pids="$pids $job"; "$Q" take "$1" --pid "$job" --dir "$2" >/dev/null 2>&1 & pids="$pids $!"; }
hold check "$T/slot-7"; sleep 2
hold "browser tests" "$T/shop-cart"; sleep 1
export CLAUDE_CODE_HOST_SESSION_ID=local_3
hold huge "$T/shop"; sleep 3
unset CLAUDE_CODE_HOST_SESSION_ID
why() { cat "$COREQUEUE_DIR/queue/".why-* | sort; }
[ "$(why)" = "needs 4 cores, 1 free
one job is ahead of it" ] && ok "waiting jobs say what they wait for" || fail "why: $(why)"
sed -n 3p "$COREQUEUE_DIR/slot-1" | grep -qx "branch= commit=$commit can=stop project=shop" && ok "a commit without a branch is written down" || fail "slot: $(cat "$COREQUEUE_DIR/slot-1")"

if [ "$(uname -s)" = Darwin ] && command -v swiftc >/dev/null; then
  cp "$ROOT/QueueBar.swift" "$T/main.swift"
  swiftc -swift-version 5 "$T/main.swift" "$ROOT/SettingsWindow.swift" "$ROOT/JobsPanel.swift" -o "$T/bar"
  # Stands in for GitHub's command.
  printf '#!/bin/sh\necho x >>"%s/asked"\necho '\''[{"number":12,"title":"A new cart","headRefName":"new-cart","headRefOid":"a"},{"number":9,"title":"Pages load faster","headRefName":"faster-pages","headRefOid":"%s"},{"number":3,"title":"Older","headRefName":"new-cart","headRefOid":"b"}]'\''\n' "$T" "$commit" >"$T/gh"
  chmod +x "$T/gh"
  export COREQUEUE_BIN="$Q" COREQUEUE_GH="$T/gh"
  now=$(date +%s)
  # Earlier checks took 100, 400 and 500 s, and a failed one 9000. Browser tests took
  # 120 s, and 3 s when there was nothing to test. The last
  # line is from an older copy of the queue.
  { for took in 100 400 500; do printf '%s\t%s\t0\tshop (check)\t%s\t5\t6\tpassed\tmain\tc\tshop\n' $((now - 9000)) $((now - 9000 + took)) "$T/shop"; done
    for took in 120 3 3 3; do printf '%s\t%s\t0\tshop (browser tests)\t%s\t4\t6\tpassed\tmain\tc\tshop\n' $((now - 9000)) $((now - 9000 + took)) "$T/shop"; done
    printf '%s\t%s\t0\tshop (check)\t%s\t5\t6\tfailed\tmain\tc\tshop\n' $((now - 9000)) "$now" "$T/shop"
    cat "$COREQUEUE_DIR/done.tsv"
    printf '%s\t%s\t30\tshop-cart (old job)\t%s\t2\t6\n' $((now - 90)) $((now - 30)) "$T/shop-cart"
  } >"$T/done" && cat "$T/done" >"$COREQUEUE_DIR/done.tsv"
  out=$("$T/bar" --print)
  says() { printf '%s\n' "$out" | grep -q "$1" && ok "$2" || fail "$2: $out"; }
  says '^  shop: Pages load faster  Full check, PR 9, about [67] min left, running for [0-9]*s, 9 cores$' "a running job: its pull request by commit, and the time left"
  says '^  shop: A new cart  Browser tests, PR 12, needs 4 cores, 1 free, waiting for [0-9]*s, takes about 2 min$' "a waiting job: the latest pull request of its branch, why it waits and how long it takes"
  says '^  shop: Faster cart  Huge, one job is ahead of it, ' "its session's title goes first"
  says '^  shop: A new cart  Code check, quick, PR 12, passed [0-9]*s ago, took [0-9]*s$' "a job that passed"
  says '^  shop: A new cart  Code check, lint, PR 12, failed ' "a job that failed"
  says '^  shop: A new cart  Code check, types, PR 12, stopped ' "a job that was stopped"
  says '^  shop: Cart  Old job, ended [0-9]*s ago, took 1m 0s, waited 30s, 2 cores$' "a line from an older copy says neither"
  says '^  shop  Docs, main, failed ' "with no name known: the project, and the branch beside the job"
  [ "$(wc -l <"$T/asked" | tr -d ' ')" = 1 ] && ok "one question for all of a project's jobs" || fail "asked $(cat "$T/asked")"
  # The kind of a job, from its name.
  for name in "some browser tests" "screens" "browser test timing" "shop unit tests" "testflight build" "page screenshot" "tidy up"; do
    printf '%s\t%s\t0\tshop (%s)\t%s\t2\t6\tpassed\tmain\tc\tshop\tshop: Kinds\n' "$now" "$now" "$name" "$T/shop"
  done >"$T/kinds"
  cp "$COREQUEUE_DIR/done.tsv" "$T/kept"
  head -4 "$T/kinds" >"$COREQUEUE_DIR/done.tsv"; out=$("$T/bar" --print)
  says '^  shop: Kinds  Some browser tests, passed ' "a name that says its kind stays as it is"
  says '^  shop: Kinds  Browser tests, screens, passed ' "one that doesn't gets it in front"
  says '^  shop: Kinds  Measurement, browser test timing, ' "timing tests is a measurement"
  says '^  shop: Kinds  Unit tests, passed ' "without the project's name"
  tail -3 "$T/kinds" >"$COREQUEUE_DIR/done.tsv"; out=$("$T/bar" --print)
  says '^  shop: Kinds  Testflight build, ' "a build, whatever it is for"
  says '^  shop: Kinds  Pictures, page screenshot, ' "pictures"
  says '^  shop: Kinds  Tidy up, passed ' "an unknown kind shows the name"
  cp "$T/kept" "$COREQUEUE_DIR/done.tsv"
  "$Q" next "shop (huge)"
  out=$("$T/bar" --print)
  [ "$(printf '%s\n' "$out" | sed -n '/^Waiting/{n;p;}' | sed 's/waiting for [0-9]*s/waiting/')" = "  shop: Faster cart  Huge, starts next, needs 6 cores, 1 free, waiting" ] && ok "one that was moved is first, with the time it really waited" || fail "moved: $out"
  sed '3s/project=/alone=1 project=/' "$COREQUEUE_DIR/slot-1" >"$T/slot"; cat "$T/slot" >"$COREQUEUE_DIR/slot-1"
  out=$("$T/bar" --print)
  says '^Running (1): alone, nothing else starts until it ends$' "a job that runs alone"
  "$Q" set pull_requests 0; : >"$T/asked"
  out=$("$T/bar" --print)
  says '^  shop: New cart  Browser tests, ' "pull_requests=0 shows the branch in words"
  says '^  shop  Full check, commit [0-9a-f]\{7\}, ' "and the commit when that is all there is"
  [ ! -s "$T/asked" ] && ok "and asks nothing" || fail "it asked"

  # The panel, on the same jobs in their first order and one more.
  sed '3s/alone=1 //' "$COREQUEUE_DIR/slot-1" >"$T/slot"; cat "$T/slot" >"$COREQUEUE_DIR/slot-1"
  "$Q" back "shop (huge)"; hold third "$T/shop"; sleep 2
  mkdir "$T/panel"
  { sed '/^app.run()$/d' "$ROOT/QueueBar.swift"; cat "$ROOT/test-panel.swift"; } >"$T/panel/main.swift"
  swiftc -swift-version 5 "$T/panel/main.swift" "$ROOT/SettingsWindow.swift" "$ROOT/JobsPanel.swift" -o "$T/panel/test"
  [ -z "${COREQUEUE_TEST_PICTURES:-}" ] || for what in plain hover drag stop; do "$T/panel/test" "$COREQUEUE_TEST_PICTURES/$what.png" "$what"; done
  "$T/panel/test" || failures=$((failures + 1))
fi

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "menu: all passed"
