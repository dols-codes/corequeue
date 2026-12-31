#!/bin/sh
# The cores CoreCap lets a command-line program and all it starts use, for
# corequeue's budget_command, so the queue never plans more than CoreCap allows:
#
#   budget_command=sh ~/.config/corequeue/corecap-budget.sh cli:claude
#
# Prints nothing when CoreCap isn't limiting it; then corequeue's `budget` counts.
file=${CORECAP_SETTINGS:-$HOME/Library/Application Support/CoreCap/settings.json}
get() { plutil -extract "$1" raw -o - "$file" 2>/dev/null; }
pgrep -x CoreCap >/dev/null || exit 0
[ "$(get masterEnabled)" = true ] && [ "$(get "rules.$1.mode")" = custom ] && get "rules.$1.maxCores"
