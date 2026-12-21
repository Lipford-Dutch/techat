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

/// Ends the server a previous run of the app started and left running, as
/// recorded in the pid file. A process with that pid that is not ours (the
/// number was reused) is left alone. Returns the pid it ended.
pub fn end_stale_server(pid_path: &Path, release_dir: &Path) -> Option<u32> {
    let pid = read_pid(pid_path);
    let _ = fs::remove_file(pid_path);
    let pid = pid?;
    if pid == std::process::id() || !is_our_server(pid, release_dir) {
        return None;
    }
    end_process(pid);
    Some(pid)
}

/// True when `command` (a process's command line) runs from `release_dir`.
pub fn command_runs_from(command: &str, release_dir: &Path) -> bool {
    let mut dirs = vec![release_dir.to_path_buf()];
    if let Ok(real) = fs::canonicalize(release_dir) {
        dirs.push(real);
    }
    dirs.iter().any(|dir| {
        let dir = dir.to_string_lossy();
        !dir.is_empty() && command.contains(dir.as_ref())
    })
}

#[cfg(unix)]
fn is_our_server(pid: u32, release_dir: &Path) -> bool {
    let Ok(out) = Command::new("ps")
        .args(["-o", "command=", "-p", &pid.to_string()])
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    else {
        return false;
    };
    out.status.success() && command_runs_from(&String::from_utf8_lossy(&out.stdout), release_dir)
}

#[cfg(unix)]
fn process_alive(pid: u32) -> bool {
    Command::new("kill")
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
    let signal = |sig: &str| {
        let _ = Command::new("kill")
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

/// On Windows the pid is the `cmd.exe` running `techat.bat`, which starts
/// the BEAM as its child, so the tree is ended. Only a `cmd.exe`, `erl.exe`
/// or `beam*` process is touched.
#[cfg(target_os = "windows")]
fn is_our_server(pid: u32, _release_dir: &Path) -> bool {
    let Ok(out) = Command::new("tasklist")
        .args(["/FI", &format!("PID eq {pid}"), "/FO", "CSV", "/NH"])
        .creation_flags(CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
    else {
        return false;
    };
    let text = String::from_utf8_lossy(&out.stdout).to_ascii_lowercase();
    text.contains(&format!("\"{pid}\""))
        && (text.contains("cmd.exe") || text.contains("erl.exe") || text.contains("beam"))
}

#[cfg(target_os = "windows")]
fn end_process(pid: u32) {
    let _ = Command::new("taskkill")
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

/// Copies what the server writes on one of its outputs into the log until
/// the output closes.
pub fn pump_into_log(mut from: impl Read + Send + 'static, log: Arc<Mutex<RotatingLog>>) {
    thread::spawn(move || {
        let mut buf = [0u8; 8192];
        loop {
            match from.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if let Ok(mut log) = log.lock() {
                        let _ = log.write_all(&buf[..n]);
                    }
                }
            }
        }
    });
}

/// Opens a folder in the system file manager. The path is one argument,
/// never part of a shell string.
pub fn open_folder(path: &Path) {
    #[cfg(target_os = "macos")]
    {
        let _ = Command::new("open").arg(path).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = Command::new("xdg-open").arg(path).spawn();
    }
    #[cfg(target_os = "windows")]
    {
        let _ = Command::new("explorer")
            .arg(path)
            .creation_flags(CREATE_NO_WINDOW)
            .spawn();
    }
}

/// Shows a downloaded file in the system file manager.
pub fn reveal_file(path: &Path) {
    #[cfg(target_os = "macos")]
    {
        let _ = Command::new("open").arg("-R").arg(path).spawn();
    }
    #[cfg(target_os = "linux")]
    {
        if let Some(dir) = path.parent() {
            let _ = Command::new("xdg-open").arg(dir).spawn();
        }
    }
    #[cfg(target_os = "windows")]
    {
        let mut arg = std::ffi::OsString::from("/select,");
        arg.push(path.as_os_str());
        let _ = Command::new("explorer")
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
        let first = choose_local_port(&path).unwrap();
        assert_eq!(read_saved_port(&path), Some(first));

        // Next launch: the same port.
        assert_eq!(choose_local_port(&path).unwrap(), first);
        assert_eq!(choose_local_port(&path).unwrap(), first);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn a_taken_port_is_replaced_and_the_new_one_saved() {
        let dir = temp_dir("port-taken");
        let path = dir.join(PORT_FILE);

        // Something else listens on the saved port.
        let busy = TcpListener::bind("127.0.0.1:0").unwrap();
        let busy_port = busy.local_addr().unwrap().port();
        save_port(&path, busy_port).unwrap();
        assert!(!port_is_free(busy_port));

        let chosen = choose_local_port(&path).unwrap();
        assert_ne!(chosen, busy_port);
        assert_eq!(read_saved_port(&path), Some(chosen));
        drop(busy);
        let _ = fs::remove_dir_all(dir);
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
    fn command_lines_are_matched_to_the_release_folder() {
        let rel = Path::new("/Applications/techat.app/Contents/Resources/resources/release");
        assert!(command_runs_from(
            "/Applications/techat.app/Contents/Resources/resources/release/erts-16.1/bin/beam.smp -- -root /Applications/techat.app/Contents/Resources/resources/release",
            rel
        ));
        assert!(!command_runs_from("/usr/bin/vim notes.txt", rel));
        assert!(!command_runs_from("", rel));
        assert!(!command_runs_from("anything", Path::new("")));
    }

    /// Starts a stand-in server, a shell script under `bin_dir`, detached
    /// (its parent shell exits at once), as a server left by an app that was
    /// killed is. Its command line names the script's path.
    #[cfg(unix)]
    fn spawn_orphan_server(bin_dir: &Path) -> u32 {
        fs::create_dir_all(bin_dir).unwrap();
        let script = bin_dir.join("fake-server");
        fs::write(&script, "while :; do sleep 1; done\n").unwrap();
        let out = Command::new("/bin/sh")
            .arg("-c")
            .arg("/bin/sh \"$1\" >/dev/null 2>&1 & echo $!")
            .arg("sh")
            .arg(&script)
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).trim().parse().unwrap()
    }

    #[cfg(unix)]
    #[test]
    fn a_stale_server_from_the_release_is_ended() {
        let dir = temp_dir("stale");
        let release = dir.join("release");
        let pid = spawn_orphan_server(&release.join("bin"));
        assert!(process_alive(pid));
        let pid_path = dir.join(PID_FILE);
        write_pid(&pid_path, pid);

        let started = Instant::now();
        assert_eq!(end_stale_server(&pid_path, &release), Some(pid));
        assert!(!pid_path.exists());
        assert!(!process_alive(pid));
        // TERM was enough: no wait for the KILL.
        assert!(started.elapsed() < Duration::from_secs(10));
        let _ = fs::remove_dir_all(dir);
    }

    #[cfg(unix)]
    #[test]
    fn a_reused_pid_that_is_not_ours_is_left_alone() {
        let dir = temp_dir("not-ours");
        let release = dir.join("release");
        fs::create_dir_all(&release).unwrap();
        let other = spawn_orphan_server(&dir.join("elsewhere"));
        let pid_path = dir.join(PID_FILE);
        write_pid(&pid_path, other);

        assert_eq!(end_stale_server(&pid_path, &release), None);
        assert!(!pid_path.exists());
        assert!(process_alive(other), "still running");
        let _ = Command::new("kill").arg(other.to_string()).status();

        // No file, or a damaged one: nothing to do.
        assert_eq!(end_stale_server(&pid_path, &release), None);
        fs::write(&pid_path, "not a pid").unwrap();
        assert_eq!(end_stale_server(&pid_path, &release), None);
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
        pump_into_log(io::Cursor::new(b"hello from the BEAM\n".to_vec()), log);
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline
            && fs::read_to_string(&path).unwrap_or_default() != "hello from the BEAM\n"
        {
            thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(fs::read_to_string(&path).unwrap(), "hello from the BEAM\n");
        let _ = fs::remove_dir_all(dir);
    }
}
