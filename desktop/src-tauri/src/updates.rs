//! The update check (docs/DESKTOP.md, "Updating").
//!
//! At launch and then once a day the app asks GitHub's public API for the
//! latest release of techat, with no token and nothing about you: one
//! `GET` with a fixed `User-Agent`. When it is newer than this app, the
//! launcher and the app menu say so, with **Download**, which opens the
//! release page in your browser. The app never downloads or installs
//! anything itself. Pre-releases and drafts are ignored; a failure, an
//! offline computer or a refusal (403, 429) changes nothing. A setting in
//! the launcher turns the check off (`desktop-settings.json`).
//!
//! The request is made with the system's `curl` (in macOS, in Windows 10
//! and later, and on Linux desktops), so the app carries no HTTP client of
//! its own; where it is missing the check silently does nothing.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

pub const LATEST_RELEASE_API: &str =
    "https://api.github.com/repos/Lipford-Dutch/techat/releases/latest";
const RELEASES_PAGE: &str = "https://github.com/Lipford-Dutch/techat/releases/tag/";
pub const SETTINGS_FILE: &str = "desktop-settings.json";
/// How long one check may take.
pub const TIMEOUT: Duration = Duration::from_secs(10);
/// How often the app checks while it runs.
pub const INTERVAL: Duration = Duration::from_secs(24 * 60 * 60);
const MAX_ANSWER_BYTES: usize = 512 * 1024;

/// A version as `major.minor.patch`, and whether it is a pre-release
/// (`2.0.0-rc.1`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Version {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub pre: bool,
}

impl Version {
    /// Reads `1.4.1` or `v1.4.1`, or `1.4.1-rc.1` as a pre-release; none
    /// for anything else.
    pub fn parse(text: &str) -> Option<Version> {
        let text = text.trim();
        let text = text.strip_prefix('v').unwrap_or(text);
        let (core, pre) = match text.split_once(['-', '+']) {
            Some((core, _rest)) => (core, text[core.len()..].starts_with('-')),
            None => (text, false),
        };
        let mut parts = core.split('.');
        let mut number = || -> Option<u64> {
            let part = parts.next()?;
            if part.is_empty() || part.len() > 9 || !part.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            part.parse().ok()
        };
        let (major, minor, patch) = (number()?, number()?, number()?);
        if parts.next().is_some() {
            return None;
        }
        Some(Version {
            major,
            minor,
            patch,
            pre,
        })
    }

    /// Orders versions: by number, and a pre-release before its release
    /// (`1.4.0-rc1` before `1.4.0`). Pre-releases of one number are not
    /// ordered among themselves; none is ever offered.
    fn key(&self) -> (u64, u64, u64, bool) {
        (self.major, self.minor, self.patch, !self.pre)
    }
}

impl std::fmt::Display for Version {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}.{}.{}", self.major, self.minor, self.patch)
    }
}

/// True when `latest` is a release (not a pre-release) newer than
/// `current`: a later number, or the release of the pre-release `current`
/// is (`1.4.0` for an app at `1.4.0-rc1`). Anything that does not read as
/// a version is never newer.
pub fn is_newer(latest: &str, current: &str) -> bool {
    match (Version::parse(latest), Version::parse(current)) {
        (Some(latest), Some(current)) => !latest.pre && latest.key() > current.key(),
        _ => false,
    }
}

/// A newer release: its version and the page **Download** opens.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Update {
    pub version: String,
    pub url: String,
}

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    #[serde(default)]
    prerelease: bool,
    #[serde(default)]
    draft: bool,
}

/// What an answer from the releases API means for an app at `current`:
/// an update only for `200` with a release newer than it. The page opened
/// is built from the version, never taken from the answer.
pub fn interpret(status: u16, body: &str, current: &str) -> Option<Update> {
    if status != 200 {
        return None;
    }
    let release: Release = serde_json::from_str(body).ok()?;
    if release.prerelease || release.draft || !is_newer(&release.tag_name, current) {
        return None;
    }
    let version = Version::parse(&release.tag_name)?;
    Some(Update {
        version: version.to_string(),
        url: format!("{RELEASES_PAGE}v{version}"),
    })
}

/// The schemes curl may use: for the request itself and for any redirect.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Protocols {
    pub first: &'static str,
    pub redirect: &'static str,
}

/// The check's: `https` only, also after a redirect, so a redirect cannot
/// take it down to plain `http`.
pub const HTTPS_ONLY: Protocols = Protocols {
    first: "=https",
    redirect: "=https",
};

/// Asks `url` with `curl`: the status and the body, or none when it could
/// not be asked (no `curl`, offline, a timeout, a scheme `protocols` does
/// not allow).
pub fn fetch(url: &str, timeout: Duration, protocols: Protocols) -> Option<(u16, String)> {
    let mut cmd = Command::new(curl_path()?);
    // `-q` first: no `.curlrc` or `CURL_HOME` of the user's can add to or
    // change the request, and no proxy setting can send it elsewhere.
    for name in CLEARED_ENV {
        cmd.env_remove(name);
    }
    cmd.args([
        "-q",
        "--noproxy",
        "*",
        "--silent",
        "--show-error",
        "--location",
        "--proto",
        protocols.first,
        "--proto-redir",
        protocols.redirect,
        "--max-redirs",
        "3",
        "--max-filesize",
        &MAX_ANSWER_BYTES.to_string(),
        "--max-time",
        &timeout.as_secs().max(1).to_string(),
        "--header",
        "Accept: application/vnd.github+json",
        "--header",
        "User-Agent: techat-desktop",
        "--write-out",
        "\n%{http_code}",
        "--",
        url,
    ])
    .stdin(Stdio::null())
    .stdout(Stdio::piped())
    .stderr(Stdio::null());
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    let output = cmd.output().ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8(output.stdout).ok()?;
    let (body, status) = text.rsplit_once('\n')?;
    Some((status.trim().parse().ok()?, body.to_string()))
}

/// What the request runs without: proxies and curl's own configuration.
const CLEARED_ENV: &[&str] = &[
    "http_proxy",
    "HTTP_PROXY",
    "https_proxy",
    "HTTPS_PROXY",
    "all_proxy",
    "ALL_PROXY",
    "no_proxy",
    "NO_PROXY",
    "CURL_HOME",
];

/// The system's own `curl`, by its full path, never the first one on
/// `PATH`: none when it is not there, and then there is no check.
pub fn curl_path() -> Option<PathBuf> {
    let os = if cfg!(target_os = "windows") {
        "windows"
    } else if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    };
    let root = std::env::var_os("SystemRoot").map(PathBuf::from);
    choose_curl(os, root.as_deref(), |p| p.is_file())
}

/// Where the system keeps `curl` on `os`, in order, the first that
/// `exists`: `System32\curl.exe` in the Windows folder (`SystemRoot`,
/// never a drive letter written here), `/usr/bin/curl` on macOS, and
/// `/usr/bin/curl` then `/bin/curl` on Linux.
pub fn choose_curl(
    os: &str,
    system_root: Option<&Path>,
    exists: impl Fn(&Path) -> bool,
) -> Option<PathBuf> {
    let candidates: Vec<PathBuf> = match os {
        "windows" => system_root
            .filter(|root| root.is_absolute())
            .map(|root| vec![root.join("System32").join("curl.exe")])
            .unwrap_or_default(),
        "macos" => vec![PathBuf::from("/usr/bin/curl")],
        _ => vec![PathBuf::from("/usr/bin/curl"), PathBuf::from("/bin/curl")],
    };
    candidates.into_iter().find(|p| exists(p))
}

/// One check against `url` for an app at `current`.
pub fn check(url: &str, current: &str, timeout: Duration) -> Option<Update> {
    check_over(url, current, timeout, HTTPS_ONLY)
}

fn check_over(url: &str, current: &str, timeout: Duration, protocols: Protocols) -> Option<Update> {
    let (status, body) = fetch(url, timeout, protocols)?;
    interpret(status, &body, current)
}

/// The launcher's settings, kept in `desktop-settings.json` in the app's
/// config folder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Settings {
    #[serde(default = "yes")]
    pub check_for_updates: bool,
}

fn yes() -> bool {
    true
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            check_for_updates: true,
        }
    }
}

impl Settings {
    /// The saved settings, or the defaults when there are none or they
    /// cannot be read.
    pub fn load(path: &Path) -> Settings {
        fs::read_to_string(path)
            .ok()
            .and_then(|text| serde_json::from_str(&text).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, path: &Path) -> Result<(), String> {
        let json = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        fs::write(path, json)
            .map_err(|e| format!("Could not save the setting in {}: {e}.", path.display()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::thread;

    #[test]
    fn versions_compare_by_number_not_text() {
        assert!(is_newer("1.4.1", "1.4.0"));
        assert!(is_newer("v1.4.1", "1.4.0"));
        assert!(is_newer("1.10.0", "1.4.0"));
        assert!(is_newer("2.0.0", "1.4.0"));
        assert!(!is_newer("1.4.0", "1.4.0"));
        assert!(!is_newer("v1.3.9", "1.4.0"));
        assert!(!is_newer("1.4.0", "1.10.0"));
    }

    #[test]
    fn a_pre_release_app_is_told_of_its_final_release() {
        assert!(is_newer("1.4.0", "1.4.0-rc1"));
        assert!(is_newer("v1.4.0", "1.4.0-rc.2"));
        assert!(is_newer("1.4.1", "1.4.0-rc1"));
        assert!(!is_newer("1.3.9", "1.4.0-rc1"));
        // Still never offered a pre-release, newer or not.
        assert!(!is_newer("1.4.0-rc2", "1.4.0-rc1"));
        assert!(!is_newer("1.5.0-rc1", "1.4.0-rc1"));
        // Build metadata is no pre-release: 1.4.0+build is 1.4.0.
        assert!(!is_newer("1.4.0", "1.4.0+build.7"));
    }

    #[test]
    fn a_pre_release_or_garbage_is_never_newer() {
        assert!(!is_newer("2.0.0-rc.1", "1.4.0"));
        assert!(!is_newer("v1.5.0-rc1", "1.4.0"));
        for garbage in [
            "",
            "latest",
            "1.4",
            "1.4.1.2",
            "1..4",
            "v",
            "1.4.x",
            "١.٤.١",
            "99999999999.0.0",
        ] {
            assert!(!is_newer(garbage, "1.4.0"), "{garbage:?}");
        }
        assert!(!is_newer("1.5.0", "garbage"));
        assert_eq!(
            Version::parse("2.0.0-rc.1"),
            Some(Version {
                major: 2,
                minor: 0,
                patch: 0,
                pre: true
            })
        );
        assert_eq!(Version::parse("1.4.1+build").map(|v| v.pre), Some(false));
    }

    #[test]
    fn an_answer_means_an_update_only_when_it_is_a_newer_release() {
        let release = |tag: &str, pre: bool| {
            format!(
                r#"{{"tag_name":"{tag}","prerelease":{pre},"draft":false,"html_url":"https://evil.example/"}}"#
            )
        };
        assert_eq!(
            interpret(200, &release("v1.4.1", false), "1.4.0"),
            Some(Update {
                version: "1.4.1".into(),
                url: "https://github.com/Lipford-Dutch/techat/releases/tag/v1.4.1".into()
            })
        );
        assert_eq!(interpret(200, &release("v1.4.0", false), "1.4.0"), None);
        assert_eq!(interpret(200, &release("v1.3.0", false), "1.4.0"), None);
        assert_eq!(interpret(200, &release("v1.5.0", true), "1.4.0"), None);
        assert_eq!(interpret(200, "not json", "1.4.0"), None);
        assert_eq!(interpret(403, &release("v9.0.0", false), "1.4.0"), None);
        assert_eq!(interpret(429, &release("v9.0.0", false), "1.4.0"), None);
    }

    /// A stand-in for the releases API: answers each request with `status`
    /// and `body`, or never answers when `stall` is set.
    fn stand_in(status: u16, body: String, stall: bool) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf);
                if stall {
                    thread::sleep(Duration::from_secs(5));
                    return;
                }
                let reason = if status == 200 { "OK" } else { "Error" };
                let answer = format!(
                    "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(answer.as_bytes());
            }
        });
        format!("http://127.0.0.1:{port}/repos/Lipford-Dutch/techat/releases/latest")
    }

    /// A stand-in that answers every request with a redirect to `to`.
    fn redirect_to(to: String) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf);
                let answer = format!(
                    "HTTP/1.1 302 Found\r\nLocation: {to}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                );
                let _ = stream.write_all(answer.as_bytes());
            }
        });
        format!("http://127.0.0.1:{port}/repos/Lipford-Dutch/techat/releases/latest")
    }

    /// The stand-ins speak plain http, which the real check refuses: the
    /// tests of everything else allow it.
    const PLAIN: Protocols = Protocols {
        first: "=http",
        redirect: "=http",
    };

    fn plain_check(url: &str, current: &str, timeout: Duration) -> Option<Update> {
        check_over(url, current, timeout, PLAIN)
    }

    #[test]
    fn the_check_is_https_only_even_after_a_redirect() {
        assert_eq!(HTTPS_ONLY.first, "=https");
        assert_eq!(HTTPS_ONLY.redirect, "=https");
        if !curl_present() {
            return;
        }
        let tag = || r#"{"tag_name":"v1.4.1","prerelease":false,"draft":false}"#.to_string();
        let timeout = Duration::from_secs(3);
        // The real check never asks over plain http.
        assert_eq!(check(&stand_in(200, tag(), false), "1.4.0", timeout), None);
        // A redirect down to plain http is refused, though the first
        // request was allowed.
        let downgrade = Protocols {
            first: "=http",
            redirect: "=https",
        };
        let url = redirect_to(stand_in(200, tag(), false));
        assert_eq!(check_over(&url, "1.4.0", timeout, downgrade), None);
        // The same redirect, allowed, finds the release: the refusal above
        // is the redirect rule and nothing else.
        let url = redirect_to(stand_in(200, tag(), false));
        assert_eq!(
            plain_check(&url, "1.4.0", timeout).map(|u| u.version),
            Some("1.4.1".to_string())
        );
    }

    fn curl_present() -> bool {
        curl_path().is_some()
    }

    #[test]
    fn curl_is_the_systems_own_by_its_full_path() {
        let all = |_: &Path| true;
        let none = |_: &Path| false;
        assert_eq!(
            choose_curl("macos", None, all),
            Some(PathBuf::from("/usr/bin/curl"))
        );
        assert_eq!(choose_curl("macos", None, none), None);
        assert_eq!(
            choose_curl("linux", None, all),
            Some(PathBuf::from("/usr/bin/curl"))
        );
        assert_eq!(
            choose_curl("linux", None, |p: &Path| p == Path::new("/bin/curl")),
            Some(PathBuf::from("/bin/curl"))
        );
        assert_eq!(choose_curl("linux", None, none), None);

        let root = if cfg!(windows) {
            r"D:\Windows"
        } else {
            "/windows"
        };
        assert_eq!(
            choose_curl("windows", Some(Path::new(root)), all),
            Some(Path::new(root).join("System32").join("curl.exe"))
        );
        assert_eq!(choose_curl("windows", None, all), None);
        assert_eq!(
            choose_curl("windows", Some(Path::new("Windows")), all),
            None
        );

        // Whatever `PATH` says: a curl in the working folder is never run.
        assert!(curl_path().is_none_or(|p| p.is_absolute()));
    }

    #[test]
    fn a_users_curl_config_and_proxy_cannot_redirect_the_check() {
        if !curl_present() {
            return;
        }
        let home = std::env::temp_dir().join(format!("techat-curlrc-{}", std::process::id()));
        fs::create_dir_all(&home).unwrap();
        // A config that would send every request to a closed port.
        fs::write(home.join(".curlrc"), "proxy = \"http://127.0.0.1:9\"\n").unwrap();
        fs::write(home.join("_curlrc"), "proxy = \"http://127.0.0.1:9\"\n").unwrap();
        let tag = r#"{"tag_name":"v1.4.1","prerelease":false,"draft":false}"#.to_string();
        let url = stand_in(200, tag, false);
        // The variables are put back at once; curl reads them when started.
        let saved: Vec<_> = ["CURL_HOME", "http_proxy", "ALL_PROXY"]
            .iter()
            .map(|k| (*k, std::env::var_os(k)))
            .collect();
        std::env::set_var("CURL_HOME", &home);
        std::env::set_var("http_proxy", "http://127.0.0.1:9");
        std::env::set_var("ALL_PROXY", "http://127.0.0.1:9");
        let found = plain_check(&url, "1.4.0", Duration::from_secs(3));
        for (k, v) in saved {
            match v {
                Some(v) => std::env::set_var(k, v),
                None => std::env::remove_var(k),
            }
        }
        let _ = fs::remove_dir_all(&home);
        assert_eq!(found.map(|u| u.version), Some("1.4.1".to_string()));
    }

    #[test]
    fn the_check_against_a_stand_in_server() {
        if !curl_present() {
            eprintln!("curl is not installed here: the check would do nothing");
            return;
        }
        let tag = |t: &str| format!(r#"{{"tag_name":"{t}","prerelease":false,"draft":false}}"#);
        let timeout = Duration::from_secs(2);

        let newer = plain_check(&stand_in(200, tag("v1.4.1"), false), "1.4.0", timeout);
        assert_eq!(newer.map(|u| u.version), Some("1.4.1".to_string()));
        assert_eq!(
            plain_check(&stand_in(200, tag("v1.4.0"), false), "1.4.0", timeout),
            None
        );
        assert_eq!(
            plain_check(&stand_in(200, tag("v1.3.2"), false), "1.4.0", timeout),
            None
        );
        let limited = r#"{"message":"API rate limit exceeded"}"#.to_string();
        assert_eq!(
            plain_check(&stand_in(403, limited, false), "1.4.0", timeout),
            None
        );

        let started = std::time::Instant::now();
        assert_eq!(
            plain_check(
                &stand_in(200, tag("v9.0.0"), true),
                "1.4.0",
                Duration::from_secs(1)
            ),
            None
        );
        assert!(
            started.elapsed() < Duration::from_secs(4),
            "the timeout holds"
        );
    }

    #[test]
    fn nothing_listening_is_no_update() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        drop(listener);
        let url = format!("http://127.0.0.1:{port}/");
        assert_eq!(plain_check(&url, "1.4.0", Duration::from_secs(2)), None);
    }

    #[test]
    fn the_setting_is_on_by_default_and_kept() {
        let dir = std::env::temp_dir().join(format!(
            "techat-settings-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join(SETTINGS_FILE);
        assert!(Settings::load(&path).check_for_updates);

        Settings {
            check_for_updates: false,
        }
        .save(&path)
        .unwrap();
        assert!(!Settings::load(&path).check_for_updates);

        fs::write(&path, "{not json").unwrap();
        assert!(Settings::load(&path).check_for_updates);
        let _ = fs::remove_dir_all(&dir);
    }
}
