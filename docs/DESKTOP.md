# The desktop app

The techat desktop app (macOS, Windows and Linux, built with Tauri v2 in
`desktop/`) runs its own techat server on your computer by default. It can
also open a techat server your team runs, such as `https://techat.example.org`.

Choose the installer for your computer from the
[latest release](https://github.com/Lipford-Dutch/techat/releases/latest).
There are installers for macOS on Apple silicon, Windows x64 and Linux
amd64 (.deb and AppImage). There is no installer for Intel Macs.

The .deb is for Ubuntu 24.04 or newer and Debian 13. We start each version
on Ubuntu 24.04, Ubuntu 26.10 and Debian 13 before it is released. Install
it with `sudo apt install ./FILE.deb`, which also installs what it needs.
It does not install on Ubuntu 22.04, whose system library is too old for it.

The AppImage installs nothing. It needs Ubuntu 24.04, or another Linux
desktop with glibc 2.39 or newer.

Download `SHA256SUMS-desktop` from the same release to check
your installer. Find its filename in the list and compare the SHA-256
checksum beside it with the one for your download. If they differ, do
not run the installer.

For a shared chat, ask the person who invited you for the server address.
Open the invite link in your browser to join. Then use the server address
in the app and sign in.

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
  server running on it, or a restore, keeps open. On Windows, it is the `cmd.exe` running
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
- **Image thumbnails cost the local server little memory.** It makes them
  one at a time, as any techat server does (`docs/CONFIG.md`), and gives
  the memory back.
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

- A link in a message opens in your default browser when you click it. A
  link to the server in use (an `?at=` link to another message, for
  example) opens in the app's window instead. The app never opens a second
  window. Only `http` and `https` links open: `mailto:`, `tel:`, `file:`
  and every other scheme do nothing, and so does a link with a user name or
  password in it. To keep a page from opening tabs by itself, at most one
  link opens every 2 seconds and 5 a minute for each server, and only while
  the techat window is in front; the rest do nothing, with one line a
  minute in `logs/desktop.log`.
- An attachment's **Download** saves the file in your Downloads folder and
  shows it there (in Finder on a Mac), and a file is shown only if it landed
  in that folder. Downloads are taken only from the server in use. The
  check is on the address the download starts from: if a server redirected
  a download to another site, the webview does not tell the app, so the
  file would still be saved (techat serves uploads from its own address,
  with no redirect).

## Notifications

The desktop app shows techat's notifications itself, as the system's own
notifications, while it is open. Its webview has no Web Push, so it asks
instead:

- **What is shown.** Exactly what Web Push would have sent you, decided by
  the same code on the server (`Techat.Push.DesktopFeed`): mentions, direct
  messages, questions waiting on you and, for a room on **Every message**,
  each of its messages; each room's level, a muted room and your choices on
  the Notifications page (the kinds, **Show message text**) apply the same
  way. One notification per message, titled and worded as the push would
  be ("Sam in #general", the start of the message). Work that ended is not
  shown yet: its thread's messages are.
- **Not for what you are looking at.** Nothing is shown for the room on
  screen while the window has focus; for a reply only in its thread, while
  that thread is open. This is the rule Web Push follows for any device.
- **Only what is new.** A message saved more than two minutes before the
  app asks is never shown on its own: Web Push already sent it when it
  happened. After the computer slept, or the app sat unable to reach the
  server, what came meanwhile is one notification, "12 new messages while
  you were away" (counted over at most 200), which opens the server's start
  page.
- **At most 10 a minute.** More in one minute are held back and counted;
  when the minute is over they are one notification, "5 more messages",
  which opens the server's start page.
- **A click** brings the window forward and, on Windows and Linux, opens
  the room or thread, if that server is still the one in use. On a Mac a
  click brings techat forward and does not open the room: to learn of a
  click there, the notification plugin keeps a thread waiting for each
  notification until it leaves Notification Center, so they would pile up
  for as long as the app runs. On Windows that wait ends when the toast
  leaves the screen, and on Linux all of them share one connection.
- **Permission.** The app asks nothing at launch. macOS asks you the first
  time techat shows a notification; allow or turn it off later in System
  Settings → Notifications → techat. Windows and Linux show them as the
  system allows.
- **Only the server on screen notifies.** With several servers saved, the
  one in use notifies and the others say nothing until you switch to them.
  Nothing is shown while the app is closed: for that, turn notifications on
  in a browser or on your phone too (see `docs/NOTIFICATIONS.md`).

**How it works.** The techat page in the window asks its own server every
5 seconds, `GET /desktop/notifications?after=<cursor>`, with the sign-in
cookie it already has, and hands the answer to the app through one command,
`desktop_notify`. The server answers only that page: the request must carry
the header `x-techat-desktop: 1`, which another site cannot send, and any
`Origin` must be the server's own; it answers nothing to someone signed out
or deactivated, is never cached, and takes at most 30 requests a minute per
sign-in. It reads the sign-in without extending it or counting it as
activity: an app left open on an unattended computer still signs out after
30 days, and **Signed-in devices** on the profile does not show it as just
active. Its cursor is a message id, so no message is shown twice or missed
between two asks; a cursor that is not a message id starts from now. It
does not count your unread messages: the page already shows that number
and hands it to the app whenever it changes, so an ask costs the server
next to nothing when nothing is new.

The app could instead have read the webview's cookie and asked the server
itself. It does not: that would copy your sign-in out of the webview into
the app, and the app has no HTTP client of its own. The page already holds
the sign-in, and a page can be given one narrow command.

**What a server can make the app do.** The page of the server in use, and
only that origin, may:

1. show a system notification, at most 10 a minute, a click on it opening
   only a path on that same server;
2. set the number on the app's icon;
3. when you click a link in it to another site (a link with
   `target="_blank"`, as every link in a message is), have that `http` or
   `https` address open in your default browser: at most one every 2
   seconds and 5 a minute, only while the techat window is in front.

Nothing else. It cannot call any other command of the app (switch servers,
read the server list, open the logs, quit), show the launcher, open a
second window, open anything but `http` and `https` outside, or take the
window to another site: a page, or a frame inside it, that sends itself to
another origin goes nowhere and nothing opens. Tauri cannot tell the app
whether a person clicked (it hands over the address alone, on every
platform), which is why the third is bounded by focus and count rather
than by the click itself: a page can still open a few tabs by itself while
the window is in front, never more than that limit. On Windows, WebView2
asks the app only about the top page, so an `<iframe>` of another site
loads inside its frame there, as in any browser, with no access to the app
and nothing opened outside.

- `desktop_notify` is granted at run time to the server in use only, by its
  exact origin (scheme, host and port), the first time the app opens it:
  never a pattern of hosts, never every site. The grant is written with
  every character the pattern language reads specially escaped, so a host
  matches only itself (`*` in a name is a star, not "anything"), and an
  IPv6 address works. If a server cannot be granted, its notifications are
  off: the server list says "Notifications are off for this server" under
  it, and `logs/desktop.log` in the app data folder says why. Every other command of the app
  stays with the bundled launcher (`capabilities/default.json`, with each
  command named in `build.rs`), so a server page still cannot switch
  servers, read the server list or quit.
- A grant lasts until the app quits, so the command checks again that the
  page asking is on the server in use; a server you switched away from, or
  edited, gets nothing. The window never shows any other site anyway.
- What a page hands over is treated as untrusted: a title and body are cut
  to 120 and 240 characters and stripped of control characters and of the
  invisible characters that can reverse text or hide in a name (bidi
  overrides, isolates and marks, the zero-width space and non-joiner, the
  byte order mark; the zero-width joiner emoji need stays), a click
  opens only a path on that same server, at most 20 items are taken from one
  call and at most 10 notifications are shown in a minute (the rest become
  one "5 more messages" when the minute is over), and the same item is
  never shown twice.

## The unread count

The app's icon shows the unread total the sidebar counts, the number the
installed web app's badge shows: the badge on the Dock on a Mac, a red dot
over the taskbar button on Windows (Windows has no number for an app's
icon), and the launcher's count on Linux desktops that have one (silently
nothing elsewhere). Zero clears it, and switching servers clears it until
the new one reports. The number comes from the page itself (the count its
sidebar shows, live), not from asking the server again.

## Getting started in the app

The app offers only what there is to do in it. The **Getting started** line in
`general` leaves out **Turn on notifications on this device**, since the app
shows notifications by itself while it is open (see Notifications) and there
is nothing to turn on, and **Install the app**, since it is already one: an owner sees **Invite someone** and **Add an agent**, a member
**Add an agent**, so it can reach "2 of 2 done" (or "1 of 1"). The account
menu has no **Install the app**. In the local workspace, invite links point
at `127.0.0.1`, so they open only on this computer: **Members** says so above
its invite form. To invite someone, run techat where they can reach it (see
`docs/DEPLOY.md`).

## Updating

**The update check.** At launch and then once a day, the app asks GitHub's
public API for the latest release of techat
(`api.github.com/repos/Lipford-Dutch/techat/releases/latest`): one request,
with no token, no account and nothing about you or your servers, only a
fixed `User-Agent: techat-desktop`. When a newer version than the app's own
exists, the launcher shows a quiet line, "techat 1.4.1 is available", with
**Download**, and the app menu (the **techat** menu on a Mac, **Workspace**
elsewhere) gets an item that does the same. **Download** opens the release
page in your browser. Pre-releases and drafts are ignored, and an app that
is itself a pre-release (`1.4.0-rc1`) is told when its release (`1.4.0`)
is out. Offline, a
refusal (GitHub allows 60 such requests an hour per address) or a timeout
(10 seconds) does nothing, silently. The app makes the request with the
system's own `curl`, by its full path (`/usr/bin/curl` on a Mac,
`/usr/bin/curl` or `/bin/curl` on Linux, `System32\curl.exe` in the
Windows folder), never one found first on `PATH`; without it there is no
check. It runs with `-q` and without proxy settings, so no `.curlrc`,
`CURL_HOME` or proxy can change or redirect the request (behind a proxy
that is the only way out, the check finds nothing), and over `https` only,
redirects included (`--proto =https --proto-redir =https`), so a redirect
cannot take it down to plain `http`.

To turn the check off, open **Workspace → Switch Server / Workspace…** and
clear **Check for updates**. The choice is kept in `desktop-settings.json`
in the app config folder.

The app never downloads or installs anything itself. To update, download
the new installer from the releases page and install it over the old app;
your server list and the local workspace are kept. The new app's server migrates the local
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
- A saved server whose address the app no longer accepts stays in the list
  with a note, to edit or remove. It cannot be opened. If it was the one in
  use, the app opens on the server list and starts nothing until you choose a
  server, also after a restart.

Switching back to the local workspace starts the local server again and opens
it. **Workspace → Reload** (`Cmd+R` or `Ctrl+R`) reloads the current page.

## Security

- **Addresses are origins only.** A server address must start with
  `https://` and have no user name, password, path, query or `#` part
  (`https://techat.example.org` or `https://techat.example.org:8443`). Plain
  `http://` is accepted only for `localhost` and `127.0.0.1`. `javascript:`,
  `file:`, `data:`, `ftp:` and every other scheme are refused.
- **The window stays on one server.** It shows only the exact origin in use
  (scheme, host and port) and the app's own launcher. A page, or a frame in
  it, that goes to any other address is stopped and nothing opens. A link
  that asks for a new window (`target="_blank"`, every link in a message)
  to another `http` or `https` address opens in your default browser,
  within the limit above (see Notifications, "What a server can make the
  app do"). Other schemes, and links with a user name or password in them,
  are blocked, and a page cannot open the launcher in a new window.
- **The local workspace is loopback only.** It listens on `127.0.0.1`, never
  on the network.
- **No stored passwords.** The app never stores passwords or tokens. Each
  server keeps its own sign-in cookie, as in a browser.
- **No desktop access for server pages.** The app's commands
  (`connect_profile`, `add_remote_profile` and the rest) are granted to the
  bundled launcher only, through `desktop/src-tauri/capabilities/default.json`,
  which has no `remote` entry. A page served by a techat server, local or
  remote, cannot call them. The server in use may call one command,
  `desktop_notify`, which shows a notification and sets the unread count
  and nothing else (see Notifications).
- **System programs by their full path.** What the app runs to open a link
  or a folder, or to check on and stop its server, is the system's own copy,
  never one found first on `PATH`: `/usr/bin/open` and `/bin/kill` on a
  Mac; `xdg-open` and `kill` from `/usr/bin`, else `/bin`, on Linux;
  `taskkill.exe` and `rundll32.exe` in `System32`, PowerShell in
  `System32\WindowsPowerShell\v1.0` and `explorer.exe` in the Windows
  folder (found from `SystemRoot`, never a drive letter). Where one is
  missing, what needed it does nothing.

## Where it lives

| File | What it does |
| --- | --- |
| `desktop/src-tauri/src/profiles.rs` | `ProfileStore` (`server-profiles.json`, `0600` on Unix), `validate_and_normalize_origin`, `evaluate_navigation`, `evaluate_new_window`, `download_allowed` and the `plan_switch` state machine, with unit tests. |
| `desktop/src-tauri/src/local.rs` | The local workspace's files in the app data folder: its private folders, the kept port (`local-port`), the server's pid (`server.pid`) and ending a stale server, and the rotated `logs/server.log`, with unit tests. |
| `desktop/src-tauri/src/main.rs` | Starts, watches and stops the bundled release, the menu, the main window with its navigation, new-window and download handlers, switching (each switch bumps a generation so older background work gives up), the reachability check for remote servers, the commands the launcher calls, `desktop_notify` and its grant to the server in use, the badge, notification clicks and the daily update check. |
| `desktop/src-tauri/src/notify.rs` | What `desktop_notify` accepts from a server page: checking and cutting each item, the room-on-screen rule, one showing per item and the limit per minute, the click address, the badge number, with unit tests. |
| `desktop/src-tauri/src/updates.rs` | The update check: reading and comparing versions, what an answer from GitHub means, the request with `curl`, and `desktop-settings.json`, with unit tests against a stand-in server. |
| `desktop/src-tauri/build.rs` | Names every command, so each is granted by name (`allow-<command>`) and a capability lists exactly what it allows. |
| `assets/js/desktop.js` | The page's side of notifications, in the desktop app only: asks `GET /desktop/notifications` every 5 seconds and hands the answer to `desktop_notify`. |
| `lib/techat/push/desktop_feed.ex`, `lib/techat_web/controllers/desktop_notifications_controller.ex` | The server's side: what Web Push would have sent since the cursor, and the endpoint that answers only the page itself. |
| `desktop/src-tauri/tauri.conf.json` | `withGlobalTauri` for the launcher, which has no bundler; `create: false` on `main` so the window is built in `setup()` with the guard in place before the first page loads. |
| `desktop/ui/index.html` | The launcher: the first-run choice, starting, the recovery screen (Retry or Restart, Open logs folder, or Quit when the app's folder cannot be made), the server list (add, edit, remove after asking, connect, copy the local address, back to the server in use), the line saying a newer release exists and the **Check for updates** setting. |
| `lib/techat/stdin_watch.ex` | The server side of "never outlives the app": stops the node when standard input closes, only with `TECHAT_STOP_ON_STDIN_CLOSE=true`. |

Run the desktop tests with `cargo test` in `desktop/src-tauri`. The Desktop
workflow (`.github/workflows/desktop.yml`) runs `cargo fmt --check` and
`cargo clippy` on Linux, and `cargo test` on Linux, macOS and Windows, on
every pull request that changes `desktop/`. The release workflow
(`release-desktop.yml`) first checks that `tauri.conf.json` and
`Cargo.toml` carry the version in `VERSION`, and the tag's
(`scripts/desktop-version-check.sh`), and publishes a pre-release for a tag
such as `v1.3.0-rc1`. Once all three builds pass, `attach` runs
`scripts/desktop-attach.sh` to upload the four installers, read them back
and check them before adding `SHA256SUMS-desktop`. When the list is already
there, the job checks the published files and leaves them unchanged.
Without a tag the job only lists checksums.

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
