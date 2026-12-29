#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod local;
mod notify;
mod profiles;
mod updates;

use local::{OutputTail, RotatingLog};
use profiles::{
    download_allowed, evaluate_navigation, evaluate_new_window, is_bundled_ui_url, plan_switch,
    NavigationDecision, OutsideOpens, ProfileStore, RemoteProfileRecord, RuntimeSnapshot,
    ServerMode, ServerProfile, SwitchPlan,
};
use rand::RngCore;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::str::FromStr;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tauri::ipc::CapabilityBuilder;
use tauri::menu::{Menu, MenuBuilder, MenuItem, MenuItemBuilder, MenuItemKind, SubmenuBuilder};
use tauri::webview::{DownloadEvent, NewWindowResponse};
use tauri::{AppHandle, Manager, RunEvent, State, Webview, WebviewWindow, WebviewWindowBuilder};
use tauri_plugin_notification::NotificationExt;
use updates::Update;
use url::Url;

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

#[cfg(target_os = "windows")]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

const MENU_SWITCH_SERVER: &str = "switch_server";
const MENU_RELOAD_VIEW: &str = "reload_view";
/// The menu item a newer release adds, and the submenu that holds it: the
/// app menu on a Mac, Workspace elsewhere.
const MENU_UPDATE: &str = "update_available";
const MENU_UPDATE_HOST: &str = "update_host";
/// The one command a server page may call (docs/DESKTOP.md, "Notifications").
const SERVER_PERMISSION: &str = "allow-desktop-notify";
const LOCAL_START_TIMEOUT: Duration = Duration::from_secs(60);
/// How often the running local server is checked.
const LOCAL_WATCH_INTERVAL: Duration = Duration::from_secs(2);
/// How long a server is given to stop by itself once its standard input
/// closes, before it is killed.
const LOCAL_STOP_GRACE: Duration = Duration::from_secs(5);
const CRASH_DUMP_FILE: &str = "erl_crash.dump";
/// How a server that refuses to start begins its last line on standard
/// error (`Techat.SchemaCheck.refusal_marker/0`); the rest is the sentence.
const REFUSAL_MARKER: &str = "techat: refused: ";
/// Where a newer techat is downloaded.
const RELEASES_URL: &str = "https://github.com/Lipford-Dutch/techat/releases/latest";
/// How long a failed start waits for the server's last words to arrive.
const REFUSAL_WAIT: Duration = Duration::from_secs(2);

type ChildSlot = Arc<Mutex<Option<Child>>>;

struct RuntimeState {
    store: ProfileStore,
    /// Port of the bundled local server this app started, once it is listening.
    local_port: Option<u16>,
    /// The one origin the webview may show besides the bundled UI.
    allowed_origin: Option<String>,
    /// The origin the webview last reached successfully.
    active_origin: Option<String>,
    /// Bumped on every switch; background work from an older switch gives up.
    generation: u64,
    status_message: String,
    last_error: Option<String>,
    bundled_ui_base: String,
    /// No choice has been made yet: the launcher asks before any server starts.
    first_run: bool,
    /// The local server stopped after it had started; the error offers Restart.
    server_exited: bool,
    /// The app could not make its own folders: the error offers Quit only.
    setup_failed: bool,
    /// The local server refused a data folder a newer techat migrated: the
    /// error offers Quit and the download page, not Retry.
    refused: bool,
}

#[derive(Clone)]
struct AppState {
    runtime: Arc<Mutex<RuntimeState>>,
    child_slot: ChildSlot,
    config_path: PathBuf,
    app_data_dir: PathBuf,
    /// Held for the whole of a local start, so an older start has finished or
    /// given up before a newer one ends stale servers, picks the port or
    /// writes the pid file.
    local_start: Arc<Mutex<()>>,
    /// The origins granted `desktop_notify` so far (`grant_server`).
    granted: Arc<Mutex<HashSet<String>>>,
    /// The origins that could not be granted it: their notifications are off.
    notifications_off: Arc<Mutex<HashSet<String>>>,
    /// The notifications shown: ids, the limit per minute, click addresses.
    shown: Arc<Mutex<notify::Shown>>,
    /// `desktop-settings.json` in the app config folder.
    settings_path: PathBuf,
    check_for_updates: Arc<AtomicBool>,
    /// Numbers the "while you were away" notifications.
    away_seq: Arc<AtomicU32>,
    /// A newer release, once the update check found one.
    update: Arc<Mutex<Option<Update>>>,
    /// The menu item that says so.
    update_item: Arc<Mutex<Option<MenuItem<tauri::Wry>>>>,
    /// Whether the window is the one in front, from its focus events.
    focused: Arc<AtomicBool>,
    /// The limit on a page opening outside addresses in the browser.
    outside_opens: Arc<Mutex<OutsideOpens>>,
}

#[derive(Debug, Clone, Serialize)]
struct DesktopStateSnapshot {
    profiles: Vec<ServerProfile>,
    /// Saved servers whose address is no longer accepted.
    rejected_profiles: Vec<RemoteProfileRecord>,
    /// The person has still to choose a server: show the list, open nothing.
    choice_pending: bool,
    active_profile_id: String,
    active_profile: ServerProfile,
    active_origin: Option<String>,
    local_running: bool,
    /// The local workspace's address (the port is kept between launches).
    local_address: Option<String>,
    logs_dir: String,
    first_run: bool,
    server_exited: bool,
    setup_failed: bool,
    refused: bool,
    status_message: String,
    last_error: Option<String>,
    /// This app's version.
    version: String,
    /// A newer release, when the update check found one.
    update: Option<Update>,
    check_for_updates: bool,
    /// The servers (origins) whose notifications are off: the app could
    /// not grant their pages `desktop_notify`.
    notifications_off: Vec<String>,
}

impl AppState {
    fn snapshot(&self) -> DesktopStateSnapshot {
        let rt = self.runtime.lock().expect("runtime mutex poisoned");
        let active_profile = rt.store.active_profile();
        DesktopStateSnapshot {
            profiles: rt.store.all_profiles(),
            rejected_profiles: rt.store.rejected_profiles.clone(),
            choice_pending: rt.store.choice_pending,
            active_profile_id: active_profile.id.clone(),
            active_profile,
            active_origin: rt.active_origin.clone(),
            local_running: rt.local_port.is_some(),
            local_address: rt
                .local_port
                .or_else(|| local::read_saved_port(&self.port_path()))
                .map(|port| format!("http://127.0.0.1:{port}")),
            logs_dir: self.logs_dir().display().to_string(),
            first_run: rt.first_run,
            server_exited: rt.server_exited,
            setup_failed: rt.setup_failed,
            refused: rt.refused,
            status_message: rt.status_message.clone(),
            last_error: rt.last_error.clone(),
            version: env!("CARGO_PKG_VERSION").to_string(),
            update: self.update.lock().ok().and_then(|u| u.clone()),
            check_for_updates: self.check_for_updates.load(Ordering::SeqCst),
            notifications_off: self
                .notifications_off
                .lock()
                .map(|off| off.iter().cloned().collect())
                .unwrap_or_default(),
        }
    }

    fn port_path(&self) -> PathBuf {
        self.app_data_dir.join(local::PORT_FILE)
    }

    fn pid_path(&self) -> PathBuf {
        self.app_data_dir.join(local::PID_FILE)
    }

    fn logs_dir(&self) -> PathBuf {
        self.app_data_dir.join(local::LOGS_DIR)
    }

    fn log_path(&self) -> PathBuf {
        self.logs_dir().join(local::LOG_FILE)
    }

    /// The app's own log, beside the server's.
    fn desktop_log_path(&self) -> PathBuf {
        self.logs_dir().join("desktop.log")
    }

    fn crash_dump_path(&self) -> PathBuf {
        crash_dump_path(&self.app_data_dir)
    }

    fn is_current_generation(&self, gen: u64) -> bool {
        self.runtime
            .lock()
            .map(|rt| rt.generation == gen)
            .unwrap_or(false)
    }

    fn bundled_ui_url(&self, query: Option<&str>) -> Url {
        let base = self
            .runtime
            .lock()
            .map(|rt| rt.bundled_ui_base.clone())
            .unwrap_or_else(|_| default_bundled_ui_base().to_string());
        let trimmed = base.trim_end_matches('/');
        let full = match query {
            Some(q) if !q.is_empty() => format!("{trimmed}/index.html?{q}"),
            _ => format!("{trimmed}/index.html"),
        };
        Url::parse(&full).expect("valid bundled UI URL")
    }
}

fn default_bundled_ui_base() -> &'static str {
    if cfg!(target_os = "windows") {
        "http://tauri.localhost"
    } else {
        "tauri://localhost"
    }
}

// ---------------------------------------------------------------------------
// Bundled techat release (Elixir/Phoenix on the BEAM)
// ---------------------------------------------------------------------------

fn load_or_create_secret_key_base(app_data_dir: &Path) -> Result<String, String> {
    let secret_path = app_data_dir.join("secret_key_base");
    if let Ok(existing) = fs::read_to_string(&secret_path) {
        let trimmed = existing.trim();
        if trimmed.len() >= 64 {
            return Ok(trimmed.to_string());
        }
    }

    let mut bytes = [0u8; 64];
    rand::thread_rng().fill_bytes(&mut bytes);
    let mut hex = String::with_capacity(128);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{b:02x}");
    }

    fs::write(&secret_path, &hex)
        .map_err(|e| format!("failed to write {}: {e}", secret_path.display()))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&secret_path, fs::Permissions::from_mode(0o600));
    }

    Ok(hex)
}

fn release_binary_name() -> &'static str {
    if cfg!(target_os = "windows") {
        "techat.bat"
    } else {
        "techat"
    }
}

fn find_release_dir(app: &AppHandle) -> Result<PathBuf, String> {
    let bin_name = release_binary_name();
    let mut candidates: Vec<PathBuf> = Vec::new();

    if let Ok(res_dir) = app.path().resource_dir() {
        candidates.push(res_dir.join("resources").join("release"));
        candidates.push(res_dir.join("release"));
    }

    if let Ok(exe) = std::env::current_exe() {
        if let Some(exe_dir) = exe.parent() {
            candidates.push(exe_dir.join("resources").join("release"));
            candidates.push(exe_dir.join("release"));
            if let Some(parent) = exe_dir.parent() {
                candidates.push(parent.join("Resources").join("resources").join("release"));
                candidates.push(parent.join("Resources").join("release"));
            }
        }
    }

    // Local development fallback
    candidates.push(PathBuf::from("resources").join("release"));
    candidates.push(PathBuf::from("src-tauri").join("resources").join("release"));

    for dir in &candidates {
        if dir.join("bin").join(bin_name).is_file() {
            return Ok(dir.clone());
        }
    }

    let searched = candidates
        .iter()
        .map(|p| p.display().to_string())
        .collect::<Vec<_>>()
        .join(", ");
    Err(format!(
        "The bundled techat server was not found (looked for bin/{bin_name} in: {searched}). Reinstall the app."
    ))
}

/// Where the BEAM writes `erl_crash.dump` when the server fails: beside
/// the server's log, never in the app (the release folder is inside a
/// signed bundle, read-only for a standard user).
fn crash_dump_path(app_data_dir: &Path) -> PathBuf {
    app_data_dir.join(local::LOGS_DIR).join(CRASH_DUMP_FILE)
}

/// Starts the bundled release's `bin/techat start` on the local workspace
/// in `app_data_dir` (`data/`, `release_tmp/`, `logs/`).
///
/// Its standard input is a pipe this app holds open and never writes to,
/// with `TECHAT_STOP_ON_STDIN_CLOSE=true`: when the app ends, however it
/// ends, the pipe closes and the server stops by itself
/// (`Techat.StdinWatch`), so it never outlives the app. Its working
/// directory is the app data folder and `ERL_CRASH_DUMP` points into
/// `logs/`, so nothing is ever written into the app's own folder. The last
/// crash dump, if any, moves to `erl_crash.dump.1` first. What it writes
/// on standard error also goes to `stderr_tail`, when given, so a refused
/// start can be shown in its own words.
fn spawn_backend(
    release_dir: &Path,
    app_data_dir: &Path,
    port: u16,
    secret_key_base: &str,
    log: Option<Arc<Mutex<RotatingLog>>>,
    stderr_tail: Option<Arc<OutputTail>>,
) -> Result<Child, String> {
    let bin_path = release_dir.join("bin").join(release_binary_name());
    let data_dir = app_data_dir.join("data");
    let release_tmp = app_data_dir.join("release_tmp");
    let crash_dump = crash_dump_path(app_data_dir);
    if crash_dump.exists() {
        let mut older = crash_dump.as_os_str().to_owned();
        older.push(".1");
        let _ = fs::rename(&crash_dump, PathBuf::from(older));
    }

    let mut cmd = Command::new(&bin_path);
    cmd.arg("start")
        .current_dir(app_data_dir)
        .env("TECHAT_DATA", &data_dir)
        .env("RELEASE_TMP", &release_tmp)
        .env("RELEASE_DISTRIBUTION", "none")
        .env("ERL_CRASH_DUMP", &crash_dump)
        .env("TECHAT_STOP_ON_STDIN_CLOSE", "true")
        .env("PORT", port.to_string())
        .env("SECRET_KEY_BASE", secret_key_base)
        .env("PHX_SERVER", "true")
        .env("PHX_HOST", "127.0.0.1")
        .env("PHX_SCHEME", "http")
        // Reachable from this computer only (docs/CONFIG.md).
        .env("TECHAT_BIND", "127.0.0.1")
        // First-run /setup asks no setup code: this server listens on
        // loopback only, and the person at this computer is its owner.
        .env("TECHAT_LOCAL_SETUP", "true")
        .env("LANG", "C.UTF-8")
        .stdin(Stdio::piped());
    if log.is_some() {
        cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    } else {
        cmd.stdout(Stdio::null()).stderr(Stdio::null());
    }

    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    // The pipe's end held here stays in `child.stdin` for as long as the
    // child is kept, and is not passed on to other programs this app starts
    // (Rust opens it close-on-exec).
    let mut child = cmd
        .spawn()
        .map_err(|e| format!("failed to launch {}: {e}", bin_path.display()))?;
    if let Some(log) = log {
        if let Some(out) = child.stdout.take() {
            local::pump_into_log(out, Arc::clone(&log), None);
        }
        if let Some(err) = child.stderr.take() {
            local::pump_into_log(err, log, stderr_tail);
        }
    }
    Ok(child)
}

/// How a server's exit reads to a person: "it exited with status 1", "it was
/// ended by the system".
fn describe_exit(status: &std::process::ExitStatus) -> String {
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(signal) = status.signal() {
            return match signal {
                9 => "it was ended by the system".to_string(),
                15 => "it was asked to stop by another program".to_string(),
                2 => "it was interrupted".to_string(),
                6 | 11 => "it crashed".to_string(),
                n => format!("it was ended by signal {n}"),
            };
        }
    }
    match status.code() {
        Some(code) => format!("it exited with status {code}"),
        None => "it ended".to_string(),
    }
}

/// The sentence the launcher shows when the local server stops: how it
/// ended, where its log is, the crash dump when the BEAM wrote one, and what
/// to do next.
fn server_stopped_message(
    while_starting: bool,
    status: &std::process::ExitStatus,
    log_path: &Path,
    crash_dump: &Path,
) -> String {
    let what = if while_starting {
        "The techat server stopped while starting"
    } else {
        "The techat server stopped"
    };
    let dump = if crash_dump.is_file() {
        format!(" It saved a crash report to {}.", crash_dump.display())
    } else {
        String::new()
    };
    let next = if while_starting {
        "Retry, or quit and open the app again."
    } else {
        "Restart it, or switch servers."
    };
    format!(
        "{what}: {}. Its log is {}.{dump} {next}",
        describe_exit(status),
        log_path.display()
    )
}

/// The sentence a server that refused to start wrote as its last line on
/// standard error, after `REFUSAL_MARKER`; None for any other failure.
fn start_refusal(stderr_tail: &OutputTail) -> Option<String> {
    let line = stderr_tail.last_line()?;
    let sentence = line.strip_prefix(REFUSAL_MARKER)?.trim();
    (!sentence.is_empty()).then(|| sentence.to_string())
}

/// True when techat answers `/healthz` on the port: status 200 and the body
/// `ok`, exactly what `TechatWeb.HealthController` sends. A redirect or any
/// other answer is some other program that took the port, and the app never
/// shows it as the local workspace.
fn check_http_ready(port: u16) -> bool {
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = TcpStream::connect_timeout(&addr, Duration::from_millis(400)) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));

    let req =
        format!("GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n");
    if stream.write_all(req.as_bytes()).is_err() {
        return false;
    }

    // Read to the end (Connection: close), at most 4 KB.
    let mut response = Vec::new();
    let mut buf = [0u8; 1024];
    while response.len() < 4096 {
        match stream.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => response.extend_from_slice(&buf[..n]),
            Err(_) => break,
        }
    }
    is_techat_health_answer(&response)
}

fn is_techat_health_answer(response: &[u8]) -> bool {
    let text = String::from_utf8_lossy(response);
    let Some((head, body)) = text.split_once("\r\n\r\n") else {
        return false;
    };
    let mut status = head.lines().next().unwrap_or("").split_whitespace();
    let proto_ok = status.next().is_some_and(|p| p.starts_with("HTTP/1."));
    proto_ok && status.next() == Some("200") && body == "ok"
}

/// Ends a bundled server process. Closing its standard input asks it to
/// stop cleanly (`Techat.StdinWatch`), so the database is closed; one still
/// running after `LOCAL_STOP_GRACE` is killed. On Windows `techat.bat`
/// starts the BEAM as a child of `cmd.exe`, so the whole tree is ended.
fn kill_child(mut child: Child) {
    if let Some(stdin) = child.stdin.take() {
        drop(stdin);
        let deadline = Instant::now() + LOCAL_STOP_GRACE;
        while Instant::now() < deadline {
            if matches!(child.try_wait(), Ok(Some(_))) {
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
    }
    #[cfg(target_os = "windows")]
    {
        if let Some(taskkill) = local::system_program("taskkill") {
            let pid = child.id().to_string();
            let mut tk = Command::new(taskkill);
            tk.args(["/F", "/T", "/PID", &pid])
                .creation_flags(CREATE_NO_WINDOW)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null());
            let _ = tk.status();
        }
    }

    let _ = child.kill();
    let _ = child.wait();
}

/// Stops the bundled server if it is running, and forgets its pid.
fn stop_backend(state: &AppState) {
    let child = state
        .child_slot
        .lock()
        .ok()
        .and_then(|mut guard| guard.take());
    if let Some(child) = child {
        stop_child(state, child);
    }
}

fn stop_child(state: &AppState, child: Child) {
    let pid = child.id();
    kill_child(child);
    local::clear_pid(&state.pid_path(), pid);
}

/// Takes the server with `pid` out of the slot, only while `generation` is
/// still current and the slot still holds that server: a newer switch's
/// server is never touched. `on_taken` updates the runtime state under the
/// same lock.
fn take_child_if_current(
    state: &AppState,
    generation: u64,
    pid: u32,
    on_taken: impl FnOnce(&mut RuntimeState),
) -> Option<Child> {
    let mut rt = state.runtime.lock().ok()?;
    if rt.generation != generation {
        return None;
    }
    let mut slot = state.child_slot.lock().ok()?;
    if slot.as_ref().map(Child::id) != Some(pid) {
        return None;
    }
    on_taken(&mut rt);
    slot.take()
}

/// Whether the slot's server is `pid`, and its exit status if it has exited.
/// None when the slot holds another server or none (it was stopped on purpose).
fn slot_child_status(state: &AppState, pid: u32) -> Option<Option<std::process::ExitStatus>> {
    let mut slot = state.child_slot.lock().ok()?;
    match slot.as_mut() {
        Some(child) if child.id() == pid => Some(child.try_wait().ok().flatten()),
        _ => None,
    }
}

// ---------------------------------------------------------------------------
// Remote servers
// ---------------------------------------------------------------------------

/// Checks that a remote origin answers before the webview goes there, so an
/// unreachable server shows techat's recovery screen instead of a blank
/// browser error page.
fn probe_remote_origin(origin: &str) -> Result<(), String> {
    let parsed = Url::parse(origin).map_err(|e| format!("The server URL is not valid: {e}."))?;
    let host = parsed
        .host_str()
        .ok_or_else(|| "The server URL has no hostname.".to_string())?;
    let port = parsed
        .port_or_known_default()
        .ok_or_else(|| "The server URL has no port.".to_string())?;

    // url keeps IPv6 hosts bracketed; the resolver wants them bare.
    let lookup_host = host.trim_start_matches('[').trim_end_matches(']');
    let addrs: Vec<_> = (lookup_host, port)
        .to_socket_addrs()
        .map_err(|e| format!("Could not look up {host}: {e}."))?
        .collect();
    if addrs.is_empty() {
        return Err(format!("No network address was found for {host}."));
    }

    let mut last_err = None;
    let mut connected = None;
    for addr in addrs {
        match TcpStream::connect_timeout(&addr, Duration::from_secs(5)) {
            Ok(stream) => {
                connected = Some(stream);
                break;
            }
            Err(e) => last_err = Some(e),
        }
    }

    let Some(mut stream) = connected else {
        let detail = last_err
            .map(|e| e.to_string())
            .unwrap_or_else(|| "connection failed".to_string());
        return Err(format!("Could not reach {origin} ({detail})."));
    };

    // Plain http (localhost and 127.0.0.1 only): confirm an HTTP server answers.
    // For https the TLS handshake happens in the webview; a TCP connect is
    // enough to tell "offline" from "online".
    if parsed.scheme() == "http" {
        let _ = stream.set_read_timeout(Some(Duration::from_secs(3)));
        let _ = stream.set_write_timeout(Some(Duration::from_secs(3)));
        let host_header = match parsed.port() {
            Some(p) => format!("{host}:{p}"),
            None => host.to_string(),
        };
        let req =
            format!("GET /healthz HTTP/1.1\r\nHost: {host_header}\r\nConnection: close\r\n\r\n");
        if let Err(e) = stream.write_all(req.as_bytes()) {
            return Err(format!(
                "Connected to {origin}, but the request failed: {e}."
            ));
        }
        let mut buf = [0u8; 64];
        match stream.read(&mut buf) {
            Ok(n) if n > 0 => {
                if !String::from_utf8_lossy(&buf[..n]).starts_with("HTTP/") {
                    return Err(format!("{origin} did not answer as a web server."));
                }
            }
            Ok(_) => return Err(format!("{origin} closed the connection without answering.")),
            Err(e) => return Err(format!("{origin} did not answer in time: {e}.")),
        }
    }

    Ok(())
}

fn open_external_url(url: &Url) {
    let scheme = url.scheme();
    if (scheme != "http" && scheme != "https")
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return;
    }

    // The URL is one argument to the opener, never part of a shell string.
    // Each opener by its full path (`local::system_program`).
    #[cfg(target_os = "macos")]
    if let Some(open) = local::system_program("open") {
        let _ = Command::new(open).arg(url.as_str()).spawn();
    }
    #[cfg(target_os = "linux")]
    if let Some(xdg_open) = local::system_program("xdg-open") {
        let _ = Command::new(xdg_open).arg(url.as_str()).spawn();
    }
    #[cfg(target_os = "windows")]
    if let Some(rundll32) = local::system_program("rundll32") {
        let mut cmd = Command::new(rundll32);
        cmd.args(["url.dll,FileProtocolHandler", url.as_str()])
            .creation_flags(CREATE_NO_WINDOW);
        let _ = cmd.spawn();
    }
}

/// Opens an outside address a server's page asked for (a link with
/// `target="_blank"`) in the browser, within the limit (`OutsideOpens`);
/// a dropped one gets a line in `logs/desktop.log`, at most once a minute
/// for each server.
fn open_outside(state: &AppState, server: Option<&str>, url: &Url) {
    let server = server.unwrap_or("the launcher");
    let focused = state.focused.load(Ordering::SeqCst);
    let now = Instant::now();
    let Ok(mut opens) = state.outside_opens.lock() else {
        return;
    };
    match opens.admit(server, focused, now) {
        Ok(()) => {
            drop(opens);
            open_external_url(url);
        }
        Err(refusal) => {
            if opens.note_refusal(server, now) {
                drop(opens);
                let shown: String = url.as_str().chars().take(200).collect();
                local::append_line(
                    &state.desktop_log_path(),
                    &format!(
                        "Did not open {shown} in the browser for {server}: {}. Others refused in the next minute are not written here.",
                        refusal.reason()
                    ),
                );
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Webview helpers
// ---------------------------------------------------------------------------

fn js_string(s: &str) -> String {
    serde_json::to_string(s).unwrap_or_else(|_| "\"\"".to_string())
}

fn update_window_title(handle: &AppHandle, profile: &ServerProfile) {
    if let Some(win) = handle.get_webview_window("main") {
        let title = match profile.mode {
            ServerMode::Local => "techat".to_string(),
            ServerMode::Remote => format!("techat — {}", profile.name),
        };
        let _ = win.set_title(&title);
    }
}

fn navigate_webview(handle: &AppHandle, url: &Url) {
    if let Some(win) = handle.get_webview_window("main") {
        let _ = win.navigate(url.clone());
    }
}

/// Status and errors are drawn by the bundled UI. If the webview is showing a
/// server page, go back to the bundled UI; on load it reads the state and
/// shows the latest status or error itself.
fn show_in_bundled_ui(handle: &AppHandle, state: &AppState, js: &str) {
    let Some(win) = handle.get_webview_window("main") else {
        return;
    };
    let on_bundled_ui = win.url().map(|u| is_bundled_ui_url(&u)).unwrap_or(false);
    if on_bundled_ui {
        let _ = win.eval(js);
    } else {
        let _ = win.navigate(state.bundled_ui_url(None));
    }
}

fn show_ui_status(handle: &AppHandle, state: &AppState, msg: &str) {
    if let Ok(mut rt) = state.runtime.lock() {
        rt.status_message = msg.to_string();
        rt.last_error = None;
    }
    let js = format!(
        "window.__setStatus && window.__setStatus({});",
        js_string(msg)
    );
    show_in_bundled_ui(handle, state, &js);
}

fn show_ui_error(handle: &AppHandle, state: &AppState, msg: &str) {
    if let Ok(mut rt) = state.runtime.lock() {
        rt.last_error = Some(msg.to_string());
    }
    let js = format!(
        "window.__showError && window.__showError({});",
        js_string(msg)
    );
    show_in_bundled_ui(handle, state, &js);
}

fn show_error_if_current(handle: &AppHandle, state: &AppState, generation: u64, msg: &str) {
    if state.is_current_generation(generation) {
        show_ui_error(handle, state, msg);
    }
}

// ---------------------------------------------------------------------------
// Notifications and the badge (docs/DESKTOP.md, "Notifications")
// ---------------------------------------------------------------------------

/// Lets pages of `origin`, the server now in use, call `desktop_notify` and
/// nothing else. Granted the first time the app opens a server, by its
/// exact origin (scheme, host and port), never a pattern of hosts. A grant
/// cannot be taken back while the app runs, so the command itself also
/// checks that the page is on the server in use; the window never shows
/// another server's pages anyway.
fn grant_server(handle: &AppHandle, state: &AppState, origin: &str) {
    let Ok(mut granted) = state.granted.lock() else {
        return;
    };
    if granted.contains(origin) {
        return;
    }
    // Checked first: Tauri gives up on a pattern it cannot read by
    // stopping the app, not with an error.
    let result = server_pattern(origin).and_then(|pattern| {
        let capability = CapabilityBuilder::new(format!("server-{}", granted.len() + 1))
            .remote(pattern)
            .local(false)
            .window("main")
            .permission(SERVER_PERMISSION);
        handle.add_capability(capability).map_err(|e| e.to_string())
    });
    match result {
        Ok(()) => {
            granted.insert(origin.to_string());
            if let Ok(mut off) = state.notifications_off.lock() {
                off.remove(origin);
            }
        }
        Err(reason) => {
            if let Ok(mut off) = state.notifications_off.lock() {
                off.insert(origin.to_string());
            }
            local::append_line(
                &state.desktop_log_path(),
                &format!("Notifications are off for {origin}: {reason}"),
            );
        }
    }
}

/// The unread total on the app's icon: the Dock's badge on a Mac, the
/// launcher's count on Linux where the desktop has one, a dot over the
/// taskbar button on Windows. Zero clears it.
fn set_badge(win: &WebviewWindow, unread: i64) {
    #[cfg(not(target_os = "windows"))]
    {
        let _ = win.set_badge_count(notify::badge_count(unread));
    }
    #[cfg(target_os = "windows")]
    {
        let icon = notify::badge_count(unread).map(|_| {
            let (rgba, width, height) = notify::dot_icon();
            tauri::image::Image::new_owned(rgba, width, height)
        });
        let _ = win.set_overlay_icon(icon);
    }
}

/// The pages a grant covers: every path on exactly `origin`, written as a
/// URLPattern with every character URLPattern reads specially escaped, so
/// a host is matched as the letters it has and nothing else. Checked to
/// read as a pattern and to match the origin itself; an error says why not.
fn server_pattern(origin: &str) -> Result<String, String> {
    let url = Url::parse(origin).map_err(|e| format!("not an address ({e})"))?;
    let host = url.host_str().ok_or("no host")?;
    let mut pattern = format!("{}://", url.scheme());
    for c in host.chars() {
        if "\\*()?+{}[]:#/@".contains(c) {
            pattern.push('\\');
        }
        pattern.push(c);
    }
    if let Some(port) = url.port() {
        pattern.push_str(&format!(":{port}"));
    }
    pattern.push_str("/*");

    let compiled = tauri::utils::url::UrlPattern::from_str(&pattern)
        .map_err(|e| format!("its address cannot be granted ({e})"))?;
    let home = url.join("/").map_err(|e| e.to_string())?;
    if compiled.test(&home) {
        Ok(pattern)
    } else {
        Err("its address cannot be granted exactly".to_string())
    }
}

/// The origin of a page, as the app writes a server's address.
fn origin_of(url: &Url) -> String {
    url.origin().ascii_serialization()
}

/// True when `page` is on the server in use, the only one that may notify.
fn page_may_notify(page: &Url, active_origin: Option<&str>) -> bool {
    active_origin == Some(origin_of(page).as_str())
}

/// A click on a notification: the window comes forward and opens what it
/// is about, if that server is still the one in use.
fn open_notification(handle: &AppHandle, state: &AppState, number: i32) {
    let Some((origin, path)) = state.shown.lock().ok().and_then(|s| s.target(number)) else {
        return;
    };
    let active = state
        .runtime
        .lock()
        .ok()
        .and_then(|rt| rt.active_origin.clone());
    let Some(win) = handle.get_webview_window("main") else {
        return;
    };
    let _ = win.unminimize();
    let _ = win.show();
    let _ = win.set_focus();
    if active.as_deref() == Some(origin.as_str()) {
        if let Some(url) = notify::click_target(&origin, &path) {
            let _ = win.navigate(url);
        }
    }
}

// ---------------------------------------------------------------------------
// The update check (docs/DESKTOP.md, "Updating")
// ---------------------------------------------------------------------------

/// Checks now, and then once a day while the check is on.
fn start_update_checks(handle: AppHandle, state: AppState) {
    thread::spawn(move || loop {
        run_update_check(&handle, &state);
        thread::sleep(updates::INTERVAL);
    });
}

fn run_update_check(handle: &AppHandle, state: &AppState) {
    if !state.check_for_updates.load(Ordering::SeqCst) {
        return;
    }
    let Some(update) = updates::check(
        updates::LATEST_RELEASE_API,
        env!("CARGO_PKG_VERSION"),
        updates::TIMEOUT,
    ) else {
        return;
    };
    // Turned off while the request was out: say nothing.
    if !state.check_for_updates.load(Ordering::SeqCst) {
        return;
    }
    if let Ok(mut slot) = state.update.lock() {
        *slot = Some(update.clone());
    }
    show_update(handle, state, Some(&update));
}

/// Says in the menu and the launcher that `update` is available, or takes
/// both back with none.
fn show_update(handle: &AppHandle, state: &AppState, update: Option<&Update>) {
    let host = handle
        .menu()
        .and_then(|menu| match menu.get(MENU_UPDATE_HOST) {
            Some(MenuItemKind::Submenu(sub)) => Some(sub),
            _ => None,
        });
    if let (Some(host), Ok(mut slot)) = (host, state.update_item.lock()) {
        match (update, slot.as_ref()) {
            (Some(update), Some(item)) => {
                let _ = item.set_text(update_menu_text(update));
            }
            (Some(update), None) => {
                if let Ok(item) =
                    MenuItemBuilder::with_id(MENU_UPDATE, update_menu_text(update)).build(handle)
                {
                    // After About on a Mac; first in Workspace elsewhere.
                    let at = if cfg!(target_os = "macos") { 1 } else { 0 };
                    if host.insert(&item, at).is_ok() {
                        *slot = Some(item);
                    }
                }
            }
            (None, Some(item)) => {
                let _ = host.remove(item);
                *slot = None;
            }
            (None, None) => {}
        }
    }

    if let Some(win) = handle.get_webview_window("main") {
        if win.url().map(|u| is_bundled_ui_url(&u)).unwrap_or(false) {
            let json = serde_json::to_string(&update).unwrap_or_else(|_| "null".to_string());
            let _ = win.eval(format!("window.__setUpdate && window.__setUpdate({json});"));
        }
    }
}

fn update_menu_text(update: &Update) -> String {
    format!("techat {} is available: Download…", update.version)
}

fn open_update_page(state: &AppState) {
    let url = state
        .update
        .lock()
        .ok()
        .and_then(|u| u.as_ref().map(|u| u.url.clone()));
    if let Some(url) = url.and_then(|u| Url::parse(&u).ok()) {
        open_external_url(&url);
    }
}

// ---------------------------------------------------------------------------
// Switching
// ---------------------------------------------------------------------------

fn activate_profile(handle: AppHandle, state: AppState, target: ServerProfile) {
    update_window_title(&handle, &target);
    // The badge counted the server before; the next one sets its own.
    if let Some(win) = handle.get_webview_window("main") {
        set_badge(&win, 0);
    }

    // Probe the local server without holding the lock: the navigation guard
    // reads the same lock on every page load.
    let known_port = state.runtime.lock().ok().and_then(|rt| rt.local_port);
    let local_healthy = known_port.map(check_http_ready).unwrap_or(false);

    let (generation, plan) = {
        let mut rt = state.runtime.lock().expect("runtime mutex poisoned");
        rt.generation = rt.generation.wrapping_add(1);
        rt.last_error = None;
        rt.server_exited = false;
        rt.refused = false;
        rt.first_run = false;
        if !local_healthy {
            rt.local_port = None;
        }
        let snap = RuntimeSnapshot {
            local_port: rt.local_port,
            active_origin: rt.active_origin.clone(),
        };
        (rt.generation, plan_switch(&snap, &target, local_healthy))
    };

    let plan = match plan {
        Ok(p) => p,
        Err(e) => {
            show_ui_error(&handle, &state, &e);
            return;
        }
    };

    match plan {
        SwitchPlan::ReuseLocal { port, origin } => {
            if let Ok(mut rt) = state.runtime.lock() {
                rt.local_port = Some(port);
                rt.allowed_origin = Some(origin.clone());
                rt.active_origin = Some(origin.clone());
                rt.status_message = "Connected to the local workspace.".to_string();
            }
            grant_server(&handle, &state, &origin);
            if let Ok(url) = Url::parse(&format!("{origin}/")) {
                navigate_webview(&handle, &url);
            }
        }
        SwitchPlan::ConnectRemote {
            stop_local: _,
            origin,
            profile_name,
        } => {
            // Never leave the bundled server running behind a remote profile.
            // Stopping unconditionally also ends a server that is still
            // starting from an earlier switch.
            stop_backend(&state);

            if let Ok(mut rt) = state.runtime.lock() {
                rt.local_port = None;
                rt.allowed_origin = Some(origin.clone());
                rt.active_origin = None;
            }
            show_ui_status(&handle, &state, &format!("Connecting to {origin}…"));

            thread::spawn(move || {
                let result = probe_remote_origin(&origin);
                if !state.is_current_generation(generation) {
                    return;
                }
                match result {
                    Ok(()) => {
                        if let Ok(mut rt) = state.runtime.lock() {
                            if rt.generation != generation {
                                return;
                            }
                            rt.allowed_origin = Some(origin.clone());
                            rt.active_origin = Some(origin.clone());
                            rt.status_message = format!("Connected to {profile_name}.");
                            rt.last_error = None;
                        }
                        grant_server(&handle, &state, &origin);
                        if let Ok(url) = Url::parse(&format!("{origin}/")) {
                            navigate_webview(&handle, &url);
                        }
                    }
                    Err(e) => show_ui_error(
                        &handle,
                        &state,
                        &format!(
                            "Could not reach {profile_name}. {e} Check your connection and retry, or switch servers."
                        ),
                    ),
                }
            });
        }
        SwitchPlan::StartLocal => {
            stop_backend(&state);
            if let Ok(mut rt) = state.runtime.lock() {
                rt.local_port = None;
                rt.allowed_origin = None;
                rt.active_origin = None;
            }
            show_ui_status(&handle, &state, "Starting the techat server…");

            thread::spawn(move || start_local(handle, state, generation));
        }
    }
}

/// Starts the bundled techat release and navigates to it once `/healthz`
/// answers. Every step checks the generation so a newer switch wins.
fn start_local(handle: AppHandle, state: AppState, generation: u64) {
    // One local start at a time (see AppState::local_start).
    let start_lock = Arc::clone(&state.local_start);
    let _one_at_a_time = start_lock.lock().unwrap_or_else(|e| e.into_inner());
    if !state.is_current_generation(generation) {
        return;
    }
    let data_dir = state.app_data_dir.join("data");
    let release_tmp = state.app_data_dir.join("release_tmp");
    // Readable by you only: the database, uploads and the log are inside.
    let prepared = local::create_private_dir(&state.app_data_dir)
        .and_then(|_| local::create_private_dir(&data_dir))
        .and_then(|_| local::create_private_dir(&state.logs_dir()))
        .and_then(|_| fs::create_dir_all(&release_tmp));
    if let Err(e) = prepared {
        show_error_if_current(
            &handle,
            &state,
            generation,
            &format!(
                "Could not prepare the data folder {}: {e}. Check that you can write to it, then retry.",
                state.app_data_dir.display()
            ),
        );
        return;
    }

    let secret_key_base = match load_or_create_secret_key_base(&state.app_data_dir) {
        Ok(s) => s,
        Err(e) => return show_error_if_current(&handle, &state, generation, &e),
    };
    let release_dir = match find_release_dir(&handle) {
        Ok(d) => d,
        Err(e) => return show_error_if_current(&handle, &state, generation, &e),
    };

    if !state.is_current_generation(generation) {
        return;
    }

    // A server left running by a crash or a force-quit still holds the data
    // folder and the port: end it first. A start that was superseded never
    // gets here, so this never ends a newer start's server.
    local::end_stale_server(&state.pid_path(), &data_dir, &release_dir);

    // The same port as last time, unless something else has taken it.
    let port = match local::choose_local_port(&state.port_path()) {
        Ok(p) => p,
        Err(e) => return show_error_if_current(&handle, &state, generation, &e),
    };

    if !state.is_current_generation(generation) {
        return;
    }

    let log = start_server_log(&state, port);
    let stderr_tail = Arc::new(OutputTail::new());
    let child = match spawn_backend(
        &release_dir,
        &state.app_data_dir,
        port,
        &secret_key_base,
        log,
        Some(Arc::clone(&stderr_tail)),
    ) {
        Ok(c) => c,
        Err(e) => return show_error_if_current(&handle, &state, generation, &e),
    };
    let pid = child.id();

    // Hand the child over while holding the runtime lock, so a switch that
    // bumps the generation afterwards always finds it in the slot to stop.
    // The pid file names only the server that is in the slot.
    let (installed, leftover) = {
        let rt = state.runtime.lock().expect("runtime mutex poisoned");
        if rt.generation != generation {
            (false, Some(child))
        } else {
            let mut slot = state.child_slot.lock().expect("child mutex poisoned");
            local::write_pid(&state.pid_path(), pid);
            (true, slot.replace(child))
        }
    };
    if let Some(old) = leftover {
        let old_pid = old.id();
        kill_child(old);
        if old_pid != pid {
            local::clear_pid(&state.pid_path(), old_pid);
        }
    }
    if !installed {
        return;
    }

    let local_origin = format!("http://127.0.0.1:{port}");
    let deadline = Instant::now() + LOCAL_START_TIMEOUT;
    while Instant::now() < deadline {
        if !state.is_current_generation(generation) {
            return;
        }

        // Give up if the server exited (or was stopped by a switch).
        match slot_child_status(&state, pid) {
            None => return,
            Some(Some(status)) => {
                if let Some(child) = take_child_if_current(&state, generation, pid, |_| {}) {
                    stop_child(&state, child);
                    // A refusal (a data folder from a newer techat) is shown
                    // in the server's own words; anything else as before.
                    stderr_tail.wait_closed(REFUSAL_WAIT);
                    let msg = match start_refusal(&stderr_tail) {
                        Some(sentence) => {
                            if let Ok(mut rt) = state.runtime.lock() {
                                if rt.generation == generation {
                                    rt.refused = true;
                                }
                            }
                            sentence
                        }
                        None => server_stopped_message(
                            true,
                            &status,
                            &state.log_path(),
                            &state.crash_dump_path(),
                        ),
                    };
                    show_error_if_current(&handle, &state, generation, &msg);
                }
                return;
            }
            Some(None) => {}
        }

        if check_http_ready(port) {
            {
                let Ok(mut rt) = state.runtime.lock() else {
                    return;
                };
                if rt.generation != generation {
                    return;
                }
                // Only our own server, still running, becomes the workspace.
                if slot_child_status(&state, pid) != Some(None) {
                    continue;
                }
                rt.local_port = Some(port);
                rt.allowed_origin = Some(local_origin.clone());
                rt.active_origin = Some(local_origin.clone());
                rt.status_message = "Connected to the local workspace.".to_string();
                rt.last_error = None;
            }
            grant_server(&handle, &state, &local_origin);
            if let Ok(url) = Url::parse(&format!("{local_origin}/")) {
                navigate_webview(&handle, &url);
            }
            thread::spawn(move || watch_local(handle, state, generation, pid));
            return;
        }

        thread::sleep(Duration::from_millis(250));
    }

    if let Some(child) = take_child_if_current(&state, generation, pid, |_| {}) {
        stop_child(&state, child);
        show_error_if_current(
            &handle,
            &state,
            generation,
            &format!(
                "The techat server did not start within 60 seconds. Its log is {}. Retry, or quit and open the app again.",
                state.log_path().display()
            ),
        );
    }
}

/// Opens the server log for a new start: the last run's log moves to
/// `server.log.1`, and the first line says what is starting. None if the log
/// cannot be written, in which case the output is dropped as before.
fn start_server_log(state: &AppState, port: u16) -> Option<Arc<Mutex<RotatingLog>>> {
    let mut log = match RotatingLog::open(&state.log_path(), local::LOG_MAX_BYTES, local::LOG_KEEP)
    {
        Ok(log) => log,
        Err(_) => return None,
    };
    if !log.is_empty() {
        let _ = log.rotate();
    }
    let started = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let _ = log.write_all(
        format!(
            "techat desktop {}: starting the local server on http://127.0.0.1:{port} (unix time {started})\n",
            env!("CARGO_PKG_VERSION")
        )
        .as_bytes(),
    );
    Some(Arc::new(Mutex::new(log)))
}

/// Watches the local server `pid` while it is the one in use. When it exits,
/// the launcher says so, names the log and offers Restart. A switch, or a
/// newer server in the slot, ends the watch without touching anything.
fn watch_local(handle: AppHandle, state: AppState, generation: u64, pid: u32) {
    loop {
        thread::sleep(LOCAL_WATCH_INTERVAL);
        if !state.is_current_generation(generation) {
            return;
        }
        let status = match slot_child_status(&state, pid) {
            None => return,
            Some(None) => continue,
            Some(Some(status)) => status,
        };
        let taken = take_child_if_current(&state, generation, pid, |rt| {
            rt.local_port = None;
            rt.allowed_origin = None;
            rt.active_origin = None;
            rt.server_exited = true;
        });
        let Some(child) = taken else {
            return;
        };
        stop_child(&state, child);
        show_error_if_current(
            &handle,
            &state,
            generation,
            &server_stopped_message(false, &status, &state.log_path(), &state.crash_dump_path()),
        );
        return;
    }
}

// ---------------------------------------------------------------------------
// Menu
// ---------------------------------------------------------------------------

fn build_menu(handle: &AppHandle) -> tauri::Result<Menu<tauri::Wry>> {
    let switch_item = MenuItemBuilder::with_id(MENU_SWITCH_SERVER, "Switch Server / Workspace…")
        .accelerator("CmdOrCtrl+Shift+S")
        .build(handle)?;
    let reload_item = MenuItemBuilder::with_id(MENU_RELOAD_VIEW, "Reload")
        .accelerator("CmdOrCtrl+R")
        .build(handle)?;

    let edit_menu = SubmenuBuilder::new(handle, "Edit")
        .undo()
        .redo()
        .separator()
        .cut()
        .copy()
        .paste()
        .select_all()
        .build()?;

    #[cfg(target_os = "macos")]
    {
        let app_menu = SubmenuBuilder::with_id(handle, MENU_UPDATE_HOST, "techat")
            .about(None)
            .separator()
            .services()
            .separator()
            .hide()
            .hide_others()
            .show_all()
            .separator()
            .quit()
            .build()?;

        let workspace_menu = SubmenuBuilder::new(handle, "Workspace")
            .item(&switch_item)
            .item(&reload_item)
            .separator()
            .close_window()
            .build()?;

        let window_menu = SubmenuBuilder::new(handle, "Window")
            .minimize()
            .maximize()
            .build()?;

        MenuBuilder::new(handle)
            .item(&app_menu)
            .item(&workspace_menu)
            .item(&edit_menu)
            .item(&window_menu)
            .build()
    }

    #[cfg(not(target_os = "macos"))]
    {
        let workspace_menu = SubmenuBuilder::with_id(handle, MENU_UPDATE_HOST, "Workspace")
            .item(&switch_item)
            .item(&reload_item)
            .separator()
            .item(&tauri::menu::PredefinedMenuItem::quit(handle, None)?)
            .build()?;

        MenuBuilder::new(handle)
            .item(&workspace_menu)
            .item(&edit_menu)
            .build()
    }
}

// ---------------------------------------------------------------------------
// Commands for the bundled UI (capabilities/default.json grants them to local
// assets only; remote pages never get IPC)
// ---------------------------------------------------------------------------

#[tauri::command]
fn get_desktop_state(state: State<'_, AppState>) -> DesktopStateSnapshot {
    state.snapshot()
}

#[tauri::command]
fn connect_profile(
    handle: AppHandle,
    state: State<'_, AppState>,
    id: String,
) -> Result<DesktopStateSnapshot, String> {
    let target = {
        let mut rt = state.runtime.lock().expect("runtime mutex poisoned");
        let profile = rt.store.select_profile(&id)?;
        rt.store.save(&state.config_path)?;
        profile
    };
    activate_profile(handle, state.inner().clone(), target);
    Ok(state.snapshot())
}

#[tauri::command]
fn retry_active(handle: AppHandle, state: State<'_, AppState>) -> DesktopStateSnapshot {
    let target = {
        let rt = state.runtime.lock().expect("runtime mutex poisoned");
        rt.store.startup_profile()
    };
    if let Some(target) = target {
        activate_profile(handle, state.inner().clone(), target);
    }
    state.snapshot()
}

#[tauri::command]
fn open_logs_folder(state: State<'_, AppState>) -> Result<(), String> {
    let dir = state.logs_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("Could not open {}: {e}.", dir.display()))?;
    local::open_folder(&dir);
    Ok(())
}

#[tauri::command]
fn add_remote_profile(
    state: State<'_, AppState>,
    name: String,
    url: String,
) -> Result<DesktopStateSnapshot, String> {
    {
        let mut rt = state.runtime.lock().expect("runtime mutex poisoned");
        rt.store.add_remote(&name, &url)?;
        rt.store.save(&state.config_path)?;
    }
    Ok(state.snapshot())
}

#[tauri::command]
fn update_remote_profile(
    state: State<'_, AppState>,
    id: String,
    name: String,
    url: String,
) -> Result<DesktopStateSnapshot, String> {
    {
        let mut rt = state.runtime.lock().expect("runtime mutex poisoned");
        let updated = rt.store.update_remote(&id, &name, &url)?;
        if rt.store.active_profile_id == updated.id {
            // The old origin is no longer trusted; connecting again probes the new one.
            rt.allowed_origin = updated.url.clone();
            rt.active_origin = None;
        }
        rt.store.save(&state.config_path)?;
    }
    Ok(state.snapshot())
}

#[tauri::command]
fn remove_remote_profile(
    handle: AppHandle,
    state: State<'_, AppState>,
    id: String,
) -> Result<DesktopStateSnapshot, String> {
    let (was_active, fallback_profile) = {
        let mut rt = state.runtime.lock().expect("runtime mutex poisoned");
        let was_active = rt.store.remove_remote_and_save(&id, &state.config_path)?;
        if was_active {
            rt.allowed_origin = None;
            rt.active_origin = None;
        }
        (was_active, rt.store.active_profile())
    };
    if was_active {
        update_window_title(&handle, &fallback_profile);
    }
    Ok(state.snapshot())
}

#[tauri::command]
fn return_to_active(handle: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    let (origin, profile) = {
        let rt = state.runtime.lock().expect("runtime mutex poisoned");
        (rt.active_origin.clone(), rt.store.startup_profile())
    };
    let Some(profile) = profile else {
        return Ok(());
    };
    match origin {
        Some(origin) => {
            update_window_title(&handle, &profile);
            let url = Url::parse(&format!("{origin}/")).map_err(|e| e.to_string())?;
            navigate_webview(&handle, &url);
        }
        None => activate_profile(handle, state.inner().clone(), profile),
    }
    Ok(())
}

/// The one command a server page may call: show these notifications and
/// this unread total. Refused for any page but the server in use. Each item
/// is checked and cut to size (`notify::sanitize`); one about the room or
/// thread the focused window shows is not shown, as Web Push does not.
#[tauri::command]
fn desktop_notify(
    handle: AppHandle,
    webview: Webview,
    state: State<'_, AppState>,
    items: Vec<notify::Item>,
    unread: Option<i64>,
    skipped: Option<u32>,
    skipped_more: Option<bool>,
) -> Result<(), String> {
    let page = webview.url().map_err(|_| "No page.".to_string())?;
    let active = state
        .runtime
        .lock()
        .ok()
        .and_then(|rt| rt.active_origin.clone());
    if !page_may_notify(&page, active.as_deref()) {
        return Err("Only the server in use may notify.".to_string());
    }
    let origin = origin_of(&page);
    let Some(win) = handle.get_webview_window("main") else {
        return Ok(());
    };
    if let Some(unread) = unread {
        set_badge(&win, unread);
    }
    let focused = win.is_focused().unwrap_or(false);
    let now = Instant::now();
    // What the limit per minute held back, once the minute is over, and
    // what came while the computer slept: one notification each.
    let dropped = state
        .shown
        .lock()
        .map(|mut shown| shown.take_dropped(&origin, now))
        .unwrap_or(0);
    let more = notify::more_summary(dropped, state.away_seq.fetch_add(1, Ordering::SeqCst));
    let away = notify::away_summary(
        skipped.unwrap_or(0),
        skipped_more.unwrap_or(false),
        state.away_seq.fetch_add(1, Ordering::SeqCst),
    );
    for item in more.into_iter().chain(away).chain(
        items
            .into_iter()
            .take(notify::MAX_ITEMS_PER_CALL)
            .filter_map(notify::sanitize),
    ) {
        if notify::on_screen(&item, Some(&page), focused) {
            continue;
        }
        // Ids are the server's own: another server may use the same ones.
        let keyed = notify::Item {
            id: format!("{origin} {}", item.id),
            ..item.clone()
        };
        let Some(number) = state
            .shown
            .lock()
            .ok()
            .and_then(|mut shown| shown.admit(&keyed, &origin, now))
        else {
            continue;
        };
        let _ = handle
            .notification()
            .builder()
            .id(number)
            .title(item.title)
            .body(item.body)
            .show();
    }
    Ok(())
}

/// Turns the update check on or off; on checks at once.
#[tauri::command]
fn set_update_check(
    handle: AppHandle,
    state: State<'_, AppState>,
    on: bool,
) -> Result<DesktopStateSnapshot, String> {
    updates::Settings {
        check_for_updates: on,
    }
    .save(&state.settings_path)?;
    state.check_for_updates.store(on, Ordering::SeqCst);
    if on {
        let (handle, state) = (handle.clone(), state.inner().clone());
        thread::spawn(move || run_update_check(&handle, &state));
    } else {
        if let Ok(mut slot) = state.update.lock() {
            *slot = None;
        }
        show_update(&handle, state.inner(), None);
    }
    Ok(state.snapshot())
}

/// Opens the newer release's page in the browser.
#[tauri::command]
fn open_release_page(state: State<'_, AppState>) {
    open_update_page(state.inner());
}

/// Opens the page a newer techat is downloaded from, in the browser.
#[tauri::command]
fn open_releases_page() {
    if let Ok(url) = Url::parse(RELEASES_URL) {
        open_external_url(&url);
    }
}

#[tauri::command]
fn quit_app(handle: AppHandle) {
    handle.exit(0);
}

/// Makes the app's own folders: the app data folder (readable by you only on
/// macOS and Linux) and the config folder. The error names the folder and
/// what to check.
fn prepare_app_folders(app_data_dir: &Path, app_config_dir: &Path) -> Result<(), String> {
    for dir in [app_data_dir, app_config_dir] {
        local::create_private_dir(dir).map_err(|e| {
            format!(
                "techat could not create its folder {}: {e}. Check that you can write to the folder that holds it, and that the disk is not full, then open techat again.",
                dir.display()
            )
        })?;
    }
    Ok(())
}

fn main() {
    let child_slot: ChildSlot = Arc::new(Mutex::new(None));
    let child_for_setup = Arc::clone(&child_slot);

    let app = tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            get_desktop_state,
            connect_profile,
            retry_active,
            add_remote_profile,
            update_remote_profile,
            remove_remote_profile,
            return_to_active,
            open_logs_folder,
            open_releases_page,
            quit_app,
            set_update_check,
            open_release_page,
            desktop_notify,
        ])
        .plugin(tauri_plugin_notification::init())
        .setup(move |app| {
            let handle = app.handle().clone();

            let app_data_dir = handle
                .path()
                .app_data_dir()
                .unwrap_or_else(|_| std::env::temp_dir().join("com.lipforddutch.techat"));
            let app_config_dir = handle
                .path()
                .app_config_dir()
                .unwrap_or_else(|_| app_data_dir.clone());
            // A folder the app cannot make (a read-only Application Support,
            // a full disk) is said in the window, with Quit, not a panic.
            let setup_error = prepare_app_folders(&app_data_dir, &app_config_dir).err();
            let setup_failed = setup_error.is_some();

            let config_path = app_config_dir.join("server-profiles.json");
            // Nothing chosen and no local workspace yet: ask first.
            let first_run =
                !setup_failed && !config_path.exists() && !app_data_dir.join("data").exists();
            let store = ProfileStore::load(&config_path);
            let initial_profile = store.active_profile();
            let startup_profile = store.startup_profile();

            let runtime = Arc::new(Mutex::new(RuntimeState {
                store,
                local_port: None,
                allowed_origin: initial_profile.url.clone(),
                active_origin: None,
                generation: 0,
                status_message: "Starting techat…".to_string(),
                last_error: setup_error,
                bundled_ui_base: default_bundled_ui_base().to_string(),
                first_run,
                server_exited: false,
                setup_failed,
                refused: false,
            }));

            let settings_path = app_config_dir.join(updates::SETTINGS_FILE);
            let settings = updates::Settings::load(&settings_path);
            let state = AppState {
                runtime: Arc::clone(&runtime),
                child_slot: Arc::clone(&child_for_setup),
                config_path,
                app_data_dir,
                local_start: Arc::new(Mutex::new(())),
                granted: Arc::new(Mutex::new(HashSet::new())),
                notifications_off: Arc::new(Mutex::new(HashSet::new())),
                shown: Arc::new(Mutex::new(notify::Shown::default())),
                settings_path,
                check_for_updates: Arc::new(AtomicBool::new(settings.check_for_updates)),
                away_seq: Arc::new(AtomicU32::new(0)),
                update: Arc::new(Mutex::new(None)),
                update_item: Arc::new(Mutex::new(None)),
                focused: Arc::new(AtomicBool::new(false)),
                outside_opens: Arc::new(Mutex::new(OutsideOpens::default())),
            };

            app.set_menu(build_menu(&handle)?)?;

            // The window is created here, not from tauri.conf.json
            // ("create": false), so the navigation guard is in place before
            // the first page loads.
            let win_cfg = app
                .config()
                .app
                .windows
                .iter()
                .find(|w| w.label == "main")
                .cloned()
                .ok_or("missing main window configuration")?;

            let runtime_for_nav = Arc::clone(&runtime);
            let runtime_for_new_window = Arc::clone(&runtime);
            let runtime_for_download = Arc::clone(&runtime);
            let handle_for_new_window = handle.clone();
            let state_for_new_window = state.clone();
            let handle_for_download = handle.clone();
            let downloads: Arc<Mutex<HashMap<String, PathBuf>>> =
                Arc::new(Mutex::new(HashMap::new()));
            let window = WebviewWindowBuilder::from_config(&handle, &win_cfg)?
                // A page, or a frame in it, may go only to the server in use.
                // Nothing is opened in the browser from here: Tauri calls
                // this for frames too and cannot say which, so an iframe of
                // another site would otherwise open a browser tab.
                .on_navigation(move |url| {
                    let allowed = runtime_for_nav
                        .lock()
                        .ok()
                        .and_then(|rt| rt.allowed_origin.clone());
                    evaluate_navigation(url, allowed.as_deref())
                        == NavigationDecision::AllowInWebview
                })
                // Links in messages are target="_blank". The app has one
                // window, so a new window is never opened: the link goes to
                // the browser, within `OutsideOpens`, or to this window when
                // it is the server in use.
                .on_new_window(move |url, _features| {
                    let allowed = runtime_for_new_window
                        .lock()
                        .ok()
                        .and_then(|rt| rt.allowed_origin.clone());
                    match evaluate_new_window(&url, allowed.as_deref()) {
                        NavigationDecision::AllowInWebview => {
                            navigate_webview(&handle_for_new_window, &url)
                        }
                        NavigationDecision::OpenExternal => {
                            open_outside(&state_for_new_window, allowed.as_deref(), &url)
                        }
                        NavigationDecision::Block => {}
                    }
                    NewWindowResponse::Deny
                })
                // An attachment's Download link saves the file in the
                // Downloads folder and shows it there. Without a handler
                // WKWebView cancels every download.
                .on_download(move |_webview, event| match event {
                    DownloadEvent::Requested { url, destination } => {
                        let allowed = runtime_for_download
                            .lock()
                            .ok()
                            .and_then(|rt| rt.allowed_origin.clone());
                        let ok = download_allowed(&url, allowed.as_deref());
                        if ok {
                            if let Ok(mut map) = downloads.lock() {
                                map.insert(url.to_string(), destination.clone());
                            }
                        }
                        ok
                    }
                    DownloadEvent::Finished { url, path, success } => {
                        let saved = downloads
                            .lock()
                            .ok()
                            .and_then(|mut map| map.remove(url.as_str()));
                        // Shown only when it landed in the Downloads folder.
                        let downloads_dir = handle_for_download.path().download_dir().ok();
                        if success {
                            if let (Some(file), Some(dir)) = (path.or(saved), downloads_dir) {
                                if local::path_is_inside(&file, &dir) {
                                    local::reveal_file(&file);
                                }
                            }
                        }
                        true
                    }
                    _ => true,
                })
                .build()?;

            // Whether the window is in front, for `open_outside`. Asked once
            // here, then kept from the window's focus events.
            state
                .focused
                .store(window.is_focused().unwrap_or(false), Ordering::SeqCst);
            let focused_for_events = Arc::clone(&state.focused);
            window.on_window_event(move |event| {
                if let tauri::WindowEvent::Focused(now) = event {
                    focused_for_events.store(*now, Ordering::SeqCst);
                }
            });

            // Record the bundled UI origin Tauri uses on this platform.
            if let Ok(initial_url) = window.url() {
                if is_bundled_ui_url(&initial_url) {
                    if let Some(host) = initial_url.host_str() {
                        let scheme = initial_url.scheme();
                        let base = match initial_url.port() {
                            Some(p) => format!("{scheme}://{host}:{p}"),
                            None => format!("{scheme}://{host}"),
                        };
                        if let Ok(mut rt) = runtime.lock() {
                            rt.bundled_ui_base = base;
                        }
                    }
                }
            }

            app.manage(state.clone());

            let state_for_menu = state.clone();
            app.on_menu_event(move |app_handle, event| match event.id().as_ref() {
                MENU_SWITCH_SERVER => {
                    let switcher_url = state_for_menu.bundled_ui_url(Some("view=switcher"));
                    navigate_webview(app_handle, &switcher_url);
                }
                MENU_RELOAD_VIEW => {
                    if let Some(win) = app_handle.get_webview_window("main") {
                        let _ = win.eval("window.location.reload();");
                    }
                }
                MENU_UPDATE => open_update_page(&state_for_menu),
                _ => {}
            });

            // A click on a notification brings the window forward and opens
            // its room or thread. Not on a Mac: there the plugin learns of a
            // click by keeping a thread waiting for each notification until
            // it leaves Notification Center, which one left there never does
            // (`notify::CLICKS_TRACKED`). A click on a Mac still brings
            // techat forward; the system does that.
            if notify::CLICKS_TRACKED {
                let state_for_click = state.clone();
                let handle_for_click = handle.clone();
                let _ = app.notification().on_action(move |performed| {
                    if performed.action_id() == "tap" {
                        if let Some(shown) = performed.notification() {
                            open_notification(&handle_for_click, &state_for_click, shown.id());
                        }
                    }
                });
            }

            if !setup_failed {
                start_update_checks(handle.clone(), state.clone());
            }

            // With the server in use refused, its owner chooses what to open.
            match startup_profile {
                Some(profile) if !first_run && !setup_failed => {
                    activate_profile(handle, state, profile);
                }
                _ => update_window_title(&handle, &initial_profile),
            }
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building the techat desktop app");

    app.run(move |app_handle, event| {
        if let RunEvent::Exit = event {
            if let Some(state) = app_handle.try_state::<AppState>() {
                stop_backend(state.inner());
            } else if let Some(child) = child_slot.lock().ok().and_then(|mut g| g.take()) {
                kill_child(child);
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    /// The names of the `#[tauri::command]` functions in a source file.
    fn command_names(source: &str) -> Vec<String> {
        let mut names = Vec::new();
        let mut lines = source.lines();
        while let Some(line) = lines.next() {
            if line.trim() != "#[tauri::command]" {
                continue;
            }
            let Some(next) = lines.next() else { break };
            let rest = next
                .trim()
                .trim_start_matches("pub ")
                .trim_start_matches("async ");
            if let Some(rest) = rest.strip_prefix("fn ") {
                let name: String = rest
                    .chars()
                    .take_while(|c| c.is_alphanumeric() || *c == '_')
                    .collect();
                names.push(name);
            }
        }
        names
    }

    /// Every command must be listed in `build.rs`, registered in
    /// `generate_handler!`, have its generated permission file, and be
    /// granted by name in `capabilities/default.json` (local only), or the
    /// bundled launcher's button is refused at run time while everything
    /// else passes. `desktop_notify` alone is granted to the server in use,
    /// at run time, and never in `default.json`.
    #[test]
    fn every_command_is_listed_and_granted_by_name() {
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
        let read = |p: &str| std::fs::read_to_string(dir.join(p)).unwrap();
        let main_rs = read("src/main.rs");
        let build_rs = read("build.rs");
        let commands = command_names(&main_rs);
        assert!(commands.len() >= 10, "found {commands:?}");
        for module in [
            "src/local.rs",
            "src/profiles.rs",
            "src/notify.rs",
            "src/updates.rs",
        ] {
            assert!(
                command_names(&read(module)).is_empty(),
                "{module} defines a command: keep them in main.rs"
            );
        }

        let listed: Vec<&str> = build_rs
            .split("const COMMANDS")
            .nth(1)
            .and_then(|rest| rest.split("];").next())
            .unwrap()
            .split('"')
            .skip(1)
            .step_by(2)
            .collect();
        let mut sorted_commands: Vec<&str> = commands.iter().map(String::as_str).collect();
        sorted_commands.sort();
        let mut sorted_listed = listed.clone();
        sorted_listed.sort();
        assert_eq!(sorted_commands, sorted_listed, "build.rs COMMANDS");

        let handler = main_rs
            .split("generate_handler![")
            .nth(1)
            .and_then(|rest| rest.split("])").next())
            .unwrap();
        let mut registered: Vec<&str> = handler
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        registered.sort();
        assert_eq!(sorted_commands, registered, "generate_handler!");

        let capability: serde_json::Value =
            serde_json::from_str(&read("capabilities/default.json")).unwrap();
        assert_eq!(capability["local"], serde_json::Value::Bool(true));
        assert!(capability.get("remote").is_none(), "no remote grant");
        let granted: Vec<&str> = capability["permissions"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|p| p.as_str())
            .collect();

        assert_eq!(SERVER_PERMISSION, "allow-desktop-notify");
        for name in &commands {
            let toml = dir.join(format!("permissions/autogenerated/{name}.toml"));
            assert!(toml.exists(), "no generated permission for {name}");
            let allow = format!("allow-{}", name.replace('_', "-"));
            if name == "desktop_notify" {
                assert!(!granted.contains(&allow.as_str()), "{allow} is for servers");
            } else {
                assert!(granted.contains(&allow.as_str()), "{allow} missing");
            }
        }
        for permission in &granted {
            if let Some(cmd) = permission.strip_prefix("allow-") {
                assert!(
                    commands.contains(&cmd.replace('-', "_")),
                    "{permission} grants no command"
                );
            }
        }
    }

    #[test]
    fn only_the_server_in_use_may_notify() {
        let page = |u: &str| Url::parse(u).unwrap();
        let local = Some("http://127.0.0.1:53817");
        assert!(page_may_notify(
            &page("http://127.0.0.1:53817/rooms/general"),
            local
        ));
        assert!(!page_may_notify(
            &page("http://127.0.0.1:53818/rooms/general"),
            local
        ));
        assert!(!page_may_notify(&page("http://localhost:53817/"), local));
        assert!(!page_may_notify(&page("http://127.0.0.1:53817/"), None));
        assert!(!page_may_notify(
            &page("tauri://localhost/index.html"),
            local
        ));

        let team = Some("https://techat.example.org");
        assert!(page_may_notify(
            &page("https://techat.example.org/rooms/x"),
            team
        ));
        assert!(page_may_notify(
            &page("https://techat.example.org:443/"),
            team
        ));
        assert!(!page_may_notify(&page("http://techat.example.org/"), team));
        assert!(!page_may_notify(
            &page("https://evil.techat.example.org/"),
            team
        ));
        assert!(!page_may_notify(
            &page("https://techat.example.org.evil.example/"),
            team
        ));
    }

    fn grant_matches(origin: &str, url: &str) -> bool {
        let pattern = server_pattern(origin).unwrap();
        tauri::utils::url::UrlPattern::from_str(&pattern)
            .unwrap()
            .test(&Url::parse(url).unwrap())
    }

    #[test]
    fn the_grant_names_exactly_the_servers_origin() {
        let local = "http://127.0.0.1:53817";
        assert!(grant_matches(local, "http://127.0.0.1:53817/"));
        assert!(grant_matches(
            local,
            "http://127.0.0.1:53817/rooms/general/threads/3?at=4"
        ));
        assert!(!grant_matches(local, "http://127.0.0.1:53818/"));
        assert!(!grant_matches(local, "https://127.0.0.1:53817/"));
        assert!(!grant_matches(local, "http://localhost:53817/"));

        let team = "https://techat.example.org";
        assert!(grant_matches(
            team,
            "https://techat.example.org/rooms/general"
        ));
        assert!(!grant_matches(team, "https://evil.example/"));
        assert!(!grant_matches(team, "https://sub.techat.example.org/"));
        assert!(!grant_matches(team, "https://techat.example.org:8443/"));
    }

    #[test]
    fn a_grant_for_an_ipv6_server_works() {
        for (origin, page, other) in [
            (
                "http://[::1]:4000",
                "http://[::1]:4000/rooms/x",
                "http://[::2]:4000/",
            ),
            (
                "https://[2001:db8::1]",
                "https://[2001:db8::1]/",
                "https://[2001:db8::2]/",
            ),
        ] {
            assert!(grant_matches(origin, page), "{origin}");
            assert!(!grant_matches(origin, other), "{origin}");
        }
    }

    #[test]
    fn special_characters_in_a_host_match_only_themselves() {
        // URLPattern reads `*` as anything and `(` as a group: escaped,
        // each is only itself.
        let star = "https://a*b.example";
        assert!(grant_matches(star, "https://a*b.example/"));
        assert!(!grant_matches(star, "https://aEVILb.example/"));
        assert!(!grant_matches(star, "https://ab.example/"));
        let paren = "https://x(y).example";
        assert!(grant_matches(paren, "https://x(y).example/"));
        assert!(!grant_matches(paren, "https://xy.example/"));
    }

    #[test]
    fn a_port_upper_case_and_a_trailing_dot() {
        let ported = "https://techat.example.org:8443";
        assert!(grant_matches(ported, "https://techat.example.org:8443/x"));
        assert!(!grant_matches(ported, "https://techat.example.org/x"));

        // The app keeps addresses as the url crate writes them: lower case.
        let upper = origin_of(&Url::parse("https://TeChat.Example.ORG").unwrap());
        assert_eq!(upper, "https://techat.example.org");
        assert!(grant_matches(&upper, "https://TECHAT.example.org/"));

        let dotted = "https://techat.example.org.";
        assert!(grant_matches(dotted, "https://techat.example.org./"));
        assert!(!grant_matches(dotted, "https://techat.example.org/"));
    }

    #[test]
    fn an_address_that_is_no_origin_is_refused_with_a_reason() {
        assert!(server_pattern("not an address").is_err());
        assert!(server_pattern("file:///tmp/x").is_err());
    }

    #[cfg_attr(not(unix), allow(dead_code))]
    fn temp_dir(label: &str) -> PathBuf {
        let mut bytes = [0u8; 6];
        rand::thread_rng().fill_bytes(&mut bytes);
        let suffix: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
        let dir = std::env::temp_dir().join(format!("techat-desktop-test-{label}-{suffix}"));
        fs::create_dir_all(&dir).unwrap();
        fs::canonicalize(dir).unwrap()
    }

    /// Every file under `dir`, relative to it.
    #[cfg_attr(not(unix), allow(dead_code))]
    fn files_under(dir: &Path) -> Vec<PathBuf> {
        let mut found = Vec::new();
        let mut stack = vec![dir.to_path_buf()];
        while let Some(d) = stack.pop() {
            for entry in fs::read_dir(&d).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() {
                    stack.push(path);
                } else {
                    found.push(path.strip_prefix(dir).unwrap().to_path_buf());
                }
            }
        }
        found.sort();
        found
    }

    #[cfg(unix)]
    #[test]
    fn a_stopped_server_is_described_in_words() {
        use std::os::unix::process::ExitStatusExt;
        let status = |raw: i32| std::process::ExitStatus::from_raw(raw);
        // A wait status: the code in the high byte, or the signal number.
        assert_eq!(describe_exit(&status(9)), "it was ended by the system");
        assert_eq!(
            describe_exit(&status(15)),
            "it was asked to stop by another program"
        );
        assert_eq!(describe_exit(&status(11)), "it crashed");
        assert_eq!(describe_exit(&status(1 << 8)), "it exited with status 1");
        assert_eq!(describe_exit(&status(0)), "it exited with status 0");

        let dir = temp_dir("stopped-words");
        let log = dir.join("logs/server.log");
        let dump = dir.join("logs/erl_crash.dump");
        let msg = server_stopped_message(false, &status(9), &log, &dump);
        assert_eq!(
            msg,
            format!(
                "The techat server stopped: it was ended by the system. Its log is {}. Restart it, or switch servers.",
                log.display()
            )
        );
        assert!(!msg.contains("SIGKILL") && !msg.contains("signal:"));

        // A crash dump, when the BEAM wrote one, is named.
        fs::create_dir_all(dump.parent().unwrap()).unwrap();
        fs::write(&dump, "=erl_crash_dump:0.5").unwrap();
        let msg = server_stopped_message(true, &status(1 << 8), &log, &dump);
        assert!(
            msg.starts_with("The techat server stopped while starting: it exited with status 1.")
        );
        assert!(msg.contains(&format!("It saved a crash report to {}.", dump.display())));
        assert!(msg.ends_with("Retry, or quit and open the app again."));
        let _ = fs::remove_dir_all(dir);
    }

    /// A stand-in release whose `bin/techat` records how it was started and
    /// then fails the way the BEAM does: it writes `erl_crash.dump` to
    /// `$ERL_CRASH_DUMP`, or to the working directory when that is unset.
    #[cfg(unix)]
    fn failing_release(root: &Path) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let release = root.join("techat.app/Contents/Resources/resources/release");
        fs::create_dir_all(release.join("bin")).unwrap();
        let script = release.join("bin/techat");
        fs::write(
            &script,
            "#!/bin/sh\n\
             pwd -P > \"$TECHAT_TEST_RECORD\"\n\
             echo \"stop=$TECHAT_STOP_ON_STDIN_CLOSE\" >> \"$TECHAT_TEST_RECORD\"\n\
             if [ -p /dev/stdin ]; then echo stdin=pipe >> \"$TECHAT_TEST_RECORD\"; fi\n\
             echo 'Kernel pid terminated' >&2\n\
             echo '=erl_crash_dump:0.5' > \"${ERL_CRASH_DUMP:-erl_crash.dump}\"\n\
             exit 1\n",
        )
        .unwrap();
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
        release
    }

    #[cfg(unix)]
    #[test]
    fn a_failed_start_writes_nothing_into_the_app() {
        let dir = temp_dir("no-write-in-bundle");
        let release = failing_release(&dir);
        let app_data = dir.join("app data");
        for sub in ["data", "logs", "release_tmp"] {
            fs::create_dir_all(app_data.join(sub)).unwrap();
        }
        // A dump from an earlier run is kept, one back.
        let dump = crash_dump_path(&app_data);
        fs::write(&dump, "older").unwrap();
        let record = dir.join("record.txt");
        std::env::set_var("TECHAT_TEST_RECORD", &record);
        let before = files_under(&release);

        let mut child = spawn_backend(&release, &app_data, 4999, "s", None, None).unwrap();
        assert!(
            child.stdin.is_some(),
            "the app holds the server's standard input"
        );
        let status = child.wait().unwrap();
        assert_eq!(status.code(), Some(1));

        // Nothing new in the release folder; the dump is beside the log.
        assert_eq!(files_under(&release), before);
        assert_eq!(fs::read_to_string(&dump).unwrap(), "=erl_crash_dump:0.5\n");
        assert_eq!(
            fs::read_to_string(app_data.join("logs/erl_crash.dump.1")).unwrap(),
            "older"
        );
        let recorded = fs::read_to_string(&record).unwrap();
        let mut lines = recorded.lines();
        assert_eq!(
            fs::canonicalize(lines.next().unwrap()).unwrap(),
            fs::canonicalize(&app_data).unwrap(),
            "the server runs in the app data folder"
        );
        assert_eq!(lines.next(), Some("stop=true"));
        assert_eq!(lines.next(), Some("stdin=pipe"));

        let msg = server_stopped_message(true, &status, &dir.join("logs/server.log"), &dump);
        assert!(msg.contains(&dump.display().to_string()));
        let _ = fs::remove_dir_all(dir);
    }

    /// A stand-in release whose `bin/techat` talks the way the real server
    /// does on a data folder from a newer techat: a few log lines, then the
    /// marker and the sentence as its last line on standard error, exit 1.
    #[cfg(unix)]
    fn release_that_says(root: &Path, last_line: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let release = root.join("release");
        fs::create_dir_all(release.join("bin")).unwrap();
        let script = release.join("bin/techat");
        fs::write(
            &script,
            format!(
                "#!/bin/sh\n\
                 echo '12:00:00.000 [info] Starting techat'\n\
                 echo 'warning: a line on standard error' >&2\n\
                 printf '%s\\n' '{last_line}' >&2\n\
                 exit 1\n"
            ),
        )
        .unwrap();
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
        release
    }

    /// What a start of `release` that fails leaves in the tail, as the
    /// launcher reads it.
    #[cfg(unix)]
    fn failed_start(dir: &Path, release: &Path) -> Option<String> {
        let app_data = dir.join("app data");
        for sub in ["data", "logs", "release_tmp"] {
            fs::create_dir_all(app_data.join(sub)).unwrap();
        }
        let log = Arc::new(Mutex::new(
            RotatingLog::open(
                &app_data.join("logs/server.log"),
                local::LOG_MAX_BYTES,
                local::LOG_KEEP,
            )
            .unwrap(),
        ));
        let tail = Arc::new(OutputTail::new());
        let mut child = spawn_backend(
            release,
            &app_data,
            4999,
            "s",
            Some(log),
            Some(Arc::clone(&tail)),
        )
        .unwrap();
        assert_eq!(child.wait().unwrap().code(), Some(1));
        assert!(tail.wait_closed(REFUSAL_WAIT));
        // Everything still reaches the log.
        let logged = fs::read_to_string(app_data.join("logs/server.log")).unwrap();
        assert!(logged.contains("a line on standard error"));
        start_refusal(&tail)
    }

    #[cfg(unix)]
    #[test]
    fn a_refused_start_shows_the_servers_own_sentence() {
        let sentence = "This data folder was last opened by a newer techat (its database is at \
                        29991231000000, this techat knows up to 20261222120000). Install that \
                        version or newer, or restore a backup taken before the update.";
        let dir = temp_dir("refused");
        let release = release_that_says(&dir, &format!("{REFUSAL_MARKER}{sentence}"));
        assert_eq!(failed_start(&dir, &release).as_deref(), Some(sentence));
        let _ = fs::remove_dir_all(dir);

        // The same words without the marker, or any other last line, are
        // not a refusal: the start keeps today's message.
        let dir = temp_dir("not-refused");
        let release = release_that_says(&dir, sentence);
        assert_eq!(failed_start(&dir, &release), None);
        let _ = fs::remove_dir_all(dir);

        let dir = temp_dir("crashed");
        let release = release_that_says(&dir, "Kernel pid terminated (application_controller)");
        assert_eq!(failed_start(&dir, &release), None);
        let _ = fs::remove_dir_all(dir);

        // A marker with nothing after it says nothing.
        let dir = temp_dir("empty-refusal");
        let release = release_that_says(&dir, REFUSAL_MARKER);
        assert_eq!(failed_start(&dir, &release), None);
        let _ = fs::remove_dir_all(dir);
    }

    #[cfg(unix)]
    #[test]
    fn a_folder_the_app_cannot_make_is_named_not_a_panic() {
        use std::os::unix::fs::PermissionsExt;
        let dir = temp_dir("setup-folder");
        let support = dir.join("Application Support");
        fs::create_dir_all(&support).unwrap();
        fs::set_permissions(&support, fs::Permissions::from_mode(0o555)).unwrap();
        let app_data = support.join("com.lipforddutch.techat");

        let err = prepare_app_folders(&app_data, &app_data).unwrap_err();
        assert!(err.starts_with(&format!(
            "techat could not create its folder {}: ",
            app_data.display()
        )));
        assert!(err.contains("Check that you can write to the folder that holds it"));

        fs::set_permissions(&support, fs::Permissions::from_mode(0o755)).unwrap();
        prepare_app_folders(&app_data, &app_data).unwrap();
        assert_eq!(
            fs::metadata(&app_data).unwrap().permissions().mode() & 0o777,
            0o700
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn probe_remote_origin_detects_reachable_and_unreachable_http_servers() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut req = [0u8; 256];
                let _ = stream.read(&mut req);
                let _ = stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok");
            }
        });

        assert!(probe_remote_origin(&format!("http://127.0.0.1:{port}")).is_ok());
        let _ = server.join();

        let closed_port = local::find_free_port().unwrap();
        assert!(probe_remote_origin(&format!("http://127.0.0.1:{closed_port}")).is_err());
    }

    #[test]
    fn probe_rejects_a_non_http_answer() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut req = [0u8; 256];
                let _ = stream.read(&mut req);
                let _ = stream.write_all(b"SSH-2.0-OpenSSH\r\n");
            }
        });
        assert!(probe_remote_origin(&format!("http://127.0.0.1:{port}")).is_err());
        let _ = server.join();
    }

    #[test]
    fn local_health_check_accepts_only_techats_own_answer() {
        let ok = b"HTTP/1.1 200 OK\r\ncache-control: max-age=0, private, must-revalidate\r\ncontent-length: 2\r\n\r\nok";
        for (reply, expected) in [
            // What TechatWeb.HealthController sends.
            (&ok[..], true),
            // Anything else on the port: a redirect, another body, an error.
            (&b"HTTP/1.1 302 Found\r\nlocation: /setup\r\ncontent-length: 0\r\n\r\n"[..], false),
            (&b"HTTP/1.1 200 OK\r\ncontent-length: 9\r\n\r\nhello sam"[..], false),
            (&b"HTTP/1.1 200 OK\r\n\r\n"[..], false),
            (&b"HTTP/1.1 503 Service Unavailable\r\ncontent-length: 20\r\n\r\ndatabase unavailable"[..], false),
            (&b"SSH-2.0-OpenSSH\r\n"[..], false),
        ] {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = listener.local_addr().unwrap().port();
            let body = reply.to_vec();
            let server = thread::spawn(move || {
                if let Ok((mut stream, _)) = listener.accept() {
                    let mut req = [0u8; 256];
                    let _ = stream.read(&mut req);
                    // Headers and body in separate writes, as a server may.
                    let split = body.len().min(17);
                    let _ = stream.write_all(&body[..split]);
                    let _ = stream.flush();
                    thread::sleep(Duration::from_millis(30));
                    let _ = stream.write_all(&body[split..]);
                }
            });
            assert_eq!(
                check_http_ready(port),
                expected,
                "{}",
                String::from_utf8_lossy(reply)
            );
            let _ = server.join();
        }
        assert!(!check_http_ready(local::find_free_port().unwrap()));
    }
}
