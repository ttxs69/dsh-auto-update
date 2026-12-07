#!/bin/sh
# install.sh: put dsh-update.sh and its launchd job on this machine.
#
#   ./install.sh            render the plist for this machine, copy the script, reload the job
#   ./install.sh --dry-run  print the paths it would write and the rendered plist; touch nothing
#
# Per-machine values (environment, with defaults):
#   DSH_UPDATE_LABEL         com.example.dsh-web      launchd label of the dsh web service the job restarts
#   DSH_UPDATE_JOB_LABEL     com.example.dsh-update   launchd label of the updater job
#   DSH_UPDATE_PORT          3080                     port dsh web answers on
#   DSH_UPDATE_CHANNEL       latest                   npm dist-tag to track (latest, next, alpha)
#   DSH_UPDATE_IDLE_MIN      120                      minutes of session silence before a restart
#   DSH_UPDATE_ALERT_HOURS   48                       hours of deferral before one notification
#   DSH_UPDATE_NODE          first node on PATH       absolute node
#   DSH_UPDATE_NPM           first npm on PATH        absolute npm
#   DSH_UPDATE_PREFIX        npm prefix -g            npm global prefix that holds @deepseek-ai/dsh
#
# Prerequisite: dsh web runs as a launchd agent under DSH_UPDATE_LABEL (README, "Prerequisite"). Without it the
# job finds nothing to restart and skips every run.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
TEMPLATE="$HERE/launchd/dsh-update.plist.template"
SCRIPT_SRC="$HERE/dsh-update.sh"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

die() { echo "error: $*" >&2; exit 1; }

[ -n "${HOME:-}" ] || die "HOME is not set"
[ -f "$TEMPLATE" ] || die "missing $TEMPLATE"
[ -f "$SCRIPT_SRC" ] || die "missing $SCRIPT_SRC"

NODE="${DSH_UPDATE_NODE:-$(command -v node 2>/dev/null || true)}"
NPM="${DSH_UPDATE_NPM:-$(command -v npm 2>/dev/null || true)}"
[ -n "$NODE" ] && [ -x "$NODE" ] || die "node not found; set DSH_UPDATE_NODE"
[ -n "$NPM" ] && [ -x "$NPM" ] || die "npm not found; set DSH_UPDATE_NPM"
PREFIX="${DSH_UPDATE_PREFIX:-$(PATH="$(dirname "$NODE"):$PATH" "$NPM" prefix -g 2>/dev/null || true)}"
[ -n "$PREFIX" ] || die "cannot resolve the npm global prefix; set DSH_UPDATE_PREFIX"
[ -f "$PREFIX/lib/node_modules/@deepseek-ai/dsh/package.json" ] ||
  die "@deepseek-ai/dsh is not installed under $PREFIX; install it first (npm i -g @deepseek-ai/dsh) or set DSH_UPDATE_PREFIX"

SERVICE_LABEL="${DSH_UPDATE_LABEL:-com.example.dsh-web}"
JOB_LABEL="${DSH_UPDATE_JOB_LABEL:-com.example.dsh-update}"
PORT="${DSH_UPDATE_PORT:-3080}"
CHANNEL="${DSH_UPDATE_CHANNEL:-latest}"
IDLE_MIN="${DSH_UPDATE_IDLE_MIN:-120}"
ALERT_HOURS="${DSH_UPDATE_ALERT_HOURS:-48}"

SCRIPT_DST="$HOME/.dsh/bin/dsh-update.sh"
PLIST_SRC="$HOME/.dsh/launchd/$JOB_LABEL.plist"
DOMAIN="gui/$(id -u)"
TARGET="$DOMAIN/$JOB_LABEL"

rendered=$("$NODE" -e '
  const fs = require("fs"), path = require("path");
  const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  const v = {};
  for (const a of process.argv.slice(2)) {
    const i = a.indexOf("=");
    v[a.slice(0, i)] = a.slice(i + 1);
  }
  v.NODE_DIR = path.dirname(v.NODE);
  let s = fs.readFileSync(process.argv[1], "utf8");
  for (const k of Object.keys(v)) s = s.split("@@" + k + "@@").join(esc(v[k]));
  if (s.includes("@@")) {
    console.error("template has an unresolved placeholder");
    process.exit(1);
  }
  process.stdout.write(s);
' "$TEMPLATE" "HOME=$HOME" "SCRIPT=$SCRIPT_DST" "JOB_LABEL=$JOB_LABEL" "SERVICE_LABEL=$SERVICE_LABEL" \
  "PORT=$PORT" "CHANNEL=$CHANNEL" "IDLE_MIN=$IDLE_MIN" "ALERT_HOURS=$ALERT_HOURS" \
  "NODE=$NODE" "NPM=$NPM" "PREFIX=$PREFIX") || die "rendering $TEMPLATE failed"

if [ "$DRY" = 1 ]; then
  echo "would write $SCRIPT_DST"
  echo "would write $PLIST_SRC"
  echo "would (re)load $TARGET"
  echo "--- rendered plist ---"
  printf '%s\n' "$rendered"
  exit 0
fi

mkdir -p "$HOME/.dsh/bin" "$HOME/.dsh/launchd" "$HOME/.dsh/logs" "$HOME/Library/LaunchAgents"
printf '%s\n' "$rendered" >"$PLIST_SRC" && chmod 600 "$PLIST_SRC" || die "cannot write $PLIST_SRC"
cp "$SCRIPT_SRC" "$SCRIPT_DST" && chmod 700 "$SCRIPT_DST" || die "cannot write $SCRIPT_DST"

if ! launchctl print "$DOMAIN/$SERVICE_LABEL" >/dev/null 2>&1; then
  echo "warning: $SERVICE_LABEL is not loaded; the job will skip every run until dsh web runs under that label" >&2
fi

# Reload: launchd keeps the plist it was bootstrapped with, so an existing job has to go before the new one starts.
if launchctl print "$TARGET" >/dev/null 2>&1; then
  "$SCRIPT_DST" uninstall >/dev/null || die "cannot unload the existing job $JOB_LABEL"
fi
DSH_UPDATE_NODE="$NODE"
DSH_UPDATE_NPM="$NPM"
DSH_UPDATE_PREFIX="$PREFIX"
export DSH_UPDATE_NODE DSH_UPDATE_NPM DSH_UPDATE_PREFIX
exec "$SCRIPT_DST" install
