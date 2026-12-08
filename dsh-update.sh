#!/bin/sh
# dsh-update.sh: keep dsh web on npm `latest` on this Mac.
#
#   dsh-update.sh run [--force]   one check; launchd runs this hourly. Installs a newer `latest` and restarts
#                                 dsh web when nothing is in flight, then probes it and rolls back if it
#                                 does not answer. --force ignores the idle check.
#   dsh-update.sh status          installed / latest / state (with what to do about it) / previous / pinned / service
#
# Every step converges from whatever the last run left behind, so a run killed at any point is finished or
# undone by the next one:
#   - npm never touches the running tree. It installs into .dsh-update-staging, and the new tree is swapped
#     in with two renames. The tree that was live stays as .dsh-update-previous, which is also what a
#     rollback swaps back, with no network.
#   - a journal (from, to, pid) exists from the moment a swap starts until the target version answers. The
#     next run reads it: if the old process is still serving, the swap is undone; if nobody is being
#     served, the update is finished, and the old version is put back when it does not answer.
#   - the live tree must be complete when a run ends; if it is not, the previous tree is put back.
#   - the previous tree is kept exactly until its update is confirmed: the run after a successful one removes
#     it. Until then it is the rollback source and needs no network.
#   - journal and pinned are written to a temporary name and renamed into place.
#   - the lock names the pid that holds it. A lock whose pid is gone, or whose pid started before the lock
#     was made, is stale.
#
# Environment, all optional:
#   DSH_HOME           dsh home; sessions, state and log live under it   (default ~/.dsh)
#   DSH_UPDATE_PREFIX  npm prefix that holds @deepseek-ai/dsh            (default /opt/homebrew)
#   DSH_UPDATE_LABEL   launchd label of the dsh web service              (default com.example.dsh-web)
#   DSH_UPDATE_PORT    port dsh web answers on                           (default 3080)
#   The launchd job sets none of these. A run started by hand reads them from $DSH_HOME/update/env (one
#   KEY=value per line) unless the environment already has them.
#
# Exit status: 0 nothing to do or done; 1 this run failed (the log says whether the service answers).
set -u

HOME_DIR="${DSH_HOME:-$HOME/.dsh}"
[ -r "$HOME_DIR/update/env" ] && . "$HOME_DIR/update/env"
PREFIX="${DSH_UPDATE_PREFIX:-/opt/homebrew}"
LABEL="${DSH_UPDATE_LABEL:-com.example.dsh-web}"
PORT="${DSH_UPDATE_PORT:-3080}"
IDLE_MIN=120
NODE="$PREFIX/bin/node"
NPM="$PREFIX/bin/npm"
PKG=@deepseek-ai/dsh
SCOPE="$PREFIX/lib/node_modules/@deepseek-ai"
TREE="$SCOPE/dsh"
PREV="$SCOPE/.dsh-update-previous"
STAGE="$SCOPE/.dsh-update-staging"
FAILED="$SCOPE/.dsh-update-failed"
STATE="$HOME_DIR/update"
LOG="$HOME_DIR/logs/update.log"
SERVICE="gui/$(id -u)/$LABEL"

mkdir -p "$STATE" "$(dirname "$LOG")"

say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >>"$LOG"; }
put() { printf '%s\n' "$2" >"$1.tmp" && mv -f "$1.tmp" "$1"; }
notify() { # best effort macOS notification; never changes the outcome
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "dsh update"' -e 'end run' "$1" >/dev/null 2>&1 || true
}

version_at() { "$NODE" -p "require('$1/package.json').version" 2>/dev/null; }

tree_complete() { # root: a complete dsh tree: readable version, web frontend, every asset the frontend references
  [ -n "$(version_at "$1")" ] || return 1
  html="$1/node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html"
  [ -r "$html" ] || return 1
  refs=$(grep -o -E '(src|href)="[^"]+"' "$html" | sed -E 's/^[a-z]+="//; s/"$//' | grep -v -E '^(https?:)?//|^data:|^#|^mailto:')
  [ -n "$refs" ] || return 1
  for ref in $refs; do
    [ -e "$(dirname "$html")/${ref%%\\?*}" ] || return 1
  done
  return 0
}

tree_ok() { # version [root]: root (default the live tree) is a complete tree of exactly this version
  [ "$(version_at "${2:-$TREE}")" = "$1" ] && tree_complete "${2:-$TREE}"
}

newer() { # candidate base: true when candidate sorts after base by semver precedence
  "$NODE" -e '
    const parse = (v) => {
      const [core, pre = ""] = v.split("+")[0].split("-");
      const [x, y, z] = core.split(".").map(Number);
      return [x, y, z, pre ? pre.split(".") : []];
    };
    const [ax, ay, az, ap] = parse(process.argv[1]);
    const [bx, by, bz, bp] = parse(process.argv[2]);
    let r = ax - bx || ay - by || az - bz;
    if (!r && (!ap.length || !bp.length)) r = (ap.length ? 0 : 1) - (bp.length ? 0 : 1);
    for (let i = 0; !r && ap.length && bp.length && i < Math.max(ap.length, bp.length); i++) {
      if (ap[i] === undefined || bp[i] === undefined) {
        r = ap.length - bp.length;
      } else {
        const an = String(Number(ap[i])) === ap[i], bn = String(Number(bp[i])) === bp[i];
        r = an && bn ? Number(ap[i]) - Number(bp[i]) : an !== bn ? (an ? -1 : 1) : ap[i] < bp[i] ? -1 : ap[i] > bp[i] ? 1 : 0;
      }
    }
    process.exit(r > 0 ? 0 : 1);
  ' "$1" "$2"
}

port_owner() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1; }

answering() { # :$PORT answers 401 or 200 right now
  code=$(curl -s --noproxy '*' -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/" 2>/dev/null || true)
  { [ "$code" = 401 ] || [ "$code" = 200 ]; } && [ -n "$(port_owner)" ]
}

probe() { # true once :$PORT answers from a process that is not $1 (the pid from before the restart)
  i=0
  while [ "$i" -lt 60 ]; do
    if answering && [ "$(port_owner)" != "$1" ]; then return 0; fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

restart() { launchctl kickstart -k "$SERVICE" >/dev/null 2>&1; }

lock_holder() { # true when the lock belongs to a run that is still alive
  p=$(cat "$STATE/lock/pid" 2>/dev/null || true)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 1
  # a pid that started before the lock was made cannot be its owner (the pid was reused)
  started=$(date -j -f '%a %b %d %T %Y' "$(ps -o lstart= -p "$p" 2>/dev/null | sed -E 's/ +/ /g;s/^ //;s/ $//')" +%s 2>/dev/null) || return 1
  [ "$started" -ge "$(stat -f %m "$STATE/lock" 2>/dev/null || echo 0)" ] 2>/dev/null
}

lock() {
  if ! mkdir "$STATE/lock" 2>/dev/null; then
    if lock_holder; then
      say "another run (pid $(cat "$STATE/lock/pid")) holds the lock; skipping"
      exit 0
    fi
    sleep 1 # the owner may be between mkdir and writing its pid
    if lock_holder; then
      say "another run (pid $(cat "$STATE/lock/pid")) holds the lock; skipping"
      exit 0
    fi
    rm -rf "$STATE/lock" # stale: its owner is gone
    mkdir "$STATE/lock" 2>/dev/null || exit 1
  fi
  echo "$$" >"$STATE/lock/pid"
  trap 'rm -rf "$STATE/lock"' EXIT
  trap 'rm -rf "$STATE/lock"; exit 1' INT TERM
}

install_staged() { # version: build it beside the live tree, verify it, swap it in; the live tree becomes PREV
  rm -rf "$STAGE" "$FAILED"
  if ! "$NPM" i -g --prefix "$STAGE" "$PKG@$1" --no-audit --no-fund --loglevel=error >>"$LOG" 2>&1 ||
    ! tree_ok "$1" "$STAGE/lib/node_modules/@deepseek-ai/dsh"; then
    rm -rf "$STAGE"
    return 1
  fi
  rm -rf "$PREV"
  if ! mv "$TREE" "$PREV"; then
    rm -rf "$STAGE"
    return 1
  fi
  if ! mv "$STAGE/lib/node_modules/@deepseek-ai/dsh" "$TREE"; then
    mv "$PREV" "$TREE" || say "CRITICAL: the previous tree is at $PREV; move it back to $TREE by hand"
    rm -rf "$STAGE"
    return 1
  fi
  rm -rf "$STAGE"
  return 0
}

apply() { # target: make the live tree $1 and the service run it. 0 answered, 1 does not answer, 2 not installed
  old_pid=$(port_owner)
  if [ "$(version_at "$TREE")" != "$1" ]; then
    put "$STATE/journal" "$(version_at "$TREE") $1 $old_pid" || return 2
    if tree_ok "$1" "$PREV"; then # a rollback: the tree we need is on disk, so two renames and no network
      if ! { mv "$TREE" "$FAILED" && mv "$PREV" "$TREE"; }; then
        [ -d "$FAILED" ] && mv "$FAILED" "$TREE"
        rm -f "$STATE/journal"
        return 2
      fi
      rm -rf "$FAILED"
    elif ! install_staged "$1"; then
      rm -f "$STATE/journal"
      return 2
    fi
  fi
  restart
  if probe "$old_pid"; then return 0; fi
  return 1
}

fail() { # bad previous reason: pin $1, put $2 back, report
  say "$1: $3; putting $2 back and pinning $1"
  put "$STATE/pinned" "$1 $2 $3 ($(date '+%Y-%m-%d %H:%M'))"
  apply "$2"
  rolled_back=$? # read it now: the next command would overwrite $?
  rm -f "$STATE/journal"
  if [ "$rolled_back" = 0 ]; then
    say "rolled back to $2"
    notify "dsh $1 did not start; rolled back to $2"
  else
    say "CRITICAL: $2 could not be put back and the service does not answer on :$PORT"
    notify "dsh $1 did not start and $2 is not answering either"
  fi
  exit 1
}

reconcile() { # make the on-disk state well-formed, whatever the last run left behind
  rm -rf "$STAGE" "$FAILED" "$STATE"/*.tmp
  # The journal is removed only after the new version answered, so a previous tree without one belongs to an
  # update that was confirmed; it is 1.3 GB and the next rollback would not use it.
  if [ -d "$PREV" ] && [ ! -f "$STATE/journal" ]; then
    rm -rf "$PREV"
    say "removed the previous tree: the update it belonged to was confirmed"
  fi
  if ! tree_complete "$TREE" && tree_complete "$PREV"; then
    mv "$PREV" "$TREE" || say "CRITICAL: the previous tree is at $PREV; move it back to $TREE by hand"
    say "the live tree was incomplete; put the previous one back"
  fi
  [ -f "$STATE/journal" ] || return 0
  from=$(cut -d' ' -f1 "$STATE/journal")
  to=$(cut -d' ' -f2 "$STATE/journal")
  old_pid=$(cut -d' ' -f3 "$STATE/journal")
  if [ "$(version_at "$TREE")" != "$to" ]; then
    # the swap never happened, or the tree was put back above: only make sure what is on disk runs
    if ! answering; then
      restart
      probe "" || say "CRITICAL: $(version_at "$TREE") is on disk but the service does not answer"
    fi
  elif [ "$(port_owner)" = "$old_pid" ] && answering; then
    # the swap happened, the restart did not: the old process is still serving, so undo the swap
    if mv "$TREE" "$FAILED" && mv "$PREV" "$TREE"; then
      rm -rf "$FAILED"
      say "the last run stopped between the swap and the restart; undid the swap"
    else
      [ -d "$FAILED" ] && mv "$FAILED" "$TREE"
      say "CRITICAL: could not undo the swap; the previous tree is at $PREV"
    fi
  elif ! answering; then
    # nobody is being served: finish the update, and put the old version back when it does not answer
    if ! apply "$to"; then
      rm -f "$STATE/journal"
      fail "$to" "$from" "the service did not answer after restart"
    fi
  fi
  rm -f "$STATE/journal"
}

run() {
  force=0
  [ "${1:-}" = "--force" ] && force=1
  lock
  reconcile

  state=$(launchctl print "$SERVICE" 2>/dev/null | sed -n 's/^[[:space:]]*state = //p' | head -1)
  if [ "$state" != running ]; then
    say "service is ${state:-not loaded}; nothing to do"
    exit 0
  fi

  cur=$(version_at "$TREE")
  latest=$("$NPM" view "$PKG@latest" version 2>/dev/null)
  if [ -z "$latest" ]; then
    say "cannot read latest from the registry; skipping"
    exit 0
  fi
  if [ -n "$cur" ] && ! newer "$latest" "$cur"; then
    say "up to date: $cur (latest $latest)"
    exit 0
  fi
  if [ "$(cut -d' ' -f1 "$STATE/pinned" 2>/dev/null)" = "$latest" ]; then
    say "$latest is pinned after a failed update; skipping"
    exit 0
  fi
  if [ "$force" != 1 ] && [ -n "$(find "$HOME_DIR/sessions" -type f -mmin "-$IDLE_MIN" 2>/dev/null | head -1)" ]; then
    say "sessions were written in the last $IDLE_MIN minutes; deferring ${cur:-unreadable} -> $latest"
    exit 0
  fi

  say "installing $latest (was ${cur:-unreadable})"
  apply "$latest"
  case $? in
    0)
      rm -f "$STATE/pinned" "$STATE/journal"
      say "OK: $latest is live on :$PORT"
      exit 0
      ;;
    2)
      say "the install did not complete; the service is untouched"
      exit 1
      ;;
  esac
  if [ -z "$cur" ]; then
    rm -f "$STATE/journal"
    say "CRITICAL: $latest does not answer and the previous version is unknown"
    notify "dsh $latest does not answer; restore by hand"
    exit 1
  fi
  fail "$latest" "$cur" "the service did not answer after restart"
}

state_line() { # current latest: the verdict, then what to do about it
  if [ -f "$STATE/journal" ]; then
    echo "the last run was interrupted; the next run finishes or undoes it"
  elif lock_holder; then
    echo "another run is in progress"
  elif [ -z "$2" ]; then
    echo "registry unreadable; the next run retries"
  elif [ -n "$1" ] && ! newer "$2" "$1"; then
    echo "up to date"
  elif [ "$(cut -d' ' -f1 "$STATE/pinned" 2>/dev/null)" = "$2" ]; then
    echo "$2 is pinned after a failed update; to retry it: rm $STATE/pinned"
  elif [ -n "$(find "$HOME_DIR/sessions" -type f -mmin "-$IDLE_MIN" 2>/dev/null | head -1)" ]; then
    echo "update pending: $1 -> $2, waiting for $IDLE_MIN quiet minutes (or: dsh-update.sh run --force)"
  else
    echo "update pending: $1 -> $2, installs on the next run"
  fi
}

status() {
  cur=$(version_at "$TREE")
  latest=$("$NPM" view "$PKG@latest" version 2>/dev/null)
  echo "installed    ${cur:-unreadable}"
  echo "latest       ${latest:-unreadable}"
  echo "state        $(state_line "$cur" "$latest")"
  if [ -d "$PREV" ]; then
    echo "previous     $(version_at "$PREV") ($(du -sh "$PREV" 2>/dev/null | cut -f1), removed on the next run)"
  else
    echo "previous     none"
  fi
  echo "pinned       $(cat "$STATE/pinned" 2>/dev/null)"
  echo "last change  $(grep -v -E 'up to date|deferring|cannot read|holds the lock|nothing to do' "$LOG" 2>/dev/null | tail -n 1)"
  echo "service      $LABEL: $(launchctl print "$SERVICE" 2>/dev/null | sed -n 's/^[[:space:]]*state = //p' | head -1)"
  echo "log          $LOG"
}

case "${1:-}" in
  run) shift; run "$@" ;;
  status) status ;;
  *) sed -n '4,7p' "$0" | sed -E 's/^# ?//'; exit 2 ;;
esac
