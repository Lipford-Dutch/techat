/// Every command the app has. Listing them makes Tauri check each call
/// against the capabilities, by name (`allow-<command>`), local pages
/// included: the launcher's commands are granted to the bundled launcher in
/// `capabilities/default.json`, and `desktop_notify` alone to the server in
/// use, at run time (`main.rs`, `grant_server`).
const COMMANDS: &[&str] = &[
    "get_desktop_state",
    "connect_profile",
    "retry_active",
    "add_remote_profile",
    "update_remote_profile",
    "remove_remote_profile",
    "return_to_active",
    "open_logs_folder",
    "quit_app",
    "set_update_check",
    "open_release_page",
    "open_releases_page",
    "desktop_notify",
];

fn main() {
    tauri_build::try_build(
        tauri_build::Attributes::new()
            .app_manifest(tauri_build::AppManifest::new().commands(COMMANDS)),
    )
    .expect("failed to run tauri-build");
}
