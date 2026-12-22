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
  only: no other computer on the network can reach it. It also sets
  `TECHAT_LOCAL_SETUP=true`, so first-run setup asks no setup code: the
  server answers this computer only, and the person at it is its owner.
- **The address stays the same.** The first launch picks a free port and
  keeps it in `local-port` in the app data folder; every later launch uses
  it again, and picks (and keeps) a new one only if another program has
  taken it. The server list shows the address, for example
  `http://127.0.0.1:53817`, with **Copy address**, for MCP and connector
  settings. Drafts and the theme choice, which the browser keeps per
  address, survive a restart.
- The SQLite database and uploads live in `data/` in the platform's app data
  folder. `secret_key_base` sits beside `data/`, in the app data folder
  itself. On macOS and Linux the app data folder, `data/` and `logs/` are
  readable by you only (`0700`), and `secret_key_base` is `0600`; a folder an
  older app made readable by others is tightened at start.
- The server runs with the app data folder as its working directory, so
  nothing is ever written inside the app. If the BEAM fails hard it writes
  `erl_crash.dump` to `logs/` (`ERL_CRASH_DUMP`), and the error screen names
  it; the one before is kept as `erl_crash.dump.1`.
- The app stops the local server when you quit, and when you switch to a
  remote server: it closes the server's standard input, the server shuts
  down cleanly, and one still running after 5 seconds is killed.
- **The server never outlives the app.** It is started with standard input
  as a pipe the app holds and `TECHAT_STOP_ON_STDIN_CLOSE=true` (see
  `docs/CONFIG.md`). When the app ends in any way, a quit, a crash or a
  force-quit, the system closes the pipe and the server stops by itself
  within a second or two, wherever the app was run from.
- **A server left running anyway** (one that did not stop, say) is ended on
  the next launch. The app writes the server's process id to `server.pid`
  in the app data folder and, before it starts a new server, ends that
  process if it is still a techat server on this workspace. On macOS and
  Linux that means both: its real executable, as the system reports it
  (`/proc/<pid>/exe` on Linux, `lsof` on macOS), is the BEAM of a techat
  release folder (`erts-*/bin/beam.smp` beside `bin/techat`), any copy of
  the app, from the disk image, `/Applications`, a moved app or an AppImage
  mount; and it has this data folder's `serving.lock` open, which only a
  server running on it keeps open. On Windows, it is the `cmd.exe` running
  this app's `bin\techat.bat start`, or a program inside this app's release
  folder. A process that only shares the number, calls itself the BEAM
  (argv[0]) or names the folder in its arguments is left alone. Only one
  local start runs at a time, so two quick **Restart** clicks never end
  each other's server.
- **Only techat becomes the workspace.** The app waits for its own server to
  answer `/healthz` with `200` and `ok`, while that server is still running.
  Another program that took the port in the meantime is never shown.
- **If the server stops** while you use it (out of memory, a crash), the
  app notices within a few seconds and shows **techat stopped**, says how
  in words ("The techat server stopped: it was ended by the system", or "it
  exited with status 1"), with the log's path and the crash dump when there
  is one, **Restart**, **Switch server…** and **Open logs folder**. A
  server that fails while starting shows **Could not start techat** the
  same way, with **Retry**. The error's text can be selected and copied.
- **If the app cannot make its own folder** (a read-only Application
  Support folder, a full disk), the window says which folder and what to
  check, and offers **Quit**.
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

## Getting started in the app

The app offers only what it can do. The **Getting started** line in
`general` leaves out **Turn on notifications on this device** and **Install
the app**: an owner sees **Invite someone** and **Add an agent**, a member
**Add an agent**, so it can reach "2 of 2 done" (or "1 of 1"). The account
menu has no **Install the app**. In the local workspace, invite links point
at `127.0.0.1`, so they open only on this computer: **Members** says so above
its invite form. To invite someone, run techat where they can reach it (see
`docs/DEPLOY.md`).

## Updating

There is no updater inside the app. To update, download the new installer
from the releases page and install it over the old app; your server list
and the local workspace are kept. The new app's server migrates the local
workspace's database forward the first time it opens it. A migrated
workspace cannot be opened by an older app: its server stops at once with
"This data folder was last opened by a newer techat…", naming both
versions, and changes nothing. The window shows that sentence, with
**Quit** and **Download the newer version** (which opens the releases page
in your browser) in place of **Retry**. So do not go back to an older version after
updating (back the data folder up first if you might).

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
- **Remove** asks first ("Remove Team chat?"). The app forgets the address
  only; nothing on the server changes.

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
| `desktop/src-tauri/src/local.rs` | The local workspace's files in the app data folder: its private folders, the kept port (`local-port`), the server's pid (`server.pid`) and ending a stale server, and the rotated `logs/server.log`, with unit tests. |
| `desktop/src-tauri/src/main.rs` | Starts, watches and stops the bundled release, the menu, the main window with its navigation, new-window and download handlers, switching (each switch bumps a generation so older background work gives up), the reachability check for remote servers, and the commands the launcher calls. |
| `desktop/src-tauri/tauri.conf.json` | `withGlobalTauri` for the launcher, which has no bundler; `create: false` on `main` so the window is built in `setup()` with the guard in place before the first page loads. |
| `desktop/ui/index.html` | The launcher: the first-run choice, starting, the recovery screen (Retry or Restart, Open logs folder, or Quit when the app's folder cannot be made) and the server list (add, edit, remove after asking, connect, copy the local address, back to the server in use). |
| `lib/techat/stdin_watch.ex` | The server side of "never outlives the app": stops the node when standard input closes, only with `TECHAT_STOP_ON_STDIN_CLOSE=true`. |

Run the desktop tests with `cargo test` in `desktop/src-tauri`. The Desktop
workflow (`.github/workflows/desktop.yml`) runs `cargo fmt --check` and
`cargo clippy` on Linux, and `cargo test` on Linux, macOS and Windows, on
every pull request that changes `desktop/`. The release workflow
(`release-desktop.yml`) first checks that `tauri.conf.json` and
`Cargo.toml` carry the version in `VERSION`, and the tag's
(`scripts/desktop-version-check.sh`), and publishes a pre-release for a tag
such as `v1.3.0-rc1`.

## Build it yourself

From the repository root on the computer you build for (macOS, Linux or
Windows; the release workflow is the reference), with the toolchain from
`mise.toml`, Rust and Node.js:

```bash
# 1. The techat release, staged where the app bundles it.
export MIX_ENV=prod
mise exec -- mix deps.get --only prod
mise exec -- mix compile
mise exec -- mix assets.setup
mise exec -- mix assets.deploy
mise exec -- mix release --overwrite
rm -rf desktop/src-tauri/resources/release
mkdir -p desktop/src-tauri/resources/release
cp -R _build/prod/rel/techat/. desktop/src-tauri/resources/release/

# 2. The app. --bundles app makes techat.app on a Mac; use deb,appimage on
#    Linux and nsis on Windows. --no-sign skips code signing.
cd desktop
npx @tauri-apps/cli@2 build --bundles app --no-sign
open src-tauri/target/release/bundle/macos/techat.app
```

`mix assets.deploy` leaves digested copies of the static files
(`priv/static/*-<digest>.*` and their `.gz`) that git shows as untracked.
Remove them when you are done with `mise exec -- mix phx.digest.clean --all`
(with `MIX_ENV=prod` still set), or `git clean -n priv/static` to see them
and `git clean -f priv/static` to delete them. The staged release in
`desktop/src-tauri/resources/release` is ignored by git.
