use rand::RngCore;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, VecDeque};
use std::fs;
use std::io::Write;
use std::path::Path;
use std::time::{Duration, Instant};
use url::{Host, Url};

pub const LOCAL_PROFILE_ID: &str = "local";
pub const LOCAL_PROFILE_NAME: &str = "Local workspace";
const STORE_VERSION: u32 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ServerMode {
    Local,
    Remote,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerProfile {
    pub id: String,
    pub name: String,
    pub mode: ServerMode,
    pub url: Option<String>,
}

impl ServerProfile {
    pub fn local() -> Self {
        Self {
            id: LOCAL_PROFILE_ID.to_string(),
            name: LOCAL_PROFILE_NAME.to_string(),
            mode: ServerMode::Local,
            url: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteProfileRecord {
    pub id: String,
    pub name: String,
    pub url: String,
}

impl From<&RemoteProfileRecord> for ServerProfile {
    fn from(rec: &RemoteProfileRecord) -> Self {
        Self {
            id: rec.id.clone(),
            name: rec.name.clone(),
            mode: ServerMode::Remote,
            url: Some(rec.url.clone()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileStore {
    #[serde(default = "default_version")]
    pub version: u32,
    #[serde(default = "default_active_profile_id")]
    pub active_profile_id: String,
    #[serde(default)]
    pub remote_profiles: Vec<RemoteProfileRecord>,
    /// Saved servers whose address is no longer accepted. They are kept and
    /// listed, never connected to, so their owner can edit or remove them.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub rejected_profiles: Vec<RemoteProfileRecord>,
    /// The server in use became one of them and its owner has not chosen
    /// another yet. Saved, so other edits and a restart do not end the wait;
    /// only `select_profile` does.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub choice_pending: bool,
}

fn default_version() -> u32 {
    STORE_VERSION
}

fn default_active_profile_id() -> String {
    LOCAL_PROFILE_ID.to_string()
}

impl Default for ProfileStore {
    fn default() -> Self {
        Self {
            version: STORE_VERSION,
            active_profile_id: LOCAL_PROFILE_ID.to_string(),
            remote_profiles: Vec::new(),
            rejected_profiles: Vec::new(),
            choice_pending: false,
        }
    }
}

/// Validates and normalizes a remote techat server origin.
///
/// Rules:
/// - Must be an `https://` origin, OR `http://localhost` / `http://127.0.0.1` for local dev.
/// - Origin-only: no credentials (`user:pass@`), no non-root path, no query, no fragment.
/// - Written plainly: nothing the URL parser would tidy away (`/admin/..`, backslashes,
///   control characters, `%74echat.example.org`, `127.1`). Upper case, international
///   names and bracketed IPv6 addresses are plain enough.
/// - Never `tauri.localhost`, which is the app's own page.
/// - Normalized to canonical `scheme://host[:port]` without a trailing slash.
pub fn validate_and_normalize_origin(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("Enter a server URL (for example, https://techat.example.org).".to_string());
    }

    let parsed = Url::parse(trimmed).map_err(|_| {
        "Enter a valid URL starting with https:// (for example, https://techat.example.org)."
            .to_string()
    })?;

    let scheme = parsed.scheme();
    if scheme != "https" && scheme != "http" {
        return Err(
            "Only https:// URLs (or http://localhost / http://127.0.0.1 for local dev) are allowed."
                .to_string(),
        );
    }

    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(
            "Do not include a username or password in the server URL. Sign in on the server's login page instead."
                .to_string(),
        );
    }

    let host = parsed
        .host_str()
        .ok_or_else(|| "Server URL must include a hostname.".to_string())?;

    if scheme == "http" {
        let lower_host = host.to_ascii_lowercase();
        if lower_host != "localhost" && lower_host != "127.0.0.1" {
            return Err(
                "Remote servers must use https:// (http:// is only allowed for localhost or 127.0.0.1)."
                    .to_string(),
            );
        }
    }

    if parsed.path() != "" && parsed.path() != "/" {
        return Err(
            "Enter the server origin only, without a path (for example, https://techat.example.org)."
                .to_string(),
        );
    }

    if parsed.query().is_some() {
        return Err("Server URL must not include a query string.".to_string());
    }

    if parsed.fragment().is_some() {
        return Err("Server URL must not include a URL fragment (#...).".to_string());
    }

    if host.trim_end_matches('.') == "tauri.localhost" {
        return Err("This hostname is reserved for the desktop app.".to_string());
    }

    // The checks above read what the parser made of the address; this one
    // reads it as typed, since the parser folds away dot segments, control
    // characters and empty credentials, and takes a backslash for a slash.
    let typed = trimmed
        .split_once("://")
        .map(|(_, rest)| rest.strip_suffix('/').unwrap_or(rest))
        .unwrap_or_default();
    // The full stops the parser takes for a period.
    if typed.contains(['。', '．', '｡']) {
        return Err(
            "Use a period (.) between the parts of the server name (for example, https://techat.example.org)."
                .to_string(),
        );
    }
    if typed.is_empty()
        || typed.contains(['/', '\\', '@'])
        || trimmed.contains(char::is_control)
        || parsed.host().is_some_and(|h| disguised_host(typed, &h))
    {
        return Err(
            "Enter the server origin only, written out in full (for example, https://techat.example.org)."
                .to_string(),
        );
    }

    // url::Url normalizes scheme and ASCII host to lowercase and omits default ports via port().
    let canonical = match parsed.port() {
        Some(port) => format!("{scheme}://{host}:{port}"),
        None => format!("{scheme}://{host}"),
    };

    Ok(canonical)
}

/// Whether the parser read `host` out of another spelling of it. `typed` is
/// `host[:port]` as the person wrote it.
fn disguised_host(typed: &str, host: &Host<&str>) -> bool {
    let typed_host = typed.split(':').next().unwrap_or_default();
    match host {
        // The parser also takes 127.1, 0x7f000001 and 2130706433.
        Host::Ipv4(ip) => typed_host != ip.to_string(),
        // Only upper case may differ, except in an international label, which
        // the parser turns into its xn-- form.
        Host::Domain(name) if typed_host.is_ascii() => !typed_host.eq_ignore_ascii_case(name),
        Host::Domain(_) => typed_host.contains('%') || typed_host.chars().any(stands_for_ascii),
        Host::Ipv6(_) => false,
    }
}

/// Whether the parser takes `c` for plain ASCII characters or drops it: a
/// full-width letter, a ligature, a soft hyphen, another kind of full stop.
/// A letter of an international name makes its label an xn-- one instead.
fn stands_for_ascii(c: char) -> bool {
    !c.is_ascii()
        && Url::parse(&format!("https://a{c}a"))
            .is_ok_and(|url| url.host_str().is_some_and(|host| !host.starts_with("xn--")))
}

/// Extracts the canonical `scheme://host[:port]` origin from an http(s) URL.
pub fn canonical_http_origin(url: &Url) -> Option<String> {
    let scheme = url.scheme();
    if scheme != "http" && scheme != "https" {
        return None;
    }
    if !url.username().is_empty() || url.password().is_some() {
        return None;
    }
    let host = url.host_str()?;
    Some(match url.port() {
        Some(port) => format!("{scheme}://{host}:{port}"),
        None => format!("{scheme}://{host}"),
    })
}

/// Returns true if `url` is the app's own page, at the address Tauri serves it
/// on this system.
/// The empty page the window starts from counts as the app's own too.
pub fn is_bundled_ui_url(url: &Url) -> bool {
    if url.as_str() == "about:blank" {
        return true;
    }
    is_launcher_on(cfg!(windows), url)
}

/// Whether `url` is where Tauri serves the launcher on Windows, or on every
/// other system. That address never has a port or credentials.
fn is_launcher_on(windows: bool, url: &Url) -> bool {
    let launcher = if windows {
        ("http", "tauri.localhost")
    } else {
        ("tauri", "localhost")
    };
    (url.scheme(), url.host_str().unwrap_or_default()) == launcher
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
}

/// Whether `url` has the host name Tauri keeps for the launcher, on any system.
fn is_reserved_host(url: &Url) -> bool {
    url.host_str()
        .is_some_and(|host| host.trim_end_matches('.') == "tauri.localhost")
}

/// Whether `url` may open in the system browser: `http` or `https`, without a
/// user name or password, and not on the launcher's host name.
pub fn may_open_in_browser(url: &Url) -> bool {
    canonical_http_origin(url).is_some() && !is_reserved_host(url)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NavigationDecision {
    AllowInWebview,
    OpenExternal,
    Block,
}

/// Decides whether the main webview may navigate to `target`. Tauri calls
/// this for the top page and for every frame inside it, and does not say
/// which (wry 0.58 passes the address alone; on Windows, WebView2 asks only
/// for the top page), so the rule is the same for both:
///
/// - The launcher's address on this system is always allowed so the launcher/switcher works.
///   Any other address on its host name is blocked.
/// - `http`/`https` URLs without embedded credentials matching `allowed_app_origin`
///   stay inside the webview.
/// - Everything else is refused, and nothing is opened anywhere: a page (or
///   a frame in it) that sends itself to another site goes nowhere. Only a
///   new-window request, what a link with `target="_blank"` makes, may
///   open in the browser (`evaluate_new_window`).
pub fn evaluate_navigation(target: &Url, allowed_app_origin: Option<&str>) -> NavigationDecision {
    if is_bundled_ui_url(target) {
        return NavigationDecision::AllowInWebview;
    }
    match web_target(target, allowed_app_origin) {
        Some(true) => NavigationDecision::AllowInWebview,
        _ => NavigationDecision::Block,
    }
}

/// Decides what to do with a request for a new window, which is what a
/// `target="_blank"` link (every link in a message) makes. The app has one
/// window, so nothing opens a second one: a link to the server in use opens
/// in this window, any other `http` or `https` address without a user name
/// or password opens in the default browser (within `OutsideOpens`), and
/// everything else is blocked: `mailto:`, `tel:`, `file:` and every other
/// scheme. The launcher never opens from a page.
pub fn evaluate_new_window(target: &Url, allowed_app_origin: Option<&str>) -> NavigationDecision {
    if is_bundled_ui_url(target) {
        return NavigationDecision::Block;
    }
    match web_target(target, allowed_app_origin) {
        Some(true) => NavigationDecision::AllowInWebview,
        Some(false) => NavigationDecision::OpenExternal,
        None => NavigationDecision::Block,
    }
}

/// For an `http` or `https` address without a user name or password:
/// whether it is on the server in use. None for anything else, and for the
/// launcher's host name.
fn web_target(target: &Url, allowed_app_origin: Option<&str>) -> Option<bool> {
    if is_reserved_host(target) {
        return None;
    }
    let origin = canonical_http_origin(target)?;
    Some(allowed_app_origin == Some(origin.as_str()))
}

/// The least time between two outside opens from one server.
pub const OUTSIDE_GAP: Duration = Duration::from_secs(2);
/// The most outside opens from one server in any minute.
pub const OUTSIDE_PER_MINUTE: usize = 5;

/// Why an outside open was dropped.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OutsideRefusal {
    /// The app's window was not the one in front.
    NotInFront,
    /// Another opened less than `OUTSIDE_GAP` ago.
    TooSoon,
    /// `OUTSIDE_PER_MINUTE` opened in the last minute.
    TooMany,
}

impl OutsideRefusal {
    pub fn reason(self) -> &'static str {
        match self {
            OutsideRefusal::NotInFront => "the techat window was not in front",
            OutsideRefusal::TooSoon => "another opened less than 2 seconds before",
            OutsideRefusal::TooMany => "5 opened in the last minute",
        }
    }
}

/// The limit on opening outside addresses in the browser. Opening one is
/// for a person's click on a link, but no platform tells the app whether a
/// person clicked (wry 0.58 passes no navigation type or user gesture), so
/// it is bounded instead: only while the window is in front, at most one in
/// `OUTSIDE_GAP` and `OUTSIDE_PER_MINUTE` in a minute for each server. The
/// rest are dropped.
#[derive(Default)]
pub struct OutsideOpens {
    opened: HashMap<String, VecDeque<Instant>>,
    noted: HashMap<String, Instant>,
}

impl OutsideOpens {
    /// Takes one outside open from `server`'s page at `now`, or says why not.
    /// A refusal uses up nothing.
    pub fn admit(
        &mut self,
        server: &str,
        focused: bool,
        now: Instant,
    ) -> Result<(), OutsideRefusal> {
        if !focused {
            return Err(OutsideRefusal::NotInFront);
        }
        let times = self.opened.entry(server.to_string()).or_default();
        while times
            .front()
            .is_some_and(|t| now.duration_since(*t) >= Duration::from_secs(60))
        {
            times.pop_front();
        }
        if times
            .back()
            .is_some_and(|t| now.duration_since(*t) < OUTSIDE_GAP)
        {
            return Err(OutsideRefusal::TooSoon);
        }
        if times.len() >= OUTSIDE_PER_MINUTE {
            return Err(OutsideRefusal::TooMany);
        }
        times.push_back(now);
        Ok(())
    }

    /// Whether a refusal from `server` at `now` gets a line in the app's log:
    /// one a minute for each server, so a page cannot fill the disk.
    pub fn note_refusal(&mut self, server: &str, now: Instant) -> bool {
        match self.noted.get(server) {
            Some(at) if now.duration_since(*at) < Duration::from_secs(60) => false,
            _ => {
                self.noted.insert(server.to_string(), now);
                true
            }
        }
    }
}

/// A download (an attachment's Download link) is saved only when it comes
/// from the server in use.
pub fn download_allowed(source: &Url, allowed_app_origin: Option<&str>) -> bool {
    match (canonical_http_origin(source), allowed_app_origin) {
        (Some(origin), Some(allowed)) => origin == allowed,
        _ => false,
    }
}

fn generate_profile_id() -> String {
    let mut bytes = [0u8; 8];
    rand::thread_rng().fill_bytes(&mut bytes);
    let mut hex = String::with_capacity(16);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{b:02x}");
    }
    format!("remote-{hex}")
}

fn normalize_profile_name(raw_name: &str, canonical_origin: &str) -> String {
    let trimmed = raw_name.trim();
    if !trimmed.is_empty() {
        return trimmed.to_string();
    }
    Url::parse(canonical_origin)
        .ok()
        .and_then(|u| {
            u.host_str().map(|host| match u.port() {
                Some(port) => format!("{host}:{port}"),
                None => host.to_string(),
            })
        })
        .unwrap_or_else(|| canonical_origin.to_string())
}

impl ProfileStore {
    pub fn load(path: &Path) -> Self {
        let Ok(raw) = fs::read(path) else {
            return Self::default();
        };
        let Ok(mut store) = serde_json::from_slice::<Self>(&raw) else {
            // Kept beside it: the next save would write over the saved servers.
            let _ = fs::copy(path, path.with_extension("json.bad"));
            return Self::default();
        };

        // Sanitize loaded remote profiles: drop reserved, empty or repeated
        // IDs, and set aside the servers whose address is not accepted.
        let mut seen_ids = std::collections::HashSet::new();
        let mut seen_urls = std::collections::HashSet::new();
        let mut valid_remotes = Vec::new();
        let mut rejected = Vec::new();
        let rejected_before = std::mem::take(&mut store.rejected_profiles);

        for rec in store.remote_profiles.drain(..).chain(rejected_before) {
            let id = rec.id.trim().to_string();
            if id.is_empty() || id == LOCAL_PROFILE_ID || !seen_ids.insert(id.clone()) {
                continue;
            }
            let Ok(canonical_url) = validate_and_normalize_origin(&rec.url) else {
                let name = normalize_profile_name(&rec.name, &rec.url);
                rejected.push(RemoteProfileRecord { id, name, ..rec });
                continue;
            };
            if !seen_urls.insert(canonical_url.clone()) {
                continue;
            }
            let name = normalize_profile_name(&rec.name, &canonical_url);
            valid_remotes.push(RemoteProfileRecord {
                id,
                name,
                url: canonical_url,
            });
        }
        store.remote_profiles = valid_remotes;
        store.choice_pending |= rejected.iter().any(|p| p.id == store.active_profile_id);
        store.rejected_profiles = rejected;
        store.version = STORE_VERSION;

        // Guarantee active_profile_id refers to an existing profile, else fall back to Local.
        if store.active_profile_id != LOCAL_PROFILE_ID
            && !store
                .remote_profiles
                .iter()
                .any(|p| p.id == store.active_profile_id)
        {
            store.active_profile_id = LOCAL_PROFILE_ID.to_string();
        }

        store
    }

    pub fn save(&self, path: &Path) -> Result<(), String> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .map_err(|e| format!("failed creating config directory: {e}"))?;
        }
        let json = serde_json::to_string_pretty(self)
            .map_err(|e| format!("failed serializing server profiles: {e}"))?;
        // A new file under a name of its own, readable by its owner only from
        // the start, so nothing already in the folder is written through.
        let tmp_path = path.with_extension(generate_profile_id());
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options
            .open(&tmp_path)
            .map_err(|e| format!("failed creating the server profiles file: {e}"))?;
        let written = file
            .write_all(json.as_bytes())
            .map_err(|e| format!("failed writing server profiles: {e}"));
        drop(file);
        let saved = written.and_then(|()| {
            fs::rename(&tmp_path, path).map_err(|e| format!("failed saving server profiles: {e}"))
        });
        if saved.is_err() {
            let _ = fs::remove_file(&tmp_path);
        }
        saved
    }

    pub fn all_profiles(&self) -> Vec<ServerProfile> {
        let mut list = vec![ServerProfile::local()];
        list.extend(self.remote_profiles.iter().map(ServerProfile::from));
        list
    }

    pub fn find_profile(&self, id: &str) -> Option<ServerProfile> {
        if id == LOCAL_PROFILE_ID {
            return Some(ServerProfile::local());
        }
        self.remote_profiles
            .iter()
            .find(|p| p.id == id)
            .map(ServerProfile::from)
    }

    pub fn active_profile(&self) -> ServerProfile {
        self.find_profile(&self.active_profile_id)
            .unwrap_or_else(ServerProfile::local)
    }

    /// The server to open without being asked, as when the app starts, or
    /// `None` while its owner has still to choose one.
    pub fn startup_profile(&self) -> Option<ServerProfile> {
        (!self.choice_pending).then(|| self.active_profile())
    }

    pub fn select_profile(&mut self, id: &str) -> Result<ServerProfile, String> {
        let profile = self
            .find_profile(id)
            .ok_or_else(|| format!("Server profile '{id}' was not found."))?;
        self.active_profile_id = profile.id.clone();
        self.choice_pending = false;
        Ok(profile)
    }

    pub fn add_remote(&mut self, name: &str, raw_url: &str) -> Result<ServerProfile, String> {
        let canonical_url = validate_and_normalize_origin(raw_url)?;
        if self.remote_profiles.iter().any(|p| p.url == canonical_url) {
            return Err(format!("A profile for {canonical_url} already exists."));
        }
        let clean_name = normalize_profile_name(name, &canonical_url);
        let rec = RemoteProfileRecord {
            id: generate_profile_id(),
            name: clean_name,
            url: canonical_url,
        };
        let profile = ServerProfile::from(&rec);
        self.remote_profiles.push(rec);
        Ok(profile)
    }

    pub fn update_remote(
        &mut self,
        id: &str,
        name: &str,
        raw_url: &str,
    ) -> Result<ServerProfile, String> {
        if id == LOCAL_PROFILE_ID {
            return Err("The built-in local workspace cannot be edited.".to_string());
        }
        let canonical_url = validate_and_normalize_origin(raw_url)?;
        if self
            .remote_profiles
            .iter()
            .any(|p| p.id != id && p.url == canonical_url)
        {
            return Err(format!("Another profile already uses {canonical_url}."));
        }
        // With an accepted address it is an ordinary server again.
        if let Some(i) = self.rejected_profiles.iter().position(|p| p.id == id) {
            self.remote_profiles.push(self.rejected_profiles.remove(i));
        }
        let rec = self
            .remote_profiles
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or_else(|| format!("Server profile '{id}' was not found."))?;
        rec.name = normalize_profile_name(name, &canonical_url);
        rec.url = canonical_url;
        Ok(ServerProfile::from(&*rec))
    }

    /// Makes `change` and saves the list to `path`. When either fails nothing
    /// has changed, so the caller can report it and try again.
    pub fn change_and_save<T>(
        &mut self,
        path: &Path,
        change: impl FnOnce(&mut Self) -> Result<T, String>,
    ) -> Result<T, String> {
        let mut next = self.clone();
        let result = change(&mut next)?;
        next.save(path)?;
        *self = next;
        Ok(result)
    }

    /// Removes a remote profile. Returns `Ok(true)` if the removed profile was active
    /// (in which case `active_profile_id` falls back to `local`).
    pub fn remove_remote(&mut self, id: &str) -> Result<bool, String> {
        if id == LOCAL_PROFILE_ID {
            return Err("The built-in local workspace cannot be removed.".to_string());
        }
        let count = |s: &Self| s.remote_profiles.len() + s.rejected_profiles.len();
        let before = count(self);
        self.remote_profiles.retain(|p| p.id != id);
        self.rejected_profiles.retain(|p| p.id != id);
        if count(self) == before {
            return Err(format!("Server profile '{id}' was not found."));
        }
        let was_active = self.active_profile_id == id;
        if was_active {
            self.active_profile_id = LOCAL_PROFILE_ID.to_string();
        }
        Ok(was_active)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SwitchPlan {
    /// Reuse the already-running local techat server on `port`.
    ReuseLocal { port: u16, origin: String },
    /// Start the bundled local techat server on loopback.
    StartLocal,
    /// Stop the local techat server (if running) and connect to the remote origin.
    ConnectRemote {
        origin: String,
        profile_name: String,
    },
}

/// Plans the switch to `target`. A local server that does not answer its
/// health check is forgotten first, so its port is never reused.
pub fn forget_unhealthy_and_plan(
    local_port: &mut Option<u16>,
    local_is_healthy: bool,
    target: &ServerProfile,
) -> Result<SwitchPlan, String> {
    if !local_is_healthy {
        *local_port = None;
    }
    plan_switch(*local_port, target)
}

/// Computes the lifecycle transition for activating `target`. `local_port`
/// is the local server's port, only when that server answers its health check.
fn plan_switch(local_port: Option<u16>, target: &ServerProfile) -> Result<SwitchPlan, String> {
    match target.mode {
        ServerMode::Local => Ok(match local_port {
            Some(port) => SwitchPlan::ReuseLocal {
                port,
                origin: format!("http://127.0.0.1:{port}"),
            },
            None => SwitchPlan::StartLocal,
        }),
        ServerMode::Remote => {
            let raw = target
                .url
                .as_deref()
                .ok_or_else(|| "Remote profile is missing a server URL.".to_string())?;
            let origin = validate_and_normalize_origin(raw)?;
            Ok(SwitchPlan::ConnectRemote {
                origin,
                profile_name: target.name.clone(),
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_config_path(label: &str) -> std::path::PathBuf {
        crate::test_dirs::temp_path(label).join("server-profiles.json")
    }

    #[test]
    fn default_store_selects_local_workspace() {
        let path = temp_config_path("missing");
        let store = ProfileStore::load(&path);
        assert_eq!(store.active_profile_id, LOCAL_PROFILE_ID);
        let active = store.active_profile();
        assert_eq!(active.id, LOCAL_PROFILE_ID);
        assert_eq!(active.name, LOCAL_PROFILE_NAME);
        assert_eq!(active.mode, ServerMode::Local);
        assert_eq!(active.url, None);
        assert_eq!(store.all_profiles().len(), 1);
    }

    #[test]
    fn validates_and_normalizes_origins() {
        assert_eq!(
            validate_and_normalize_origin("https://techat.example.org").unwrap(),
            "https://techat.example.org"
        );
        assert_eq!(
            validate_and_normalize_origin("  HTTPS://Techat.Example.ORG/  ").unwrap(),
            "https://techat.example.org"
        );
        assert_eq!(
            validate_and_normalize_origin("https://techat.example.org:443/").unwrap(),
            "https://techat.example.org"
        );
        assert_eq!(
            validate_and_normalize_origin("https://techat.example.org:8443/").unwrap(),
            "https://techat.example.org:8443"
        );
        assert_eq!(
            validate_and_normalize_origin("http://localhost:3000/").unwrap(),
            "http://localhost:3000"
        );
        assert_eq!(
            validate_and_normalize_origin("http://127.0.0.1:3000").unwrap(),
            "http://127.0.0.1:3000"
        );
        assert_eq!(
            validate_and_normalize_origin("http://localhost:80").unwrap(),
            "http://localhost"
        );
    }

    /// Other spellings of 127.0.0.1 and of techat.example.org.
    const DISGUISED_HOSTS: [&str; 19] = [
        "https://127.1",
        "https://127.0.1:8443",
        "https://0x7f000001",
        "https://0x7f.0.0.1",
        "https://0177.0.0.1",
        "https://2130706433",
        "https://127.0.0.1.",
        "https://%31%32%37.0.0.1",
        "https://１２７.0.0.1",
        "https://%74echat.example.org",
        "https://techat%2Eexample.org",
        "https://ｔechat.example.org",
        "https://te\u{ad}chat.example.org",
        // Beside, or inside, a genuine international name.
        "https://ｔechat.bücher.example",
        "https://te\u{ad}chat.bücher.example",
        "https://bücher.ｔechat.example",
        "https://techat。bücher.example",
        "https://bü\u{ad}cher.example",
        "https://büｃher.example",
    ];

    #[test]
    fn rejects_disguised_and_reserved_origins() {
        let bad = [
            // The app's own page.
            "https://tauri.localhost",
            "http://tauri.localhost",
            "https://TAURI.localhost./",
            "https://tauri.localhost:8443",
            // Spellings the URL parser tidies into a bare origin.
            "https://techat.example.org/admin/..",
            "https://techat.example.org/.",
            "https:/techat.example.org",
            "https:techat.example.org",
            "https:///techat.example.org",
            "https:\\\\techat.example.org",
            "https://techat.example.org\\",
            "https://@techat.example.org",
            "https://techat\n.example.org",
            "https://techat.\texample.org",
            // Other ways to write 127.0.0.1.
            "http://127.1:3000",
            "http://0x7f000001:3000",
            "http://2130706433:3000",
        ];
        for input in bad {
            assert!(
                validate_and_normalize_origin(input).is_err(),
                "expected {input:?} to be rejected"
            );
        }
    }

    #[test]
    fn a_disguised_host_is_never_added_saved_over_another_or_loaded() {
        let mut store = ProfileStore::default();
        let good = store
            .add_remote("Good", "https://team.example.org")
            .unwrap();
        let bucher = store
            .add_remote("International", "https://team.bücher.example")
            .unwrap();
        for input in DISGUISED_HOSTS {
            assert!(store.add_remote("Bad", input).is_err(), "added {input}");
            assert!(
                store.update_remote(&good.id, "Good", input).is_err(),
                "edited to {input}"
            );
        }
        let kept = store.remote_profiles.clone();
        assert_eq!(kept.len(), 2);
        assert_eq!(kept[0].url, "https://team.example.org");
        assert_eq!(kept[1].id, bucher.id);
        assert_eq!(kept[1].url, "https://team.xn--bcher-kva.example");

        // The same addresses in a hand-edited file.
        for (i, input) in DISGUISED_HOSTS.iter().enumerate() {
            store.remote_profiles.push(RemoteProfileRecord {
                id: format!("remote-bad-{i}"),
                name: "Bad".to_string(),
                url: input.to_string(),
            });
        }
        store.active_profile_id = "remote-bad-0".to_string();
        let path = temp_config_path("disguised");
        store.save(&path).unwrap();
        let loaded = ProfileStore::load(&path);
        assert_eq!(loaded.remote_profiles, kept);
        assert_eq!(loaded.rejected_profiles.len(), DISGUISED_HOSTS.len());
        assert_eq!(loaded.active_profile_id, LOCAL_PROFILE_ID);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn ordinary_hosts_are_accepted_over_https() {
        for (input, origin) in [
            ("https://Techat.Example.ORG", "https://techat.example.org"),
            ("https://techat.example.org.", "https://techat.example.org."),
            ("https://127.0.0.1:8443", "https://127.0.0.1:8443"),
            ("https://192.168.1.50", "https://192.168.1.50"),
            ("https://bücher.example", "https://xn--bcher-kva.example"),
            (
                "https://BÜCHER.example:8443",
                "https://xn--bcher-kva.example:8443",
            ),
            (
                "https://Techat.Bücher.example",
                "https://techat.xn--bcher-kva.example",
            ),
            // The same name typed as u and a combining mark.
            (
                "https://bu\u{308}cher.example",
                "https://xn--bcher-kva.example",
            ),
            ("https://例え.テスト", "https://xn--r8jz45g.xn--zckzah"),
            (
                "https://xn--bcher-kva.example",
                "https://xn--bcher-kva.example",
            ),
            ("https://[::1]", "https://[::1]"),
            ("https://[2001:DB8::1]:8443/", "https://[2001:db8::1]:8443"),
        ] {
            assert_eq!(
                validate_and_normalize_origin(input).as_deref(),
                Ok(origin),
                "{input}"
            );
        }
    }

    #[test]
    fn another_full_stop_between_labels_gets_a_hint() {
        for input in ["https://例え。jp", "https://例え．jp", "https://例え｡jp"] {
            let error = validate_and_normalize_origin(input).unwrap_err();
            assert!(error.contains("Use a period (.)"), "{input}: {error}");
        }
        assert_eq!(
            validate_and_normalize_origin("https://例え.jp").as_deref(),
            Ok("https://xn--r8jz45g.jp")
        );
        // Any other refusal keeps the general message.
        let error = validate_and_normalize_origin("https://127.1").unwrap_err();
        assert!(!error.contains("period"), "{error}");
    }

    #[test]
    fn a_change_that_cannot_be_saved_is_not_made() {
        let path = temp_config_path("failed-change");
        // A folder where the file goes makes the save fail.
        fs::create_dir_all(path.join("keep")).unwrap();
        let mut store = ProfileStore::default();
        let id = store
            .add_remote("Team", "https://techat.example.org")
            .unwrap()
            .id;
        store.select_profile(&id).unwrap();
        let before = store.clone();

        type Change = fn(&mut ProfileStore, &str) -> Result<(), String>;
        let changes: [Change; 3] = [
            |s, _| s.add_remote("New", "https://new.example.org").map(drop),
            |s, id| {
                s.update_remote(id, "Renamed", "https://new.example.org")
                    .map(drop)
            },
            |s, id| s.remove_remote(id).map(drop),
        ];
        for change in changes {
            assert!(store.change_and_save(&path, |s| change(s, &id)).is_err());
            assert_eq!(store, before);
        }

        // Once the list can be saved, the same change goes through.
        fs::remove_dir_all(&path).unwrap();
        assert_eq!(
            store.change_and_save(&path, |s| s.remove_remote(&id)),
            Ok(true)
        );
        assert!(ProfileStore::load(&path).find_profile(&id).is_none());
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn a_list_saved_by_v1_5_0_loads_and_saves_unchanged() {
        // As v1.5.0 writes it: its field order, spacing and address spelling.
        let saved = r#"{
  "version": 1,
  "active_profile_id": "remote-0000000000000002",
  "remote_profiles": [
    {
      "id": "remote-0000000000000001",
      "name": "Team",
      "url": "https://techat.example.org"
    },
    {
      "id": "remote-0000000000000002",
      "name": "Port",
      "url": "https://techat.example.org:8443"
    },
    {
      "id": "remote-0000000000000003",
      "name": "Dot",
      "url": "https://techat.example.org."
    },
    {
      "id": "remote-0000000000000004",
      "name": "International",
      "url": "https://xn--bcher-kva.example"
    },
    {
      "id": "remote-0000000000000005",
      "name": "IPv4",
      "url": "https://192.168.1.50"
    },
    {
      "id": "remote-0000000000000006",
      "name": "IPv6",
      "url": "https://[2001:db8::1]:8443"
    },
    {
      "id": "remote-0000000000000007",
      "name": "Dev",
      "url": "http://localhost:3000"
    },
    {
      "id": "remote-0000000000000008",
      "name": "Dev by number",
      "url": "http://127.0.0.1"
    }
  ]
}"#;
        let path = temp_config_path("v1.5.0");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, saved).unwrap();
        let store = ProfileStore::load(&path);
        assert_eq!(store.remote_profiles.len(), 8);
        assert_eq!(
            store.startup_profile().unwrap().id,
            "remote-0000000000000002"
        );
        store.save(&path).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), saved);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn a_failed_save_leaves_no_file_behind() {
        let path = temp_config_path("failed-save");
        // A folder where the file goes makes the save fail.
        fs::create_dir_all(path.join("keep")).unwrap();
        assert!(ProfileStore::default().save(&path).is_err());
        let left: Vec<_> = fs::read_dir(path.parent().unwrap())
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(left, ["server-profiles.json"]);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn rejects_invalid_or_unsafe_urls() {
        let bad = [
            "",
            "   ",
            "techat.example.org",
            "http://techat.example.org",
            "http://192.168.1.50:3000",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,<script>alert(1)</script>",
            "ftp://techat.example.org",
            "tauri://localhost",
            "https://user:pass@techat.example.org",
            "https://user@techat.example.org",
            "https://techat.example.org/projects",
            "https://techat.example.org/projects/1",
            "https://techat.example.org/?next=/admin",
            "https://techat.example.org/#section",
            "http://localhost:3000/projects",
            "http://127.0.0.1:3000?a=1",
        ];
        for input in bad {
            assert!(
                validate_and_normalize_origin(input).is_err(),
                "expected '{input}' to be rejected"
            );
        }
    }

    /// A list saved by a version that accepted `https://127.1`, in use.
    fn store_with_a_refused_server(path: &Path) -> ProfileStore {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(
            path,
            r#"{"version": 1, "active_profile_id": "remote-old", "remote_profiles": [
                {"id": "remote-ok", "name": "Good", "url": "https://chat.example.org"},
                {"id": "remote-old", "name": "Team chat", "url": "https://127.1"}
            ]}"#,
        )
        .unwrap();
        ProfileStore::load(path)
    }

    #[test]
    fn a_saved_server_with_a_refused_address_stays_listed() {
        let path = temp_config_path("refused-kept");
        let mut store = store_with_a_refused_server(&path);

        // Choosing another server, saving and loading again does not lose it.
        store.select_profile("remote-ok").unwrap();
        store.save(&path).unwrap();
        let mut store = ProfileStore::load(&path);
        assert_eq!(store.rejected_profiles.len(), 1);
        assert_eq!(store.rejected_profiles[0].name, "Team chat");
        assert_eq!(store.rejected_profiles[0].url, "https://127.1");

        // Its owner can remove it, or edit it into an ordinary server.
        let mut removed = store.clone();
        assert_eq!(removed.remove_remote("remote-old"), Ok(false));
        assert!(removed.rejected_profiles.is_empty());
        store
            .update_remote("remote-old", "Team chat", "https://techat.example.org")
            .unwrap();
        assert!(store.rejected_profiles.is_empty());
        assert!(store.select_profile("remote-old").is_ok());
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn a_saved_server_with_a_refused_address_cannot_be_opened() {
        let path = temp_config_path("refused-closed");
        let mut store = store_with_a_refused_server(&path);

        // It was in use: the app shows the list instead of opening anything.
        assert_eq!(store.startup_profile(), None);
        assert!(store.select_profile("remote-old").is_err());
        assert!(store.all_profiles().iter().all(|p| p.id != "remote-old"));

        // Editing it to another refused address changes nothing.
        assert!(store
            .update_remote("remote-old", "Team chat", "https://tauri.localhost")
            .is_err());
        assert!(store.select_profile("remote-old").is_err());
        assert_eq!(store.rejected_profiles[0].url, "https://127.1");

        store.select_profile("remote-ok").unwrap();
        assert_eq!(store.startup_profile().unwrap().id, "remote-ok");
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn only_choosing_a_server_ends_the_wait_for_a_choice() {
        type Change = fn(&mut ProfileStore);
        let changes: [(&str, Change); 5] = [
            ("nothing", |_| {}),
            ("add", |s| {
                s.add_remote("New", "https://new.example.org").unwrap();
            }),
            ("edit another", |s| {
                s.update_remote("remote-ok", "Renamed", "https://chat.example.org")
                    .unwrap();
            }),
            ("correct it", |s| {
                s.update_remote("remote-old", "Team chat", "https://techat.example.org")
                    .unwrap();
            }),
            ("remove it", |s| {
                s.remove_remote("remote-old").unwrap();
            }),
        ];
        for (what, change) in changes {
            let path = temp_config_path("pending");
            let mut store = store_with_a_refused_server(&path);
            change(&mut store);
            store.save(&path).unwrap();
            for restart in 1..=2 {
                store = ProfileStore::load(&path);
                assert_eq!(store.startup_profile(), None, "{what}, restart {restart}");
                store.save(&path).unwrap();
            }

            // The local workspace is a choice like any other.
            store.select_profile(LOCAL_PROFILE_ID).unwrap();
            store.save(&path).unwrap();
            let store = ProfileStore::load(&path);
            assert_eq!(store.startup_profile(), Some(ServerProfile::local()));
            let _ = fs::remove_dir_all(path.parent().unwrap());
        }
    }

    // Two elements with one id share the first one's handlers, and the
    // second does nothing: Download on the error page was such a button.
    #[test]
    fn every_id_in_the_launcher_page_is_used_once() {
        let page = include_str!("../../ui/index.html");
        let mut seen = std::collections::HashSet::new();
        for rest in page.split(" id=\"").skip(1) {
            let id = rest.split('"').next().unwrap();
            assert!(seen.insert(id), "two elements have the id {id}");
        }
        assert!(seen.contains("btn-download"));
    }

    // The form's own error line is hidden with the form, which is usually
    // closed when someone presses Remove.
    #[test]
    fn a_failed_remove_is_shown_beside_the_server_list() {
        let page = include_str!("../../ui/index.html");
        let (_, list) = page.split_once("<ul id=\"profiles\"").unwrap();
        let (beside_list, _) = list.split_once("<form id=\"remote-form\"").unwrap();
        assert!(
            beside_list.contains("id=\"list-error\" class=\"form-error hidden\" role=\"alert\"")
        );

        let (_, remove) = page.split_once("async function remove(id) {").unwrap();
        let (_, failed) = remove.split_once("} catch (err) {").unwrap();
        let (failed, _) = failed.split_once('}').unwrap();
        assert!(failed.contains("showMessage(listError, err);"), "{failed}");
    }

    #[cfg(unix)]
    #[test]
    fn saving_never_writes_through_a_link_left_in_its_folder() {
        let path = temp_config_path("link");
        let dir = path.parent().unwrap();
        fs::create_dir_all(dir).unwrap();
        let other = dir.join("other");
        fs::write(&other, "untouched").unwrap();
        std::os::unix::fs::symlink(&other, path.with_extension("json.tmp")).unwrap();

        ProfileStore::default().save(&path).unwrap();

        assert_eq!(fs::read_to_string(&other).unwrap(), "untouched");
        assert!(fs::symlink_metadata(&path).unwrap().is_file());
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn persistence_round_trip_and_crud() {
        let path = temp_config_path("crud");
        let mut store = ProfileStore::default();

        let added = store
            .add_remote("Team chat", "https://techat.example.org/")
            .unwrap();
        assert_eq!(added.name, "Team chat");
        assert_eq!(added.url.as_deref(), Some("https://techat.example.org"));
        assert_eq!(added.mode, ServerMode::Remote);

        // Duplicate origin is rejected.
        assert!(store
            .add_remote("Duplicate", "https://TECHAT.EXAMPLE.ORG")
            .is_err());

        // Blank name falls back to hostname.
        let dev = store.add_remote("   ", "http://localhost:3000").unwrap();
        assert_eq!(dev.name, "localhost:3000");

        // Select remote profile and save.
        store.select_profile(&added.id).unwrap();
        store.save(&path).unwrap();

        // Reload from disk.
        let mut reloaded = ProfileStore::load(&path);
        assert_eq!(reloaded.active_profile_id, added.id);
        assert_eq!(reloaded.all_profiles().len(), 3);
        assert_eq!(
            reloaded.active_profile().url.as_deref(),
            Some("https://techat.example.org")
        );

        // Edit remote profile.
        let updated = reloaded
            .update_remote(
                &added.id,
                "Team chat (prod)",
                "https://techat.example.org:8443",
            )
            .unwrap();
        assert_eq!(updated.name, "Team chat (prod)");
        assert_eq!(
            updated.url.as_deref(),
            Some("https://techat.example.org:8443")
        );

        // Built-in local profile cannot be edited or removed.
        assert!(reloaded
            .update_remote(LOCAL_PROFILE_ID, "Renamed", "https://example.com")
            .is_err());
        assert!(reloaded.remove_remote(LOCAL_PROFILE_ID).is_err());

        // Removing the active remote profile falls back to Local Workspace.
        let was_active = reloaded.remove_remote(&added.id).unwrap();
        assert!(was_active);
        assert_eq!(reloaded.active_profile_id, LOCAL_PROFILE_ID);
        assert_eq!(reloaded.active_profile().mode, ServerMode::Local);

        // Cleanup temp dir.
        if let Some(parent) = path.parent() {
            let _ = fs::remove_dir_all(parent);
        }
    }

    #[test]
    fn an_unreadable_list_is_kept_beside_the_new_one() {
        let path = temp_config_path("unreadable");
        let kept = path.with_extension("json.bad");
        let mut store = ProfileStore::default();
        store
            .add_remote("Team", "https://team.example.org")
            .unwrap();
        store.save(&path).unwrap();
        let list = fs::read_to_string(&path).unwrap();

        // A list the app can read stays as it is, with no copy.
        assert_eq!(ProfileStore::load(&path).remote_profiles.len(), 1);
        assert_eq!(fs::read_to_string(&path).unwrap(), list);
        assert!(!kept.exists());

        // Cut short, not text, not JSON, or a value of the wrong kind: the app
        // starts with no saved servers. The copy is of the last list it could
        // not read, byte for byte.
        let half = &list.as_bytes()[..list.len() / 2];
        let mut damaged = list.clone().into_bytes();
        damaged[list.find("Team").unwrap()] = 0xff; // no longer UTF-8
        let wrong_kind = br#"{"remote_profiles": "none"}"#;
        for unreadable in [half, &damaged, b"", b"not a list", wrong_kind] {
            fs::write(&path, unreadable).unwrap();
            let mut started = ProfileStore::load(&path);
            assert!(started.remote_profiles.is_empty(), "{unreadable:?}");
            assert_eq!(started.active_profile_id, LOCAL_PROFILE_ID);
            assert_eq!(fs::read(&path).unwrap(), unreadable);
            assert_eq!(fs::read(&kept).unwrap(), unreadable);

            // The next save writes a new list and leaves the copy alone.
            started
                .add_remote("New", "https://new.example.org")
                .unwrap();
            started.save(&path).unwrap();
            assert_eq!(ProfileStore::load(&path).remote_profiles.len(), 1);
            assert_eq!(fs::read(&kept).unwrap(), unreadable);
        }

        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn corrupt_or_invalid_persisted_file_falls_back_safely() {
        let path = temp_config_path("corrupt");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, "{ not valid json").unwrap();
        let store = ProfileStore::load(&path);
        assert_eq!(store.active_profile_id, LOCAL_PROFILE_ID);
        assert!(store.remote_profiles.is_empty());

        // Valid JSON with an unsafe URL and dangling active_profile_id.
        fs::write(
            &path,
            r#"{
                "version": 1,
                "active_profile_id": "remote-bad",
                "remote_profiles": [
                    {"id": "remote-bad", "name": "Bad", "url": "javascript:alert(1)"},
                    {"id": "remote-good", "name": "Good", "url": "https://techat.example.org/"}
                ]
            }"#,
        )
        .unwrap();
        let sanitized = ProfileStore::load(&path);
        assert_eq!(sanitized.active_profile_id, LOCAL_PROFILE_ID);
        assert_eq!(sanitized.remote_profiles.len(), 1);
        assert_eq!(
            sanitized.remote_profiles[0].url,
            "https://techat.example.org"
        );

        if let Some(parent) = path.parent() {
            let _ = fs::remove_dir_all(parent);
        }
    }

    /// The app's own page, as Tauri serves it on this system.
    const LAUNCHER_PAGE: &str = if cfg!(windows) {
        "http://tauri.localhost/index.html?view=switcher"
    } else {
        "tauri://localhost/index.html?view=switcher"
    };

    #[test]
    fn the_launcher_has_one_address_on_each_system() {
        for (input, on_windows, elsewhere) in [
            ("tauri://localhost/index.html", false, true),
            ("http://tauri.localhost/index.html", true, false),
            ("https://tauri.localhost/index.html", false, false),
            ("http://tauri.localhost:8080/index.html", false, false),
            ("https://tauri.localhost:8443/", false, false),
            ("http://tauri.localhost./", false, false),
            ("http://user@tauri.localhost/", false, false),
            ("http://user:pw@tauri.localhost/", false, false),
            ("tauri://localhost:1/", false, false),
            ("tauri://user@localhost/", false, false),
            ("tauri://tauri.localhost/", false, false),
            ("http://localhost/", false, false),
        ] {
            let url = Url::parse(input).unwrap();
            assert_eq!(is_launcher_on(true, &url), on_windows, "{input}");
            assert_eq!(is_launcher_on(false, &url), elsewhere, "{input}");
        }
        assert!(is_bundled_ui_url(&Url::parse(LAUNCHER_PAGE).unwrap()));
    }

    #[test]
    fn any_other_address_like_the_launchers_opens_nowhere() {
        let other_system = if cfg!(windows) {
            "tauri://localhost/x"
        } else {
            "http://tauri.localhost/x"
        };
        for input in [
            other_system,
            "https://tauri.localhost/x",
            "http://tauri.localhost:8080/",
            "https://TAURI.localhost./",
        ] {
            let url = Url::parse(input).unwrap();
            let own_origin = canonical_http_origin(&url);
            for active in [None, Some("https://app.example.org"), own_origin.as_deref()] {
                assert_eq!(
                    evaluate_navigation(&url, active),
                    NavigationDecision::Block,
                    "{input}"
                );
                assert_eq!(
                    evaluate_new_window(&url, active),
                    NavigationDecision::Block,
                    "{input}"
                );
            }
            assert!(!may_open_in_browser(&url), "{input}");
        }
        for (input, opens) in [
            ("https://example.org/a?b=1", true),
            ("http://127.0.0.1:4000/", true),
            ("https://user@example.org/", false),
            ("mailto:sam@example.org", false),
            ("file:///etc/passwd", false),
        ] {
            let url = Url::parse(input).unwrap();
            assert_eq!(may_open_in_browser(&url), opens, "{input}");
        }
    }

    #[test]
    fn a_navigation_of_any_frame_stays_on_the_server_and_never_opens_outside() {
        let allowed = Some("https://techat.example.org");

        assert_eq!(
            evaluate_navigation(&Url::parse(LAUNCHER_PAGE).unwrap(), allowed),
            NavigationDecision::AllowInWebview
        );
        assert_eq!(
            evaluate_navigation(
                &Url::parse("https://techat.example.org/projects/42").unwrap(),
                allowed
            ),
            NavigationDecision::AllowInWebview
        );
        assert_eq!(
            evaluate_navigation(
                &Url::parse("https://github.com/Lipford-Dutch/techat").unwrap(),
                allowed
            ),
            NavigationDecision::Block
        );
        assert_eq!(
            evaluate_navigation(&Url::parse("http://techat.example.org/").unwrap(), allowed),
            NavigationDecision::Block
        );
        assert_eq!(
            evaluate_navigation(&Url::parse("javascript:alert(1)").unwrap(), allowed),
            NavigationDecision::Block
        );
        assert_eq!(
            evaluate_navigation(&Url::parse("file:///etc/passwd").unwrap(), allowed),
            NavigationDecision::Block
        );
        assert_eq!(
            evaluate_navigation(
                &Url::parse("https://user:pass@techat.example.org/").unwrap(),
                allowed
            ),
            NavigationDecision::Block
        );
    }

    #[test]
    fn new_window_requests_follow_the_navigation_rules() {
        let allowed = Some("http://127.0.0.1:4000");
        let check = |raw: &str| evaluate_new_window(&Url::parse(raw).unwrap(), allowed);

        // A link in a message to another site opens in the browser.
        assert_eq!(
            check("https://github.com/Lipford-Dutch/techat"),
            NavigationDecision::OpenExternal
        );
        assert_eq!(
            check("http://example.com/x"),
            NavigationDecision::OpenExternal
        );
        // A link to the server in use stays in this window.
        assert_eq!(
            check("http://127.0.0.1:4000/rooms/general?at=12"),
            NavigationDecision::AllowInWebview
        );
        // Another port of this machine is another origin.
        assert_eq!(
            check("http://127.0.0.1:4001/"),
            NavigationDecision::OpenExternal
        );
        // Never the launcher, another scheme or a link with a password.
        assert_eq!(
            check("tauri://localhost/index.html"),
            NavigationDecision::Block
        );
        assert_eq!(
            check("http://tauri.localhost/index.html"),
            NavigationDecision::Block
        );
        assert_eq!(check("javascript:alert(1)"), NavigationDecision::Block);
        assert_eq!(check("file:///etc/passwd"), NavigationDecision::Block);
        assert_eq!(check("mailto:sam@example.com"), NavigationDecision::Block);
        assert_eq!(
            check("https://user:pass@example.com/"),
            NavigationDecision::Block
        );
        // With no server in use, every web link goes to the browser.
        assert_eq!(
            evaluate_new_window(&Url::parse("http://127.0.0.1:4000/").unwrap(), None),
            NavigationDecision::OpenExternal
        );
    }

    #[test]
    fn only_http_and_https_ever_open_outside() {
        let allowed = Some("https://techat.example.org");
        let check = |raw: &str| evaluate_new_window(&Url::parse(raw).unwrap(), allowed);
        for refused in [
            "mailto:sam@example.com",
            "tel:+15555550100",
            "sms:+15555550100",
            "file:///etc/passwd",
            "ftp://example.com/x",
            "data:text/html,hi",
            "blob:https://techat.example.org/0b2d",
            "javascript:alert(1)",
            "vscode://file/etc/passwd",
            "x-apple.systempreferences:com.apple.preference.security",
            "ms-settings:privacy",
            "about:config",
            "https://user@example.com/",
            "https://user:pass@example.com/",
            "https://:pass@example.com/",
        ] {
            assert_eq!(check(refused), NavigationDecision::Block, "{refused}");
            assert_eq!(
                evaluate_navigation(&Url::parse(refused).unwrap(), allowed),
                NavigationDecision::Block,
                "{refused}"
            );
        }
        assert_eq!(
            check("HTTPS://Example.COM/"),
            NavigationDecision::OpenExternal
        );
    }

    fn opens() -> (OutsideOpens, Instant) {
        (OutsideOpens::default(), Instant::now())
    }

    const SERVER: &str = "https://techat.example.org";

    #[test]
    fn an_outside_open_needs_the_window_in_front() {
        let (mut o, start) = opens();
        assert_eq!(
            o.admit(SERVER, false, start),
            Err(OutsideRefusal::NotInFront)
        );
        // A refusal does not use up the allowance.
        assert_eq!(o.admit(SERVER, true, start), Ok(()));
    }

    #[test]
    fn at_most_one_outside_open_in_two_seconds() {
        let (mut o, start) = opens();
        assert_eq!(o.admit(SERVER, true, start), Ok(()));
        let soon = start + Duration::from_millis(1999);
        assert_eq!(o.admit(SERVER, true, soon), Err(OutsideRefusal::TooSoon));
        // A refused one does not push the next one further away.
        assert_eq!(o.admit(SERVER, true, start + OUTSIDE_GAP), Ok(()));
    }

    #[test]
    fn at_most_five_outside_opens_a_minute_for_each_server() {
        let (mut o, start) = opens();
        for n in 0..OUTSIDE_PER_MINUTE as u64 {
            let at = start + Duration::from_secs(3 * n);
            assert_eq!(o.admit(SERVER, true, at), Ok(()), "open {n}");
        }
        let sixth = start + Duration::from_secs(15);
        assert_eq!(o.admit(SERVER, true, sixth), Err(OutsideRefusal::TooMany));
        // Another server has its own allowance.
        assert_eq!(o.admit("http://127.0.0.1:4000", true, sixth), Ok(()));
        // A minute after the first, one more may open.
        assert_eq!(
            o.admit(SERVER, true, start + Duration::from_secs(60)),
            Ok(())
        );
        assert_eq!(
            o.admit(SERVER, true, start + Duration::from_secs(62)),
            Err(OutsideRefusal::TooMany)
        );
    }

    #[test]
    fn a_refusal_is_written_down_once_a_minute_for_each_server() {
        let (mut o, start) = opens();
        assert!(o.note_refusal(SERVER, start));
        assert!(!o.note_refusal(SERVER, start + Duration::from_secs(59)));
        assert!(o.note_refusal("http://127.0.0.1:4000", start));
        assert!(o.note_refusal(SERVER, start + Duration::from_secs(60)));
    }

    #[test]
    fn downloads_come_only_from_the_server_in_use() {
        let allowed = Some("https://techat.example.org");
        let ok = |raw: &str, allowed| download_allowed(&Url::parse(raw).unwrap(), allowed);
        assert!(ok(
            "https://techat.example.org/uploads/12/report.pdf?download=1",
            allowed
        ));
        assert!(!ok("https://evil.example/report.pdf", allowed));
        assert!(!ok(
            "http://techat.example.org/uploads/12/report.pdf",
            allowed
        ));
        assert!(!ok(
            "https://user:pw@techat.example.org/uploads/12",
            allowed
        ));
        assert!(!ok("blob:https://techat.example.org/1234", allowed));
        assert!(!ok("data:text/plain,hi", allowed));
        assert!(!ok("https://techat.example.org/uploads/12", None));
    }

    #[test]
    fn switch_plan_transitions() {
        let local = ServerProfile::local();
        let remote = ServerProfile {
            id: "remote-1".to_string(),
            name: "Team chat".to_string(),
            mode: ServerMode::Remote,
            url: Some("https://techat.example.org".to_string()),
        };

        // No healthy local server: starts one.
        assert_eq!(plan_switch(None, &local).unwrap(), SwitchPlan::StartLocal);

        // Local running -> Remote: stops local server and connects to remote.
        assert_eq!(
            plan_switch(Some(41234), &remote).unwrap(),
            SwitchPlan::ConnectRemote {
                origin: "https://techat.example.org".to_string(),
                profile_name: "Team chat".to_string(),
            }
        );

        // Local running -> Local healthy: reuses existing local server.
        assert_eq!(
            plan_switch(Some(41234), &local).unwrap(),
            SwitchPlan::ReuseLocal {
                port: 41234,
                origin: "http://127.0.0.1:41234".to_string(),
            }
        );
    }

    #[cfg(unix)]
    #[test]
    fn saved_profile_file_is_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let path = temp_config_path("perms");
        let mut store = ProfileStore::default();
        store
            .add_remote("Team chat", "https://techat.example.org")
            .unwrap();
        store.save(&path).unwrap();
        let mode = fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
        if let Some(parent) = path.parent() {
            let _ = fs::remove_dir_all(parent);
        }
    }

    #[test]
    fn navigation_without_active_origin_keeps_only_bundled_ui() {
        assert_eq!(
            evaluate_navigation(&Url::parse(LAUNCHER_PAGE).unwrap(), None),
            NavigationDecision::AllowInWebview
        );
        assert_eq!(
            evaluate_navigation(&Url::parse("http://127.0.0.1:4000/").unwrap(), None),
            NavigationDecision::Block
        );
        assert_eq!(
            evaluate_navigation(&Url::parse("data:text/html,hi").unwrap(), None),
            NavigationDecision::Block
        );
        assert_eq!(
            evaluate_navigation(&Url::parse("ftp://techat.example.org/").unwrap(), None),
            NavigationDecision::Block
        );
        // A different port on the same host is a different origin.
        assert_eq!(
            evaluate_navigation(
                &Url::parse("http://127.0.0.1:4001/").unwrap(),
                Some("http://127.0.0.1:4000")
            ),
            NavigationDecision::Block
        );
        // The bundled UI host is only trusted on its own scheme/host pair.
        assert_eq!(
            evaluate_navigation(&Url::parse("https://localhost/").unwrap(), None),
            NavigationDecision::Block
        );
    }

    // Open on the local workspace while its server runs but fails its check.
    #[test]
    fn an_unhealthy_local_server_is_started_again_not_reused() {
        let local = ServerProfile::local();

        let mut port = Some(41234);
        let plan = forget_unhealthy_and_plan(&mut port, false, &local).unwrap();
        assert_eq!(port, None);
        assert_eq!(plan, SwitchPlan::StartLocal);

        let mut port = Some(41234);
        let plan = forget_unhealthy_and_plan(&mut port, true, &local).unwrap();
        assert_eq!(port, Some(41234));
        assert_eq!(
            plan,
            SwitchPlan::ReuseLocal {
                port: 41234,
                origin: "http://127.0.0.1:41234".to_string(),
            }
        );
    }

    #[test]
    fn switch_plan_remote_to_remote_and_errors() {
        let other = ServerProfile {
            id: "remote-2".to_string(),
            name: "Other".to_string(),
            mode: ServerMode::Remote,
            url: Some("https://chat.example.net:8443/".to_string()),
        };
        assert_eq!(
            plan_switch(None, &other).unwrap(),
            SwitchPlan::ConnectRemote {
                origin: "https://chat.example.net:8443".to_string(),
                profile_name: "Other".to_string(),
            }
        );

        let missing_url = ServerProfile {
            url: None,
            ..other.clone()
        };
        assert!(plan_switch(None, &missing_url).is_err());

        let unsafe_url = ServerProfile {
            url: Some("javascript:alert(1)".to_string()),
            ..other
        };
        assert!(plan_switch(None, &unsafe_url).is_err());
    }
}
