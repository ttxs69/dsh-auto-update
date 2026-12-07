#!/bin/sh
# drill.sh: end-to-end check of dsh-update.sh against a throwaway dsh install and a throwaway launchd service.
#
#   ./drill.sh          run every phase, print PASS or FAIL per phase, then remove the sandbox
#   KEEP=1 ./drill.sh   keep the sandbox and the drill service for inspection
#
# Nothing under ~/.dsh is touched: the npm prefix, DSH_HOME, state, log and session tree all live in a temp dir,
# and the updater is only ever called as "dsh-update.sh run" with DSH_UPDATE_* pointing there.
#
# Needs macOS with launchd, node, npm, curl, lsof, and access to the npm registry. It installs real dsh versions
# (about 1.4 GB each, six installs) into the sandbox prefix and boots a real dsh web on a spare port.
#
# Knobs: DRILL_PORT [34567], DRILL_LABEL [com.example.dsh-update-drill], DSH_UPDATE_CHANNEL [latest].
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
UPDATER="$HERE/dsh-update.sh"
PKG='@deepseek-ai/dsh'
PORT="${DRILL_PORT:-34567}"
LABEL="${DRILL_LABEL:-com.example.dsh-update-drill}"
CHANNEL="${DSH_UPDATE_CHANNEL:-latest}"
KEEP="${KEEP:-0}"
DOMAIN="gui/$(id -u)"
TARGET="$DOMAIN/$LABEL"

pass=0
fail=0

die() { echo "error: $*" >&2; exit 1; }
ok() { pass=$((pass + 1)); echo "PASS  $1"; }
bad() { fail=$((fail + 1)); echo "FAIL  $1"; }
check() { # description expected actual
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$2', got '$3'"; fi
}
logged() { # description pattern
  if grep -qF -- "$2" "$LOG" 2>/dev/null; then ok "$1"; else bad "$1: log has no '$2'"; fi
}
state_get() { sed -n "s/^$1=//p" "$STATE/state.env" 2>/dev/null | tail -1; }
state_is() { # key value
  if grep -qx -- "$1=$2" "$STATE/state.env" 2>/dev/null; then
    ok "state $1=$2"
  else
    bad "state $1: expected '$2', got '$(state_get "$1")'"
  fi
}
gate() { [ "$fail" = 0 ] || { echo "stopping: an earlier phase failed"; exit 1; }; }
tree_version() { "$NODE" -p "require('$PKGJSON').version" 2>/dev/null || echo unreadable; }
svc_pid() { launchctl print "$TARGET" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1; }
svc_runs() { launchctl print "$TARGET" 2>/dev/null | sed -n 's/^[[:space:]]*runs = //p' | head -1; }
svc_state() { launchctl print "$TARGET" 2>/dev/null | sed -n 's/^[[:space:]]*state = //p' | head -1; }
reset_log() { : >"$LOG"; }

wait_healthy() {
  i=0
  while [ "$i" -lt 60 ]; do
    code=$(curl -s --noproxy '*' -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/" 2>/dev/null || true)
    if [ "$code" = 401 ] || [ "$code" = 200 ]; then return 0; fi
    i=$((i + 1))
    sleep 1
  done
  return 1
}

npm_install() { # version
  "$NPM" i -g --prefix "$PREFIX" "$PKG@$1" --prefer-offline --no-audit --no-fund --loglevel=error >"$SANDBOX/npm.log" 2>&1
}

updater() { # [args]; prints the exit status; the drill log is truncated first
  reset_log
  rc=0
  "$UPDATER" run "$@" >/dev/null 2>&1 || rc=$?
  echo "$rc"
}

[ "$(uname -s)" = Darwin ] || die "macOS only: the drill drives launchd"
[ -f "$UPDATER" ] || die "missing $UPDATER"
NODE=$(command -v node 2>/dev/null || true)
NPM=$(command -v npm 2>/dev/null || true)
[ -n "$NODE" ] || die "node not found"
[ -n "$NPM" ] || die "npm not found"
if launchctl print "$TARGET" >/dev/null 2>&1; then die "$LABEL is already loaded; boot it out or set DRILL_LABEL"; fi
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t >/dev/null 2>&1; then die "port $PORT is in use; set DRILL_PORT"; fi

SANDBOX=$(mktemp -d /tmp/dsh-update-drill.XXXXXX) || die "cannot create the sandbox"
cleanup() {
  launchctl bootout "$TARGET" >/dev/null 2>&1 || true
  if [ "$KEEP" = 1 ]; then
    echo "kept: $SANDBOX"
    return 0
  fi
  case "$SANDBOX" in
    /tmp/dsh-update-drill.*) rm -rf "$SANDBOX" ;;
    *) echo "refusing to remove $SANDBOX" >&2 ;;
  esac
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PREFIX="$SANDBOX/prefix"
PKGJSON="$PREFIX/lib/node_modules/@deepseek-ai/dsh/package.json"
STATE="$SANDBOX/state"
LOG="$SANDBOX/update.log"
SESS="$SANDBOX/sessions"
mkdir -p "$PREFIX" "$STATE" "$SESS" "$SANDBOX/home"
export DSH_UPDATE_LABEL="$LABEL"
export DSH_UPDATE_PORT="$PORT"
export DSH_UPDATE_PREFIX="$PREFIX"
export DSH_UPDATE_STATE_DIR="$STATE"
export DSH_UPDATE_LOG="$LOG"
export DSH_UPDATE_SESSIONS_DIR="$SESS"
export DSH_UPDATE_CHANNEL="$CHANNEL"
export DSH_UPDATE_NODE="$NODE"
export DSH_UPDATE_NPM="$NPM"
export DRILL_NODE="$NODE"
export DRILL_NPM="$NPM"
export DRILL_PKG_JSON="$PKGJSON"
: >"$LOG"

echo "== setup =="
TARGET_VERSION=$("$NPM" view "$PKG@$CHANNEL" version 2>/dev/null)
[ -n "$TARGET_VERSION" ] || die "cannot read $CHANNEL from the registry"
awk '/^is_newer\(\)/{f=1} f{print} f&&/^}/{exit}' "$UPDATER" >"$SANDBOX/is_newer.sh" || die "cannot extract is_newer"
. "$SANDBOX/is_newer.sh"
BASE=""
"$NPM" view "$PKG" versions --json 2>/dev/null |
  "$NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const v of JSON.parse(s))console.log(v)})' >"$SANDBOX/versions.txt"
while read -r v; do
  if is_newer "$TARGET_VERSION" "$v"; then BASE="$v"; fi
done <"$SANDBOX/versions.txt"
[ -n "$BASE" ] || die "no published version is older than $TARGET_VERSION; nothing to upgrade from"
echo "base $BASE, target $TARGET_VERSION, port $PORT, label $LABEL"

npm_install "$BASE" || die "cannot install $BASE into the sandbox prefix (see $SANDBOX/npm.log)"
check "sandbox holds $BASE" "$BASE" "$(tree_version)"
cat >"$SANDBOX/service.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$NODE</string>
        <string>$PREFIX/lib/node_modules/@deepseek-ai/dsh/lib/bin.js</string>
        <string>--profile</string>
        <string>web</string>
        <string>--no-open</string>
        <string>--port</string>
        <string>$PORT</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$SANDBOX</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$HOME</string>
        <key>DSH_HOME</key>
        <string>$SANDBOX/home</string>
        <key>PATH</key>
        <string>$(dirname "$NODE"):/usr/bin:/bin:/usr/sbin:/sbin</string>
        <key>LANG</key>
        <string>en_US.UTF-8</string>
    </dict>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>StandardOutPath</key>
    <string>$SANDBOX/web.log</string>
    <key>StandardErrorPath</key>
    <string>$SANDBOX/web.log</string>
</dict>
</plist>
PLIST
launchctl bootstrap "$DOMAIN" "$SANDBOX/service.plist" >/dev/null 2>&1 || die "cannot bootstrap the drill service"
wait_healthy || die "the drill service did not answer on :$PORT (see $SANDBOX/web.log)"
ok "drill service answers on :$PORT"

echo "== 1. semver order =="
gate
semver_ok=1
t() {
  if is_newer "$1" "$2"; then r=newer; else r=not-newer; fi
  [ "$r" = "$3" ] || semver_ok=0
}
t 0.2.2-rc.5 0.2.2-rc.4 newer
t 0.2.2-rc.4 0.2.2-rc.5 not-newer
t 0.2.2-rc.10 0.2.2-rc.9 newer
t 0.2.2-rc.5 0.2.2-rc.5 not-newer
t 0.2.2 0.2.2-rc.5 newer
t 0.2.2-rc.5 0.2.2 not-newer
t 0.2.3-alpha.4 0.2.2-rc.5 newer
t 0.2.2-rc.5 0.2.3-alpha.4 not-newer
t 0.2.2-alpha.1 0.2.2-rc.1 not-newer
t 0.3.0 0.2.9 newer
check "is_newer follows semver precedence on 10 pairs" 1 "$semver_ok"

echo "== 2. idle guard defers while a session was just written =="
gate
: >"$SESS/session.fake"
check "exit status 0" 0 "$(updater)"
logged "log says deferred" "deferred: session tree busy"
if [ -n "$(state_get defer_since)" ]; then ok "state records defer_since"; else bad "state has no defer_since"; fi

echo "== 3. --force upgrades and restarts =="
gate
pid_before=$(svc_pid)
check "exit status 0" 0 "$(updater --force)"
logged "log says the new version is live" "OK: $TARGET_VERSION live and answering"
check "tree is $TARGET_VERSION" "$TARGET_VERSION" "$(tree_version)"
if [ "$pid_before" != "$(svc_pid)" ]; then ok "service pid changed"; else bad "service pid did not change"; fi
state_is last_good "$TARGET_VERSION"
state_is defer_since ""
rm -f "$SESS/session.fake"

echo "== 4. an unhealthy new version is rolled back and pinned =="
gate
npm_install "$BASE" || die "cannot reset the sandbox to $BASE"
launchctl kickstart -k "$TARGET" >/dev/null 2>&1
wait_healthy || die "the drill service did not come back on $BASE"
rm -f "$STATE/state.env"
reset_log
rc=0
DSH_UPDATE_HEALTH_CMD="sh $HERE/drill/health-seam.sh $BASE" "$UPDATER" run >/dev/null 2>&1 || rc=$?
check "exit status 1" 1 "$rc"
logged "log says rolled back" "ROLLED BACK: $BASE live; $TARGET_VERSION pinned as failed"
check "tree is $BASE" "$BASE" "$(tree_version)"
state_is skip "$TARGET_VERSION"
state_is last_good "$BASE"
state_is pending ""
if wait_healthy; then ok "service answers after the rollback"; else bad "service does not answer after the rollback"; fi

echo "== 5. a pinned version is not retried =="
gate
check "exit status 0" 0 "$(updater)"
logged "log says pinned" "pinned as failed; skipping"
check "tree is still $BASE" "$BASE" "$(tree_version)"

echo "== 6. an npm failure before the tree is touched leaves the service alone =="
gate
sed -i '' '/^skip=/d' "$STATE/state.env"
pid_before=$(svc_pid)
runs_before=$(svc_runs)
reset_log
rc=0
DSH_UPDATE_NPM="$HERE/drill/npm-fake.sh" "$UPDATER" run >/dev/null 2>&1 || rc=$?
check "exit status 1" 1 "$rc"
logged "log says the tree was untouched" "failed before the tree was touched"
check "service pid unchanged" "$pid_before" "$(svc_pid)"
check "launchd runs unchanged" "$runs_before" "$(svc_runs)"
if [ -z "$(state_get skip)" ]; then ok "a network failure does not pin the version"; else bad "version pinned after a network failure"; fi

echo "== 7. a broken tree is repaired with last_good =="
gate
rm -f "$PKGJSON"
check "exit status 0" 0 "$(updater)"
logged "log says repaired" "OK: repaired, $BASE live"
check "tree is $BASE" "$BASE" "$(tree_version)"
if wait_healthy; then ok "service answers after the repair"; else bad "service does not answer after the repair"; fi

echo "== 8. a restart left pending by a dead run is finished =="
gate
sed -i '' "s/^pending=.*/pending=$BASE/" "$STATE/state.env"
pid_before=$(svc_pid)
check "exit status 0" 0 "$(updater)"
logged "log says finishing" "finishing an interrupted update: restarting into $BASE"
state_is pending ""
if [ "$pid_before" != "$(svc_pid)" ]; then ok "service pid changed"; else bad "service pid did not change"; fi

echo "== 9. a stopped service is left alone =="
gate
launchctl kill SIGTERM "$TARGET" >/dev/null 2>&1
i=0
while [ "$i" -lt 20 ]; do
  [ "$(svc_state)" != running ] && break
  i=$((i + 1))
  sleep 1
done
check "launchd reports it stopped" "not running" "$(svc_state)"
check "exit status 0" 0 "$(updater)"
logged "log says not running" "is not running"
launchctl kickstart "$TARGET" >/dev/null 2>&1
if wait_healthy; then ok "service back after kickstart"; else bad "service did not come back after kickstart"; fi

echo "== 10. an unloaded service is left alone =="
gate
launchctl bootout "$TARGET" >/dev/null 2>&1
i=0
while [ "$i" -lt 20 ]; do
  launchctl print "$TARGET" >/dev/null 2>&1 || break
  i=$((i + 1))
  sleep 1
done
check "exit status 0" 0 "$(updater)"
logged "log says not loaded" "is not loaded; nothing to do"
launchctl bootstrap "$DOMAIN" "$SANDBOX/service.plist" >/dev/null 2>&1
if wait_healthy; then ok "service back after bootstrap"; else bad "service did not come back after bootstrap"; fi

echo "== 11. an unreadable registry is not an update =="
gate
reset_log
rc=0
DSH_UPDATE_NPM=/usr/bin/false "$UPDATER" run >/dev/null 2>&1 || rc=$?
check "exit status 0" 0 "$rc"
logged "log says cannot read" "cannot read $CHANNEL from the registry"

echo "== 12. the run lock =="
gate
mkdir -p "$STATE/lock"
sleep 20 &
holder=$!
echo "$holder" >"$STATE/lock/pid"
check "exit status 0 while another run holds the lock" 0 "$(updater)"
logged "log says another run holds the lock" "another run holds the lock"
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null
echo "skip=$TARGET_VERSION" >>"$STATE/state.env"
echo 999999 >"$STATE/lock/pid"
check "exit status 0 with a stale lock" 0 "$(updater)"
logged "stale lock is cleared" "clearing a stale lock"
logged "the run then reaches the pinned path" "pinned as failed; skipping"
if [ -d "$STATE/lock" ]; then bad "lock left behind"; else ok "lock removed after the run"; fi

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ] || exit 1
exit 0
