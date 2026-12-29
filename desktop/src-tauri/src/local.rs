//! The local workspace's files in the app data folder: the port it keeps,
//! the pid of the server the app started, and the server's rotated log.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

#[cfg(target_os = "windows")]
use std::os::windows::process::CommandExt;

#[cfg(target_os = "windows")]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

pub const PORT_FILE: &str = "local-port";
pub const PID_FILE: &str = "server.pid";
pub const LOGS_DIR: &str = "logs";
pub const LOG_FILE: &str = "server.log";
/// One log file grows to this size before it is rotated.
pub const LOG_MAX_BYTES: u64 = 5 * 1024 * 1024;
/// Rotated files kept beside `server.log`: `server.log.1` (newest) and on.
pub const LOG_KEEP: usize = 4;

// ---------------------------------------------------------------------------
// Folders only you can read
// ---------------------------------------------------------------------------

/// Creates the folder `dir` (and those above it) and, on macOS and Linux,
/// makes it readable by you only: 0700 when new, and a folder an older app
/// made 0755 loses its group and other bits (never gaining any). The local
/// workspace's database, uploads, log (which holds the setup code until
/// there is an owner) and `secret_key_base` are inside.
pub fn create_private_dir(dir: &Path) -> io::Result<()> {
    fs::create_dir_all(dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = fs::metadata(dir)?.permissions().mode() & 0o777;
        if mode & 0o077 != 0 {
            fs::set_permissions(dir, fs::Permissions::from_mode(mode & 0o700))?;
        }
    }
    Ok(())
}

// ---------------------------------------------------------------------------
// The port
// ---------------------------------------------------------------------------

pub fn find_free_port() -> Result<u16, String> {
    let listener = TcpListener::bind("127.0.0.1:0")
        .map_err(|e| format!("failed to bind loopback port: {e}"))?;
    let port = listener
        .local_addr()
        .map_err(|e| format!("failed to read bound port: {e}"))?
        .port();
    Ok(port)
}

/// True when nothing answers on `127.0.0.1:port` and it can be bound.
pub fn port_is_free(port: u16) -> bool {
    if port == 0 {
        return false;
    }
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    if TcpStream::connect_timeout(&addr, Duration::from_millis(200)).is_ok() {
        return false;
    }
    TcpListener::bind(addr).is_ok()
}

pub fn read_saved_port(path: &Path) -> Option<u16> {
    let raw = fs::read_to_string(path).ok()?;
    match raw.trim().parse::<u16>() {
        Ok(0) | Err(_) => None,
        Ok(port) => Some(port),
    }
}

pub fn save_port(path: &Path, port: u16) -> Result<(), String> {
    fs::write(path, format!("{port}\n"))
        .map_err(|e| format!("Could not save the port in {}: {e}.", path.display()))
}

/// The port for the local workspace: the saved one while it is free, else a
/// new free one, which is saved for next time.
pub fn choose_local_port(path: &Path) -> Result<u16, String> {
    choose_port_with(path, port_is_free, find_free_port)
}

fn choose_port_with(
    path: &Path,
    is_free: impl Fn(u16) -> bool,
    fresh: impl FnOnce() -> Result<u16, String>,
) -> Result<u16, String> {
    if let Some(saved) = read_saved_port(path) {
        if is_free(saved) {
            return Ok(saved);
        }
    }
    let port = fresh()?;
    save_port(path, port)?;
    Ok(port)
}

// ---------------------------------------------------------------------------
// A server left over from a crash or a force-quit
// ---------------------------------------------------------------------------

pub fn write_pid(path: &Path, pid: u32) {
    let _ = fs::write(path, format!("{pid}\n"));
}

pub fn read_pid(path: &Path) -> Option<u32> {
    let raw = fs::read_to_string(path).ok()?;
    match raw.trim().parse::<u32>() {
        Ok(0) | Err(_) => None,
        Ok(pid) => Some(pid),
    }
}

/// Removes the pid file, but only while it still names `pid`: a newer
/// server's file is left alone.
pub fn clear_pid(path: &Path, pid: u32) {
    if read_pid(path) == Some(pid) {
        let _ = fs::remove_file(path);
    }
}

/// The file in the data folder a running server keeps open, and locked, for
/// as long as it runs (`Techat.ServingLock`).
#[cfg_attr(not(unix), allow(dead_code))]
pub const SERVING_LOCK: &str = "serving.lock";

/// Ends the server a previous run of the app started and left running, as
/// recorded in the pid file. A process with that pid that is not ours (the
/// number was reused) is left alone. Returns the pid it ended.
///
/// The app's server normally never outlives the app: it stops when its
/// standard input, a pipe the app holds, closes (`Techat.StdinWatch`). This
/// is the second line, for a server that did not.
///
/// On macOS and Linux a process is ours when its real executable is the
/// BEAM of *a* techat release folder (any copy of the app, wherever it runs
/// from) **and** it has this data folder's `serving.lock` open, which only a
/// server running on this data folder does. Both are read from the system
/// (the executable from `/proc/<pid>/exe` or `lsof`'s `txt` entry, the open
/// files from `/proc/<pid>/fd` or `lsof`), never from the process's
/// arguments. On Windows, see `windows_process_is_ours`: the folder is this
/// app's `release_dir`.
pub fn end_stale_server(pid_path: &Path, data_dir: &Path, release_dir: &Path) -> Option<u32> {
    let pid = read_pid(pid_path);
    let _ = fs::remove_file(pid_path);
    let pid = pid?;
    if pid == std::process::id() || !is_our_server(pid, data_dir, release_dir) {
        return None;
    }
    end_process(pid);
    Some(pid)
}

#[cfg(unix)]
fn is_our_server(pid: u32, data_dir: &Path, _release_dir: &Path) -> bool {
    let Some(exe) = process_executable(pid) else {
        return false;
    };
    if !is_release_beam(&exe) {
        return false;
    }
    let Ok(lock) = fs::canonicalize(data_dir.join(SERVING_LOCK)) else {
        return false;
    };
    process_open_files(pid)
        .iter()
        .any(|open| open == &lock || fs::canonicalize(open).ok().as_ref() == Some(&lock))
}

/// True when `exe` is the BEAM of a techat release folder: it is
/// `<release>/erts-<version>/bin/beam.smp` and `<release>/bin/techat` is a
/// file beside it, after resolving links. Which copy of the release does not
/// matter.
#[cfg(unix)]
pub fn is_release_beam(exe: &Path) -> bool {
    let Ok(exe) = fs::canonicalize(exe) else {
        return false;
    };
    if exe.file_name().and_then(|n| n.to_str()) != Some("beam.smp") {
        return false;
    }
    let Some(bin) = exe.parent() else {
        return false;
    };
    let Some(erts) = bin.parent() else {
        return false;
    };
    let erts_name = erts.file_name().and_then(|n| n.to_str()).unwrap_or("");
    if bin.file_name().and_then(|n| n.to_str()) != Some("bin") || !erts_name.starts_with("erts-") {
        return false;
    }
    match erts.parent() {
        Some(release) => release.join("bin").join("techat").is_file(),
        None => false,
    }
}

/// The file a running process executes, as the system knows it (not its
/// argv[0], which whoever started it chose).
#[cfg(target_os = "linux")]
fn process_executable(pid: u32) -> Option<PathBuf> {
    fs::read_link(format!("/proc/{pid}/exe")).ok()
}

/// The files a process has open.
#[cfg(target_os = "linux")]
fn process_open_files(pid: u32) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(format!("/proc/{pid}/fd")) else {
        return Vec::new();
    };
    entries
        .filter_map(|e| fs::read_link(e.ok()?.path()).ok())
        .collect()
}

/// macOS: `lsof`'s first `txt` entry, the executable's real path, read by
/// the kernel from the process's text vnode. `ps -o comm=` would give
/// argv[0]. `proc_pidpath` gives the same as `lsof` but needs the `libc`
/// crate; `lsof` ships with macOS.
#[cfg(all(unix, not(target_os = "linux")))]
fn process_executable(pid: u32) -> Option<PathBuf> {
    lsof_names(pid, true).into_iter().next()
}

#[cfg(all(unix, not(target_os = "linux")))]
fn process_open_files(pid: u32) -> Vec<PathBuf> {
    lsof_names(pid, false)
}

/// The paths `lsof` lists for `pid`: its `txt` entries only (the executable
/// first), or every open file. `-F n` prints one `n<path>` line each.
#[cfg(all(unix, not(target_os = "linux")))]
fn lsof_names(pid: u32, txt_only: bool) -> Vec<PathBuf> {
    let Some(lsof) = system_program("lsof") else {
        return Vec::new();
    };
    let mut cmd = Command::new(lsof);
    cmd.args(["-w", "-n", "-P", "-a", "-p", &pid.to_string()]);
    if txt_only {
        cmd.args(["-d", "txt"]);
    }
    let Ok(out) = cmd
        .arg("-Fn")
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    else {
        return Vec::new();
    };
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|line| line.strip_prefix('n'))
        .filter(|path| path.starts_with('/'))
        .map(PathBuf::from)
        .collect()
}

/// True when `path` lies inside the folder `dir`, compared by whole path
/// components (so `Downloads-other/` is not inside `Downloads/`), after
/// resolving links. A path that cannot be resolved and climbs with `..` is
/// never inside. Used for downloads, which are shown only when the file
/// landed in the Downloads folder.
pub fn path_is_inside(path: &Path, dir: &Path) -> bool {
    use std::path::Component;
    if path.as_os_str().is_empty() || dir.as_os_str().is_empty() {
        return false;
    }
    // Resolve links; a file not there (yet) is resolved through its folder.
    let resolve = |p: &Path| {
        fs::canonicalize(p)
            .ok()
            .or_else(|| {
                let parent = fs::canonicalize(p.parent()?).ok()?;
                Some(parent.join(p.file_name()?))
            })
            .unwrap_or_else(|| p.to_path_buf())
    };
    let path = resolve(path);
    let dir = resolve(dir);
    let climbs = |p: &Path| {
        p.components()
            .any(|c| matches!(c, Component::ParentDir | Component::CurDir))
    };
    if climbs(&path) || climbs(&dir) || !path.is_absolute() {
        return false;
    }
    path != dir && path.starts_with(&dir)
}

/// Windows: the pid the app records is the `cmd.exe` that runs the
/// release's `bin\techat.bat start` (which then starts `erl.exe`). A process
/// is ours when its executable lies inside the release folder, or when it is
/// `cmd.exe` and its command line runs exactly `<release>\bin\techat.bat`
/// (quoted, so a sibling folder cannot match) with `start`. `exe` and
/// `command_line` come from `Win32_Process`; case does not matter.
#[cfg_attr(not(target_os = "windows"), allow(dead_code))]
pub fn windows_process_is_ours(exe: &str, command_line: &str, release_dir: &str) -> bool {
    let norm = |s: &str| s.trim().replace('/', "\\").to_ascii_lowercase();
    let exe = norm(exe);
    let line = norm(command_line);
    let dir = norm(release_dir).trim_end_matches('\\').to_string();
    if exe.is_empty() || dir.is_empty() {
        return false;
    }
    if exe.starts_with(&format!("{dir}\\")) && !exe[dir.len()..].contains("\\..\\") {
        return true;
    }
    if !exe.ends_with("\\cmd.exe") {
        return false;
    }
    let script = format!("\"{dir}\\bin\\techat.bat\"");
    match line.find(&script) {
        Some(at) => line[at + script.len()..].trim_start().starts_with("start"),
        None => false,
    }
}

#[cfg(unix)]
fn process_alive(pid: u32) -> bool {
    let Some(kill) = system_program("kill") else {
        return false;
    };
    Command::new(kill)
        .args(["-0", &pid.to_string()])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

/// Asks the process to stop (the BEAM shuts down cleanly on TERM and lets go
/// of the data folder), then kills it if it is still there after 15 seconds.
#[cfg(unix)]
fn end_process(pid: u32) {
    let Some(kill) = system_program("kill") else {
        return;
    };
    let signal = |sig: &str| {
        let _ = Command::new(&kill)
            .args([sig, &pid.to_string()])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    };
    signal("-TERM");
    let deadline = Instant::now() + Duration::from_secs(15);
    while Instant::now() < deadline {
        if !process_alive(pid) {
            return;
        }
        thread::sleep(Duration::from_millis(100));
    }
    signal("-KILL");
    let deadline = Instant::now() + Duration::from_secs(5);
    while Instant::now() < deadline && process_alive(pid) {
        thread::sleep(Duration::from_millis(100));
    }
}

/// Windows: reads the process's executable and command line from
/// `Win32_Process` (PowerShell, the pid as a number only) and matches them
/// with `windows_process_is_ours`.
#[cfg(target_os = "windows")]
fn is_our_server(pid: u32, _data_dir: &Path, release_dir: &Path) -> bool {
    let script = format!(
        "$p = Get-CimInstance Win32_Process -Filter 'ProcessId={pid}'; if ($p) {{ $p.ExecutablePath; $p.CommandLine }}"
    );
    let Some(powershell) = system_program("powershell") else {
        return false;
    };
    let Ok(out) = Command::new(powershell)
        .args(["-NoProfile", "-NonInteractive", "-Command", &script])
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    else {
        return false;
    };
    let text = String::from_utf8_lossy(&out.stdout);
    let mut lines = text.lines();
    let exe = lines.next().unwrap_or("");
    let command_line = lines.next().unwrap_or("");
    windows_process_is_ours(exe, command_line, &release_dir.to_string_lossy())
}

#[cfg(target_os = "windows")]
fn end_process(pid: u32) {
    let Some(taskkill) = system_program("taskkill") else {
        return;
    };
    let _ = Command::new(taskkill)
        .args(["/F", "/T", "/PID", &pid.to_string()])
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

// ---------------------------------------------------------------------------
// The server's log
// ---------------------------------------------------------------------------

/// `server.log`, rotated to `server.log.1` … when it passes `max_bytes`.
pub struct RotatingLog {
    path: PathBuf,
    max_bytes: u64,
    keep: usize,
    file: Option<File>,
    size: u64,
}

impl RotatingLog {
    pub fn open(path: &Path, max_bytes: u64, keep: usize) -> io::Result<Self> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let file = OpenOptions::new().create(true).append(true).open(path)?;
        let size = file.metadata().map(|m| m.len()).unwrap_or(0);
        Ok(Self {
            path: path.to_path_buf(),
            max_bytes,
            keep,
            file: Some(file),
            size,
        })
    }

    fn numbered(&self, n: usize) -> PathBuf {
        let mut name = self.path.as_os_str().to_owned();
        name.push(format!(".{n}"));
        PathBuf::from(name)
    }

    /// Moves `server.log` to `server.log.1` (and each older one up a
    /// number, dropping the oldest), then starts an empty `server.log`.
    pub fn rotate(&mut self) -> io::Result<()> {
        self.file = None;
        if self.keep == 0 {
            let _ = fs::remove_file(&self.path);
        } else {
            let _ = fs::remove_file(self.numbered(self.keep));
            for n in (1..self.keep).rev() {
                let from = self.numbered(n);
                if from.exists() {
                    fs::rename(&from, self.numbered(n + 1))?;
                }
            }
            if self.path.exists() {
                fs::rename(&self.path, self.numbered(1))?;
            }
        }
        self.file = Some(
            OpenOptions::new()
                .create(true)
                .append(true)
                .open(&self.path)?,
        );
        self.size = 0;
        Ok(())
    }

    pub fn write_all(&mut self, bytes: &[u8]) -> io::Result<()> {
        if self.size > 0 && self.size + bytes.len() as u64 > self.max_bytes {
            self.rotate()?;
        }
        let file = self
            .file
            .as_mut()
            .ok_or_else(|| io::Error::other("log file is not open"))?;
        file.write_all(bytes)?;
        self.size += bytes.len() as u64;
        Ok(())
    }

    pub fn is_empty(&self) -> bool {
        self.size == 0
    }
}

/// Adds one line, with the time, to a log of the app's own (`logs/desktop.log`),
/// making its private folder first. Nothing happens if it cannot be written.
pub fn append_line(path: &Path, line: &str) {
    if let Some(dir) = path.parent() {
        let _ = create_private_dir(dir);
    }
    let at = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    if let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) {
        let _ = writeln!(file, "unix time {at}: {line}");
    }
}

/// The last bytes the server wrote on one output, kept so that a start
/// that fails can show the server's own last line (#150). Closed once the
/// output is.
pub struct OutputTail {
    bytes: Mutex<Vec<u8>>,
    closed: Mutex<bool>,
}

/// How much of the output a tail keeps: a few lines are enough.
const TAIL_MAX_BYTES: usize = 8 * 1024;

impl OutputTail {
    pub fn new() -> Self {
        OutputTail {
            bytes: Mutex::new(Vec::new()),
            closed: Mutex::new(false),
        }
    }

    fn push(&self, chunk: &[u8]) {
        if let Ok(mut bytes) = self.bytes.lock() {
            bytes.extend_from_slice(chunk);
            let len = bytes.len();
            if len > TAIL_MAX_BYTES {
                bytes.drain(..len - TAIL_MAX_BYTES);
            }
        }
    }

    fn close(&self) {
        if let Ok(mut closed) = self.closed.lock() {
            *closed = true;
        }
    }

    /// Waits up to `timeout` for the output to close, so its last line is
    /// in; true when it did.
    pub fn wait_closed(&self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        loop {
            if self.closed.lock().map(|c| *c).unwrap_or(true) {
                return true;
            }
            if Instant::now() >= deadline {
                return false;
            }
            thread::sleep(Duration::from_millis(20));
        }
    }

    /// The last line that is not blank, without its line ending.
    pub fn last_line(&self) -> Option<String> {
        let bytes = self.bytes.lock().ok()?;
        String::from_utf8_lossy(&bytes)
            .lines()
            .map(str::trim_end)
            .rfind(|line| !line.trim().is_empty())
            .map(str::to_string)
    }
}

impl Default for OutputTail {
    fn default() -> Self {
        Self::new()
    }
}

/// Copies what the server writes on one of its outputs into the log until
/// the output closes, and into `tail` when one is given.
pub fn pump_into_log(
    mut from: impl Read + Send + 'static,
    log: Arc<Mutex<RotatingLog>>,
    tail: Option<Arc<OutputTail>>,
) {
    thread::spawn(move || {
        let mut buf = [0u8; 8192];
        loop {
            match from.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if let Ok(mut log) = log.lock() {
                        let _ = log.write_all(&buf[..n]);
                    }
                    if let Some(tail) = &tail {
                        tail.push(&buf[..n]);
                    }
                }
            }
        }
        if let Some(tail) = &tail {
            tail.close();
        }
    });
}

/// A program of the system's own, by its full path: never one found first
/// on `PATH` or in the working folder. None when it is not there, and then
/// what needed it does nothing.
pub fn system_program(name: &str) -> Option<PathBuf> {
    let os = if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    };
    let root = std::env::var_os("SystemRoot").map(PathBuf::from);
    choose_program(os, name, root.as_deref(), |p| p.is_file())
}

/// Where `os` keeps the program `name`, in order, the first that `exists`.
/// On Windows every one is under the Windows folder (`SystemRoot`, never a
/// drive letter written here, and never a relative one): `System32` for
/// `taskkill`, `rundll32` and `curl`, `System32\WindowsPowerShell\v1.0`
/// for `powershell`, the folder itself for `explorer`. On macOS `open` is
/// `/usr/bin/open`, `kill` `/bin/kill`, `lsof` `/usr/sbin/lsof` and `curl`
/// `/usr/bin/curl`. Linux has no one place for `xdg-open`, `kill` or
/// `curl`: `/usr/bin` then `/bin`.
pub fn choose_program(
    os: &str,
    name: &str,
    system_root: Option<&Path>,
    exists: impl Fn(&Path) -> bool,
) -> Option<PathBuf> {
    let candidates: Vec<PathBuf> = if os == "windows" {
        let root = system_root.filter(|root| root.is_absolute())?;
        let system32 = root.join("System32");
        match name {
            "taskkill" | "rundll32" | "curl" => vec![system32.join(format!("{name}.exe"))],
            "powershell" => vec![system32
                .join("WindowsPowerShell")
                .join("v1.0")
                .join("powershell.exe")],
            "explorer" => vec![root.join("explorer.exe")],
            _ => return None,
        }
    } else {
        let paths: &[&str] = match (os, name) {
            ("macos", "open") => &["/usr/bin/open"],
            ("macos", "kill") => &["/bin/kill"],
            ("macos", "lsof") => &["/usr/sbin/lsof", "/usr/bin/lsof"],
            ("macos", "curl") => &["/usr/bin/curl"],
            ("linux", "xdg-open") => &["/usr/bin/xdg-open", "/bin/xdg-open"],
            ("linux", "kill") => &["/usr/bin/kill", "/bin/kill"],
            ("linux", "curl") => &["/usr/bin/curl", "/bin/curl"],
            _ => return None,
        };
        paths.iter().map(PathBuf::from).collect()
    };
    candidates.into_iter().find(|p| exists(p))
}

/// Opens a folder in the system file manager. The path is one argument,
/// never part of a shell string.
pub fn open_folder(path: &Path) {
    #[cfg(target_os = "macos")]
    if let Some(open) = system_program("open") {
        let _ = Command::new(open).arg(path).spawn();
    }
    #[cfg(target_os = "linux")]
    if let Some(xdg_open) = system_program("xdg-open") {
        let _ = Command::new(xdg_open).arg(path).spawn();
    }
    #[cfg(target_os = "windows")]
    if let Some(explorer) = system_program("explorer") {
        let _ = Command::new(explorer)
            .arg(path)
            .creation_flags(CREATE_NO_WINDOW)
            .spawn();
    }
}

/// Shows a downloaded file in the system file manager.
pub fn reveal_file(path: &Path) {
    #[cfg(target_os = "macos")]
    if let Some(open) = system_program("open") {
        let _ = Command::new(open).arg("-R").arg(path).spawn();
    }
    #[cfg(target_os = "linux")]
    if let (Some(dir), Some(xdg_open)) = (path.parent(), system_program("xdg-open")) {
        let _ = Command::new(xdg_open).arg(dir).spawn();
    }
    #[cfg(target_os = "windows")]
    if let Some(explorer) = system_program("explorer") {
        let mut arg = std::ffi::OsString::from("/select,");
        arg.push(path.as_os_str());
        let _ = Command::new(explorer)
            .arg(arg)
            .creation_flags(CREATE_NO_WINDOW)
            .spawn();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rand::RngCore;
    use std::env;

    #[test]
    fn system_programs_are_run_by_their_full_path() {
        let all = |_: &Path| true;
        let none = |_: &Path| false;
        let mac = |name| choose_program("macos", name, None, all);
        assert_eq!(mac("open"), Some(PathBuf::from("/usr/bin/open")));
        assert_eq!(mac("kill"), Some(PathBuf::from("/bin/kill")));
        assert_eq!(mac("lsof"), Some(PathBuf::from("/usr/sbin/lsof")));
        assert_eq!(mac("curl"), Some(PathBuf::from("/usr/bin/curl")));
        assert_eq!(choose_program("macos", "open", None, none), None);
        assert_eq!(choose_program("macos", "curl", None, none), None);

        let linux =
            |name, exists: &dyn Fn(&Path) -> bool| choose_program("linux", name, None, exists);
        assert_eq!(
            linux("xdg-open", &all),
            Some(PathBuf::from("/usr/bin/xdg-open"))
        );
        assert_eq!(
            linux("xdg-open", &|p: &Path| p == Path::new("/bin/xdg-open")),
            Some(PathBuf::from("/bin/xdg-open"))
        );
        assert_eq!(linux("xdg-open", &none), None);
        assert_eq!(linux("kill", &all), Some(PathBuf::from("/usr/bin/kill")));
        assert_eq!(
            linux("kill", &|p: &Path| p == Path::new("/bin/kill")),
            Some(PathBuf::from("/bin/kill"))
        );
        assert_eq!(linux("curl", &all), Some(PathBuf::from("/usr/bin/curl")));
        assert_eq!(
            linux("curl", &|p: &Path| p == Path::new("/bin/curl")),
            Some(PathBuf::from("/bin/curl"))
        );
        assert_eq!(linux("curl", &none), None);

        let root = if cfg!(windows) {
            r"D:\Windows"
        } else {
            "/windows"
        };
        let root = Path::new(root);
        let win = |name| choose_program("windows", name, Some(root), all);
        assert_eq!(
            win("taskkill"),
            Some(root.join("System32").join("taskkill.exe"))
        );
        assert_eq!(
            win("powershell"),
            Some(
                root.join("System32")
                    .join("WindowsPowerShell")
                    .join("v1.0")
                    .join("powershell.exe")
            )
        );
        assert_eq!(
            win("rundll32"),
            Some(root.join("System32").join("rundll32.exe"))
        );
        assert_eq!(win("curl"), Some(root.join("System32").join("curl.exe")));
        assert_eq!(win("explorer"), Some(root.join("explorer.exe")));
        // No Windows folder, or a relative one, is no program at all.
        assert_eq!(choose_program("windows", "taskkill", None, all), None);
        assert_eq!(
            choose_program("windows", "taskkill", Some(Path::new("Windows")), all),
            None
        );
        // A name with no known place is never looked for on `PATH`.
        for os in ["macos", "linux", "windows"] {
            assert_eq!(choose_program(os, "sh", Some(root), all), None, "{os}");
        }
        // Whatever `PATH` holds, what is run is a full path.
        for name in [
            "open",
            "xdg-open",
            "kill",
            "lsof",
            "curl",
            "taskkill",
            "powershell",
        ] {
            assert!(
                system_program(name).is_none_or(|p| p.is_absolute()),
                "{name}"
            );
        }
    }

    fn temp_dir(label: &str) -> PathBuf {
        let mut bytes = [0u8; 6];
        rand::thread_rng().fill_bytes(&mut bytes);
        let suffix: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
        let dir = env::temp_dir().join(format!("techat-desktop-test-{label}-{suffix}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn the_saved_port_is_kept_while_it_is_free() {
        let dir = temp_dir("port-kept");
        let path = dir.join(PORT_FILE);

        // First launch: no file, a fresh port is chosen and saved.
        let first = choose_port_with(&path, |_| true, || Ok(53_817)).unwrap();
        assert_eq!(first, 53_817);
        assert_eq!(read_saved_port(&path), Some(53_817));

        // Next launches, while it is free: the same port, no fresh one asked for.
        for _ in 0..3 {
            let again = choose_port_with(&path, |p| p == 53_817, || panic!("not needed"));
            assert_eq!(again.unwrap(), 53_817);
        }

        // Taken: a fresh one, which is saved and kept from then on.
        let moved = choose_port_with(&path, |p| p != 53_817, || Ok(53_900)).unwrap();
        assert_eq!(moved, 53_900);
        assert_eq!(read_saved_port(&path), Some(53_900));
        let kept = choose_port_with(&path, |_| true, || panic!("not needed")).unwrap();
        assert_eq!(kept, 53_900);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_port_something_listens_on_is_not_free() {
        let busy = TcpListener::bind("127.0.0.1:0").unwrap();
        let busy_port = busy.local_addr().unwrap().port();
        assert!(!port_is_free(busy_port));
        assert!(!port_is_free(0));
    }

    #[test]
    fn a_damaged_port_file_is_replaced() {
        let dir = temp_dir("port-bad");
        let path = dir.join(PORT_FILE);
        for bad in ["", "0", "seventy", "70000", "-1"] {
            fs::write(&path, bad).unwrap();
            assert_eq!(read_saved_port(&path), None, "{bad:?}");
            let chosen = choose_port_with(&path, |_| true, || Ok(41_234)).unwrap();
            assert_eq!(chosen, 41_234);
            assert_eq!(read_saved_port(&path), Some(41_234));
        }
        // The saved port is tried first, and the fresh one only when it is taken.
        save_port(&path, 50_000).unwrap();
        assert_eq!(
            choose_port_with(&path, |p| p == 50_000, || panic!("not needed")).unwrap(),
            50_000
        );
        assert_eq!(
            choose_port_with(&path, |_| false, || Ok(50_001)).unwrap(),
            50_001
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_download_is_shown_only_inside_the_downloads_folder() {
        let dir = temp_dir("downloads");
        let downloads = dir.join("Downloads");
        fs::create_dir_all(&downloads).unwrap();
        fs::write(downloads.join("report.pdf"), "x").unwrap();
        assert!(path_is_inside(&downloads.join("report.pdf"), &downloads));
        assert!(path_is_inside(
            &downloads.join("not yet there.pdf"),
            &downloads
        ));
        assert!(!path_is_inside(
            &dir.join("Downloads-other/report.pdf"),
            &downloads
        ));
        assert!(!path_is_inside(
            &downloads.join("../secret.txt"),
            &downloads
        ));
        assert!(!path_is_inside(&downloads, &downloads));
        assert!(!path_is_inside(Path::new("/etc/passwd"), &downloads));
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn on_windows_only_cmd_running_the_release_script_is_ours() {
        let rel = r"C:\Users\Sam\AppData\Local\techat\resources\release";
        let cmd = r"C:\WINDOWS\system32\cmd.exe";
        let ours = |exe: &str, line: &str| windows_process_is_ours(exe, line, rel);

        // What Rust's Command starts for a .bat (std's make_bat_command_line),
        // and the BEAM itself.
        assert!(ours(
            cmd,
            r#"cmd.exe /e:ON /v:OFF /d /c ""C:\Users\Sam\AppData\Local\techat\resources\release\bin\techat.bat" start""#
        ));
        assert!(ours(
            r"c:\users\sam\appdata\local\techat\resources\release\erts-17.1.2\bin\erl.exe",
            r#""c:\users\sam\appdata\local\techat\resources\release\erts-17.1.2\bin\erl.exe" -boot start"#
        ));
        // A cmd.exe running something else, or another folder's script.
        assert!(!ours(
            cmd,
            r#"C:\WINDOWS\system32\cmd.exe /c "C:\build\make.bat""#
        ));
        assert!(!ours(
            cmd,
            r#"C:\WINDOWS\system32\cmd.exe /d /c ""C:\Users\Sam\AppData\Local\techat\resources\release-other\bin\techat.bat" start""#
        ));
        // The script named only as an argument of another program.
        assert!(!ours(
            r"C:\Windows\notepad.exe",
            r#"notepad.exe "C:\Users\Sam\AppData\Local\techat\resources\release\bin\techat.bat""#
        ));
        // Another erl.exe, and one in a sibling folder.
        assert!(!ours(r"C:\Program Files\Erlang\bin\erl.exe", "erl.exe"));
        assert!(!ours(
            r"C:\Users\Sam\AppData\Local\techat\resources\release-other\bin\erl.exe",
            "erl.exe"
        ));
        assert!(!ours("", ""));
    }

    /// Not a test: the stand-in server the stale-server tests start, as a
    /// copy of this test binary. It runs only when they ask it to, keeps the
    /// file `TECHAT_TEST_STAND_IN_LOCK` open (a server's `serving.lock`) when
    /// given, and sleeps.
    #[test]
    #[ignore]
    fn stand_in_server() {
        if env::var_os("TECHAT_TEST_STAND_IN").is_some() {
            let _lock = env::var_os("TECHAT_TEST_STAND_IN_LOCK").map(|p| File::open(p).unwrap());
            thread::sleep(Duration::from_secs(60));
        }
    }

    /// A process a test started. It is killed when the test ends, passed,
    /// failed or interrupted by a panic, so `cargo test` never leaves one
    /// behind. Only while it still runs `exe` (when known), so a pid the
    /// system reused is never touched.
    #[cfg(unix)]
    struct TestProcess {
        pid: u32,
        exe: Option<PathBuf>,
        child: Option<std::process::Child>,
    }

    #[cfg(unix)]
    impl Drop for TestProcess {
        fn drop(&mut self) {
            if let Some(mut child) = self.child.take() {
                let _ = child.kill();
                let _ = child.wait();
                return;
            }
            let still_ours = match &self.exe {
                Some(want) => {
                    process_executable(self.pid).and_then(|p| fs::canonicalize(p).ok())
                        == fs::canonicalize(want).ok()
                }
                None => true,
            };
            if still_ours && process_alive(self.pid) {
                end_test_process(self.pid);
            }
        }
    }

    /// Lays out a techat release folder at `root` the way `mix release`
    /// does (`bin/techat` beside `erts-<version>/bin/beam.smp`), with a copy
    /// of this test binary as the BEAM. Returns the BEAM's path.
    #[cfg(unix)]
    fn make_release(root: &Path) -> PathBuf {
        fs::create_dir_all(root.join("bin")).unwrap();
        fs::write(root.join("bin/techat"), "#!/bin/sh\n").unwrap();
        let beam = root.join("erts-17.1.2/bin/beam.smp");
        fs::create_dir_all(beam.parent().unwrap()).unwrap();
        fs::copy(env::current_exe().unwrap(), &beam).unwrap();
        beam
    }

    /// A data folder with its `serving.lock`.
    #[cfg(unix)]
    fn make_data_dir(dir: &Path) -> PathBuf {
        fs::create_dir_all(dir).unwrap();
        fs::write(dir.join(SERVING_LOCK), "").unwrap();
        dir.to_path_buf()
    }

    /// Waits until `pid` runs a program named `exe_name` (when given) and
    /// has `lock` open (when given).
    #[cfg(unix)]
    fn wait_until_running(pid: u32, exe_name: Option<&str>, lock: Option<&Path>) {
        if !started(pid, exe_name, lock, Duration::from_secs(10)) {
            panic!("pid {pid} did not start {exe_name:?}");
        }
    }

    /// Whether `pid` comes to run `exe_name` with `lock` open within `wait`.
    #[cfg(unix)]
    fn started(pid: u32, exe_name: Option<&str>, lock: Option<&Path>, wait: Duration) -> bool {
        let lock = lock.map(|l| fs::canonicalize(l).unwrap());
        let deadline = Instant::now() + wait;
        while Instant::now() < deadline {
            let exe_ok = exe_name.is_none()
                || process_executable(pid)
                    .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()))
                    .as_deref()
                    == exe_name;
            let lock_ok = match &lock {
                Some(lock) => process_open_files(pid)
                    .iter()
                    .any(|p| fs::canonicalize(p).ok().as_ref() == Some(lock)),
                None => true,
            };
            if exe_ok && lock_ok {
                return true;
            }
            thread::sleep(Duration::from_millis(20));
        }
        false
    }

    /// Starts a copy of this test binary at `exe` as a stand-in server,
    /// detached (its parent shell exits at once), as a server left by an app
    /// that was killed is, keeping `lock` open when given. Returns once it
    /// runs `exe` and has `lock` open.
    #[cfg(unix)]
    ///
    /// On Linux, starting a binary just copied can fail with "text file
    /// busy" while a process another test forks at that moment still holds
    /// the copy open for writing, so a start that does not come up is tried
    /// again a few times.
    fn spawn_orphan_server(exe: &Path, lock: Option<&Path>) -> TestProcess {
        if !exe.exists() {
            fs::create_dir_all(exe.parent().unwrap()).unwrap();
            fs::copy(env::current_exe().unwrap(), exe).unwrap();
        }
        for _ in 0..4 {
            let guard = start_orphan_server(exe, lock);
            if started(guard.pid, Some("beam.smp"), lock, Duration::from_secs(3)) {
                return guard;
            }
        }
        let guard = start_orphan_server(exe, lock);
        wait_until_running(guard.pid, Some("beam.smp"), lock);
        guard
    }

    #[cfg(unix)]
    fn start_orphan_server(exe: &Path, lock: Option<&Path>) -> TestProcess {
        let mut cmd = Command::new("/bin/sh");
        cmd.arg("-c")
            .arg("\"$1\" local::tests::stand_in_server --exact --ignored >/dev/null 2>&1 & echo $!")
            .arg("sh")
            .arg(exe)
            .env("TECHAT_TEST_STAND_IN", "1")
            .env_remove("TECHAT_TEST_STAND_IN_LOCK");
        if let Some(lock) = lock {
            cmd.env("TECHAT_TEST_STAND_IN_LOCK", lock);
        }
        let out = cmd.output().unwrap();
        let pid: u32 = String::from_utf8_lossy(&out.stdout).trim().parse().unwrap();
        TestProcess {
            pid,
            exe: Some(exe.to_path_buf()),
            child: None,
        }
    }

    /// A detached process that is not ours but names `arg` on its command
    /// line, with `lock` open.
    #[cfg(unix)]
    fn spawn_orphan_mentioning(arg: &Path, lock: &Path) -> TestProcess {
        let out = Command::new("/bin/sh")
            .arg("-c")
            .arg("/bin/sh -c 'exec 3<\"$2\"; while :; do sleep 1; done' sh \"$1\" \"$2\" >/dev/null 2>&1 & echo $!")
            .arg("sh")
            .arg(arg)
            .arg(lock)
            .output()
            .unwrap();
        let pid = String::from_utf8_lossy(&out.stdout).trim().parse().unwrap();
        let guard = TestProcess {
            pid,
            exe: None,
            child: None,
        };
        wait_until_running(pid, None, Some(lock));
        guard
    }

    #[cfg(unix)]
    fn end_test_process(pid: u32) {
        let _ = Command::new("kill")
            .arg("-KILL")
            .arg(pid.to_string())
            .status();
    }

    #[cfg(unix)]
    #[test]
    fn a_release_beam_is_known_by_its_folder_wherever_it_is() {
        let dir = temp_dir("release-beam");
        let beam = make_release(&dir.join("techat.app/Contents/Resources/resources/release"));
        assert!(is_release_beam(&beam));
        // Through a link to the folder: the real path counts.
        std::os::unix::fs::symlink(dir.join("techat.app"), dir.join("linked.app")).unwrap();
        assert!(is_release_beam(&dir.join(
            "linked.app/Contents/Resources/resources/release/erts-17.1.2/bin/beam.smp"
        )));

        // No bin/techat beside it: not a techat release.
        let lone = dir.join("lone/erts-17.1.2/bin/beam.smp");
        fs::create_dir_all(lone.parent().unwrap()).unwrap();
        fs::write(&lone, "").unwrap();
        assert!(!is_release_beam(&lone));
        // Another program in the release, a folder not named erts-*, a
        // path that is not there.
        let release = dir.join("techat.app/Contents/Resources/resources/release");
        fs::write(release.join("erts-17.1.2/bin/epmd"), "").unwrap();
        assert!(!is_release_beam(&release.join("erts-17.1.2/bin/epmd")));
        let odd = release.join("lib/bin/beam.smp");
        fs::create_dir_all(odd.parent().unwrap()).unwrap();
        fs::write(&odd, "").unwrap();
        assert!(!is_release_beam(&odd));
        assert!(!is_release_beam(&release.join("erts-9/bin/beam.smp")));
        assert!(!is_release_beam(Path::new("/bin/sh")));
        assert!(!is_release_beam(Path::new("")));
        let _ = fs::remove_dir_all(dir);
    }

    /// The app ran from one folder (the disk image, an AppImage mount), was
    /// killed, and now runs from another (/Applications, a new mount). The
    /// server the first copy left is still ended.
    #[cfg(unix)]
    #[test]
    fn a_stale_server_from_another_copy_of_the_app_is_ended() {
        let dir = temp_dir("stale");
        let data = make_data_dir(&dir.join("data"));
        let first = make_release(&dir.join("first/techat.app/release"));
        let second = dir.join("second/techat.app/release");
        make_release(&second);

        let server = spawn_orphan_server(&first, Some(&data.join(SERVING_LOCK)));
        let pid = server.pid;
        assert!(process_alive(pid));
        let pid_path = dir.join(PID_FILE);
        write_pid(&pid_path, pid);

        let started = Instant::now();
        assert_eq!(end_stale_server(&pid_path, &data, &second), Some(pid));
        assert!(!pid_path.exists());
        assert!(!process_alive(pid));
        // TERM was enough: no wait for the KILL.
        assert!(started.elapsed() < Duration::from_secs(10));
        drop(server);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn append_line_adds_lines_to_a_log_in_a_new_folder() {
        let dir = std::env::temp_dir().join(format!("techat-append-{}", std::process::id()));
        let path = dir.join("logs").join("desktop.log");
        append_line(&path, "one");
        append_line(&path, "two");
        let text = fs::read_to_string(&path).unwrap();
        assert_eq!(text.lines().count(), 2);
        assert!(text.lines().next().unwrap().ends_with(": one"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn a_reused_pid_that_is_not_ours_is_left_alone() {
        let dir = temp_dir("not-ours");
        let data = make_data_dir(&dir.join("data"));
        let lock = data.join(SERVING_LOCK);
        let other_data = make_data_dir(&dir.join("other-data"));
        let release = dir.join("release");
        let beam = make_release(&release);
        let pid_path = dir.join(PID_FILE);

        let not_ours = [
            // A techat server on another data folder.
            spawn_orphan_server(&beam, Some(&other_data.join(SERVING_LOCK))),
            // A techat BEAM with no data folder open (a command, say).
            spawn_orphan_server(&beam, None),
            // A program called beam.smp outside a release, with the lock open.
            spawn_orphan_server(
                &dir.join("release-other/erts-17.1.2/bin/beam.smp"),
                Some(&lock),
            ),
            // A program that only names the release as an argument.
            spawn_orphan_mentioning(&release.join("bin/techat"), &lock),
        ];

        for process in &not_ours {
            let pid = process.pid;
            write_pid(&pid_path, pid);
            assert_eq!(
                end_stale_server(&pid_path, &data, &release),
                None,
                "pid {pid}"
            );
            assert!(!pid_path.exists());
            assert!(process_alive(pid), "pid {pid} still running");
        }
        drop(not_ours);

        // No file, or a damaged one: nothing to do.
        assert_eq!(end_stale_server(&pid_path, &data, &release), None);
        fs::write(&pid_path, "not a pid").unwrap();
        assert_eq!(end_stale_server(&pid_path, &data, &release), None);
        let _ = fs::remove_dir_all(dir);
    }

    /// argv[0] is chosen by whoever starts a process: a `sleep` that calls
    /// itself the release's beam.smp, with the data folder's lock open, is
    /// still not ours.
    #[cfg(unix)]
    #[test]
    fn a_process_that_only_calls_itself_the_beam_is_left_alone() {
        let dir = temp_dir("argv0");
        let data = make_data_dir(&dir.join("data"));
        let lock = data.join(SERVING_LOCK);
        let release = dir.join("release");
        let beam = make_release(&release);

        let child = Command::new("/bin/bash")
            .arg("-c")
            .arg("exec 3<\"$1\"; exec -a \"$2\" sleep 900")
            .arg("bash")
            .arg(&lock)
            .arg(&beam)
            .stdin(Stdio::null())
            .spawn()
            .unwrap();
        let spoof = TestProcess {
            pid: child.id(),
            exe: None,
            child: Some(child),
        };
        // Once `ps` shows the borrowed name, the exec is done.
        wait_until_running(spoof.pid, None, Some(&lock));
        let deadline = Instant::now() + Duration::from_secs(10);
        let args = || {
            let out = Command::new("ps")
                .args(["-o", "args=", "-p", &spoof.pid.to_string()])
                .output()
                .unwrap();
            String::from_utf8_lossy(&out.stdout).trim().to_string()
        };
        while !args().starts_with(&format!("{} 900", beam.display())) {
            assert!(Instant::now() < deadline, "the sleep did not start");
            thread::sleep(Duration::from_millis(20));
        }

        let pid_path = dir.join(PID_FILE);
        write_pid(&pid_path, spoof.pid);
        assert_eq!(end_stale_server(&pid_path, &data, &release), None);
        assert!(process_alive(spoof.pid), "the sleep was ended");
        drop(spoof);
        let _ = fs::remove_dir_all(dir);
    }

    #[cfg(unix)]
    #[test]
    fn the_app_folders_are_readable_by_you_only() {
        use std::os::unix::fs::PermissionsExt;
        let dir = temp_dir("private");
        let mode = |p: &Path| fs::metadata(p).unwrap().permissions().mode() & 0o777;

        // New folders, and the folders above them.
        let logs = dir.join("app data/logs");
        create_private_dir(&logs).unwrap();
        assert_eq!(mode(&logs), 0o700);

        // One an older app made 0755 is tightened.
        let data = dir.join("app data/data");
        fs::create_dir_all(&data).unwrap();
        fs::set_permissions(&data, fs::Permissions::from_mode(0o755)).unwrap();
        create_private_dir(&data).unwrap();
        assert_eq!(mode(&data), 0o700);

        // Only ever tightened: a read-only folder stays read-only.
        let read_only = dir.join("app data/read-only");
        fs::create_dir_all(&read_only).unwrap();
        fs::set_permissions(&read_only, fs::Permissions::from_mode(0o555)).unwrap();
        create_private_dir(&read_only).unwrap();
        assert_eq!(mode(&read_only), 0o500);
        fs::set_permissions(&read_only, fs::Permissions::from_mode(0o700)).unwrap();

        // A folder that cannot be made says so.
        let locked = dir.join("locked");
        fs::create_dir_all(&locked).unwrap();
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o555)).unwrap();
        assert!(create_private_dir(&locked.join("app")).is_err());
        fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap();
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn the_pid_file_is_cleared_only_for_its_own_pid() {
        let dir = temp_dir("pid-clear");
        let path = dir.join(PID_FILE);
        write_pid(&path, 4242);
        clear_pid(&path, 1111);
        assert_eq!(read_pid(&path), Some(4242));
        clear_pid(&path, 4242);
        assert!(!path.exists());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn the_log_rotates_by_size_and_keeps_a_few() {
        let dir = temp_dir("log");
        let path = dir.join(LOGS_DIR).join(LOG_FILE);
        let mut log = RotatingLog::open(&path, 10, 2).unwrap();
        assert!(log.is_empty());

        log.write_all(b"aaaaaaaa").unwrap(); // 8 bytes
        log.write_all(b"bbbb").unwrap(); // would pass 10: rotates first
        log.write_all(b"cccccccc").unwrap(); // rotates again
        log.write_all(b"dddddddd").unwrap(); // and again: "aaaa…" is dropped

        assert_eq!(fs::read_to_string(&path).unwrap(), "dddddddd");
        assert_eq!(
            fs::read_to_string(dir.join(LOGS_DIR).join("server.log.1")).unwrap(),
            "cccccccc"
        );
        assert_eq!(
            fs::read_to_string(dir.join(LOGS_DIR).join("server.log.2")).unwrap(),
            "bbbb"
        );
        assert!(!dir.join(LOGS_DIR).join("server.log.3").exists());

        // Reopening appends, and counts what is already there.
        drop(log);
        let mut log = RotatingLog::open(&path, 10, 2).unwrap();
        assert!(!log.is_empty());
        log.write_all(b"e").unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "dddddddde");

        // A start rotates explicitly.
        log.rotate().unwrap();
        assert!(log.is_empty());
        assert_eq!(fs::read_to_string(&path).unwrap(), "");
        assert_eq!(
            fs::read_to_string(dir.join(LOGS_DIR).join("server.log.1")).unwrap(),
            "dddddddde"
        );
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_single_write_larger_than_the_limit_still_lands() {
        let dir = temp_dir("log-big");
        let path = dir.join(LOG_FILE);
        let mut log = RotatingLog::open(&path, 4, 1).unwrap();
        log.write_all(b"0123456789").unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "0123456789");
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn the_pump_copies_output_into_the_log() {
        let dir = temp_dir("pump");
        let path = dir.join(LOG_FILE);
        let log = Arc::new(Mutex::new(
            RotatingLog::open(&path, LOG_MAX_BYTES, 1).unwrap(),
        ));
        pump_into_log(
            io::Cursor::new(b"hello from the BEAM\n".to_vec()),
            log,
            None,
        );
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline
            && fs::read_to_string(&path).unwrap_or_default() != "hello from the BEAM\n"
        {
            thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(fs::read_to_string(&path).unwrap(), "hello from the BEAM\n");
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_tail_keeps_the_last_line_and_says_when_the_output_closed() {
        let dir = temp_dir("tail");
        let log = Arc::new(Mutex::new(
            RotatingLog::open(&dir.join(LOG_FILE), LOG_MAX_BYTES, 1).unwrap(),
        ));
        let tail = Arc::new(OutputTail::new());
        let mut output = vec![b'x'; TAIL_MAX_BYTES * 2];
        output.extend_from_slice(b"\nfirst line\r\nlast line\n\n  \n");
        pump_into_log(io::Cursor::new(output), log, Some(Arc::clone(&tail)));
        assert!(tail.wait_closed(Duration::from_secs(5)));
        assert_eq!(tail.last_line().as_deref(), Some("last line"));
        assert!(tail.bytes.lock().unwrap().len() <= TAIL_MAX_BYTES);
        assert_eq!(OutputTail::new().last_line(), None);
        assert!(!OutputTail::new().wait_closed(Duration::from_millis(50)));
        let _ = fs::remove_dir_all(dir);
    }
}
