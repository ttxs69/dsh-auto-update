#!/bin/sh
# install.sh: put the dsh-update binary and its launchd job on this Mac, then run it once.
#
#   ./install.sh                     the only thing it needs to know: the launchd label of dsh web
#   DSH_UPDATE_LABEL=<label> ./install.sh
#
# It downloads the newest release binary for this arch and checks it against SHA256SUMS (falling back to
# building from dsh-update-rs/ with cargo when there is no release, the checksum does not match, or
# DSH_UPDATE_FROM_SOURCE=1), finds node, npm and the npm prefix by itself, renders the plist, loads the
# job, runs one check and prints the status. Run it again any time: it reloads the job with the current
# binary and plist.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
TEMPLATE="$HERE/launchd/dsh-update.plist.template"
die() { echo "error: $*" >&2; exit 1; }

[ -n "${HOME:-}" ] || die "HOME is not set"
[ -f "$TEMPLATE" ] || die "missing $TEMPLATE"
[ -d "$HERE/dsh-update-rs" ] || die "missing $HERE/dsh-update-rs"
LABEL="${DSH_UPDATE_LABEL:-}"
if [ -z "$LABEL" ]; then
  # The label is the one thing that cannot be guessed: it is whatever the user named the dsh web agent.
  running=""
  for job in $(launchctl list 2>/dev/null | awk 'NR > 1 && $3 ~ /dsh/ { print $3 }'); do
    plist="$HOME/Library/LaunchAgents/$job.plist"
    if [ -f "$plist" ] && grep -q '@deepseek-ai/dsh/lib/bin.js' "$plist" && ! grep -q 'dsh-update' "$plist"; then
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

# cargo is optional: the release binary is preferred, and cargo is the fallback.
CARGO=$(command -v cargo 2>/dev/null || true)
[ -n "$CARGO" ] || CARGO="$HOME/.cargo/bin/cargo"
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
  if [ -f "$HOME/Library/LaunchAgents/$job.plist" ] && grep -q 'dsh-update' "$HOME/Library/LaunchAgents/$job.plist"; then
    JOB="$job"
  fi
done
[ "$LABEL" = "$JOB" ] && die "the dsh web label cannot be the updater's own label ($JOB)"
DOMAIN="gui/$(id -u)"
BIN_DST="$HOME/.dsh/bin/dsh-update"

# Where the binary comes from: the newest GitHub Release for this arch, checked against SHA256SUMS,
# else built from source with cargo. A downloaded binary runs npm and launchctl as this user, so a
# mismatch is fatal for the download, never for the install: it just falls back to cargo.
RELEASE_REPO=ttxs69/dsh-auto-update
BIN=""
download_release() {
  arch=$(uname -m)
  base="https://github.com/$RELEASE_REPO/releases/latest/download"
  tmp=$(mktemp -d) || return 1
  echo "downloading dsh-update-$arch from the latest release"
  curl -fsSL --proto '=https' -o "$tmp/dsh-update" "$base/dsh-update-$arch" 2>/dev/null || { rm -rf "$tmp"; return 1; }
  curl -fsSL --proto '=https' -o "$tmp/SHA256SUMS" "$base/SHA256SUMS" 2>/dev/null || { rm -rf "$tmp"; return 1; }
  expected=$(awk -v f="dsh-update-$arch" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
  [ -n "$expected" ] || { echo "the release has no checksum for $arch; building from source"; rm -rf "$tmp"; return 1; }
  got=$(shasum -a 256 "$tmp/dsh-update" | awk '{ print $1 }')
  if [ "$got" != "$expected" ]; then
    echo "the download does not match SHA256SUMS (got $got, expected $expected); building from source" >&2
    rm -rf "$tmp"
    return 1
  fi
  chmod 700 "$tmp/dsh-update"
  BIN="$tmp/dsh-update"
}
build_from_source() {
  [ -x "$CARGO" ] || die "no release binary for $(uname -m) and no cargo; install cargo from https://rustup.rs"
  echo "building dsh-update"
  (cd "$HERE/dsh-update-rs" && "$CARGO" build --release --quiet) || die "cargo build failed"
  BIN="$HERE/dsh-update-rs/target/release/dsh-update"
  [ -x "$BIN" ] || die "cargo produced no binary at $BIN"
}
# DSH_UPDATE_FROM_SOURCE=1 skips the download for anyone who would rather trust their own toolchain.
if [ "${DSH_UPDATE_FROM_SOURCE:-0}" = 1 ]; then
  build_from_source
else
  download_release || build_from_source
fi

mkdir -p "$HOME/.dsh/bin" "$HOME/.dsh/update" "$HOME/.dsh/logs" "$HOME/Library/LaunchAgents"
cp "$BIN" "$BIN_DST" && chmod 700 "$BIN_DST" || die "cannot write $BIN_DST"
# The sh version ran under the same name with a suffix; a job still pointing at it would keep the old code.
[ -f "$HOME/.dsh/bin/dsh-update.sh" ] && rm -f "$HOME/.dsh/bin/dsh-update.sh"
printf 'DSH_UPDATE_LABEL=%s\n' "$LABEL" >"$HOME/.dsh/update/env" && chmod 600 "$HOME/.dsh/update/env" ||
  die "cannot write ~/.dsh/update/env"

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

echo "installed. one check now:"
"$BIN_DST" run
"$BIN_DST" status
