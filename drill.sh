#!/bin/sh
# drill.sh: check the updater against a throwaway dsh install and a throwaway service.
#
#   ./drill.sh          run every phase, print PASS or FAIL, then remove the sandbox
#   QUICK=1 ./drill.sh  only the phases that need no further install (about 90 seconds); for iterating
#   KEEP=1 ./drill.sh   keep the sandbox and the drill service for inspection
#   UPDATER=<path>    the updater under test: dsh-update.sh (default) or the Rust binary from dsh-update-rs
#
# Nothing under ~/.dsh is touched: DSH_HOME and the npm prefix point into a temp dir, and the updater is
# only ever called as "dsh-update.sh run" with those two variables set.
#
# Needs macOS with launchd, or Linux with a systemd user manager; node, npm, curl, lsof (or iproute2's ss)
# and the npm registry. Four real dsh installs (1.4 GB unpacked each) and about five minutes.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
UPDATER="${UPDATER:-$HERE/dsh-update.sh}"
# Is the updater the sh script (its functions can be sourced for the unit phases) or a binary (ask it)?
IS_SH=0
head -c 2 "$UPDATER" 2>/dev/null | grep -q '#!' && grep -q '^newer()' "$UPDATER" 2>/dev/null && IS_SH=1
PKG=@deepseek-ai/dsh
OS=$(uname -s)
PORT=34567
LABEL=com.example.dsh-update-drill
DOMAIN="gui/$(id -u)"
TARGET="$DOMAIN/$LABEL"
UNIT="$LABEL.service" # the name systemd knows it by; the updater appends .service itself
pass=0
fail=0

die() { echo "error: $*" >&2; exit 1; }
ok() { pass=$((pass + 1)); echo "PASS  $1"; }
bad() { fail=$((fail + 1)); echo "FAIL  $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$2', got '$3'"; fi; }
logged() { if grep -qF -- "$2" "$LOG" 2>/dev/null; then ok "$1"; else bad "$1: log has no '$2'"; fi; }
gone() { if [ -e "$1" ]; then bad "$2: $1 still exists"; else ok "$2"; fi; }
gate() { [ "$fail" = 0 ] || { echo "stopping: an earlier phase failed"; exit 1; }; }

svc_stop() { # unload the drill service, if it is loaded at all
  if [ "$OS" = Darwin ]; then
    launchctl bootout "$TARGET" >/dev/null 2>&1 || true
  else
    systemctl --user stop "$UNIT" >/dev/null 2>&1 || true
  fi
}
svc_pid() { # the pid the supervisor has for the drill service
  if [ "$OS" = Darwin ]; then
    launchctl print "$TARGET" 2>/dev/null | sed -n 's/^[[:space:]]*pid = //p' | head -1
  else
    systemctl --user show "$UNIT" -p MainPID --value 2>/dev/null
  fi
}
port_pid() { # the pid listening on $PORT, if any
  if command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1
  else
    ss -ltnpH "sport = :$PORT" 2>/dev/null | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -1
  fi
}

case "$OS" in Darwin | Linux) ;; *) die "macOS (launchd) or Linux (systemd --user) only: the drill drives one of the two" ;; esac
[ -f "$UPDATER" ] || die "missing $UPDATER"
[ "$OS" = Darwin ] || [ "$IS_SH" = 0 ] || die "the sh updater is macOS-only; pass UPDATER=<the binary>"
NODE=$(command -v node 2>/dev/null || true)
NPM=$(command -v npm 2>/dev/null || true)
[ -n "$NODE" ] && [ -n "$NPM" ] || die "node and npm must be on PATH"
svc_stop # a drill that was killed earlier may have left the service loaded
owner=$(port_pid)
if [ -n "$owner" ]; then
  die "port $PORT is in use by pid $owner ($(ps -o command= -p "$owner" | cut -c1-80)); another drill, or a drill that was killed, is still running"
fi

SANDBOX=$(mktemp -d /tmp/dsh-update-drill.XXXXXX) || die "cannot create the sandbox"
find /tmp/ -maxdepth 1 -name 'dsh-update-drill.*' -mmin +180 -exec rm -rf {} + 2>/dev/null || true # killed drills
cleanup() {
  svc_stop
  if [ "$OS" = Linux ]; then
    rm -f "$HOME/.config/systemd/user/$UNIT"
    systemctl --user daemon-reload >/dev/null 2>&1 || true
  fi
  if [ "${KEEP:-0}" = 1 ]; then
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
TREE="$PREFIX/lib/node_modules/@deepseek-ai/dsh"
PREV="$PREFIX/lib/node_modules/@deepseek-ai/.dsh-update-previous"
STAGE="$PREFIX/lib/node_modules/@deepseek-ai/.dsh-update-staging"
DIST="$TREE/node_modules/@deepseek-ai/dsh-web-frontend/dist"
HOME_DIR="$SANDBOX/home"
LOG="$HOME_DIR/logs/update.log"
mkdir -p "$PREFIX/bin" "$HOME_DIR/sessions" "$HOME_DIR/logs"
ln -s "$NODE" "$PREFIX/bin/node"
ln -s "$NPM" "$PREFIX/bin/npm"
# The rollback phases must not notify a real desktop: a no-op where the updater looks for the notifier.
STUB=osascript
[ "$OS" = Linux ] && STUB=notify-send
printf '#!/bin/sh\nexit 0\n' >"$PREFIX/bin/$STUB"
chmod 700 "$PREFIX/bin/$STUB"
export PATH="$PREFIX/bin:$(dirname "$NODE"):$PATH"
export DSH_HOME="$HOME_DIR"
export DSH_UPDATE_PREFIX="$PREFIX"
export DSH_UPDATE_LABEL="$LABEL"
export DSH_UPDATE_PORT="$PORT"

# The comparison and the tree check under test are the updater's own: sourced from the sh script, or asked
# of the binary through its read-only probes. No second copy to drift.
if [ "$IS_SH" = 1 ]; then
  for fn in version_at tree_complete tree_ok newer; do
    awk -v fn="$fn" '$0 ~ "^" fn "\\(\\)" {f=1} f{print} f&&/^}/{exit}' "$UPDATER"
  done >"$SANDBOX/fns.sh"
  . "$SANDBOX/fns.sh"
else
  version_at() { "$NODE" -p "require('$1/package.json').version" 2>/dev/null; } # a read, not logic under test
  tree_ok() { "$UPDATER" tree-ok "${2:-$TREE}" "$1"; }
  newer() { "$UPDATER" newer "$1" "$2"; }
fi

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

updater() { # [args]: prints the exit status; the log is truncated first
  : >"$LOG"
  rc=0
  "$UPDATER" run "$@" >/dev/null 2>&1 || rc=$?
  echo "$rc"
}

service() { # bin [fail_on]: load the drill service on that tree; it refuses to boot the version fail_on
  if [ "$OS" = Linux ]; then
    # Restart=on-failure is KeepAlive { SuccessfulExit: false }: a crash is relaunched, a clean exit stays down.
    mkdir -p "$HOME/.config/systemd/user"
    cat >"$HOME/.config/systemd/user/$UNIT" <<EOF
[Unit]
Description=dsh-update drill

[Service]
Type=simple
ExecStart=/bin/sh $HERE/drill/service.sh
WorkingDirectory=$SANDBOX
Environment=HOME=$HOME
Environment=DSH_HOME=$HOME_DIR
Environment=PATH=$(dirname "$NODE"):/usr/bin:/bin:/usr/sbin:/sbin
Environment=LANG=en_US.UTF-8
Environment=DRILL_NODE=$NODE
Environment=DRILL_BIN=$1
Environment=DRILL_FAIL_ON=${2:-}
Environment=DRILL_PORT=$PORT
Restart=on-failure
RestartSec=10
StandardOutput=append:$SANDBOX/web.log
StandardError=append:$SANDBOX/web.log
EOF
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user restart "$UNIT" >/dev/null 2>&1 || die "cannot start the drill service (see systemctl --user status $UNIT)"
    return 0
  fi
  cat >"$SANDBOX/service.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/sh</string>
        <string>$HERE/drill/service.sh</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$SANDBOX</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$HOME</string>
        <key>DSH_HOME</key>
        <string>$HOME_DIR</string>
        <key>PATH</key>
        <string>$(dirname "$NODE"):/usr/bin:/bin:/usr/sbin:/sbin</string>
        <key>LANG</key>
        <string>en_US.UTF-8</string>
        <key>DRILL_NODE</key>
        <string>$NODE</string>
        <key>DRILL_BIN</key>
        <string>$1</string>
        <key>DRILL_FAIL_ON</key>
        <string>${2:-}</string>
        <key>DRILL_PORT</key>
        <string>$PORT</string>
    </dict>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ThrottleInterval</key>
    <integer>10</integer>
    <key>StandardOutPath</key>
    <string>$SANDBOX/web.log</string>
    <key>StandardErrorPath</key>
    <string>$SANDBOX/web.log</string>
</dict>
</plist>
EOF
  launchctl bootout "$TARGET" >/dev/null 2>&1 || true
  i=0 # launchd releases the label asynchronously; bootstrapping before that fails with a vague error
  while [ "$i" -lt 50 ] && launchctl print "$TARGET" >/dev/null 2>&1; do
    i=$((i + 1))
    sleep 0.1
  done
  launchctl bootstrap "$DOMAIN" "$SANDBOX/service.plist" >/dev/null 2>&1 || die "cannot bootstrap the drill service (see launchctl print $TARGET)"
}

echo "== setup =="
TARGET_VERSION=$("$NPM" view "$PKG@latest" version 2>/dev/null)
[ -n "$TARGET_VERSION" ] || die "cannot read latest from the registry"
BASE=""
"$NPM" view "$PKG" versions --json 2>/dev/null |
  "$NODE" -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{for(const v of JSON.parse(s))console.log(v)})' >"$SANDBOX/versions.txt"
while read -r v; do
  if newer "$TARGET_VERSION" "$v"; then BASE="$v"; fi
done <"$SANDBOX/versions.txt"
[ -n "$BASE" ] || die "no published version is older than $TARGET_VERSION"
echo "base $BASE, target $TARGET_VERSION, port $PORT, label $LABEL"

"$NPM" i -g --prefix "$PREFIX" "$PKG@$BASE" --no-audit --no-fund --loglevel=error >"$SANDBOX/npm.log" 2>&1 ||
  die "cannot install $BASE into the sandbox (see $SANDBOX/npm.log)"
check "sandbox holds $BASE" "$BASE" "$(version_at "$TREE")"
service "$TREE/lib/bin.js"
wait_healthy || die "the drill service did not answer on :$PORT (see $SANDBOX/web.log)"
ok "drill service answers on :$PORT"

echo "== 1. semver order =="
gate
# One assertion per pair, so a failure names the pair. The expected column comes from semver precedence
# (the requirement), written here by hand, not from the updater.
t() { # candidate base expected
  if newer "$1" "$2"; then r=newer; else r=not-newer; fi
  check "$1 vs $2" "$3" "$r"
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

echo "== 2. idle check defers while a session was just written =="
gate
: >"$HOME_DIR/sessions/session.fake"
check "exit status 0" 0 "$(updater)"
logged "log says deferring" "deferring"
check "tree is still $BASE" "$BASE" "$(version_at "$TREE")"
check "status says the update is waiting and how to skip the wait" "update pending: $BASE -> $TARGET_VERSION, waiting for 120 quiet minutes (or: $(basename "$UPDATER") run --force)" "$("$UPDATER" status | sed -n 's/^state  *//p')"
rm -f "$HOME_DIR/sessions/session.fake"

echo "== 2b. npm killed mid-install changes nothing =="
gate
# npm prints nothing when it is killed (on a small machine the killer is the memory controller), so the
# run has to name the signal itself, and leave the tree, the service and every record as they were.
# The stub answers "view" (to read latest) and kills itself on the install.
pid_before=$(svc_pid)
# $PREFIX/bin/npm is a symlink to the real npm: remove it first. A redirect through the link would overwrite
# the real one (it happened once, on the machine running the drill).
rm -f "$PREFIX/bin/npm"
printf '#!/bin/sh\n[ "$1" = view ] && exec "%s" "$@"\nkill -9 $$\n' "$NPM" >"$PREFIX/bin/npm"
chmod 700 "$PREFIX/bin/npm"
check "exit status 1" 1 "$(updater --force)"
logged "log names the signal that killed npm" "npm was killed by signal 9"
logged "log says the service is untouched" "the install did not complete; the service is untouched"
check "tree is still $BASE" "$BASE" "$(version_at "$TREE")"
check "service pid unchanged" "$pid_before" "$(svc_pid)"
gone "$HOME_DIR/update/pinned" "nothing pinned"
gone "$HOME_DIR/update/journal" "no journal left"
gone "$PREV" "no previous tree"
gone "$STAGE" "no staging tree"
rm -f "$PREFIX/bin/npm"
ln -s "$NPM" "$PREFIX/bin/npm"
[ "$(readlink "$PREFIX/bin/npm" 2>/dev/null || true)" = "$NPM" ] &&
  ok "the real npm is back in place" || bad "the real npm is not back in place: $(ls -l "$PREFIX/bin/npm" 2>&1)"

if [ "${QUICK:-0}" = 1 ]; then
  echo
  echo "QUICK: phases 3 to 11 skipped; run without QUICK before shipping"
  echo "passed $pass, failed $fail"
  [ "$fail" = 0 ] || exit 1
  exit 0
fi

echo "== 3. a version that does not answer is rolled back and pinned =="
gate
service "$TREE/lib/bin.js" "$TARGET_VERSION"
check "exit status 1" 1 "$(updater --force)"
logged "log says rolled back and pinned" "putting $BASE back and pinning $TARGET_VERSION"
check "tree is $BASE" "$BASE" "$(version_at "$TREE")"
check "pinned file holds the version, the previous one and the reason" "$TARGET_VERSION $BASE the service did not answer after restart" "$(sed -E 's/ \([0-9-]+ [0-9:]+\)$//' "$HOME_DIR/update/pinned" 2>/dev/null)"
gone "$PREV" "previous tree was swapped back, not left on disk"
if wait_healthy; then ok "service answers after the rollback"; else bad "service does not answer after the rollback"; fi

echo "== 4. a pinned version is not retried =="
gate
check "exit status 0" 0 "$(updater)"
logged "log says pinned" "is pinned after a failed update"
check "tree is still $BASE" "$BASE" "$(version_at "$TREE")"
check "status says pinned and how to retry" "$TARGET_VERSION is pinned after a failed update; to retry it: rm $HOME_DIR/update/pinned" "$("$UPDATER" status | sed -n 's/^state  *//p')"

echo "== 5. an incomplete tree on disk is never swapped in =="
gate
# Driven through run, not through the tree check: the observable promise is that a tree missing a web
# asset never ends up live. Make the previous tree incomplete and leave a journal that says the target
# was being applied; the updater's only other way to a live tree would be the broken one, so it must
# refuse, and the live path must be complete when the run ends.
service "$TREE/lib/bin.js"
rm -f "$HOME_DIR/update/pinned"
check "forward update so a previous tree exists" 0 "$(updater --force)"
asset=$(ls "$PREV/node_modules/@deepseek-ai/dsh-web-frontend/dist"/assets/index-*.js | head -1)
rm "$asset" # the previous tree is now incomplete
dead_pid=999999 # a pid that cannot be alive: the journal reads as "nobody was serving when it stopped"
echo "$BASE $TARGET_VERSION $dead_pid" >"$HOME_DIR/update/journal"
rc=$(updater)
case "$rc" in
  0|1) ok "run ends with a status callers branch on (got $rc)" ;;
  *) bad "run ended with an unexpected status: $rc" ;;
esac
if [ -e "$TREE/node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html" ] &&
   [ -n "$(ls "$TREE/node_modules/@deepseek-ai/dsh-web-frontend/dist"/assets/index-*.js 2>/dev/null)" ]; then
  ok "the live tree is complete when the run ends"
else
  bad "the live tree is incomplete after the run"
fi
# Restore a complete previous tree for the phases that follow.
# Phase 6 needs a clean base to upgrade from, and the previous tree here is the one we broke; put the
# sandbox back on the base the same way phase 7 does.
rm -rf "$PREV"
rm -f "$HOME_DIR/update/pinned" "$HOME_DIR/update/journal"
"$NPM" i -g --prefix "$PREFIX" "$PKG@$BASE" --no-audit --no-fund --loglevel=error >"$SANDBOX/npm.log" 2>&1 ||
  die "cannot reset the sandbox to $BASE (see $SANDBOX/npm.log)"
service "$TREE/lib/bin.js"
wait_healthy || die "the drill service did not come back on $BASE"
check "sandbox is back on $BASE" "$BASE" "$(version_at "$TREE")"

echo "== 6. --force installs the new version and restarts =="
gate
service "$TREE/lib/bin.js"
echo "0.0.0-stale" >"$HOME_DIR/update/pinned"
pid_before=$(svc_pid)
check "exit status 0" 0 "$(updater --force)"
logged "log says the new version is live" "OK: $TARGET_VERSION is live"
check "tree is $TARGET_VERSION" "$TARGET_VERSION" "$(version_at "$TREE")"
check "the tree it replaced is kept for rollback" "$BASE" "$(version_at "$PREV")"
if [ "$pid_before" != "$(svc_pid)" ]; then ok "service pid changed"; else bad "service pid did not change"; fi
gone "$HOME_DIR/update/pinned" "stale pin cleared"
gone "$HOME_DIR/update/journal" "journal removed"

echo "== 6b. the next run removes the previous tree once the update is confirmed =="
gate
check "previous tree is present right after the update" "$BASE" "$(version_at "$PREV")"
prev_line=$("$UPDATER" status | sed -n 's/^previous  *//p')
if printf '%s' "$prev_line" | grep -q "^$BASE ([0-9.]*[GM], removed on the next run)\$"; then
  ok "status shows the previous tree with its size"
else
  bad "status shows the previous tree with its size: got '$prev_line'"
fi
pid_before=$(svc_pid)
check "exit status 0" 0 "$(updater)"
logged "log says the previous tree was removed" "removed the previous tree"
check "status shows no previous tree after the cleanup" "none" "$("$UPDATER" status | sed -n 's/^previous  *//p')"
gone "$PREV" "previous tree removed"
check "service pid unchanged" "$pid_before" "$(svc_pid)"
check "tree is still $TARGET_VERSION" "$TARGET_VERSION" "$(version_at "$TREE")"

echo "== 7. a run killed between the swap and the restart is undone =="
gate
# Phase 6b consumed the previous tree; put the sandbox back on the base so phase 7 has an update to make.
rm -f "$HOME_DIR/update/pinned"
"$NPM" i -g --prefix "$PREFIX" "$PKG@$BASE" --no-audit --no-fund --loglevel=error >"$SANDBOX/npm.log" 2>&1 ||
  die "cannot reset the sandbox to $BASE (see $SANDBOX/npm.log)"
service "$TREE/lib/bin.js"
wait_healthy || die "the drill service did not come back on $BASE"
check "sandbox is back on $BASE" "$BASE" "$(version_at "$TREE")"
check "forward update again, keeping the previous tree" 0 "$(updater --force)"
service "$PREV/lib/bin.js" # the old process, still serving from the tree that was swapped out
wait_healthy || die "the drill service did not start from the previous tree"
pid_before=$(svc_pid)
echo "$BASE $TARGET_VERSION $pid_before" >"$HOME_DIR/update/journal"
: >"$HOME_DIR/sessions/session.fake" # busy, so the run does not start the update again
check "exit status 0" 0 "$(updater)"
logged "log says the swap was undone" "undid the swap"
check "tree is $BASE again" "$BASE" "$(version_at "$TREE")"
check "service pid unchanged" "$pid_before" "$(svc_pid)"
gone "$HOME_DIR/update/journal" "journal removed"
gone "$PREV" "previous tree moved back"
rm -f "$HOME_DIR/sessions/session.fake"

echo "== 8. a run killed after the restart, with the new version not answering, is rolled back =="
gate
check "forward update again" 0 "$(updater --force)"
echo "$BASE $TARGET_VERSION $dead_pid" >"$HOME_DIR/update/journal"
service "$TREE/lib/bin.js" "$TARGET_VERSION" # from here on the target refuses to boot
check "exit status 1" 1 "$(updater)"
logged "log says rolled back" "putting $BASE back"
check "tree is $BASE" "$BASE" "$(version_at "$TREE")"
check "pinned file holds the reason" "$TARGET_VERSION $BASE the service did not answer after restart" "$(sed -E 's/ \([0-9-]+ [0-9:]+\)$//' "$HOME_DIR/update/pinned" 2>/dev/null)"
if wait_healthy; then ok "service answers after the rollback"; else bad "service does not answer after the rollback"; fi
gone "$HOME_DIR/update/journal" "journal removed"

echo "== 9. a run killed during the swap leaves the previous tree to be put back =="
gate
mv "$TREE" "$PREV"
mkdir -p "$STAGE/lib/node_modules/@deepseek-ai/dsh"
echo "$BASE $TARGET_VERSION $dead_pid" >"$HOME_DIR/update/journal"
: >"$HOME_DIR/sessions/session.fake"
check "exit status 0" 0 "$(updater)"
logged "log says the previous tree was put back" "put the previous one back"
check "tree is $BASE" "$BASE" "$(version_at "$TREE")"
gone "$STAGE" "staging removed"
gone "$HOME_DIR/update/journal" "journal removed"
rm -f "$HOME_DIR/sessions/session.fake"

echo "== 10. a stale lock is taken, and a second run changes nothing =="
gate
mkdir "$HOME_DIR/update/lock"
echo 999999 >"$HOME_DIR/update/lock/pid"
check "a stale lock does not stop the run" 0 "$(updater)"
gone "$HOME_DIR/update/lock" "stale lock removed"
pid_before=$(svc_pid)
tree_before=$(version_at "$TREE")
journal_before=$(cat "$HOME_DIR/update/journal" 2>/dev/null || echo none)
check "a second run changes nothing" 0 "$(updater)"
check "tree unchanged" "$tree_before" "$(version_at "$TREE")"
check "service pid unchanged" "$pid_before" "$(svc_pid)"
check "journal unchanged" "$journal_before" "$(cat "$HOME_DIR/update/journal" 2>/dev/null || echo none)"

echo "== 11. a run started by hand reads the machine settings from the config file =="
gate
printf 'DSH_UPDATE_LABEL=%s\nDSH_UPDATE_PREFIX=%s\nDSH_UPDATE_NODE_DIR=%s\nDSH_UPDATE_PORT=%s\n' "$LABEL" "$PREFIX" "$(dirname "$NODE")" "$PORT" >"$HOME_DIR/update/env"
check "status finds the service without environment variables" "$LABEL: running" "$(env -u DSH_UPDATE_LABEL -u DSH_UPDATE_PREFIX -u DSH_UPDATE_PORT "$UPDATER" status | sed -n 's/^service  *//p')"
rm -f "$HOME_DIR/update/env"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ] || exit 1
exit 0
