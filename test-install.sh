#!/bin/sh
# Tests for install.sh and uninstall.sh, in a home folder of their own. The app
# is a stand-in: the real one would change what opens at login on this computer.
# test.sh runs these too.
#
#   sh test-install.sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
unset COREQUEUE COREQUEUE_HELD COREQUEUE_DIR COREQUEUE_CONFIG COREQUEUE_SLOTS XDG_CACHE_HOME CLAUDE_CODE_HOST_SESSION_ID CLAUDECODE 2>/dev/null || :
T=$(mktemp -d "${TMPDIR:-/tmp}/corequeue-install.XXXXXX")
pid=
trap 'if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; fi; rm -rf "$T"' EXIT
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
ok() { echo "ok: $1"; }
export HOME="$T/home" COREQUEUE_NOTIFY=0 COREQUEUE_LOAD_LIMIT=0 COREQUEUE_NICE=0
mkdir -p "$HOME" "$T/bin"
Q=$HOME/.local/bin/corequeue
app="$HOME/Applications/CoreQueue.app"
if [ "$(uname -s)" = Darwin ]; then log=$HOME/Library/Caches/corequeue; else log=$HOME/.cache/corequeue; fi

# Without Apple's tools: the command, and how to get the app.
printf '#!/bin/sh\nexit 2\n' >"$T/bin/xcode-select"; chmod +x "$T/bin/xcode-select"
out=$(PATH="$T/bin:$PATH" sh "$ROOT/install.sh")
[ "$("$Q" --version)" = "$("$ROOT/corequeue" --version)" ] && ok "installs the command" || fail "install: $out"
printf '%s' "$out" | grep -q 'export PATH=' && ok "says how to find it when the shell doesn't" || fail "no word on PATH: $out"
[ ! -e "$app" ] && ok "goes on without the app when it can't be built" || fail "an app without tools"
PATH="$T/bin:$HOME/.local/bin:$PATH" sh "$ROOT/install.sh" | grep -q 'export PATH=' && fail "PATH again" || ok "and is silent about it otherwise"

"$Q" set budget 3
"$Q" run "check" -- true
fake() { mkdir -p "$app/Contents/MacOS"; printf '#!/bin/sh\necho "$@" >>"%s/asked"\n' "$T" >"$app/Contents/MacOS/CoreQueue"; chmod +x "$app/Contents/MacOS/CoreQueue"; }

fake
sh "$ROOT/uninstall.sh" --everything >/dev/null 2>&1 && fail "took a wrong option" || ok "refuses an option it doesn't know"
sh "$ROOT/uninstall.sh" >/dev/null
[ ! -e "$Q" ] && [ ! -e "$app" ] && ok "removes the command and the app" || fail "left: $(find "$HOME")"
[ "$(cat "$T/asked")" = --forget ] && ok "after the app no longer opens at login" || fail "asked: $(cat "$T/asked")"
[ -s "$HOME/.config/corequeue/config" ] && [ -d "$log" ] && ok "and keeps the settings and the log" || fail "lost the settings or the log"

PATH="$T/bin:$PATH" sh "$ROOT/install.sh" >/dev/null
sleep 60 & pid=$!
"$Q" take "check" --pid "$pid" >/dev/null
sh "$ROOT/uninstall.sh" --all >/dev/null 2>&1 && fail "removed the queue under a job" || ok "--all waits for running jobs"
[ -x "$Q" ] && [ -d "$log" ] && ok "and has removed nothing" || fail "half removed"
kill "$pid"; wait "$pid" 2>/dev/null || :; pid=
n=0; until [ "$("$Q" count)" = 0 ] || [ "$n" -ge 40 ]; do sleep 0.25; n=$((n + 1)); done

# The download has the built app beside the scripts.
mkdir -p "$T/download/CoreQueue.app/Contents/MacOS"
cp "$ROOT/corequeue" "$ROOT/install.sh" "$T/download/"
printf '#!/bin/sh\n' >"$T/download/CoreQueue.app/Contents/MacOS/CoreQueue"
if [ "$(uname -s)" = Darwin ]; then
  PATH="$T/bin:$PATH" sh "$T/download/install.sh" >/dev/null
  [ -e "$app/Contents/MacOS/CoreQueue" ] && ok "installs the app that came with it, without tools" || fail "no app from the download"
  chmod +x "$app/Contents/MacOS/CoreQueue"
fi

# The wrapper for projects: with corequeue and without.
[ "$(PATH="$HOME/.local/bin:$PATH" sh "$ROOT/examples/queued.sh" "check" sh -c 'echo "${COREQUEUE_HELD:-0} $1"' x "a b" 2>/dev/null)" = "1 a b" ] && ok "queued.sh runs a command in its turn" || fail "queued.sh with corequeue"
[ "$(PATH=/usr/bin:/bin sh "$ROOT/examples/queued.sh" "check" sh -c 'echo "${COREQUEUE_HELD:-0} $1"' x "a b")" = "0 a b" ] && ok "and right away without corequeue" || fail "queued.sh without corequeue"

"$Q" set dir "$T/mine"
out=$(sh "$ROOT/uninstall.sh" --all)
printf '%s' "$out" | grep -q "stays: $T/mine" && ok "says that a folder of your own stays" || fail "no word on the folder"
[ ! -e "$Q" ] && [ ! -e "$HOME/.config/corequeue" ] && [ ! -e "$log" ] && ok "--all removes the settings and the log" || fail "left: $(find "$HOME")"

if [ "$failures" -gt 0 ]; then echo "$failures failed" >&2; exit 1; fi
echo "install: all passed"
