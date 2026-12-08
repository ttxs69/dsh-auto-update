#!/bin/sh
# dsh-update.sh: keep dsh web on npm `latest` on this Mac.
#
#   dsh-update.sh run [--force]   one check; launchd runs this hourly. Installs a newer `latest` and restarts
#                                 dsh web when nothing is in flight, then probes it and rolls back if it
#                                 does not answer. --force ignores the idle check.
#   dsh-update.sh status          installed / latest / state / pinned / last change / service
#
# What it will not do:
#   - restart while a session may be in flight: any file under $DSH_HOME/sessions written in the last
#     IDLE_MIN minutes means "not now"
#   - install on top of an interrupted npm install: a hidden .dsh-* directory next to the package means
#     npm would delete part of the running tree before failing, so it stops and says so
#   - leave a bad version live: the installed tree is verified (version and web frontend), the service is
#     restarted and probed, and a version that does not answer is reinstalled at the previous version,
#     pinned together with the reason, and reported with a notification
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
STATE="$HOME_DIR/update"
LOG="$HOME_DIR/logs/update.log"
SERVICE="gui/$(id -u)/$LABEL"

mkdir -p "$STATE" "$(dirname "$LOG")"

say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >>"$LOG"; }

notify() { # best effort macOS notification; never changes the outcome
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "dsh update"' -e 'end run' "$1" >/dev/null 2>&1 || true
}

installed() { "$NODE" -p "require('$TREE/package.json').version" 2>/dev/null; }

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

tree_ok() { # version: the tree reads as this version and the web frontend is complete
  [ "$(installed)" = "$1" ] || return 1
  html="$TREE/node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html"
  [ -r "$html" ] || return 1
  refs=$(grep -o -E '(src|href)="[^"]+"' "$html" | sed -E 's/^[a-z]+="//; s/"$//' | grep -v -E '^(https?:)?//|^data:|^#|^mailto:')
  [ -n "$refs" ] || return 1
  for ref in $refs; do
    [ -e "$(dirname "$html")/${ref%%\\?*}" ] || return 1
  done
  return 0
}

port_owner() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1; }

probe() { # true once :$PORT answers 401 or 200 from a process that is not $1 (the pid from before the restart)
  i=0
  while [ "$i" -lt 60 ]; do
    code=$(curl -s --noproxy '*' -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/" 2>/dev/null || true)
    owner=$(port_owner)
    if { [ "$code" = 401 ] || [ "$code" = 200 ]; } && [ -n "$owner" ] && [ "$owner" != "$1" ]; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

restart() { launchctl kickstart -k "$SERVICE" >/dev/null 2>&1; }

rollback() { # bad previous reason
  say "$1: $3; putting $2 back and pinning $1"
  echo "$1 $3 ($(date '+%Y-%m-%d %H:%M'))" >"$STATE/pinned"
  if "$NPM" i -g --prefix "$PREFIX" "$PKG@$2" --no-audit --no-fund --loglevel=error >>"$LOG" 2>&1; then
    restart
  fi
  if probe ""; then
    say "rolled back to $2"
    notify "dsh $1 did not start; rolled back to $2"
  else
    say "CRITICAL: $2 is installed but the service does not answer on :$PORT"
    notify "dsh $1 did not start and $2 is not answering either"
  fi
  exit 1
}

run() {
  force=0
  [ "${1:-}" = "--force" ] && force=1

  if ! mkdir "$STATE/lock" 2>/dev/null; then
    holder=$(cat "$STATE/lock/pid" 2>/dev/null || true)
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
      say "another run holds the lock; skipping"
      exit 0
    fi
    rm -rf "$STATE/lock"
    mkdir "$STATE/lock" 2>/dev/null || exit 1
  fi
  echo "$$" >"$STATE/lock/pid"
  trap 'rm -rf "$STATE/lock"' EXIT
  trap 'rm -rf "$STATE/lock"; exit 1' INT TERM

  state=$(launchctl print "$SERVICE" 2>/dev/null | sed -n 's/^[[:space:]]*state = //p' | head -1)
  if [ "$state" != running ]; then
    say "service is ${state:-not loaded}; nothing to do"
    exit 0
  fi

  cur=$(installed)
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
  if ls -d "$SCOPE"/.dsh-* >/dev/null 2>&1; then
    say "npm left $(ls -d "$SCOPE"/.dsh-* | tr '\\n' ' ')next to the package; refusing to install over it"
    exit 1
  fi

  old_pid=$(port_owner)
  say "installing $latest (was ${cur:-unreadable})"
  if ! "$NPM" i -g --prefix "$PREFIX" "$PKG@$latest" --no-audit --no-fund --loglevel=error >>"$LOG" 2>&1; then
    say "npm install failed; not restarting"
    exit 1
  fi
  if ! tree_ok "$latest"; then
    if [ -z "$cur" ]; then
      say "CRITICAL: the installed tree is incomplete and the previous version is unknown"
      notify "dsh $latest is installed but incomplete; restore by hand"
      exit 1
    fi
    rollback "$latest" "$cur" "the installed tree is incomplete"
  fi
  rm -f "$STATE/pinned"
  restart
  if probe "$old_pid"; then
    say "OK: $latest is live on :$PORT"
    exit 0
  fi
  if [ -z "$cur" ]; then
    say "CRITICAL: $latest does not answer and the previous version is unknown"
    notify "dsh $latest does not answer; restore by hand"
    exit 1
  fi
  rollback "$latest" "$cur" "the service did not answer after restart"
}

state_line() { # current latest
  if [ -z "$2" ]; then
    echo "registry unreadable"
  elif [ -n "$1" ] && ! newer "$2" "$1"; then
    echo "up to date"
  elif [ "$(cut -d' ' -f1 "$STATE/pinned" 2>/dev/null)" = "$2" ]; then
    echo "$2 is pinned after a failed update"
  elif [ -n "$(find "$HOME_DIR/sessions" -type f -mmin "-$IDLE_MIN" 2>/dev/null | head -1)" ]; then
    echo "update pending: $1 -> $2, waiting for $IDLE_MIN quiet minutes"
  else
    echo "update pending: $1 -> $2, installs on the next run"
  fi
}

status() {
  cur=$(installed)
  latest=$("$NPM" view "$PKG@latest" version 2>/dev/null)
  echo "installed    ${cur:-unreadable}"
  echo "latest       ${latest:-unreadable}"
  echo "state        $(state_line "$cur" "$latest")"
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
