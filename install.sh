#!/bin/sh
# install.sh: put the dsh-update binary and its hourly job on this machine, then run it once.
#
#   ./install.sh                     the only thing it needs to know: what runs dsh web: a launchd label
#                                    on macOS, a systemd --user unit on Linux
#   DSH_UPDATE_LABEL=<label|unit> ./install.sh
#   DSH_UPDATE_DOWNLOAD_BASE=<url> ./install.sh   take the release files from that root instead of github.com
#
# macOS: a LaunchAgent in ~/Library/LaunchAgents. Linux: dsh-update.service and dsh-update.timer in
# ~/.config/systemd/user; the timer only ticks without a login session when linger is on.
#
# DSH_UPDATE_DOWNLOAD_BASE is for a network that cannot reach github.com: any root that serves the same
# file names. SHA256SUMS is taken from the same root, so it catches a damaged download, not a bad mirror.
# The source fallback builds --offline from the dependencies vendored in dsh-update-rs/vendor; only
# rustup, when it has to install the pinned toolchain, needs the network.
#
# It downloads the newest release binary for this arch and checks it against SHA256SUMS (falling back to
# building from dsh-update-rs/ with cargo when there is no release, the checksum does not match, or
# DSH_UPDATE_FROM_SOURCE=1), finds node, npm and the npm prefix by itself, renders the job, loads it,
# runs one check and prints the status. Run it again any time: it reloads the job with the current
# binary and unit.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
die() { echo "error: $*" >&2; exit 1; }

[ -n "${HOME:-}" ] || die "HOME is not set"
[ -d "$HERE/dsh-update-rs" ] || die "missing $HERE/dsh-update-rs"
OS=$(uname -s)
case "$OS" in
  Darwin | Linux) ;;
  *) die "macOS (launchd) or Linux (systemd --user) only, not $OS" ;;
esac

LABEL="${DSH_UPDATE_LABEL:-}"
if [ -z "$LABEL" ]; then
  # The label is the one thing that cannot be guessed: it is whatever the user named the dsh web service.
  running=""
  if [ "$OS" = Darwin ]; then
    for job in $(launchctl list 2>/dev/null | awk 'NR > 1 && $3 ~ /dsh/ { print $3 }'); do
      plist="$HOME/Library/LaunchAgents/$job.plist"
      if [ -f "$plist" ] && grep -q '@deepseek-ai/dsh/lib/bin.js' "$plist" && ! grep -q 'dsh-update' "$plist"; then
        running="$running $job"
      fi
    done
    hint="launchctl list | grep dsh"
  else
    for unit in $(systemctl --user list-unit-files --type=service --no-legend --no-pager 2>/dev/null | awk '{ print $1 }'); do
      text=$(systemctl --user cat "$unit" 2>/dev/null)
      if printf '%s' "$text" | grep -q '@deepseek-ai/dsh/lib/bin.js' && ! printf '%s' "$text" | grep -q 'dsh-update'; then
        running="$running $unit"
      fi
    done
    hint="systemctl --user list-unit-files | grep dsh"
  fi
  case "$running" in
    ' *[! ]*') die "found more than one dsh web service:$running; which one?  DSH_UPDATE_LABEL=<name> ./install.sh" ;;
    ' ') die "which one runs your dsh web?  DSH_UPDATE_LABEL=<name> ./install.sh   (see: $hint)" ;;
    *) LABEL=$(echo "$running" | tr -d ' ') ;;
  esac
  echo "using $LABEL"
fi

# cargo is optional: the release binary is preferred, and cargo is the fallback.
CARGO=$(command -v cargo 2>/dev/null || true)
[ -n "$CARGO" ] || CARGO="$HOME/.cargo/bin/cargo"
NODE=$(command -v node 2>/dev/null || true)
NPM=$(command -v npm 2>/dev/null || true)
[ -n "$NODE" ] && [ -n "$NPM" ] || die "node and npm must be on PATH"
PREFIX=$(npm prefix -g 2>/dev/null || true)
[ -n "$PREFIX" ] || die "cannot find the npm global prefix"
[ -f "$PREFIX/lib/node_modules/@deepseek-ai/dsh/package.json" ] || die "@deepseek-ai/dsh is not installed under $PREFIX; run: npm i -g @deepseek-ai/dsh"
if [ "$OS" = Darwin ]; then
  case "$PREFIX/bin/node" in
    "$NODE") ;;
    *) die "node on PATH is $NODE but the npm prefix is $PREFIX; use the node that matches npm" ;;
  esac
else
  # The updater runs npm as you and never uses sudo, so a prefix owned by root would make every run fail.
  [ -w "$PREFIX/lib/node_modules/@deepseek-ai" ] ||
    die "the npm prefix $PREFIX is not writable by $(id -un). Give npm a prefix you own (npm config set prefix ~/.local/npm-global), install dsh there, and run this again"
fi

# The updater's own job: reuse one this machine already has (a reinstall must not create a second job
# that would race the first), else the default. Linux has one name, so there is nothing to reuse.
JOB=com.example.dsh-update
if [ "$OS" = Darwin ]; then
  for job in $(launchctl list 2>/dev/null | awk 'NR > 1 && $3 ~ /dsh-update/ { print $3 }'); do
    if [ -f "$HOME/Library/LaunchAgents/$job.plist" ] && grep -q 'dsh-update' "$HOME/Library/LaunchAgents/$job.plist"; then
      JOB="$job"
    fi
  done
  [ "$LABEL" = "$JOB" ] && die "the dsh web label cannot be the updater's own label ($JOB)"
else
  JOB=dsh-update
  case "$LABEL" in
    dsh-update | dsh-update.service | dsh-update.timer) die "the dsh web unit cannot be the updater's own ($LABEL)" ;;
  esac
fi
DOMAIN="gui/$(id -u)"
BIN_DST="$HOME/.dsh/bin/dsh-update"

# Where the binary comes from: the newest GitHub Release for this OS and arch, checked against
# SHA256SUMS, else built from source with cargo. A downloaded binary runs npm and the service manager as
# this user, so a mismatch is fatal for the download, never for the install: it just falls back to cargo.
RELEASE_REPO=ttxs69/dsh-auto-update
BIN=""
sha256() {
  if [ "$OS" = Darwin ]; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    sha256sum "$1" | awk '{ print $1 }'
  fi
}
download_release() {
  arch=$(uname -m)
  # Linux carries its OS in the name: a macOS runner that happens to be Intel must not overwrite it.
  if [ "$OS" = Linux ]; then name="dsh-update-linux-$arch"; else name="dsh-update-$arch"; fi
  base="${DSH_UPDATE_DOWNLOAD_BASE:-https://github.com/$RELEASE_REPO/releases/latest/download}"
  tmp=$(mktemp -d) || return 1
  echo "downloading $name from the latest release"
  curl -fsSL --proto '=https' -o "$tmp/dsh-update" "$base/$name" 2>/dev/null || { rm -rf "$tmp"; return 1; }
  curl -fsSL --proto '=https' -o "$tmp/SHA256SUMS" "$base/SHA256SUMS" 2>/dev/null || { rm -rf "$tmp"; return 1; }
  expected=$(awk -v f="$name" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
  [ -n "$expected" ] || { echo "the release has no checksum for $name; building from source"; rm -rf "$tmp"; return 1; }
  got=$(sha256 "$tmp/dsh-update")
  if [ "$got" != "$expected" ]; then
    echo "the download does not match SHA256SUMS (got $got, expected $expected); building from source" >&2
    rm -rf "$tmp"
    return 1
  fi
  chmod 700 "$tmp/dsh-update"
  BIN="$tmp/dsh-update"
}
build_from_source() {
  [ -x "$CARGO" ] || die "could not download dsh-update for $(uname -s)/$(uname -m) and there is no cargo to build it. Check the network, point DSH_UPDATE_DOWNLOAD_BASE at a root that serves the release files, or install cargo from https://rustup.rs"
  echo "building dsh-update from source (offline, from dsh-update-rs/vendor)"
  # --locked: exactly the versions in Cargo.lock. --offline: the dependencies are vendored, so nothing
  # here needs a registry, which is the point on the networks where the download failed in the first place.
  (cd "$HERE/dsh-update-rs" && "$CARGO" build --release --locked --offline --quiet) || die "cargo build failed"
  BIN="$HERE/dsh-update-rs/target/release/dsh-update"
  [ -x "$BIN" ] || die "cargo produced no binary at $BIN"
}
# DSH_UPDATE_FROM_SOURCE=1 skips the download for anyone who would rather trust their own toolchain.
if [ "${DSH_UPDATE_FROM_SOURCE:-0}" = 1 ]; then
  build_from_source
else
  download_release || build_from_source
fi

mkdir -p "$HOME/.dsh/bin" "$HOME/.dsh/update" "$HOME/.dsh/logs"
cp "$BIN" "$BIN_DST" && chmod 700 "$BIN_DST" || die "cannot write $BIN_DST"
# The sh version ran under the same name with a suffix; a job still pointing at it would keep the old code.
[ -f "$HOME/.dsh/bin/dsh-update.sh" ] && rm -f "$HOME/.dsh/bin/dsh-update.sh"
{
  printf 'DSH_UPDATE_LABEL=%s\n' "$LABEL"
  printf 'DSH_UPDATE_PREFIX=%s\n' "$PREFIX"
  # macOS keeps node and npm in the prefix's bin; on Linux they are wherever the user installed node.
  if [ "$OS" = Linux ]; then printf 'DSH_UPDATE_NODE_DIR=%s\n' "$(dirname "$NODE")"; fi
} >"$HOME/.dsh/update/env" && chmod 600 "$HOME/.dsh/update/env" || die "cannot write ~/.dsh/update/env"

if [ "$OS" = Darwin ]; then
  TEMPLATE="$HERE/launchd/dsh-update.plist.template"
  [ -f "$TEMPLATE" ] || die "missing $TEMPLATE"
  mkdir -p "$HOME/Library/LaunchAgents"
  sed -e "s|@@HOME@@|$HOME|g" \
      -e "s|@@BIN@@|$BIN_DST|g" \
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
else
  UNIT_DIR="$HOME/.config/systemd/user"
  mkdir -p "$UNIT_DIR"
  for f in service timer; do
    [ -f "$HERE/systemd/dsh-update.$f" ] || die "missing $HERE/systemd/dsh-update.$f"
    sed -e "s|@@HOME@@|$HOME|g" \
        -e "s|@@BIN@@|$BIN_DST|g" \
        -e "s|@@NODE_DIR@@|$(dirname "$NODE")|g" \
        "$HERE/systemd/dsh-update.$f" >"$UNIT_DIR/dsh-update.$f" || die "cannot render dsh-update.$f"
    chmod 600 "$UNIT_DIR/dsh-update.$f"
  done
  if command -v systemd-analyze >/dev/null 2>&1; then
    systemd-analyze --user verify "$UNIT_DIR/dsh-update.service" "$UNIT_DIR/dsh-update.timer" ||
      die "the rendered units do not verify"
  fi
  systemctl --user daemon-reload || die "cannot talk to the user manager (systemctl --user daemon-reload failed)"
  systemctl --user enable --now dsh-update.timer || die "cannot enable dsh-update.timer"
  # Without linger the user manager, and with it the timer, only runs while someone is logged in.
  if [ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null)" != yes ]; then
    loginctl enable-linger "$(id -un)" 2>/dev/null || sudo -n loginctl enable-linger "$(id -un)" 2>/dev/null ||
      echo "warning: linger is off; the timer only ticks while you are logged in (loginctl enable-linger $(id -un))" >&2
  fi
  if ! systemctl --user is-active --quiet "$LABEL"; then
    echo "warning: $LABEL is not active; the job will skip every run until dsh web runs under it" >&2
  fi
fi

echo "installed. one check now:"
if [ "$OS" = Linux ]; then
  # Through the unit, not the binary. The timer is OnBootSec=1min, which has already passed on a machine
  # that has been up for a while, so it fires the moment it is enabled above; "start" waits for that run
  # (or makes it) instead of racing it for the lock.
  systemctl --user start dsh-update.service ||
    echo "warning: the first check did not succeed; see $HOME/.dsh/logs/update.log" >&2
else
  "$BIN_DST" run
fi
"$BIN_DST" status
