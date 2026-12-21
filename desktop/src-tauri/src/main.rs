#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod local;
mod profiles;

use local::RotatingLog;
use profiles::{
    download_allowed, evaluate_navigation, evaluate_new_window, is_bundled_ui_url, plan_switch,
    NavigationDecision, ProfileStore, RuntimeSnapshot, ServerMode, ServerProfile, SwitchPlan,
};
use rand::RngCore;
use serde::Serialize;
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tauri::menu::{Menu, MenuBuilder, MenuItemBuilder, SubmenuBuilder};
use tauri::webview::{DownloadEvent, NewWindowResponse};
use tauri::{AppHandle, Manager, RunEvent, State, WebviewWindowBuilder};
use url::Url;

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

#[cfg(target_os = "windows")]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

const MENU_SWITCH_SERVER: &str = "switch_server";
const MENU_RELOAD_VIEW: &str = "reload_view";
const LOCAL_START_TIMEOUT: Duration = Duration::from_secs(60);
/// How often the running local server is checked.
const LOCAL_WATCH_INTERVAL: Duration = Duration::from_secs(2);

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
}

#[derive(Debug, Clone, Serialize)]
struct DesktopStateSnapshot {
    profiles: Vec<ServerProfile>,
    active_profile_id: String,
    active_profile: ServerProfile,
    active_origin: Option<String>,
    local_running: bool,
    /// The local workspace's address (the port is kept between launches).
    local_address: Option<String>,
    logs_dir: String,
    first_run: bool,
    server_exited: bool,
    status_message: String,
    last_error: Option<String>,
}

impl AppState {
    fn snapshot(&self) -> DesktopStateSnapshot {
        let rt = self.runtime.lock().expect("runtime mutex poisoned");
        let active_profile = rt.store.active_profile();
        DesktopStateSnapshot {
            profiles: rt.store.all_profiles(),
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
            status_message: rt.status_message.clone(),
            last_error: rt.last_error.clone(),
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

fn spawn_backend(
    release_dir: &Path,
    data_dir: &Path,
    release_tmp: &Path,
    port: u16,
    secret_key_base: &str,
    log: Option<Arc<Mutex<RotatingLog>>>,
) -> Result<Child, String> {
    let bin_path = release_dir.join("bin").join(release_binary_name());

    let mut cmd = Command::new(&bin_path);
    cmd.arg("start")
        .current_dir(release_dir)
        .env("TECHAT_DATA", data_dir)
        .env("RELEASE_TMP", release_tmp)
        .env("RELEASE_DISTRIBUTION", "none")
        .env("PORT", port.to_string())
        .env("SECRET_KEY_BASE", secret_key_base)
        .env("PHX_SERVER", "true")
        .env("PHX_HOST", "127.0.0.1")
        .env("PHX_SCHEME", "http")
        // Reachable from this computer only (docs/CONFIG.md).
        .env("TECHAT_BIND", "127.0.0.1")
        .env("LANG", "C.UTF-8")
        .stdin(Stdio::null());
    if log.is_some() {
        cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    } else {
        cmd.stdout(Stdio::null()).stderr(Stdio::null());
    }

    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("failed to launch {}: {e}", bin_path.display()))?;
    if let Some(log) = log {
        if let Some(out) = child.stdout.take() {
            local::pump_into_log(out, Arc::clone(&log));
        }
        if let Some(err) = child.stderr.take() {
            local::pump_into_log(err, log);
        }
    }
    Ok(child)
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

/// Ends a bundled server process. On Windows `techat.bat` starts the BEAM as a
/// child of `cmd.exe`, so the whole tree is ended first.
fn kill_child(mut child: Child) {
    #[cfg(target_os = "windows")]
    {
        let pid = child.id().to_string();
        let mut tk = Command::new("taskkill");
        tk.args(["/F", "/T", "/PID", &pid])
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        let _ = tk.status();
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
    #[cfg(target_os = "macos")]
    {
        let _ = Command::new("open").arg(url.as_str()).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = Command::new("xdg-open").arg(url.as_str()).spawn();
    }
    #[cfg(target_os = "windows")]
    {
        let mut cmd = Command::new("rundll32");
        cmd.args(["url.dll,FileProtocolHandler", url.as_str()])
            .creation_flags(CREATE_NO_WINDOW);
        let _ = cmd.spawn();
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
// Switching
// ---------------------------------------------------------------------------

fn activate_profile(handle: AppHandle, state: AppState, target: ServerProfile) {
    update_window_title(&handle, &target);

    // Probe the local server without holding the lock: the navigation guard
    // reads the same lock on every page load.
    let known_port = state.runtime.lock().ok().and_then(|rt| rt.local_port);
    let local_healthy = known_port.map(check_http_ready).unwrap_or(false);

    let (generation, plan) = {
        let mut rt = state.runtime.lock().expect("runtime mutex poisoned");
        rt.generation = rt.generation.wrapping_add(1);
        rt.last_error = None;
        rt.server_exited = false;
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
    if let Err(e) = fs::create_dir_all(&data_dir).and_then(|_| fs::create_dir_all(&release_tmp)) {
        show_error_if_current(
            &handle,
            &state,
            generation,
            &format!("Could not prepare the data folder: {e}."),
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
    local::end_stale_server(&state.pid_path(), &release_dir);

    // The same port as last time, unless something else has taken it.
    let port = match local::choose_local_port(&state.port_path()) {
        Ok(p) => p,
        Err(e) => return show_error_if_current(&handle, &state, generation, &e),
    };

    if !state.is_current_generation(generation) {
        return;
    }

    let log = start_server_log(&state, port);
    let child = match spawn_backend(
        &release_dir,
        &data_dir,
        &release_tmp,
        port,
        &secret_key_base,
        log,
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
                    show_error_if_current(
                        &handle,
                        &state,
                        generation,
                        &format!(
                            "The techat server stopped while starting ({status}). Its log is {}. Retry, or quit and open the app again.",
                            state.log_path().display()
                        ),
                    );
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
            &format!(
                "The techat server stopped ({status}). Its log is {}. Restart it, or switch servers.",
                state.log_path().display()
            ),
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
        let app_menu = SubmenuBuilder::new(handle, "techat")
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
        let workspace_menu = SubmenuBuilder::new(handle, "Workspace")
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
        rt.store.active_profile()
    };
    activate_profile(handle, state.inner().clone(), target);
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
        let was_active = rt.store.remove_remote(&id)?;
        if was_active {
            rt.allowed_origin = None;
            rt.active_origin = None;
        }
        rt.store.save(&state.config_path)?;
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
        (rt.active_origin.clone(), rt.store.active_profile())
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
        ])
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
            fs::create_dir_all(&app_config_dir)?;

            let config_path = app_config_dir.join("server-profiles.json");
            // Nothing chosen and no local workspace yet: ask first.
            let first_run = !config_path.exists() && !app_data_dir.join("data").exists();
            let store = ProfileStore::load(&config_path);
            let initial_profile = store.active_profile();

            let runtime = Arc::new(Mutex::new(RuntimeState {
                store,
                local_port: None,
                allowed_origin: initial_profile.url.clone(),
                active_origin: None,
                generation: 0,
                status_message: "Starting techat…".to_string(),
                last_error: None,
                bundled_ui_base: default_bundled_ui_base().to_string(),
                first_run,
                server_exited: false,
            }));

            let state = AppState {
                runtime: Arc::clone(&runtime),
                child_slot: Arc::clone(&child_for_setup),
                config_path,
                app_data_dir,
                local_start: Arc::new(Mutex::new(())),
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
            let handle_for_download = handle.clone();
            let downloads: Arc<Mutex<HashMap<String, PathBuf>>> =
                Arc::new(Mutex::new(HashMap::new()));
            let window = WebviewWindowBuilder::from_config(&handle, &win_cfg)?
                .on_navigation(move |url| {
                    let allowed = runtime_for_nav
                        .lock()
                        .ok()
                        .and_then(|rt| rt.allowed_origin.clone());
                    match evaluate_navigation(url, allowed.as_deref()) {
                        NavigationDecision::AllowInWebview => true,
                        NavigationDecision::OpenExternal => {
                            open_external_url(url);
                            false
                        }
                        NavigationDecision::Block => false,
                    }
                })
                // Links in messages are target="_blank". The app has one
                // window, so a new window is never opened: the link goes to
                // the browser, or to this window when it is the server in use.
                .on_new_window(move |url, _features| {
                    let allowed = runtime_for_new_window
                        .lock()
                        .ok()
                        .and_then(|rt| rt.allowed_origin.clone());
                    match evaluate_new_window(&url, allowed.as_deref()) {
                        NavigationDecision::AllowInWebview => {
                            navigate_webview(&handle_for_new_window, &url)
                        }
                        NavigationDecision::OpenExternal => open_external_url(&url),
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
                _ => {}
            });

            if first_run {
                update_window_title(&handle, &initial_profile);
            } else {
                activate_profile(handle, state, initial_profile);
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
