#!/bin/sh
# drill helper: healthy only while the sandbox tree is at the version given as $1.
# drill.sh exports DRILL_NODE and DRILL_PKG_JSON.
v=$("$DRILL_NODE" -p "require(process.env.DRILL_PKG_JSON).version" 2>/dev/null)
[ "$v" = "$1" ]
