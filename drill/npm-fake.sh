#!/bin/sh
# drill helper: registry reads work, installs fail before touching anything.
# drill.sh exports DRILL_NPM.
case "$1" in
  view) exec "$DRILL_NPM" "$@" ;;
  *) echo "simulated npm install failure" >&2; exit 1 ;;
esac
