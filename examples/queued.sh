#!/bin/sh
# Copy this into your project, for example as scripts/queued.sh. It runs a
# command in its turn, or right away for people who don't have corequeue:
#
#   sh scripts/queued.sh "browser tests" npx playwright test
what=$1; shift
if command -v corequeue >/dev/null; then exec corequeue run "$what" -- "$@"; fi
exec "$@"
