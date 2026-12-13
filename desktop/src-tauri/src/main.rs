#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use rand::RngCore;
use std::fs;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{Manager, RunEvent};

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

#[cfg(target_os = "windows")]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

struct BackendState {
    child: Arc<Mutex<Option<Child>>>,
}

fn find_free_port() -> Result<u16, String> {
    let listener =
        TcpListener::bind("127.0.0.1:0").map_err(|e| format!("failed to bind loopback port: {e}"))?;
    let port = listener
        .local_addr()
        .map_err(|e| format!("failed to read bound port: {e}"))?
        .port();
    Ok(port)
}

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

fn find_release_dir(app: &tauri::AppHandle) -> Result<PathBuf, String> {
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
        "Bundled Techat release not found (looked for bin/{bin_name} in: {searched})"
    ))
}

fn spawn_backend(
    release_dir: &Path,
    data_dir: &Path,
    release_tmp: &Path,
    port: u16,
    secret_key_base: &str,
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
        .env("LANG", "C.UTF-8")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());

    #[cfg(target_os = "windows")]
    {
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    cmd.spawn()
        .map_err(|e| format!("failed to launch {}: {e}", bin_path.display()))
}

fn check_http_ready(port: u16) -> bool {
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = TcpStream::connect_timeout(&addr, Duration::from_millis(400)) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(Duration::from_millis(500)));
    let _ = stream.set_write_timeout(Some(Duration::from_millis(500)));

    let req = format!(
        "GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n"
    );
    if stream.write_all(req.as_bytes()).is_err() {
        return false;
    }

    let mut buf = [0u8; 256];
    let Ok(n) = stream.read(&mut buf) else {
        return false;
    };
    if n == 0 {
        return false;
    }

    let header = String::from_utf8_lossy(&buf[..n]);
    if let Some(status_line) = header.lines().next() {
        let mut parts = status_line.split_whitespace();
        let _proto = parts.next();
        if let Some(code) = parts.next() {
            return code == "200" || code == "302";
        }
    }
    false
}

fn stop_backend(child_arc: &Arc<Mutex<Option<Child>>>) {
    if let Ok(mut guard) = child_arc.lock() {
        if let Some(mut child) = guard.take() {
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
    }
}

fn show_splash_error(app: &tauri::AppHandle, msg: &str) {
    if let Some(win) = app.get_webview_window("main") {
        if let Ok(json_msg) = serde_json::to_string(msg) {
            let script = format!(
                "if (window.__techatShowError) {{ window.__techatShowError({json_msg}); }}"
            );
            let _ = win.eval(&script);
        }
    }
}

fn main() {
    let backend_child: Arc<Mutex<Option<Child>>> = Arc::new(Mutex::new(None));
    let setup_child = Arc::clone(&backend_child);

    let app = tauri::Builder::default()
        .manage(BackendState {
            child: Arc::clone(&backend_child),
        })
        .setup(move |app| {
            let handle = app.handle().clone();

            let app_data_dir = handle
                .path()
                .app_data_dir()
                .unwrap_or_else(|_| std::env::temp_dir().join("com.lipforddutch.techat"));
            let data_dir = app_data_dir.join("data");
            let release_tmp = app_data_dir.join("release_tmp");

            if let Err(e) = fs::create_dir_all(&data_dir).and_then(|_| fs::create_dir_all(&release_tmp)) {
                show_splash_error(&handle, &format!("Failed to prepare data folder: {e}"));
                return Ok(());
            }

            let secret_key_base = match load_or_create_secret_key_base(&app_data_dir) {
                Ok(s) => s,
                Err(e) => {
                    show_splash_error(&handle, &e);
                    return Ok(());
                }
            };

            let port = match find_free_port() {
                Ok(p) => p,
                Err(e) => {
                    show_splash_error(&handle, &e);
                    return Ok(());
                }
            };

            let release_dir = match find_release_dir(&handle) {
                Ok(d) => d,
                Err(e) => {
                    show_splash_error(&handle, &e);
                    return Ok(());
                }
            };

            match spawn_backend(&release_dir, &data_dir, &release_tmp, port, &secret_key_base) {
                Ok(child) => {
                    if let Ok(mut guard) = setup_child.lock() {
                        *guard = Some(child);
                    }
                }
                Err(e) => {
                    show_splash_error(&handle, &e);
                    return Ok(());
                }
            }

            let poll_child = Arc::clone(&setup_child);
            std::thread::spawn(move || {
                let deadline = Instant::now() + Duration::from_secs(60);
                let target_url = format!("http://127.0.0.1:{port}/");

                while Instant::now() < deadline {
                    if check_http_ready(port) {
                        if let Some(win) = handle.get_webview_window("main") {
                            if let Ok(parsed) = target_url.parse() {
                                let _ = win.navigate(parsed);
                            }
                        }
                        return;
                    }

                    // Abort early if the backend exited unexpectedly
                    if let Ok(mut guard) = poll_child.lock() {
                        if let Some(child) = guard.as_mut() {
                            if let Ok(Some(status)) = child.try_wait() {
                                show_splash_error(
                                    &handle,
                                    &format!("Techat server exited early ({status})."),
                                );
                                return;
                            }
                        }
                    }

                    std::thread::sleep(Duration::from_millis(250));
                }

                show_splash_error(
                    &handle,
                    "Timed out waiting for the Techat server to start.",
                );
            });

            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building Techat desktop application");

    app.run(move |app_handle, event| {
        if let RunEvent::Exit = event {
            if let Some(state) = app_handle.try_state::<BackendState>() {
                stop_backend(&state.child);
            }
            stop_backend(&backend_child);
        }
    });
}
