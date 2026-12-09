//! dsh-update: keep dsh web on npm `latest` on this machine (macOS with launchd, Linux with systemd --user).
//!
//!   dsh-update run [--force]   one check; the supervisor's timer runs this hourly
//!   dsh-update status          what is installed, what is pending, what to do about it
//!
//! Every step converges from whatever the last run left behind, so a run killed at any point is finished or
//! undone by the next one. The on-disk contract is shared with the sh version that ran before this one, so
//! an upgrade needs no state migration:
//!   - npm never touches the running tree. It installs into .dsh-update-staging and the new tree is swapped
//!     in with two renames. The tree that was live stays as .dsh-update-previous, which is also what a
//!     rollback swaps back, with no network.
//!   - a journal "from to pid" exists from the moment a swap starts until the target version answers.
//!   - journal and pinned are written to a temporary name and renamed into place.
//!   - the previous tree is kept until its update is confirmed (the journal is gone), then removed.

use std::ffi::OsString;
use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use semver::Version;

const PKG: &str = "@deepseek-ai/dsh";
// Where a global npm install lands when nothing says otherwise; install.sh writes the real one into
// ~/.dsh/update/env.
#[cfg(target_os = "macos")]
const DEFAULT_PREFIX: &str = "/opt/homebrew";
#[cfg(not(target_os = "macos"))]
const DEFAULT_PREFIX: &str = "/usr/local";
const IDLE_MINUTES: u64 = 120;
const PROBE_TRIES: u32 = 60;
const LOCK_STALE_AFTER: Duration = Duration::from_secs(5);

// ---------- settings: everything that differs per machine comes from one file ----------

struct Settings {
    home: PathBuf,             // $DSH_HOME, default ~/.dsh
    prefix: PathBuf,           // npm global prefix that holds @deepseek-ai/dsh
    node_dir: Option<PathBuf>, // where node and npm live, when that is not the prefix's bin
    label: String,             // launchd label, or systemd --user unit, of the dsh web service
    port: u16,
}

impl Settings {
    fn load() -> Settings {
        let home = std::env::var_os("DSH_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(&std::env::var_os("HOME").expect("HOME is not set")).join(".dsh")
            });
        // The launchd job sets nothing; a run started by hand reads $DSH_HOME/update/env unless the
        // environment already has the value. One file, so the job and a shell behave the same.
        let env_file = home.join("update/env");
        if let Ok(text) = fs::read_to_string(&env_file) {
            for line in text.lines() {
                let line = line.trim();
                if line.is_empty() || line.starts_with('#') {
                    continue;
                }
                if let Some((k, v)) = line.split_once('=') {
                    if std::env::var_os(k).is_none() {
                        // SAFETY: single-threaded start-up, before anything reads the environment again.
                        unsafe { std::env::set_var(k, v) };
                    }
                }
            }
        }
        Settings {
            home,
            prefix: env_path("DSH_UPDATE_PREFIX", DEFAULT_PREFIX),
            node_dir: std::env::var_os("DSH_UPDATE_NODE_DIR")
                .map(PathBuf::from)
                .filter(|p| !p.as_os_str().is_empty()),
            label: std::env::var("DSH_UPDATE_LABEL")
                .unwrap_or_else(|_| "com.example.dsh-web".into()),
            port: std::env::var("DSH_UPDATE_PORT")
                .ok()
                .and_then(|p| p.parse().ok())
                .unwrap_or(3080),
        }
    }

    fn state(&self) -> PathBuf {
        self.home.join("update")
    }
    fn log(&self) -> PathBuf {
        self.home.join("logs/update.log")
    }
    /// npm's shebang is "#!/usr/bin/env node", so where npm lives also decides which node runs it: the
    /// prefix's bin on macOS, or DSH_UPDATE_NODE_DIR (where install.sh found node) on Linux.
    fn npm(&self) -> PathBuf {
        match &self.node_dir {
            Some(dir) => dir.join("npm"),
            None => self.prefix.join("bin/npm"),
        }
    }

    fn npm_command(&self) -> Command {
        let mut cmd = Command::new(self.npm());
        if let Some(dir) = &self.node_dir {
            // A run started by hand must use the node npm was installed with, not the one a shell put first.
            let mut path = OsString::from(dir);
            path.push(":");
            path.push(std::env::var_os("PATH").unwrap_or_default());
            cmd.env("PATH", path);
        }
        cmd
    }
    fn scope(&self) -> PathBuf {
        self.prefix.join("lib/node_modules/@deepseek-ai")
    }
    fn tree(&self) -> PathBuf {
        self.scope().join("dsh")
    }
    fn prev(&self) -> PathBuf {
        self.scope().join(".dsh-update-previous")
    }
    fn stage(&self) -> PathBuf {
        self.scope().join(".dsh-update-staging")
    }
    fn failed(&self) -> PathBuf {
        self.scope().join(".dsh-update-failed")
    }
    fn journal(&self) -> PathBuf {
        self.state().join("journal")
    }
    fn pinned(&self) -> PathBuf {
        self.state().join("pinned")
    }
    fn lock(&self) -> PathBuf {
        self.state().join("lock")
    }
    /// How the supervisor names the dsh web service: a launchd domain and label, or a systemd --user unit.
    #[cfg(target_os = "macos")]
    fn service(&self) -> String {
        format!("gui/{}/{}", uid(), self.label)
    }
    #[cfg(not(target_os = "macos"))]
    fn service(&self) -> String {
        self.label.clone()
    }
}

fn env_path(key: &str, default: &str) -> PathBuf {
    std::env::var_os(key)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(default))
}

fn uid() -> u32 {
    extern "C" {
        fn getuid() -> u32;
    }
    // SAFETY: getuid has no preconditions.
    unsafe { getuid() }
}

// ---------- the log and the notification: the two outputs ----------

fn now_epoch() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn say(settings: &Settings, line: &str) {
    let stamp = chrono_like(now_epoch());
    let _ = fs::create_dir_all(settings.log().parent().unwrap());
    if let Ok(mut f) = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(settings.log())
    {
        let _ = writeln!(f, "{stamp} {line}");
    }
}

/// %Y-%m-%d %H:%M:%S in local time, without a date crate: the C library knows the timezone.
fn chrono_like(epoch: u64) -> String {
    #[repr(C)]
    struct Tm {
        sec: i32,
        min: i32,
        hour: i32,
        mday: i32,
        mon: i32,
        year: i32,
        wday: i32,
        yday: i32,
        isdst: i32,
        gmtoff: i64,
        zone: *const u8,
    }
    // Use libc's localtime_r through the linker; declared here so no libc crate is needed.
    extern "C" {
        fn localtime_r(t: *const i64, tm: *mut Tm) -> *mut Tm;
    }
    let t = epoch as i64;
    let mut tm = Tm {
        sec: 0,
        min: 0,
        hour: 0,
        mday: 0,
        mon: 0,
        year: 0,
        wday: 0,
        yday: 0,
        isdst: 0,
        gmtoff: 0,
        zone: std::ptr::null(),
    };
    unsafe {
        localtime_r(&t, &mut tm);
        format!(
            "{:04}-{:02}-{:02} {:02}:{:02}:{:02}",
            tm.year + 1900,
            tm.mon + 1,
            tm.mday,
            tm.hour,
            tm.min,
            tm.sec
        )
    }
}

#[cfg(target_os = "macos")]
fn notify(message: &str) {
    // best effort; never changes the outcome
    let _ = Command::new("osascript")
        .args([
            "-e",
            "on run argv",
            "-e",
            "display notification (item 1 of argv) with title \"dsh update\"",
            "-e",
            "end run",
            message,
        ])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

/// A server has no desktop to notify; this reaches someone only where a session bus and notify-send exist.
/// Either way the same sentence is in the log.
#[cfg(not(target_os = "macos"))]
fn notify(message: &str) {
    let _ = Command::new("notify-send")
        .args(["dsh update", message])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

// ---------- what is on disk ----------

fn version_at(node: &Path, root: &Path) -> Option<Version> {
    let text = fs::read_to_string(root.join("package.json")).ok()?;
    // The version field is the first thing after "version"; parse the package.json as JSON would need a
    // crate, and this file is machine-written by npm.
    let start = text.find("\"version\"")? + "\"version\"".len();
    let rest = &text[start..];
    let rest = rest.trim_start_matches([' ', ':', '\n', '\t']);
    let rest = rest.strip_prefix('"')?;
    let end = rest.find('"')?;
    let raw = &rest[..end];
    let _ = node;
    Version::parse(raw).ok()
}

/// A complete dsh tree: a readable version, the web frontend, and every local asset its index.html references.
fn tree_complete(root: &Path) -> Option<Version> {
    let version = version_at(Path::new(""), root)?;
    let html_path = root.join("node_modules/@deepseek-ai/dsh-web-frontend/dist/index.html");
    let html = fs::read_to_string(&html_path).ok()?;
    let dist = html_path.parent().unwrap();
    let mut refs = 0;
    for (attr, value) in attr_refs(&html) {
        let _ = attr;
        if is_external(&value) {
            continue;
        }
        let path = value.split('?').next().unwrap_or("");
        if !dist.join(path).exists() {
            return None;
        }
        refs += 1;
    }
    if refs == 0 {
        return None;
    }
    Some(version)
}

fn tree_is(root: &Path, expected: &Version) -> bool {
    tree_complete(root).as_ref() == Some(expected)
}

fn attr_refs(html: &str) -> Vec<(&'static str, String)> {
    let mut out = Vec::new();
    for attr in ["src", "href"] {
        let needle = format!("{attr}=\"");
        let mut rest = html;
        while let Some(i) = rest.find(&needle) {
            let after = &rest[i + needle.len()..];
            if let Some(end) = after.find('"') {
                out.push((
                    if attr == "src" { "src" } else { "href" },
                    after[..end].to_string(),
                ));
            }
            rest = &rest[i + needle.len()..];
        }
    }
    out
}

fn is_external(v: &str) -> bool {
    v.starts_with("http://")
        || v.starts_with("https://")
        || v.starts_with("//")
        || v.starts_with("data:")
        || v.starts_with('#')
        || v.starts_with("mailto:")
}

fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, format!("{text}\n"))?;
    fs::rename(&tmp, path)
}

// ---------- the service: who owns the port, and does it answer ----------

#[cfg(target_os = "macos")]
fn port_owner(port: u16) -> Option<u32> {
    lsof_owner(port)
}

/// Linux: lsof when it is installed (it is not part of a base system), else iproute2's ss, whose -p names
/// the owning process for this user's sockets.
#[cfg(not(target_os = "macos"))]
fn port_owner(port: u16) -> Option<u32> {
    lsof_owner(port).or_else(|| ss_owner(port))
}

fn lsof_owner(port: u16) -> Option<u32> {
    let out = Command::new("lsof")
        .args(["-nP", &format!("-iTCP:{port}"), "-sTCP:LISTEN", "-t"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .next()
        .and_then(|l| l.trim().parse().ok())
}

#[cfg(not(target_os = "macos"))]
fn ss_owner(port: u16) -> Option<u32> {
    let out = Command::new("ss")
        .args(["-ltnpH", &format!("sport = :{port}")])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    // LISTEN 0 511 127.0.0.1:3080 0.0.0.0:* users:(("MainThread",pid=2165244,fd=21))
    let text = String::from_utf8_lossy(&out.stdout);
    text.split("pid=")
        .skip(1)
        .filter_map(|rest| {
            rest.split(|c: char| !c.is_ascii_digit())
                .next()?
                .parse()
                .ok()
        })
        .next()
}

fn answering(port: u16) -> bool {
    port_owner(port).is_some() && http_status(port).is_some_and(|s| s == 401 || s == 200)
}

/// The status line of a one-shot HTTP request, by hand: no runtime dependency for a GET.
fn http_status(port: u16) -> Option<u16> {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).ok()?;
    stream.set_read_timeout(Some(Duration::from_secs(3))).ok()?;
    stream
        .write_all(b"GET / HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n")
        .ok()?;
    let mut buf = String::new();
    stream.read_to_string(&mut buf).ok()?;
    let line = buf.lines().next()?;
    let code = line.split(' ').nth(1)?;
    code.parse().ok()
}

/// Blocks until the port answers from a process other than `not_pid` (the pid from before the restart).
fn probe(port: u16, not_pid: Option<u32>) -> bool {
    for _ in 0..PROBE_TRIES {
        let owner = port_owner(port);
        if answering(port) && owner.is_some() && owner != not_pid {
            return true;
        }
        std::thread::sleep(Duration::from_secs(1));
    }
    false
}

#[cfg(target_os = "macos")]
fn restart(service: &str) {
    let _ = Command::new("launchctl")
        .args(["kickstart", "-k", service])
        .output();
}

#[cfg(not(target_os = "macos"))]
fn restart(service: &str) {
    let _ = systemctl(["restart", service]).output();
}

#[cfg(target_os = "macos")]
fn service_state(service: &str) -> Option<String> {
    let out = Command::new("launchctl")
        .args(["print", service])
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    text.lines()
        .find_map(|l| l.trim_start().strip_prefix("state = ").map(str::to_string))
}

/// `is-active` prints the state and exits non-zero when the unit is not active. "active" is what launchd
/// calls "running", so everything above this reads one vocabulary.
#[cfg(not(target_os = "macos"))]
fn service_state(service: &str) -> Option<String> {
    let out = systemctl(["is-active", service]).output().ok()?;
    let state = String::from_utf8_lossy(&out.stdout).trim().to_string();
    match state.as_str() {
        "" => None,
        "active" => Some("running".into()),
        other => Some(other.to_string()),
    }
}

/// systemctl --user as this user, also from a shell or cron that has no session bus in its environment.
#[cfg(not(target_os = "macos"))]
fn systemctl(args: [&str; 2]) -> Command {
    let mut cmd = Command::new("systemctl");
    cmd.arg("--user").args(args);
    if std::env::var_os("XDG_RUNTIME_DIR").is_none() {
        cmd.env("XDG_RUNTIME_DIR", format!("/run/user/{}", uid()));
    }
    cmd
}

// ---------- the lock: a directory whose pid must be alive ----------

fn lock(settings: &Settings) -> bool {
    let dir = settings.lock();
    let pid_file = dir.join("pid");
    let held = |p: &Path| -> bool {
        match fs::read_to_string(p)
            .ok()
            .and_then(|s| s.trim().parse::<u32>().ok())
        {
            Some(pid) => process_alive(pid) && process_started(pid) >= file_mtime(&dir),
            None => false,
        }
    };
    if fs::create_dir(&dir).is_err() {
        if held(&pid_file) {
            return false;
        }
        // The owner may be between mkdir and writing its pid.
        std::thread::sleep(LOCK_STALE_AFTER);
        if held(&pid_file) {
            return false;
        }
        let _ = fs::remove_dir_all(&dir);
        if fs::create_dir(&dir).is_err() {
            return false;
        }
    }
    let _ = fs::write(&pid_file, std::process::id().to_string());
    true
}

fn unlock(settings: &Settings) {
    let _ = fs::remove_dir_all(settings.lock());
}

fn process_alive(pid: u32) -> bool {
    extern "C" {
        fn kill(pid: i32, sig: i32) -> i32;
    }
    // SAFETY: signal 0 only checks for the process; it never delivers anything.
    unsafe { kill(pid as i32, 0) == 0 }
}

/// Process start time as an epoch, from the same source launchd uses. None if the pid is gone.
#[cfg(target_os = "macos")]
fn process_started(pid: u32) -> u64 {
    // LC_ALL=C: ps localises lstart (zh_CN prints "三 12月  9 ...") and the parser reads English months.
    let out = Command::new("ps")
        .env("LC_ALL", "C")
        .args(["-o", "lstart=", "-p", &pid.to_string()])
        .output();
    let Ok(out) = out else { return 0 };
    let text = String::from_utf8_lossy(&out.stdout).trim().to_string();
    parse_lstart(&text).unwrap_or(0)
}

fn file_mtime(path: &Path) -> u64 {
    fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Process start time as an epoch, from the elapsed seconds procps prints. None if the pid is gone.
#[cfg(not(target_os = "macos"))]
fn process_started(pid: u32) -> u64 {
    let out = Command::new("ps")
        .args(["-o", "etimes=", "-p", &pid.to_string()])
        .output();
    let Ok(out) = out else { return 0 };
    let Ok(elapsed) = String::from_utf8_lossy(&out.stdout).trim().parse::<u64>() else {
        return 0;
    };
    now_epoch().saturating_sub(elapsed)
}

/// "Tue Dec  8 13:22:20 2026" -> epoch, via the C library so the timezone is right. Built on every
/// platform, though only macOS calls it, so the test below checks its `struct tm` against the C library
/// in CI's ubuntu job as well.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn parse_lstart(text: &str) -> Option<u64> {
    let parts: Vec<&str> = text.split_whitespace().collect();
    if parts.len() != 5 {
        return None;
    }
    let mon = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]
    .iter()
    .position(|m| *m == parts[1])? as i32;
    let mday: i32 = parts[2].parse().ok()?;
    let (h, mi, s): (i32, i32, i32);
    {
        let mut it = parts[3].split(':');
        h = it.next()?.parse().ok()?;
        mi = it.next()?.parse().ok()?;
        s = it.next()?.parse().ok()?;
    }
    let year: i32 = parts[4].parse().ok()?;
    extern "C" {
        fn mktime(tm: *mut TmRust) -> i64;
    }
    #[repr(C)]
    struct TmRust {
        sec: i32,
        min: i32,
        hour: i32,
        mday: i32,
        mon: i32,
        year: i32,
        wday: i32,
        yday: i32,
        isdst: i32,
        gmtoff: i64,
        zone: *const u8,
    }
    let mut tm = TmRust {
        sec: s,
        min: mi,
        hour: h,
        mday,
        mon,
        year: year - 1900,
        wday: 0,
        yday: 0,
        isdst: -1,
        gmtoff: 0,
        zone: std::ptr::null(),
    };
    // SAFETY: tm is a valid, fully initialised struct; mktime fills the fields it cares about.
    let t = unsafe { mktime(&mut tm) };
    if t < 0 {
        None
    } else {
        Some(t as u64)
    }
}

// ---------- install: stage, verify, swap ----------

fn npm_install(s: &Settings, target: &Version) -> bool {
    let log_file = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(s.log())
        .ok();
    let mut cmd = s.npm_command();
    cmd.args(["i", "-g", "--prefix"])
        .arg(s.stage())
        .arg(format!("{PKG}@{target}"))
        .args(["--no-audit", "--no-fund", "--loglevel=error"]);
    match log_file {
        Some(f) => {
            cmd.stdout(Stdio::from(f.try_clone().unwrap()))
                .stderr(Stdio::from(f));
        }
        None => {
            cmd.stdout(Stdio::null()).stderr(Stdio::null());
        }
    }
    match cmd.status() {
        Ok(status) if status.success() => true,
        Ok(status) => {
            // npm prints nothing when it is killed, and on a small machine the killer is the memory
            // controller. Without this line the log would only ever say the install did not complete.
            let how = match status.signal() {
                Some(signal) => {
                    format!("was killed by signal {signal}: most often the machine ran out of memory during the install")
                }
                None => format!("exited with status {}", status.code().unwrap_or(-1)),
            };
            say(s, &format!("npm {how}"));
            false
        }
        Err(e) => {
            say(s, &format!("npm could not be started: {e}"));
            false
        }
    }
}

/// Build the version beside the live tree, verify it, swap it in. The live tree becomes prev.
fn install_staged(s: &Settings, target: &Version) -> bool {
    let _ = fs::remove_dir_all(s.stage());
    let _ = fs::remove_dir_all(s.failed());
    if !npm_install(s, target) {
        let _ = fs::remove_dir_all(s.stage());
        return false;
    }
    let staged_tree = s.stage().join("lib/node_modules/@deepseek-ai/dsh");
    if !tree_is(&staged_tree, target) {
        let _ = fs::remove_dir_all(s.stage());
        return false;
    }
    let _ = fs::remove_dir_all(s.prev());
    if fs::rename(s.tree(), s.prev()).is_err() {
        let _ = fs::remove_dir_all(s.stage());
        return false;
    }
    if fs::rename(&staged_tree, s.tree()).is_err() {
        if fs::rename(s.prev(), s.tree()).is_err() {
            say(
                s,
                &format!(
                    "CRITICAL: the previous tree is at {}; move it back to {} by hand",
                    s.prev().display(),
                    s.tree().display()
                ),
            );
        }
        let _ = fs::remove_dir_all(s.stage());
        return false;
    }
    let _ = fs::remove_dir_all(s.stage());
    true
}

// ---------- apply: make the live tree be `target` and the service run it ----------

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
enum Applied {
    Answered,
    NoAnswer,
    NotInstalled,
}

fn apply(s: &Settings, target: &Version) -> Applied {
    let old_pid = port_owner(s.port);
    let live = version_at(Path::new(""), &s.tree());
    if live.as_ref() != Some(target) {
        let from = live
            .clone()
            .map(|v| v.to_string())
            .unwrap_or_else(|| "unknown".into());
        if write_atomic(
            &s.journal(),
            &format!("{from} {target} {}", pid_text(old_pid)),
        )
        .is_err()
        {
            return Applied::NotInstalled;
        }
        let swapped = if tree_is(&s.prev(), target) {
            // A rollback: the tree we need is on disk, so two renames and no network.
            swap_back(s)
        } else {
            install_staged(s, target)
        };
        if !swapped {
            let _ = fs::remove_file(s.journal());
            return Applied::NotInstalled;
        }
    }
    restart(&s.service());
    if probe(s.port, old_pid) {
        Applied::Answered
    } else {
        Applied::NoAnswer
    }
}

fn swap_back(s: &Settings) -> bool {
    if fs::rename(s.tree(), s.failed()).is_err() {
        return false;
    }
    if fs::rename(s.prev(), s.tree()).is_err() {
        let _ = fs::rename(s.failed(), s.tree());
        return false;
    }
    let _ = fs::remove_dir_all(s.failed());
    true
}

fn pid_text(p: Option<u32>) -> String {
    p.map(|v| v.to_string()).unwrap_or_else(|| "none".into())
}

fn pid_of(text: &str) -> Option<u32> {
    if text == "none" {
        None
    } else {
        text.parse().ok()
    }
}

/// Pin `bad` with the reason, put `previous` back, report. Always exits.
fn fail(s: &Settings, bad: &Version, previous: &Version, reason: &str) -> ! {
    say(
        s,
        &format!("{bad}: {reason}; putting {previous} back and pinning {bad}"),
    );
    let now = chrono_like(now_epoch());
    let _ = write_atomic(&s.pinned(), &format!("{bad} {previous} {reason} ({now})"));
    let rolled_back = apply(s, previous);
    let _ = fs::remove_file(s.journal());
    match rolled_back {
        Applied::Answered => {
            say(s, &format!("rolled back to {previous}"));
            notify(&format!(
                "dsh {bad} did not start; rolled back to {previous}"
            ));
        }
        _ => {
            say(s, &format!("CRITICAL: {previous} could not be put back and the service does not answer on :{}", s.port));
            notify(&format!(
                "dsh {bad} did not start and {previous} is not answering either"
            ));
        }
    }
    std::process::exit(1);
}

// ---------- reconcile: make the on-disk state well-formed, whatever the last run left behind ----------

fn reconcile(s: &Settings) {
    let _ = fs::remove_dir_all(s.stage());
    let _ = fs::remove_dir_all(s.failed());
    if let Ok(entries) = fs::read_dir(s.state()) {
        for e in entries.flatten() {
            if e.path().extension().is_some_and(|x| x == "tmp") {
                let _ = fs::remove_file(e.path());
            }
        }
    }
    let journal = fs::read_to_string(s.journal()).ok();
    // The journal goes only after the new version answered, so a previous tree without one is confirmed.
    if s.prev().is_dir() && journal.is_none() {
        let _ = fs::remove_dir_all(s.prev());
        say(
            s,
            "removed the previous tree: the update it belonged to was confirmed",
        );
    }
    if tree_complete(&s.tree()).is_none() && tree_complete(&s.prev()).is_some() {
        if fs::rename(s.prev(), s.tree()).is_err() {
            say(
                s,
                &format!(
                    "CRITICAL: the previous tree is at {}; move it back to {} by hand",
                    s.prev().display(),
                    s.tree().display()
                ),
            );
        } else {
            say(s, "the live tree was incomplete; put the previous one back");
        }
    }
    let Some(journal) = journal else { return };
    let mut parts = journal.split_whitespace();
    let from = parts.next().and_then(|v| Version::parse(v).ok());
    let to = parts.next().and_then(|v| Version::parse(v).ok());
    let old_pid = parts.next().and_then(pid_of);
    let (Some(from), Some(to)) = (from, to) else {
        let _ = fs::remove_file(s.journal());
        return;
    };
    let live = version_at(Path::new(""), &s.tree());
    if live.as_ref() != Some(&to) {
        // The swap never happened, or the tree was put back above: make sure what is on disk runs.
        if !answering(s.port) {
            restart(&s.service());
            if !probe(s.port, None) {
                let what = live
                    .map(|v| v.to_string())
                    .unwrap_or_else(|| "the live tree".into());
                say(
                    s,
                    &format!("CRITICAL: {what} is on disk but the service does not answer"),
                );
            }
        }
    } else if port_owner(s.port) == old_pid && answering(s.port) {
        // The swap happened, the restart did not: the old process is still serving, so undo the swap.
        if swap_back(s) {
            say(
                s,
                "the last run stopped between the swap and the restart; undid the swap",
            );
        } else {
            say(
                s,
                &format!(
                    "CRITICAL: could not undo the swap; the previous tree is at {}",
                    s.prev().display()
                ),
            );
        }
    } else if !answering(s.port) {
        // Nobody is being served: finish the update, and put the old version back when it does not answer.
        if apply(s, &to) != Applied::Answered {
            let _ = fs::remove_file(s.journal());
            fail(s, &to, &from, "the service did not answer after restart");
        }
    }
    let _ = fs::remove_file(s.journal());
}

// ---------- run ----------

fn run(s: &Settings, force: bool) -> i32 {
    if !lock(s) {
        let holder = fs::read_to_string(s.lock().join("pid"))
            .unwrap_or_default()
            .trim()
            .to_string();
        say(
            s,
            &format!("another run (pid {holder}) holds the lock; skipping"),
        );
        return 0;
    }
    let result = run_locked(s, force);
    unlock(s);
    result
}

fn run_locked(s: &Settings, force: bool) -> i32 {
    reconcile(s);

    if service_state(&s.service()).as_deref() != Some("running") {
        let state = service_state(&s.service()).unwrap_or_else(|| "not loaded".into());
        say(s, &format!("service is {state}; nothing to do"));
        return 0;
    }

    let cur = version_at(Path::new(""), &s.tree());
    let latest = match latest_from_registry(s) {
        Some(v) => v,
        None => {
            say(s, "cannot read latest from the registry; skipping");
            return 0;
        }
    };
    if let Some(cur) = &cur {
        if latest <= *cur {
            say(s, &format!("up to date: {cur} (latest {latest})"));
            return 0;
        }
    }
    if pinned_version(&fs::read_to_string(s.pinned()).unwrap_or_default()) == Some(latest.clone()) {
        say(
            s,
            &format!("{latest} is pinned after a failed update; skipping"),
        );
        return 0;
    }
    if !force && sessions_busy(&s.home) {
        let cur_text = cur
            .map(|v| v.to_string())
            .unwrap_or_else(|| "unreadable".into());
        say(s, &format!("sessions were written in the last {IDLE_MINUTES} minutes; deferring {cur_text} -> {latest}"));
        return 0;
    }

    let cur_text = cur
        .as_ref()
        .map(|v| v.to_string())
        .unwrap_or_else(|| "unreadable".into());
    say(s, &format!("installing {latest} (was {cur_text})"));
    match apply(s, &latest) {
        Applied::Answered => {
            let _ = fs::remove_file(s.pinned());
            let _ = fs::remove_file(s.journal());
            say(s, &format!("OK: {latest} is live on :{}", s.port));
            0
        }
        Applied::NotInstalled => {
            say(s, "the install did not complete; the service is untouched");
            1
        }
        Applied::NoAnswer => {
            let _ = fs::remove_file(s.journal());
            match cur {
                None => {
                    say(s, &format!("CRITICAL: {latest} does not answer and the previous version is unknown"));
                    notify(&format!("dsh {latest} does not answer; restore by hand"));
                    1
                }
                Some(cur) => fail(s, &latest, &cur, "the service did not answer after restart"),
            }
        }
    }
}

fn latest_from_registry(s: &Settings) -> Option<Version> {
    let out = s
        .npm_command()
        .args(["view", &format!("{PKG}@latest"), "version"])
        .stderr(Stdio::null())
        .output()
        .ok()?;
    Version::parse(String::from_utf8_lossy(&out.stdout).trim()).ok()
}

fn pinned_version(text: &str) -> Option<Version> {
    text.split_whitespace()
        .next()
        .and_then(|v| Version::parse(v).ok())
}

fn sessions_busy(home: &Path) -> bool {
    let cutoff = now_epoch() - IDLE_MINUTES * 60;
    walk_recent(&home.join("sessions"), cutoff, Instant::now())
}

fn walk_recent(dir: &Path, cutoff: u64, started: Instant) -> bool {
    if started.elapsed() > Duration::from_secs(10) {
        return true; // too many files to scan: assume busy
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return false;
    };
    for e in entries.flatten() {
        let p = e.path();
        let Ok(meta) = e.metadata() else { continue };
        if meta.is_dir() {
            if walk_recent(&p, cutoff, started) {
                return true;
            }
        } else if meta
            .modified()
            .map(|t| {
                t.duration_since(UNIX_EPOCH)
                    .map(|d| d.as_secs() >= cutoff)
                    .unwrap_or(false)
            })
            .unwrap_or(false)
        {
            return true;
        }
    }
    false
}

// ---------- status ----------

fn status(s: &Settings) {
    let cur = version_at(Path::new(""), &s.tree());
    let latest = latest_from_registry(s);
    let cur_text = cur
        .as_ref()
        .map(|v| v.to_string())
        .unwrap_or_else(|| "unreadable".into());
    let latest_text = latest
        .as_ref()
        .map(|v| v.to_string())
        .unwrap_or_else(|| "unreadable".into());
    println!("installed    {cur_text}");
    println!("latest       {latest_text}");
    println!("state        {}", state_line(s, &cur, &latest));
    if s.prev().is_dir() {
        println!(
            "previous     {} ({}, removed on the next run)",
            version_at(Path::new(""), &s.prev())
                .map(|v| v.to_string())
                .unwrap_or_else(|| "unreadable".into()),
            du(&s.prev())
        );
    } else {
        println!("previous     none");
    }
    println!(
        "pinned       {}",
        fs::read_to_string(s.pinned()).unwrap_or_default().trim()
    );
    println!("last change  {}", last_change(&s.log()));
    let svc = service_state(&s.service()).unwrap_or_else(|| "not loaded".into());
    println!("service      {}: {}", s.label, svc);
    println!("log          {}", s.log().display());
}

fn state_line(s: &Settings, cur: &Option<Version>, latest: &Option<Version>) -> String {
    if s.journal().exists() {
        return "the last run was interrupted; the next run finishes or undoes it".into();
    }
    if lock_is_held(s) {
        return "another run is in progress".into();
    }
    let Some(latest) = latest else {
        return "registry unreadable; the next run retries".into();
    };
    if let Some(cur) = cur {
        if latest <= cur {
            return "up to date".into();
        }
    }
    let pinned = fs::read_to_string(s.pinned()).unwrap_or_default();
    if pinned_version(&pinned) == Some(latest.clone()) {
        return format!(
            "{latest} is pinned after a failed update; to retry it: rm {}",
            s.pinned().display()
        );
    }
    if sessions_busy(&s.home) {
        let me = std::env::args()
            .next()
            .and_then(|a| {
                Path::new(&a)
                    .file_name()
                    .map(|f| f.to_string_lossy().into_owned())
            })
            .unwrap_or_else(|| "dsh-update".into());
        return format!("update pending: {} -> {latest}, waiting for {IDLE_MINUTES} quiet minutes (or: {me} run --force)", cur.as_ref().map(|v| v.to_string()).unwrap_or_else(|| "unreadable".into()));
    }
    format!(
        "update pending: {} -> {latest}, installs on the next run",
        cur.as_ref()
            .map(|v| v.to_string())
            .unwrap_or_else(|| "unreadable".into())
    )
}

fn lock_is_held(s: &Settings) -> bool {
    match fs::read_to_string(s.lock().join("pid"))
        .ok()
        .and_then(|t| t.trim().parse::<u32>().ok())
    {
        Some(pid) => process_alive(pid) && process_started(pid) >= file_mtime(&s.lock()),
        None => false,
    }
}

fn last_change(log: &Path) -> String {
    let text = fs::read_to_string(log).unwrap_or_default();
    let routine = [
        "up to date",
        "deferring",
        "cannot read",
        "holds the lock",
        "nothing to do",
    ];
    text.lines()
        .rfind(|l| !routine.iter().any(|r| l.contains(r)))
        .map(|l| {
            // strip the stamp so the line reads as a sentence
            l.splitn(3, ' ').nth(2).unwrap_or("").to_string()
        })
        .unwrap_or_default()
}

fn du(path: &Path) -> String {
    let out = Command::new("du")
        .args(["-sh", &path.display().to_string()])
        .output();
    match out {
        Ok(o) if o.status.success() => String::from_utf8_lossy(&o.stdout)
            .split_whitespace()
            .next()
            .unwrap_or("?")
            .to_string(),
        _ => "?".into(),
    }
}

// ---------- entry ----------

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let s = Settings::load();
    let _ = fs::set_permissions(s.state(), fs::Permissions::from_mode(0o700));
    let _ = fs::create_dir_all(s.state());
    let code = match args.first().map(String::as_str) {
        Some("run") => {
            let force = args.iter().any(|a| a == "--force");
            run(&s, force)
        }
        Some("status") => {
            status(&s);
            0
        }
        // Two read-only probes, so a test can exercise the same comparison and tree check the run uses.
        Some("newer") if args.len() == 3 => {
            let (a, b) = (Version::parse(&args[1]).ok(), Version::parse(&args[2]).ok());
            match (a, b) {
                (Some(a), Some(b)) if b < a => 0,
                _ => 1,
            }
        }
        Some("tree-ok") if args.len() == 3 => match Version::parse(&args[2]).ok() {
            Some(v) if tree_is(Path::new(&args[1]), &v) => 0,
            _ => 1,
        },
        _ => {
            eprintln!("usage: dsh-update run [--force] | dsh-update status | dsh-update newer A B | dsh-update tree-ok DIR VERSION");
            2
        }
    };
    std::process::exit(code);
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The two hand-written `struct tm` layouts are only right if they match the C library's. A round trip
    /// through mktime and localtime_r says so on whichever libc this was built for, in any timezone.
    #[test]
    fn local_time_round_trips() {
        let epoch = parse_lstart("Tue Dec  8 13:22:20 2026").expect("mktime");
        assert_eq!(chrono_like(epoch), "2026-12-08 13:22:20");
    }
}
