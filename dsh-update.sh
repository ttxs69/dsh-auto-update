#!/bin/sh
# dsh-update.sh: keep the installed DSH on the newest version of a registry channel, restart "dsh web" to pick
# it up, and put the previous version back when the new one does not answer.
#
#   dsh-update.sh run [--force]   one check: update and restart when the channel is newer and nothing is in flight
#   dsh-update.sh check           print installed / channel / service / state; changes nothing
#   dsh-update.sh status          launchd state of this job, the state file, the last log lines
#   dsh-update.sh install         copy the plist into ~/Library/LaunchAgents and load the hourly job
#   dsh-update.sh uninstall       unload the job and remove the plist copy (script, state and log stay)
#   dsh-update.sh log             tail -f the log
#
# Why it is not "npm i -g latest && restart":
#   - A restart kills every in-flight session, so the update waits until nothing under ~/.dsh/sessions has been
#     written for DSH_UPDATE_IDLE_MIN minutes (default 120). No idle window means no update; a notification goes
#     out once after DSH_UPDATE_ALERT_HOURS (default 48) and "run --force" overrides the guard.
#   - The service is never stopped for the install. npm replaces the package tree under the running process; the
#     version is read back from disk and the new binary is smoke-tested before anything is restarted.
#   - After the restart the HTTP wall on 127.0.0.1:$PORT must answer 401 or 200 and the port must belong to a dsh
#     process that is not the one from before the restart. Otherwise the previous version is reinstalled, the
#     service is restarted again, and the bad version
#     is pinned (state key skip) so later runs do not retry it. A failed npm install is not pinned: that is a
#     network problem and is retried on the next run.
#   - "Newer" is semver order, not "!=": a newer prerelease already on the machine is never downgraded.
#   - The state key pending records the version being installed. A run that dies between install and restart
#     leaves it set, and the next run finishes the restart instead of assuming the service caught up.
#   - A tree that no longer reads (package.json gone, binary does not run) is repaired with last_good.
#   - This is its own LaunchAgent because it has to outlive the restart it performs.
#
# Tunables (environment). install.sh writes every one of them into the plist, so the launchd job never depends
# on these defaults; they only apply to runs started by hand.
#   DSH_UPDATE_CHANNEL       registry dist-tag to track                         (default latest)
#   DSH_UPDATE_IDLE_MIN      minutes of session silence required               (default 120)
#   DSH_UPDATE_ALERT_HOURS   hours of deferral before one notification         (default 48)
#   DSH_UPDATE_LABEL         launchd label of the service to restart           (default com.example.dsh-web)
#   DSH_UPDATE_JOB_LABEL     launchd label of this job                         (default com.example.dsh-update)
#   DSH_UPDATE_PORT          port the service answers on                       (default 3080)
#   DSH_UPDATE_PREFIX        npm prefix that holds the package                 (default /opt/homebrew)
#   DSH_UPDATE_NODE          absolute node                                     (default: node on PATH)
#   DSH_UPDATE_NPM           absolute npm                                      (default: npm on PATH)
#   DSH_UPDATE_SESSIONS_DIR  session tree watched for activity                 (default ~/.dsh/sessions)
#   DSH_UPDATE_STATE_DIR     state file and lock                               (default ~/.dsh/update)
#   DSH_UPDATE_LOG           log file                                          (default ~/.dsh/logs/update.log)
#   DSH_UPDATE_PLIST         plist that "install" copies and loads             (default ~/.dsh/launchd/<job label>.plist)
#   DSH_UPDATE_HEALTH_CMD    command that exits 0 when the service is healthy  (default: built-in HTTP probe)
#
# Exit status: 0 = nothing to do, or done; 1 = this run failed (the log says whether the service still answers).
set -u

[ -n "${HOME:-}" ] || { echo "error: HOME is not set" >&2; exit 2; }

PKG='@deepseek-ai/dsh'
SERVICE_LABEL="${DSH_UPDATE_LABEL:-com.example.dsh-web}"
JOB_LABEL="${DSH_UPDATE_JOB_LABEL:-com.example.dsh-update}"
CHANNEL="${DSH_UPDATE_CHANNEL:-latest}"
IDLE_MIN="${DSH_UPDATE_IDLE_MIN:-120}"
ALERT_HOURS="${DSH_UPDATE_ALERT_HOURS:-48}"
PORT="${DSH_UPDATE_PORT:-3080}"
PREFIX="${DSH_UPDATE_PREFIX:-/opt/homebrew}"
NODE="${DSH_UPDATE_NODE:-$(command -v node 2>/dev/null || echo /opt/homebrew/bin/node)}"
NPM="${DSH_UPDATE_NPM:-$(command -v npm 2>/dev/null || echo /opt/homebrew/bin/npm)}"
SESSIONS="${DSH_UPDATE_SESSIONS_DIR:-$HOME/.dsh/sessions}"
STATE_DIR="${DSH_UPDATE_STATE_DIR:-$HOME/.dsh/update}"
LOG="${DSH_UPDATE_LOG:-$HOME/.dsh/logs/update.log}"
HEALTH_CMD="${DSH_UPDATE_HEALTH_CMD:-}"
PLIST_SRC="${DSH_UPDATE_PLIST:-$HOME/.dsh/launchd/$JOB_LABEL.plist}"
PLIST_DST="$HOME/Library/LaunchAgents/$JOB_LABEL.plist"
DOMAIN="gui/$(id -u)"
TREE="$PREFIX/lib/node_modules/$PKG"
BIN="$TREE/lib/bin.js"
STATE="$STATE_DIR/state.env"
LOCK="$STATE_DIR/lock"
TMP="${TMPDIR:-/tmp}/dsh-update.$$.tmp"
ERR="${TMPDIR:-/tmp}/dsh-update.$$.err"
OLD_PID=""

case "$LOCK" in */lock) ;; *) echo "error: bad state dir '$STATE_DIR'" >&2; exit 2 ;; esac

say() {
  line="$(date '+%Y-%m-%d %H:%M:%S') $*"
  echo "$line" >>"$LOG" 2>/dev/null || echo "$line" >&2
  [ -t 1 ] && echo "$line"
  return 0
}

die() { echo "error: $*" >&2; exit 2; }

cleanup() { rm -f "$TMP" "$ERR"; lock_drop; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

rotate_log() {
  [ -f "$LOG" ] || return 0
  size=$(wc -c <"$LOG" 2>/dev/null | tr -d ' ')
  case "$size" in '' | *[!0-9]*) return 0 ;; esac
  [ "$size" -gt 1048576 ] || return 0
  mv -f "$LOG" "$LOG.1" 2>/dev/null || true
}

state_get() { # key
  [ -f "$STATE" ] || return 0
  sed -n "s/^$1=//p" "$STATE" 2>/dev/null | tail -1
}

state_put() { # key=value ...
  mkdir -p "$STATE_DIR" || return 1
  keys=""
  for kv in "$@"; do keys="$keys${keys:+|}${kv%%=*}"; done
  tmp="$STATE.tmp.$$"
  if [ -f "$STATE" ]; then
    awk -v keys="^($keys)=" '!($0 ~ keys)' "$STATE" >"$tmp" 2>/dev/null || : >"$tmp"
  else
    : >"$tmp"
  fi
  for kv in "$@"; do echo "$kv" >>"$tmp"; done
  mv -f "$tmp" "$STATE"
}

lock_take() {
  mkdir -p "$STATE_DIR" 2>/dev/null || return 1
  if mkdir "$LOCK" 2>/dev/null; then
    echo "$$" >"$LOCK/pid"
    return 0
  fi
  holder=$(cat "$LOCK/pid" 2>/dev/null || true)
  case "$holder" in '' | *[!0-9]*) holder="" ;; esac
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    return 1
  fi
  say "clearing a stale lock (pid ${holder:-unknown})"
  rm -rf "$LOCK"
  mkdir "$LOCK" 2>/dev/null || return 1
  echo "$$" >"$LOCK/pid"
  return 0
}

lock_drop() {
  [ -d "$LOCK" ] || return 0
  [ "$(cat "$LOCK/pid" 2>/dev/null || true)" = "$$" ] || return 0
  rm -rf "$LOCK"
}

installed_version() { # empty when the tree does not read
  [ -f "$TREE/package.json" ] || return 0
  "$NODE" -e 'try{process.stdout.write(require(process.argv[1]).version||"")}catch(e){}' "$TREE/package.json" 2>/dev/null
}

smoke_ok() { "$NODE" "$BIN" --version >/dev/null 2>&1; }

tree_stamp() { stat -f '%m' "$TREE" 2>/dev/null || echo none; }

channel_version() { # the version behind the dist-tag; non-zero when the registry cannot be read
  v=$("$NPM" view "$PKG@$CHANNEL" version --fetch-retries=1 --fetch-timeout=30000 2>"$ERR") || return 1
  printf '%s' "$v" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' || return 1
  printf '%s' "$v"
}

is_newer() { # candidate base: 0 when candidate sorts strictly after base (semver precedence)
  "$NODE" -e '
    const parse = (v) => {
      const [core, pre = ""] = v.split("+")[0].split("-");
      const [x, y, z] = core.split(".").map(Number);
      return { x, y, z, pre: pre ? pre.split(".") : [] };
    };
    const cmp = (p, q) => {
      const pn = String(Number(p)) === p, qn = String(Number(q)) === q;
      if (pn && qn) return Number(p) - Number(q);
      if (pn !== qn) return pn ? -1 : 1;
      return p < q ? -1 : p > q ? 1 : 0;
    };
    const a = parse(process.argv[1]), b = parse(process.argv[2]);
    let r = a.x - b.x || a.y - b.y || a.z - b.z;
    if (r === 0 && (!a.pre.length || !b.pre.length)) {
      r = (a.pre.length ? 0 : 1) - (b.pre.length ? 0 : 1);
    } else if (r === 0) {
      for (let i = 0; !r && i < Math.max(a.pre.length, b.pre.length); i++) {
        if (a.pre[i] === undefined || b.pre[i] === undefined) r = a.pre.length - b.pre.length;
        else r = cmp(a.pre[i], b.pre[i]);
      }
    }
    process.exit(r > 0 ? 0 : 1);
  ' "$1" "$2"
}

service_state() {
  launchctl print "$DOMAIN/$SERVICE_LABEL" 2>/dev/null | sed -n 's/^[[:space:]]*state = //p' | head -1
}

port_owner() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1; }

service_restart() { # remembers who owned the port, so the health probe can insist on a new process
  OLD_PID=$(port_owner)
  launchctl kickstart -k "$DOMAIN/$SERVICE_LABEL" >/dev/null 2>&1
}

health_ok() { # 0 once the service answers; up to 60 tries, one second apart
  i=0
  while [ "$i" -lt 60 ]; do
    if [ -n "$HEALTH_CMD" ]; then
      sh -c "$HEALTH_CMD" >/dev/null 2>&1 && return 0
    else
      code=$(curl -s --noproxy '*' -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/" 2>/dev/null || true)
      if [ "$code" = "401" ] || [ "$code" = "200" ]; then
        owner=$(port_owner)
        # Still owned by the process from before the restart: the new one has not taken over yet.
        if [ -z "$OLD_PID" ] || [ "$owner" != "$OLD_PID" ]; then
          case "$(ps -o command= -p "${owner:-0}" 2>/dev/null)" in
            *bin.js*) return 0 ;;
          esac
        fi
      fi
    fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

idle_ok() { # 0 when nothing under the session tree was written in the last IDLE_MIN minutes
  case "$IDLE_MIN" in '' | *[!0-9]*) return 0 ;; esac
  [ "$IDLE_MIN" -gt 0 ] || return 0
  [ -d "$SESSIONS" ] || return 0
  find "$SESSIONS" -type f -mmin "-$IDLE_MIN" -print >"$TMP" 2>/dev/null || return 1
  [ ! -s "$TMP" ]
}

idle_reason() {
  printf 'session tree busy (%s)' "$(head -1 "$TMP" 2>/dev/null | sed "s|$HOME|~|")"
}

notify() { # best effort macOS notification; never changes the outcome
  command -v osascript >/dev/null 2>&1 || return 0
  osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "dsh update"' -e 'end run' "$1" >/dev/null 2>&1 || true
  return 0
}

install_version() { # version
  say "npm install $PKG@$1 into $PREFIX"
  if ! "$NPM" i -g --prefix "$PREFIX" "$PKG@$1" --prefer-offline --no-audit --no-fund --loglevel=error \
      --fetch-retries=2 --fetch-timeout=120000 >"$TMP" 2>&1; then
    say "npm install failed: $(tail -n 2 "$TMP" | paste -sd' ' - | cut -c1-300)"
    return 1
  fi
  got=$(installed_version)
  if [ "$got" != "$1" ]; then
    say "tree reports version '$got' after installing '$1'"
    return 1
  fi
  if ! "$NODE" "$BIN" --version >"$TMP" 2>&1; then
    say "installed binary does not run: $(tail -n 2 "$TMP" | paste -sd' ' - | cut -c1-300)"
    return 1
  fi
  return 0
}

update_to() { # target previous
  before=$(tree_stamp)
  state_put "pending=$1"
  if ! install_version "$1"; then
    if [ "$(tree_stamp)" = "$before" ] && smoke_ok; then
      say "install of $1 failed before the tree was touched; service left running on $2"
      state_put "pending=" "last_good=$2"
      return 1
    fi
    say "install of $1 left the tree unusable; restoring $2"
    if install_version "$2" && service_restart && health_ok; then
      say "OK: $2 restored and answering"
      state_put "pending=" "last_good=$2"
      notify "dsh update to $1 failed; restored $2"
      return 1
    fi
    if health_ok; then
      say "restore of $2 failed, but the service still answers on :$PORT"
      state_put "pending=" "last_good=$2"
      return 1
    fi
    say "CRITICAL: could not restore $2 and the service does not answer"
    notify "dsh update failed and the service is down"
    return 1
  fi

  say "restarting $SERVICE_LABEL into $1"
  service_restart
  if health_ok; then
    say "OK: $1 live and answering on :$PORT"
    state_put "pending=" "last_good=$1" "skip=" "defer_since=" "alerted="
    return 0
  fi

  say "$1 installed but the service does not answer; rolling back to $2"
  state_put "skip=$1"
  if install_version "$2" && service_restart && health_ok; then
    say "ROLLED BACK: $2 live; $1 pinned as failed"
    state_put "pending=" "last_good=$2"
    notify "dsh $1 failed its health check; rolled back to $2"
    return 1
  fi
  say "CRITICAL: rollback to $2 did not bring the service back"
  notify "dsh rollback failed; the service is down"
  return 1
}

defer() { # current target
  now=$(date +%s)
  since=$(state_get defer_since)
  case "$since" in '' | *[!0-9]*) since=$now; state_put "defer_since=$since" ;; esac
  hours=$(((now - since) / 3600))
  say "update $1 -> $2 deferred: $(idle_reason); pending ${hours}h"
  if [ "$hours" -ge "$ALERT_HOURS" ] && [ "$(state_get alerted)" != "$2" ]; then
    state_put "alerted=$2"
    notify "dsh $2 has waited ${hours}h for an idle window"
  fi
}

cmd_run() {
  force=0
  [ "${1:-}" = "--force" ] && force=1
  rotate_log
  if ! lock_take; then
    say "another run holds the lock; skipping"
    exit 0
  fi

  st=$(service_state)
  if [ -z "$st" ]; then
    say "$SERVICE_LABEL is not loaded; nothing to do"
    exit 0
  fi
  if [ "$st" != "running" ]; then
    say "$SERVICE_LABEL is not running (launchd state: $st); skipping"
    exit 0
  fi

  cur=$(installed_version)
  if [ -z "$cur" ] || ! smoke_ok; then
    good=$(state_get last_good)
    if [ -z "$good" ]; then
      say "CRITICAL: install tree is broken (version '${cur:-unreadable}') and no last_good is recorded; repair by hand"
      notify "dsh install tree is broken; manual repair needed"
      exit 1
    fi
    say "install tree is broken (version '${cur:-unreadable}'); repairing with last_good $good"
    if install_version "$good" && service_restart && health_ok; then
      say "OK: repaired, $good live"
      state_put "pending=" "last_good=$good"
      exit 0
    fi
    say "CRITICAL: repair with $good did not bring the service back"
    notify "dsh repair failed; the service needs a manual start"
    exit 1
  fi

  pending=$(state_get pending)
  if [ -n "$pending" ] && [ "$pending" = "$cur" ]; then
    if [ "$force" != 1 ] && ! idle_ok; then
      say "restart into $cur (left pending by an earlier run) deferred: $(idle_reason)"
      exit 0
    fi
    say "finishing an interrupted update: restarting into $cur"
    service_restart
    if health_ok; then
      say "OK: $cur live and answering on :$PORT"
      state_put "pending=" "last_good=$cur"
      exit 0
    fi
    good=$(state_get last_good)
    if [ -z "$good" ] || [ "$good" = "$cur" ]; then
      say "CRITICAL: $cur does not answer and there is no other version to fall back to"
      notify "dsh $cur is not answering; manual intervention needed"
      exit 1
    fi
    state_put "skip=$cur"
    if install_version "$good" && service_restart && health_ok; then
      say "ROLLED BACK: $good live; $cur pinned as failed"
      state_put "pending=" "last_good=$good"
      notify "dsh $cur failed its health check; rolled back to $good"
      exit 1
    fi
    say "CRITICAL: rollback to $good did not bring the service back"
    notify "dsh rollback failed; the service is down"
    exit 1
  fi

  latest=$(channel_version) || {
    say "cannot read $CHANNEL from the registry: $(tail -n 1 "$ERR" 2>/dev/null | cut -c1-200)"
    exit 0
  }
  if ! is_newer "$latest" "$cur"; then
    say "up to date: installed $cur, $CHANNEL $latest"
    state_put "last_good=$cur" "pending=" "defer_since=" "alerted="
    exit 0
  fi
  if [ "$(state_get skip)" = "$latest" ]; then
    say "$CHANNEL $latest is newer than $cur but pinned as failed; skipping"
    exit 0
  fi
  if [ "$force" != 1 ] && ! idle_ok; then
    defer "$cur" "$latest"
    exit 0
  fi
  if update_to "$latest" "$cur"; then exit 0; fi
  exit 1
}

cmd_check() {
  cur=$(installed_version)
  printf 'installed   %s\n' "${cur:-<unreadable>}"
  if latest=$(channel_version); then
    printf '%-11s %s\n' "$CHANNEL" "$latest"
  else
    printf '%-11s %s\n' "$CHANNEL" "<unavailable>"
  fi
  printf 'service     %s (%s)\n' "$SERVICE_LABEL" "$(service_state)"
  if idle_ok; then printf 'idle guard  %s min, idle now\n' "$IDLE_MIN"; else printf 'idle guard  %s min, busy now\n' "$IDLE_MIN"; fi
  printf 'state       %s\n' "$(cat "$STATE" 2>/dev/null | tr '\n' ' ')"
  if [ -n "$cur" ] && [ -n "${latest:-}" ] && is_newer "$latest" "$cur"; then
    printf 'update      %s -> %s\n' "$cur" "$latest"
  else
    printf 'update      none\n'
  fi
}

cmd_status() {
  printf 'job         %s\n' "$JOB_LABEL"
  if launchctl print "$DOMAIN/$JOB_LABEL" >/dev/null 2>&1; then
    launchctl print "$DOMAIN/$JOB_LABEL" | grep -E '^[[:space:]]*(state|runs|last exit code) =' | sed 's/^[[:space:]]*/  /'
  else
    printf '  not loaded\n'
  fi
  cmd_check
  printf 'log         %s\n' "$LOG"
  [ -f "$LOG" ] && tail -n 5 "$LOG" | sed 's/^/  /'
  return 0
}

cmd_install() {
  [ -f "$PLIST_SRC" ] || die "missing $PLIST_SRC"
  [ -x "$NODE" ] || die "$NODE is not executable"
  [ -x "$NPM" ] || die "$NPM is not executable"
  if launchctl print "$DOMAIN/$JOB_LABEL" >/dev/null 2>&1; then
    echo "$JOB_LABEL is already loaded; run it now with: launchctl kickstart -k $DOMAIN/$JOB_LABEL"
    exit 0
  fi
  mkdir -p "$HOME/Library/LaunchAgents" "$(dirname "$LOG")" "$STATE_DIR"
  touch "$LOG" && chmod 600 "$LOG"
  cp "$PLIST_SRC" "$PLIST_DST" && chmod 600 "$PLIST_DST" || die "cannot install $PLIST_DST"
  if ! launchctl bootstrap "$DOMAIN" "$PLIST_DST"; then
    rm -f "$PLIST_DST"
    die "bootstrap failed; removed $PLIST_DST"
  fi
  sleep 3
  exec "$0" status
}

cmd_uninstall() {
  if launchctl print "$DOMAIN/$JOB_LABEL" >/dev/null 2>&1; then launchctl bootout "$DOMAIN/$JOB_LABEL"; fi
  rm -f "$PLIST_DST"
  echo "removed $PLIST_DST; script, state and log are kept"
}

case "${1:-}" in
  run) shift; cmd_run "$@" ;;
  check) cmd_check ;;
  status) cmd_status ;;
  install) cmd_install ;;
  uninstall) cmd_uninstall ;;
  log) exec tail -n 40 -f "$LOG" ;;
  *) # Usage is the comment block above; keep the line range in sync with it.
    sed -n '5,10p' "$0" | sed -E 's/^# ?//'
    exit 2
    ;;
esac
