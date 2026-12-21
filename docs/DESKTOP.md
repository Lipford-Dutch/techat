# The desktop app

The techat desktop app (macOS, Windows and Linux, built with Tauri v2 in
`desktop/`) runs its own techat server on your computer by default. It can
also open a techat server your team runs, such as `https://techat.example.org`.

## First launch

Before any server starts, the app asks how you want to use techat:

- **Use techat on this computer only.** Rooms, messages and files stay on
  this computer, for you and your agents. This is the local workspace below.
- **Connect to your team's server.** Sign in to the techat server your team
  runs, at an address like `https://techat.example.org`. This opens **Add a
  server** (see Remote servers).

You can change it later under **Workspace → Switch Server / Workspace…**. The
question is asked once: after a choice, the app opens the server in use.

## Local workspace

The **local workspace** is a techat server the app runs on your computer:

- It starts the bundled techat release (Elixir and Phoenix on the BEAM) with
  `TECHAT_BIND=127.0.0.1` (see `docs/CONFIG.md`), so it listens on loopback
  only: no other computer on the network can reach it.
- **The address stays the same.** The first launch picks a free port and
  keeps it in `local-port` in the app data folder; every later launch uses
  it again, and picks (and keeps) a new one only if another program has
  taken it. The server list shows the address, for example
  `http://127.0.0.1:53817`, with **Copy address**, for MCP and connector
  settings. Drafts and the theme choice, which the browser keeps per
  address, survive a restart.
- The SQLite database and uploads live in `data/` in the platform's app data
  folder. `secret_key_base` sits beside `data/`, in the app data folder
  itself, readable by you only on macOS and Linux.
- The app stops the local server when you quit, and when you switch to a
  remote server.
- **After a crash or a force-quit** the server can be left running. The app
  writes the server's process id to `server.pid` in the app data folder and,
  on the next launch, ends that process before it starts a new one, so the
  data folder and the port are free again. It is ended only if it is still
  the bundled server: on macOS and Linux, a program whose executable lies
  inside the app's bundled release folder; on Windows, the `cmd.exe` running
  that folder's `bin\techat.bat start`, or a program inside the folder. A
  process that only shares the number, or names the folder in its
  arguments, is left alone. Only one local start runs at a time, so two
  quick **Restart** clicks never end each other's server.
- **Only techat becomes the workspace.** The app waits for its own server to
  answer `/healthz` with `200` and `ok`, while that server is still running.
  Another program that took the port in the meantime is never shown.
- **If the server stops** while you use it (out of memory, a crash), the
  app notices within a few seconds and shows "The techat server stopped",
  with the log's path, **Restart**, **Switch server…** and **Open logs
  folder**. The error's text can be selected and copied.
- **Logs.** Everything the server prints goes to `logs/server.log` in the app
  data folder. Each start moves the last run's log to `server.log.1`, and a
  log over 5 MB is rotated the same way; four old files are kept.

The app data folder is
`~/Library/Application Support/com.lipforddutch.techat` on macOS,
`%APPDATA%\com.lipforddutch.techat` on Windows and
`~/.local/share/com.lipforddutch.techat` on Linux.

## Links and downloads

- A link in a message opens in your default browser. A link to the server in
  use (an `?at=` link to another message, for example) opens in the app's
  window instead. The app never opens a second window.
- An attachment's **Download** saves the file in your Downloads folder and
  shows it there (in Finder on a Mac), and a file is shown only if it landed
  in that folder. Downloads are taken only from the server in use. The
  check is on the address the download starts from: if a server redirected
  a download to another site, the webview does not tell the app, so the
  file would still be saved (techat serves uploads from its own address,
  with no redirect).

## Notifications

The desktop app does not show notifications yet: its webview has no Web Push.
The Notifications page says so. Turn notifications on in a browser or on your
phone (see `docs/NOTIFICATIONS.md`).

## Updating

There is no updater inside the app. To update, download the new installer
from the releases page and install it over the old app; your server list
and the local workspace are kept. The new app's server migrates the local
workspace's database forward the first time it opens it. A migrated
workspace cannot be opened by an older app, so do not go back to an older
version after updating (back the data folder up first if you might).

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
  `https` link opens in your default browser, whether it is followed in the
  page or asks for a new window (`target="_blank"`, every link in a message).
  Other schemes, and links with a user name or password in them, are
  blocked, and a page cannot open the launcher in a new window.
- **The local workspace is loopback only.** It listens on `127.0.0.1`, never
  on the network.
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
| `desktop/src-tauri/src/profiles.rs` | `ProfileStore` (`server-profiles.json`, `0600` on Unix), `validate_and_normalize_origin`, `evaluate_navigation`, `evaluate_new_window`, `download_allowed` and the `plan_switch` state machine, with unit tests. |
| `desktop/src-tauri/src/local.rs` | The local workspace's files in the app data folder: the kept port (`local-port`), the server's pid (`server.pid`) and ending a stale server, and the rotated `logs/server.log`, with unit tests. |
| `desktop/src-tauri/src/main.rs` | Starts, watches and stops the bundled release, the menu, the main window with its navigation, new-window and download handlers, switching (each switch bumps a generation so older background work gives up), the reachability check for remote servers, and the commands the launcher calls. |
| `desktop/src-tauri/tauri.conf.json` | `withGlobalTauri` for the launcher, which has no bundler; `create: false` on `main` so the window is built in `setup()` with the guard in place before the first page loads. |
| `desktop/ui/index.html` | The launcher: the first-run choice, starting, the recovery screen (Retry or Restart, Open logs folder) and the server list (add, edit, remove, connect, copy the local address, back to the server in use). |

Run the desktop tests with `cargo test` in `desktop/src-tauri`. The Desktop
workflow (`.github/workflows/desktop.yml`) runs `cargo fmt --check`,
`cargo clippy` and `cargo test` on every pull request that changes
`desktop/`.
