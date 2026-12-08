#!/bin/sh
# install.sh: put dsh-update.sh and its launchd job on this Mac, then run it once.
#
#   ./install.sh                     the only thing it needs to know: the launchd label of dsh web
#   DSH_UPDATE_LABEL=<label> ./install.sh
#
# It finds node, npm and the npm prefix by itself, renders the plist, loads the job, runs one check and
# prints the status. Run it again any time: it reloads the job with the current script and plist.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
TEMPLATE="$HERE/launchd/dsh-update.plist.template"
die() { echo "error: $*" >&2; exit 1; }

[ -n "${HOME:-}" ] || die "HOME is not set"
[ -f "$TEMPLATE" ] || die "missing $TEMPLATE"
[ -f "$HERE/dsh-update.sh" ] || die "missing $HERE/dsh-update.sh"
LABEL="${DSH_UPDATE_LABEL:-}"
if [ -z "$LABEL" ]; then
  # The label is the one thing that cannot be guessed: it is whatever the user named the dsh web agent.
  # Candidates: a loaded agent whose name mentions dsh and whose plist runs the dsh binary.
  running=""
  for job in $(launchctl list 2>/dev/null | awk 'NR > 1 && $3 ~ /dsh/ { print $3 }'); do
    plist="$HOME/Library/LaunchAgents/$job.plist"
    if [ -f "$plist" ] && grep -q '@deepseek-ai/dsh/lib/bin.js' "$plist" && ! grep -q 'dsh-update.sh' "$plist"; then
      running="$running $job"
    fi
  done
  case "$running" in
    ' *[! ]*') die "found more than one dsh web agent:$running; which one?  DSH_UPDATE_LABEL=<label> ./install.sh" ;;
    ' ') die "which launchd label runs your dsh web?  DSH_UPDATE_LABEL=<label> ./install.sh   (see: launchctl list | grep dsh)" ;;
    *) LABEL=$(echo "$running" | tr -d ' ') ;;
  esac
  echo "using $LABEL"
fi

NODE=$(command -v node 2>/dev/null || true)
NPM=$(command -v npm 2>/dev/null || true)
[ -n "$NODE" ] && [ -n "$NPM" ] || die "node and npm must be on PATH"
PREFIX=$(npm prefix -g 2>/dev/null || true)
[ -n "$PREFIX" ] || die "cannot find the npm global prefix"
[ -f "$PREFIX/lib/node_modules/@deepseek-ai/dsh/package.json" ] || die "@deepseek-ai/dsh is not installed under $PREFIX; run: npm i -g @deepseek-ai/dsh"
case "$PREFIX/bin/node" in
  "$NODE") ;;
  *) die "node on PATH is $NODE but the npm prefix is $PREFIX; use the node that matches npm" ;;
esac

# The updater's own label: reuse one this machine already has (a reinstall must not create a second job
# that would race the first), else the default.
JOB=com.example.dsh-update
for job in $(launchctl list 2>/dev/null | awk 'NR > 1 && $3 ~ /dsh-update/ { print $3 }'); do
  if [ -f "$HOME/Library/LaunchAgents/$job.plist" ] && grep -q 'dsh-update.sh' "$HOME/Library/LaunchAgents/$job.plist"; then
    JOB="$job"
  fi
done
[ "$LABEL" = "$JOB" ] && die "the dsh web label cannot be the updater's own label ($JOB)"
DOMAIN="gui/$(id -u)"
SCRIPT_DST="$HOME/.dsh/bin/dsh-update.sh"

mkdir -p "$HOME/.dsh/bin" "$HOME/.dsh/update" "$HOME/.dsh/logs" "$HOME/Library/LaunchAgents"
cp "$HERE/dsh-update.sh" "$SCRIPT_DST" && chmod 700 "$SCRIPT_DST" || die "cannot write $SCRIPT_DST"
printf 'DSH_UPDATE_LABEL=%s\n' "$LABEL" >"$HOME/.dsh/update/env" && chmod 600 "$HOME/.dsh/update/env" ||
  die "cannot write ~/.dsh/update/env"

sed -e "s|@@HOME@@|$HOME|g" \
    -e "s|@@SCRIPT@@|$SCRIPT_DST|g" \
    -e "s|@@JOB_LABEL@@|$JOB|g" \
    -e "s|@@NODE_DIR@@|$(dirname "$NODE")|g" \
    "$TEMPLATE" >"$HOME/Library/LaunchAgents/$JOB.plist" || die "cannot render the plist"
chmod 600 "$HOME/Library/LaunchAgents/$JOB.plist"
plutil -lint "$HOME/Library/LaunchAgents/$JOB.plist" >/dev/null || die "the rendered plist does not lint"

# launchd releases a label asynchronously; booting out and straight back in fails with a vague error.
if launchctl print "$DOMAIN/$JOB" >/dev/null 2>&1; then
  launchctl bootout "$DOMAIN/$JOB"
  i=0
  while [ "$i" -lt 50 ] && launchctl print "$DOMAIN/$JOB" >/dev/null 2>&1; do
    i=$((i + 1))
    sleep 0.1
  done
fi
launchctl bootstrap "$DOMAIN" "$HOME/Library/LaunchAgents/$JOB.plist" || die "cannot load the job"

if ! launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  echo "warning: $LABEL is not loaded; the job will skip every run until dsh web runs under it" >&2
fi

echo "installed. one check now:"
"$SCRIPT_DST" run
"$SCRIPT_DST" status
