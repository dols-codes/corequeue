#!/bin/sh
# Removes what install.sh put on this computer: the command and the menu bar app.
# Your settings and the log of past jobs stay, unless you add --all.
#
#   sh uninstall.sh [--all]
set -eu
case "${1:-}" in ''|--all) ;; *) echo "usage: sh uninstall.sh [--all]" >&2; exit 2 ;; esac
command=$HOME/.local/bin/corequeue
app="$HOME/Applications/CoreQueue.app"
config=$HOME/.config/corequeue
if [ "$(uname -s)" = Darwin ]; then log=$HOME/Library/Caches/corequeue; else log=${XDG_CACHE_HOME:-$HOME/.cache}/corequeue; fi

# Jobs hold their turn with files in the queue's folder: never remove it under them.
if [ "${1:-}" = --all ] && [ -x "$command" ]; then
  if "$command" status | grep -qE '^(slots: [1-9]|waiting: [1-9])'; then
    echo "Jobs are running or waiting (see corequeue status). Nothing was removed." >&2
    exit 1
  fi
  dir=$("$command" config | sed -n 's/^dir=//p')
  case "$dir" in "$log"/*) ;; *) echo "The log is in a folder you chose, so it stays: $dir" ;; esac
fi

if [ -d "$app" ]; then
  # First off the list of what opens at login, which only the app itself can do.
  "$app/Contents/MacOS/CoreQueue" --forget || :
  pkill -f "^$app/Contents/MacOS/CoreQueue" || :
  rm -rf "$app"
  echo "Removed ~/Applications/CoreQueue.app"
fi
if [ -e "$command" ]; then rm -f "$command"; echo "Removed ~/.local/bin/corequeue"; fi
if [ "${1:-}" = --all ]; then
  rm -rf "$config" "$log"
  echo "Removed the settings and the log of past jobs"
else
  echo "Your settings and the log of past jobs are still there. Remove them with: sh uninstall.sh --all"
fi
echo "Projects that check for corequeue first now run without waiting."
