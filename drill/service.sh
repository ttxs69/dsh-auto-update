#!/bin/sh
# drill helper, run as the drill's launchd service: dsh web from $DRILL_BIN, unless the version it would
# run is the one named in $DRILL_FAIL_ON.
v=$("$DRILL_NODE" -p "require('$(dirname "$DRILL_BIN")/../package.json').version" 2>/dev/null)
if [ -n "$DRILL_FAIL_ON" ] && [ "$v" = "$DRILL_FAIL_ON" ]; then
  echo "drill: simulated boot failure on $v" >&2
  exit 1
fi
exec "$DRILL_NODE" "$DRILL_BIN" --profile web --no-open --port "$DRILL_PORT"
