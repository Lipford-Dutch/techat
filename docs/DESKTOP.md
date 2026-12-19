# The desktop app

The techat desktop app (macOS, Windows and Linux, built with Tauri v2 in
`desktop/`) runs its own techat server on your computer by default. It can
also open a techat server your team runs, such as `https://techat.example.org`.

## Local workspace (the default)

On first launch the app opens the **local workspace** with no setup:

- It starts the bundled techat release (Elixir and Phoenix on the BEAM) on a
  free loopback port on `127.0.0.1`.
- The SQLite database, uploads and `secret_key_base` live in the platform's
  app data folder, under `data/`.
- The app stops the local server when you quit, and when you switch to a
  remote server.

## Remote servers

To add a server:

1. Open **Workspace → Switch Server / Workspace…** in the menu bar, or press
   `Cmd+Shift+S` on a Mac (`Ctrl+Shift+S` on Windows and Linux).
2. Choose **Add a server**.
3. Enter the server address, for example `https://techat.example.org`, and an
   optional name.
4. Choose **Save and connect**, then sign in on the server's own page.

While a remote server is in use:

- The bundled local server is stopped, so nothing runs in the background.
- The server list and the one in use are kept in `server-profiles.json` in
  the platform's app config folder (readable only by you on macOS and Linux).
- If the server cannot be reached, the app shows **Retry**, **Switch
  server…** and **Use local workspace** instead of a browser error page.

Switching back to the local workspace starts the local server again and opens
it. **Workspace → Reload** (`Cmd+R` or `Ctrl+R`) reloads the current page.

## Security

- **Addresses are origins only.** A server address must start with
  `https://` and have no user name, password, path, query or `#` part
  (`https://techat.example.org` or `https://techat.example.org:8443`). Plain
  `http://` is accepted only for `localhost` and `127.0.0.1`. `javascript:`,
  `file:`, `data:`, `ftp:` and every other scheme are refused.
- **The window stays on one server.** It shows only the exact origin in use
  (scheme, host and port) and the app's own launcher. Any other `http` or
  `https` link opens in your default browser. Other schemes, and links with a
  user name or password in them, are blocked.
- **No stored passwords.** The app never stores passwords or tokens. Each
  server keeps its own sign-in cookie, as in a browser.
- **No desktop access for server pages.** The app's commands
  (`connect_profile`, `add_remote_profile` and the rest) are granted to the
  bundled launcher only, through `desktop/src-tauri/capabilities/default.json`,
  which has no `remote` entry. A page served by a techat server, local or
  remote, cannot call them.

## Where it lives

| File | What it does |
| --- | --- |
| `desktop/src-tauri/src/profiles.rs` | `ProfileStore` (`server-profiles.json`, `0600` on Unix), `validate_and_normalize_origin`, `evaluate_navigation` and the `plan_switch` state machine, with unit tests. |
| `desktop/src-tauri/src/main.rs` | Starts and stops the bundled release, the menu, the main window with its navigation guard, switching (each switch bumps a generation so older background work gives up), the reachability check for remote servers, and the commands the launcher calls. |
| `desktop/src-tauri/tauri.conf.json` | `withGlobalTauri` for the launcher, which has no bundler; `create: false` on `main` so the window is built in `setup()` with the guard in place before the first page loads. |
| `desktop/ui/index.html` | The launcher: starting, the recovery screen and the server list (add, edit, remove, connect, back to the server in use). |

Run the desktop tests with `cargo test` in `desktop/src-tauri`.
