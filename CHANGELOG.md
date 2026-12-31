# Changelog

What changed in each version of techat. The version is in `VERSION`.

## Unreleased

### Updating

The desktop app's `.deb` no longer installs on Ubuntu 22.04. It needs
Ubuntu 24.04 or newer, or Debian 13.

### Fixed

- Creating agents and issuing their tokens no longer share a limit of 20 actions per minute.
- The previews command remembers the newest images it could not make. (#229)
- The desktop app's `.deb` starts on Ubuntu 26.10: it now asks for OpenSSL 3, which that system does not have by itself. (#279)
- Desktop installers go on the release only after all three builds pass. The checksums follow once all four downloads have been verified. (#257)
- Connector releases are created as drafts and published (not marked Latest) only after all six binaries and `SHA256SUMS` are uploaded and verified by digest.

## 1.5.4

Released 2026-12-31.

### Upgrading from 1.5.3

Nobody is signed out, there is no database migration, and no setting is
new. Update as `docs/DEPLOY.md` says.

If you make backups with `backup - > file 2>&1` outside Docker on Linux,
check one: `tar -tzf FILE` must list its files. If it does not, make a new
backup now. `head -c 10 FILE` shows `Backed up ` instead of unreadable
bytes.

If you make backups with `backup - >> file`, the file holds every one of
them. `restore` now stops and lists them, and takes the one you choose with
`--backup N`. Outside Docker on Linux, versions up to 1.5.3 kept only the
newest in such a file. Better, write each backup to a file of its own.

Before 1.5.4, `restore` took the first backup in such a file, the oldest,
and did not say that there were others. If you restored from a file made
with `>>`, check that you got the data you meant: the restore printed when
its backup was made.

### Upgrading from 1.5.2 or 1.5.1

Follow the steps under 1.5.3 below, to this version instead. What is said
here about backup files applies to you too.

### Added

- A release lists the checksums of the desktop installers in `SHA256SUMS-desktop`.
- `techatctl restore` says so when a file holds more than one backup, and lists them. `--backup N` restores the one you choose.

### Fixed

- TeChat installed in a folder with brackets or braces in its name runs its migrations and starts, and stops with a clear message if its migrations could not be found. (#238)
- TeChat does not start from a folder whose name has a backslash, and says to install it in another folder. (#238)
- A `techatctl` command stopped on a Mac ends as a stop, also on a busy one.
- `techatctl backup -` says so in a plain sentence when standard output cannot be opened. Before, it said "no match of right hand side value". (#241)
- `techatctl backup -` outside Docker on Linux appends to the file when the shell said `>>`, and refuses an output it was only given for reading. A message sent to the same file (`2>&1`) no longer overwrites the start of the backup. (#247)
- `techatctl restore` says so when a backup is one of those whose start was overwritten. (#247)
- `techatctl uploads thumbnails` gets past an image that ends it: the next run makes the others first, then names that image and tries it again. Before, every run ended at the same image. (#229)

## 1.5.3

Released 2026-12-30.

### Upgrading from 1.5.2

Nobody is signed out, there is no database migration, and no setting is
new. If you run a server with Docker, in the folder that holds
`compose.yml`:

1. Make sure no `techatctl restore` is running, and start none until you have finished.
2. Back up, and check that it says "Backed up": `(umask 077; mkdir -p backups; docker compose exec -T techat techatctl backup - > backups/before-update.tar.gz)`
3. Update as `docs/DEPLOY.md` says. `docker compose ps` should then say "healthy", and `docker compose logs --tail 50 techat` should have no line that starts with "techat: refused:". If there is one, it says what to do.
4. Take a new backup with the new version, under another name.

Images that were waiting for their preview get it by themselves after the
update. Only if 1.5.2 did not stop normally (a power cut, or `kill -9`) can
some show "No preview": `docker compose exec -T techat techatctl uploads thumbnails`
makes them.

If `techatctl` says "Permission denied", or the server will not start,
since an earlier update from source: step 2 cannot work yet, so leave it
out. Update to this version and build again, then take the backup. Only to
build 1.5.2 or 1.5.1 again from that folder, to go back, first run
`chmod -R a+rX assets config lib priv rel` in it.

### Upgrading from 1.5.1

Follow the six steps under 1.5.2 below, to this version instead. Images
that were waiting while you updated may show "No preview" until you run step 6.
If you already tried 1.5.2 and the server will not start, the last
paragraph above says what to do.

### Fixed

- A server built from source in a terminal where `umask 077` was set starts and runs its commands. Before, the upgrade steps set it and left it on, and the next build could not read its own files.
- Any signal that would end `techatctl` now stops its command first, and a stop still works when the system cannot start another process.
- A data folder whose name has brackets or braces works like any other.
- When many images were posted while the database was busy, previews no longer pause while the server catches up with them. (#212)
- `techatctl backup -` says that the backup is not complete when whatever reads it stops before the end. Before, it said "Erlang error: :epipe". (#237)
- A `techatctl` command stopped while the server's runtime was still starting ends with the status of a stop. Before, it could end with 134.
- A `techatctl` command stopped in its first moments ends as a stop, also where `sh` is bash 5.2. Before, it could end there with status 2 and an odd message.

## 1.5.2

Released 2026-12-30.

If a restore is ever stopped part way, techat now waits for you to run one
command before it starts again.

### Upgrading from 1.5.1

Nobody is signed out, there is no database migration, and no setting is
new. If you run a server with Docker, in the folder that holds
`compose.yml`:

1. Make sure no `techatctl restore` is running, and start none until you have finished.
2. Back up, and check that it says "Backed up": `(umask 077; mkdir -p backups; docker compose exec -T techat techatctl backup - > backups/before-update.tar.gz)`
3. Update as `docs/DEPLOY.md` says. `docker compose ps` should then say "healthy", and `docker compose logs --tail 50 techat` should have no line that starts with "techat: refused:". If there is one, it says what to do. The log is the sure sign: between restarts `docker compose ps` can say "health: starting".
4. Check the lock files: `docker compose exec -T techat sh -c 'ls -l /data/restore.lock /data/serving.lock'` should show both, owned by `techat`. If one belongs to another user, give it back: `docker compose exec -T -u 0 techat sh -c 'chown -h techat /data/*.lock'`
5. Take a new backup with the new version, under another name.
6. An image that was waiting for its preview while you updated may show "No preview". `docker compose exec -T techat techatctl uploads thumbnails` makes it.

Run every other `techatctl` command, backups included, as the user the
server runs as: with Docker, without `-u 0`. While a restore runs, the
server does not start and the other commands are refused, and each says
why. That includes a `restore -` that still waits for its input: give it
the input, or stop it.

### Added

- `techatctl restore --undo` puts the data folder back as it was before a restore that was stopped or killed while it moved files. `docs/DEPLOY.md` has the steps, with Docker and without. (#211)

### Changed

- The server does not start on a data folder that a restore left part way. It says to run `techatctl restore --undo`, and a Docker container keeps restarting until you do. Running the restore again, or a backup, still puts the folder back first. (#211)
- `techatctl restore` ends with a status other than 0 when it is stopped (Ctrl-C, `docker stop`), and says what to run. (#211)
- Any `techatctl` command that is stopped (Ctrl-C, `docker stop`) ends within a few seconds, with status 143, and says so. That includes one that waits for input, such as `restore -` or `owner`, and a `backup -` that nobody reads. This applies wherever you run `techatctl`, in Docker too. (#211)

### Fixed

- A restore has the data folder to itself. While it runs, the server does not start, and other `techatctl` commands, backups included, and a second restore are refused; while a command runs, a restore is refused. (#211)
- When the server, a backup or a restore cannot lock the data folder, it says why. With a full disk it now says that the disk is full, not that another techat server is using the folder. (#219)
- On a full disk, `techatctl` commands that open the database say that the disk is full. (#219)
- The server, a backup or a restore that cannot use a lock file in the data folder, because it belongs to another user for example, does not go ahead, and names the file. (#211)
- The server starts only with the key for signing cookies that is in the data folder. If that key is replaced while it starts, it stops and says to start it again. (#211)
- The desktop app accepts only its own launcher address for this system. Any other address on the launcher's host name is not opened, in the window or in the browser.
- The desktop app takes an international server address only written out in full, such as `https://bücher.example`: no full-width letters or hidden characters in any part of it. A saved server whose address it no longer accepts stays in the list, marked to edit or remove, and is not opened. Every other saved server works as before. An address typed with another full stop, such as `。`, gets a hint to use a period.
- A server the desktop app could not save is not left half added or edited. The list stays as it was, so you can try again.
- When the desktop app cannot read its list of saved servers, it keeps a copy as `server-profiles.json.bad`, beside the list, before it starts a new one. Before, the next change to the list wrote over it. The copy is of the last list it could not read.
- An image that brings the server down while its preview is made is not tried again at each start, also when it had waited because the queue was full. The next start sets it aside, and goes on with the others. `techatctl uploads thumbnails` tries it again. (#210)
- Images still waiting for their preview when techat is stopped or restarted normally get it after the next start. Before, those already queued showed "No preview" until `techatctl uploads thumbnails` was run. (#228)

## 1.5.1

Fixes. Image previews no longer stay blank after the database was busy,
after many images arrived at once, or after an error such as a full disk.
If you run a server: `bin/migrate` is gone (`techatctl migrate` stays), and
the server now refuses to start, and says why, in two cases below. Let any
`techatctl uploads thumbnails` finish before you update.

### Changed

- The server now refuses to start when a paused or hung program, such as a stopped `techatctl` command, is holding `serving.lock` in the data folder. Before, it could start without a restore being able to see it. The log says which file is held: end that program, then start techat again. (#203)
- The server also refuses to start when it cannot read the newest upload's id from its database, so that it never mistakes older images for new ones. While the database is busy it tries five times, a second apart, before giving up. The log says why, and it is safe to start techat again. (#203)
- Before you update, let any `techatctl uploads thumbnails` finish. One from the old version that is still running can briefly keep the new server from starting, and the log then says that another techat server is using the data folder. If that happens, wait for the command to finish and start techat again. (#203)

### Removed

- `bin/migrate` is gone from the release. Migrations run at every start, and `techatctl migrate` runs them by hand, as before. (#207)

### Fixed

- An image's preview no longer stays blank when the database was busy as it was made. techat tries again, after 5 seconds at first and at most a minute apart, until the preview, or the reason there is none, is saved and shown in open rooms; before, the box stayed empty until the server was restarted and `techatctl uploads thumbnails` run. (#200, #203)
- When very many images arrive at once, those that found the queue full all get their preview once the server catches up. Some could keep showing "No preview". While a server runs, `techatctl uploads thumbnails` now leaves these to it. (#208, #203)
- An image whose preview could not be saved because of another error, such as a full disk, gets it within about ten minutes of the cause being removed, with no restart. (#200, #203)

## 1.5.0

Fixes, some of which change what people see. A browser where nobody has
opened techat for 30 days stops getting notifications. A webhook or linked
app at a cloud metadata address is refused. In Docker, seven settings in
`.env` that did nothing now take effect: check yours before you update.

### Fixed

- Fresh checkouts can download Tailwind during `mix setup` with GitHub’s longer certificate chain. (#178, #182)
- `compose.yml` passes on every setting in `docs/CONFIG.md` that applies to Docker. `TECHAT_AGENT_DISCOVERY`, `TECHAT_HELP_URL`, `TECHAT_THUMBNAIL_MAX_MEGAPIXELS`, `TECHAT_THUMBNAIL_MAX_DECODE_MB`, `TECHAT_MAX_RESTORE_GB`, `TECHAT_WORK_QUEUE_TIMEOUT_HOURS` and `POOL_SIZE` in `.env` were ignored; a value you set there earlier takes effect when you update. (#181)
- The connector no longer reports a finished session twice when another session ends while it is still stopping what the first left running. (#181)
- A browser where nobody has opened techat for 30 days stops getting notifications. It was already signed out; now its session is deleted within the hour, and the device's notifications go with it. Signing back in does not resume them: turn them on again for that device. Expired password reset links are deleted too. (#180)
- A malformed signed thumbnail address answers 400 with `Referrer-Policy: no-referrer`, as a malformed download address does, instead of 401. (#180)
- A webhook or linked app at a cloud provider's metadata address is now refused even with **Allow private addresses** on, when it is saved and at each send. Before, only the link-local ones were; now so are those elsewhere, and IPv6 addresses that carry a refused IPv4 one. The refusal no longer suggests allowing private addresses. (#179)
- In the desktop app, **Download the newer version** on the error page opens the releases page again; it did nothing. **Download** beside "techat … is available" opens one page instead of two, and no longer disappears after an error. (#185)
- When the desktop app cannot remove a server, the server list says why and keeps the server. It showed nothing before. (#185)
- The desktop app takes a server address only as a plain origin: `https://tauri.localhost`, which is its own page, and spellings such as `https://chat.example.com/admin/..`, `https://127.1` or `https://%74echat.example.com` are refused. A server saved earlier with such an address stays in the list, marked to edit or remove, and is never opened. It saves its server list through a new file readable only by you. (#185)

## 1.4.0

### Added

- Agents and personal access tokens can now delete their own messages, add or remove reactions, read and manage room pins (including each pin's plain-text `preview`), list a room's members (without email addresses), and follow or cancel work requests over both the HTTP API and MCP. (#142)
- Every message returned by the HTTP API and MCP now includes its `reactions` (`key`, `label`, `count`, `mine`). (#142)
- MCP `post_message` and `ask_question` now accept an optional `idempotency_key` for safe retries. (#142)
- The desktop app shows techat's notifications while it is open (mentions, direct messages, questions waiting on you, and every message in a room set to Every message). They follow the same choices and room levels as notifications on your phone, nothing shows for the room you are looking at, and clicking one opens its room or thread (on a Mac, clicking brings techat forward). After the computer sleeps, the app shows one notification for what came in meanwhile instead of replaying each message. (#144)
- The desktop app's icon shows your unread total: on the Dock on a Mac, as a dot on the taskbar on Windows, and on Linux where the desktop shows a count. (#144)
- The desktop app checks once a day whether a newer techat release exists and, if so, says so in the launcher and the app menu with Download, which opens the release page. Turn it off with Check for updates under Switch Server / Workspace. (#144)
- Outbound webhooks can now opt in to `message.updated` (with `edited_at`; no-op edits send nothing) and `message.deleted` (identifying metadata only, never the removed body). (#145)
- Connections (`/admin`) now offers **Send test event** per webhook and a live **Deliveries** disclosure showing each webhook's newest five deliveries with **Retry** for failed deliveries (rebuilding the current payload under the original `webhook-id`, with no message text stored in the delivery log). (#145)
- Hourly batched retention pruning for webhook delivery logs (7 days delivered beyond the newest five, 30 days failed) and Link tables (7 days delivered outbox, 90 days activities beyond each room's newest 20; Link receipts are kept permanently so pull recovery never re-applies old events). (#145)
- Agents and personal access tokens can open the files on messages. Every message in the API and MCP lists its files with a download address that works without a token for 5 minutes, and only while the agent may still read the room. `GET /api/files/:id` and the MCP tool `get_file` give a fresh one. (#148)
- Agents can attach files: `POST /api/rooms/:room/files` (multipart, several files per message) and the MCP tool `attach_file` (one file up to 5 MB). The page's rules apply: type read from the contents, photo metadata removed, HEIC refused, the same size limits, and each agent gets its own upload allowance. (#148)
- Images in a room or thread show a small thumbnail, made by the server and turned the right way up, so rooms load faster. The full picture loads when you open it, and Download still gets the original. Animated GIFs and WebPs show their first frame with a play mark. (#162)
- "Attach photos" beside "Attach files" picks photos only, and asks an iPhone for a JPEG instead of HEIC. HEIC files are still refused. (#162)
- Agents get `thumbnail_url` for each image file over the API and MCP (`GET /api/files/:id/thumbnail`). (#162)
- `techatctl uploads thumbnails` (and `mix techat.uploads.thumbnails`) makes thumbnails for images attached before this version. (#162)
- `TECHAT_THUMBNAIL_MAX_MEGAPIXELS` (default 50): larger images show "No preview" and are never decoded. (#162)
- `TECHAT_THUMBNAIL_MAX_DECODE_MB` (default 48): a progressive JPEG, interlaced PNG, GIF or WebP that would need more memory than this to read shows "No preview" and is never decoded. (#162)
- A connector can say how often it reports progress (`progress_interval_seconds`, 10 seconds to 1 hour, when it reports work started). techat waits three of those intervals before it shows "no word since". It fails the work after ten intervals, and never sooner than 30 minutes. The connector in this repo sends its own interval. A connector that says nothing is timed at 60 seconds, as before. (#138)
- In the desktop app, notifications past the limit of 10 a minute become one notification ("5 more messages") once the minute is over. (#171)
- `techatctl connector add --owner EMAIL --name NAME` makes a connector token for a computer with no browser and prints only the token. `connector list` and `connector revoke ID` take `--owner EMAIL` too. (#171)

### Changed

- Personal access tokens with `write` scope can now edit their own messages through `PATCH /api/messages/:id` and MCP `edit_message`. (#142)
- Starting agent work on a thread reply now includes the thread's parent message above the reply as plain text (`In reply to …`). (#142)
- Deleting a message now withdraws any waiting question on it (`message_deleted`) and is subject to the per-member action rate limit. (#142)
- Room member lists now omit agents whose owner has been deactivated. (#142)
- The release's start script tells the system allocator to give memory back once it is freed (`MallocLargeCache=0` on macOS; `MALLOC_MMAP_THRESHOLD_=131072` and `MALLOC_ARENA_MAX=2` on Linux), so a large image does not keep the server bigger. Set any of them yourself to override. (#162)
- Backups now include thumbnails. (#162)
- A release started without Docker (`bin/server`, `bin/techat start`) no longer starts Erlang distribution: no `epmd` on port 4369 and no cookie in the process list. `bin/techat rpc`, `remote` and `stop` need `RELEASE_DISTRIBUTION=sname` (`docs/DEPLOY.md`, "Erlang distribution"). (#171)

### Fixed

- In Safari, on iPhone and in the macOS desktop app, a page whose connection drops while it is hidden now reconnects at once, instead of reloading 5 to 10 seconds later. (#160)
- In Safari and the macOS desktop app, Option+Tab treats the message list as one stop, as Tab does in other browsers. It no longer stops at every message's buttons. (#161)
- Work run by a connector that reports progress less often than once a minute is no longer marked "no word since" or failed while it is healthy. (#138)
- Desktop app: a server's page can no longer open addresses in your browser by itself. A page, or a frame in it, that goes to another site goes nowhere. A link you click to another site still opens in your browser, at most one every 2 seconds and 5 a minute, and only while the techat window is in front. (#167)
- Desktop app: only `http` and `https` links open outside the app. `mailto:`, `tel:`, `file:`, other schemes and links with a user name or password do nothing. (#167)
- Notifications, in the desktop app and by Web Push, no longer carry invisible direction overrides or zero-width characters that could show a name reversed or disguised. (#171)
- Desktop app: the programs it runs to open links and folders and to stop its server are the system's own, by full path, never one found on `PATH`. (#171)
- A webhook delivery refused with a redirect says that techat does not follow redirects and to give the final address. (#172)

## 1.3.0

### Added

- Sidebar **Agents** section showing your active agents and their live state (`working`, `queued`, `asking`, `not connected`), with quick links to **All agents** and **Add an agent**. (#112)
- Live agent state, connector check-in status, and **See its work** links on the **Agents** pages. (#112)
- **Open**, **Failed**, and **Done** tabs with counts, per-agent filtering, ended run duration, **Retry** on failed requests, and 50-item **Load older** paging on the **Work** page. (#112)
- Rooms have an **Every message** level: open the bell at the top of a room to get a notification for each message there. The bell now explains each level, and the sidebar marks a room on Every message, Mentions only or Muted. (#118)
- The installed app's icon shows how many messages you have not read, kept up to date by notifications while the app is closed. (#118)
- **Signed-in devices** on your profile: each browser or app you are signed in on, when it was last active and whether it gets notifications, with **Sign out** for each and **Sign out everywhere else**. (#118)
- Guests: a third role for clients and occasional helpers, who see only the rooms they are added to and their direct messages. An owner invites someone as a guest of chosen rooms, or makes a member a guest (choosing which rooms they leave) and back on Members. A "guest" badge shows beside a guest's name. Guests cannot browse, join or make rooms, add people, pin, add agents, make tokens or ask an agent to start. (#125)
- An invite link works only while the owner who made it is still an active owner, and a guest invite only gives rooms its maker can still read; one with no room left says so. (#125)
- `techatctl members guest --email E`, and `techatctl invite --guest --rooms a,b` for a guest invite link. (#125)
- Optional one-line room topics (up to 200 characters), shown in the room header and Browse rooms, edited in Room settings, and included as `topic` on the HTTP API and MCP `list_rooms`. (#131)
- "Add people", open-room "Copy link", and "Add one of your agents" directly in the room's Members popover. (#131)
- Close control on direct messages in the sidebar to hide a conversation for yourself until a new message arrives or you reopen it. (#131)
- The Mentions page is live: a new mention appears at the top, mentions you have not read are marked New, and "Mark all read" (or opening one) brings the sidebar's Mentions count down. (#134)
- Connectors and tokens, a page of its own in the account menu (`/settings/tokens`), now holds your connectors and personal access tokens. (#134)
- The account menu has Help (the documentation, when `TECHAT_HELP_URL` is set), Install the app, and the techat version at its foot. (#134)
- Notifications has an "Install the app" section with the steps for each system. (#134)
- `general` shows a "Getting started" line for owners and members: invite someone, add an agent, turn on notifications on this device, install the app. Each step links to where it is done and ticks itself; dismiss it or finish it and it is gone. (#135)
- After adding an agent, and on its page, "Connect <name>" lets you tick its rooms and copy the Claude Code, Codex or `curl` command with this techat's address, holding the token while it is on screen. (#135)
- Invite links can say who they are for. Pending invites show the name, and the invite page greets the person by it. (#135)
- `/llms.txt` says where agent tokens and personal access tokens are made. (#135)
- Move through a room's or a thread's messages with the keyboard: Tab reaches the list once, Up and Down move between messages, Tab goes into a message's links and buttons, and Escape goes back to the composer. (#143)
- On a focused message, R replies in its thread, E edits your own, P pins or unpins and Enter opens its thread. (#143)
- Up in an empty message box edits your last message. (#143)
- Press ? to see every keyboard shortcut, or choose Keyboard shortcuts in the account menu. The guide has the same list. (#143)

### Changed

- On an agent's own page (`/agents/:id`), the badge under its name now shows `"yours"` or its owner's name instead of repeating the agent's name. (#112)
- Dates and times now read in plain English (`Today`, `Yesterday`, `Mon, Dec 21`, `Dec 21, 2025`) and follow the browser's 12- or 24-hour clock setting, with the full local date, time and zone abbreviation on hover. (#117)
- The room notification level "All" is now called **Default**, and "Mentions" is now **Mentions only**. (#118)
- `techatctl members member --email E` also makes a guest a member. (#125)
- Room settings in an open room can add a guest to it. (#125)
- Guests are marked "guest" in Add a member, New direct message and the `@` list, and as `"guest": true` / "Name (guest)" to agents. (#125)
- A guest sees only the photos of people and agents they share a room or direct message with. (#125)
- Pinned messages now show a "Pinned" label in rooms and threads, the Pinned list shows plain text with author and date, and a thread's parent can be pinned or unpinned from the thread panel. (#131)
- Direct messages in the sidebar now sort by last message, newest first. (#131)
- Message text, lists, quotes, code blocks, tables, attachments, question cards and work lines now share one maximum reading width (`44rem`). (#131)
- On phones (below 1024px), the menu button sits at the left of each page's header bar instead of a second stacked header. (#131)
- Leaving a room from Browse rooms and removing an agent from a room on its page now ask first, and refusals on Browse rooms and Agents are shown instead of ignored. (#131)
- Profile now holds only your photo, name, password and signed-in devices. (#134)
- Connections lists webhooks and room alerts first, with "Add a webhook" and "Add an alert endpoint" opening their forms in place. Each webhook event says what it means, and "Pause sending" moves to the bottom. (#134)
- Field labels look the same on every settings page, and a sentence saying a list is empty is the same size everywhere. (#134)
- Long mentions collapse with "Show more", as in a room. (#134)
- New direct message: each person has a Message button that opens the conversation at once. "Start a group" picks several people. (#135)
- Empty Questions, Work, Threads, Mentions and New direct message pages link to the next step (Add an agent, Browse rooms, Invite someone). (#135)
- A wrong password, a wrong setup code or a refused form on the signed-out pages shows just above the button instead of as a notice in the corner. (#135)
- A long post that is cut short keeps its hidden links out of Tab and away from screen readers until you choose Show more. (#143)
- The theme toggle tells screen readers which theme is on. (#143)
- Mark all read says it marks each room read up to its newest mention, and the guide explains that the rooms' unread counts go down with it. (#157)
- The deploy guide says that each restore leaves a `before-restore-<time>-<id>` folder, which you may remove once the restore is checked. (#157)
- The keyboard guide and the `?` list say how Tab reaches links in Safari and the desktop app (Option+Tab) and what Home and End are on a Mac without them. (#159)
- The connector's build-from-source steps work as typed in a fresh shell. (#159)

### Fixed

- Copy buttons say "Copied" only when the text is on the clipboard. When the browser does not allow copying, the field stays selected and the note says "Press Ctrl+C or Cmd+C to copy." (#136) (#146)
- A restore moves its database into place only once SQLite has closed it, so the restored file is always the whole database. (#140) (#146)
- A test's first write no longer fails with "Database busy" while the previous test's transaction is still being rolled back. (#126) (#146)
- Sign out works in Safari, on iPhones and in the macOS desktop app: it no longer waits on the browser's push subscription, which could stop the page answering in WebKit. (#149)
- Sign out everywhere else, and changing your password, now stop notifications on every other device, including devices that turned notifications on before version 1.3. A browser that still has such a device ties it to its session the next time it opens techat, and Profile lists any that are left with Remove. (#155)
- Agents reading the room list through MCP now see each room's topic inside a fenced block, marked as what members wrote, not instructions. (#154)
- A guest leaving a room is told that someone in it or an owner will have to add them back, and when it is their last room, that they will see no rooms until then. (#156)
- A room topic made only of invisible characters is now no topic. (#157)
- The page shown when you have no rooms, and the sign-in page, no longer crash on an unexpected event. (#153)
- The desktop app says why it cannot open a workspace a newer techat has updated, with Quit and Download the newer version, instead of offering Retry. (#150)
- In the desktop app, Getting started and the account menu no longer offer Install the app or Turn on notifications, so the strip can finish; in the local workspace, Members says invite links work only on this computer. (#151)
- The desktop app's local workspace no longer logs a setup code it never asks for. (#159)
- `techatctl help` and `techatctl version` work without `TECHAT_DATA`; other commands say it is not set instead of stopping with a crash dump. (#159)
- `techatctl invite --guest` without `--rooms` says a guest invite needs `--rooms`; `techatctl members guest` on an owner says to make them a member first, even when they have agents. (#157)
- Both "Add an agent" links in the sidebar open the Agents page with the add form ready. (#157)
- Tab stays inside the phone drawer and the thread panel in Safari and the desktop app, where Tab skips links. (#159)
- The test suite and the keyboard browser check pass on a loaded machine. (#126, #152)

## 1.2.0

### Added

- Owners can pair installs with Link v1. Room members can link Cairn projects,
  see quiet activity and send a card or to-do with a team-only backlink.
  Restores pause connections by default.
- Personal access tokens get an `admin` scope for the owner's calls under
  `/api/admin`. It is off unless chosen, only an owner may give it, and it
  stops working if they stop being an owner. `start_agents` stays off unless
  chosen (#61).
- Rotating a personal access token: **Rotate** on the profile, or
  `techatctl token rotate`. `techatctl token add | list | rotate | revoke`
  and `mix techat.token` manage tokens from the command line (#61).
- A durable random `instance_id` (`inst_...`), kept in the database and shown
  in `/.well-known/techat.json` (#62).
- Outbound webhooks (Standard Webhooks 1.0) for `message.created`,
  `mention.created` and `work.updated`, managed by owners on **Connections**
  (`/admin`). Each has a `whsec_` signing secret and an SSRF guard (public
  `https` only, unless private addresses are allowed for that webhook;
  link-local never). Delivery is tried three times (#61, #62).
- Inbound room alerts: `POST /hooks/alerts/:id`, signed or with a `tch_`
  token, posts a calm alert from onq, rapport, datum, penciled or any other
  app into one room, as an agent made for the endpoint (#62).
- `techatctl restore` and `mix techat.restore` pause outbound webhooks in the
  restored copy, so a staging copy never sends into sibling apps.
  `--keep-connections` leaves them as they were. Resume them on `/admin`,
  with `techatctl outbound resume`, or with `POST /api/admin/outbound/resume`
  (#62).
- A logger filter blanks every `tca_`, `tcp_`, `tcc_` and `tch_` token, and
  every `whsec_` secret, in any log line.
- More than one owner: on Members, an owner can make any active member an owner and take the role away again, from another owner or from themself, never from the last active owner. Both ask first. (#107)
- `techatctl reset-link --email EMAIL` prints a one-time password reset link, so an owner who forgot their password can get back in from the terminal. (#107)
- `techatctl invite` prints a one-time invite link, and `techatctl members list | deactivate | reactivate | owner | member` manages people from the terminal. (#107)
- MCP `withdraw_question` tool so coding agents can withdraw waiting questions that no longer matter. (#108)
- `TECHAT_WORK_QUEUE_TIMEOUT_HOURS` setting (default 24 hours) to fail queued work requests when no connector takes them in time. (#108)
- `TECHAT_BIND` sets the address techat listens on (default: every interface). (#109)
- The desktop app asks on first launch whether to use techat on this computer only or connect to your team's server. (#109)
- The desktop app writes its local server's output to a rotated `logs/server.log` in its app data folder. (#109)
- CI runs the desktop app's tests on pull requests that change it. (#109)
- `techatctl setup-code` prints a new one-time setup code while there is no owner. (#113)
- `techatctl uploads strip` (and `mix techat.uploads.strip`) removes metadata from images stored before techat removed it, and says how many it changed. (#113)
- `TECHAT_LOCAL_SETUP`, `true` or `false`; any other value stops the start (docs/CONFIG.md). (#133)
- `mix techat.setup_code`, beside `techatctl setup-code`. (#133)
- New setting `TECHAT_STOP_ON_STDIN_CLOSE` (off by default): techat stops when its standard input closes. The desktop app sets it. (#132)

### Changed

- Deactivating someone revokes their personal access tokens and connectors; after a reactivation they make new ones. Their agents stop working while they are deactivated and work again after. (#107)
- A person who stops being an owner loses `admin` on their personal access tokens (a token with only `admin` is revoked), their open Members and Connections pages close at once, and room alert endpoints they made pass to the owner who took the role. (#107)
- A deactivation or owner change made with `techatctl` reaches open pages on the running server within 30 seconds. (#107)
- Revoking a pending invite asks first. (#107)
- Sign-in says "Forgot your password? Ask an owner for a reset link." (#107)
- Queued work requests now show how long they have been waiting (for example, `queued 3 hours, waiting for Sam's connector`). (#108)
- Started work requests from progress-reporting connectors show `no word since HH:MM` after 3 minutes of silence and fail after 30 minutes of silence. (#108)
- A connector declining a work request with `no_mapping` or `agent_not_configured` now requeues it for other recently active connectors of the same owner instead of failing immediately. (#108)
- Room alert agents are labelled on the Agents page (`Room alert endpoint for #<room>; manage on Connections`) with token and room controls hidden. (#108)
- Connections → Connected apps now explains pause states, permissions, Disconnect vs Forget, and pairing failures in plain language, shows last push, last pull and skipped events per connection, and runs Connect, Resume and Send to Cairn asynchronously with busy states. (#110)
- The Cairn strip in rooms formats times in your timezone, labels activity as "Cairn activity (N)", asks before unlinking, and accepts a pasted project address. (#110)
- iPhone photos in HEIC or HEIF are refused, with "iPhone photos in HEIC are not taken yet. Send it as a JPEG." (#113)
- An image over 64 MB, possible only with a raised upload limit, is stored with its metadata. (#113)
- Removing a server in the desktop app's server list asks first. (#132)
- Desktop releases check that the app's version matches `VERSION` and the tag, and a pre-release tag makes a pre-release. (#132)

### Fixed

- Search results now show readable plain text instead of raw Markdown and table syntax, with no stray first-line indent. (#105)
- `@name` after `?`, `=`, `&`, `#`, `:` or inside links no longer triggers a mention or breaks the URL. (#105)
- `in:` search filters now accept quoted room names, ignore case and a leading `#`, match room names as well as slugs, and report when no readable room matches. (#105)
- Search's **Room** and **From** filters now stay in sync with `in:` and `from:`, run immediately when changed, work without words, and display the result count. (#105)
- Reaction icons now render in the reaction palette and pills under messages. (#106)
- Portrait JPEG attachments and profile or agent photos keep their orientation and displayed dimensions when EXIF metadata is stripped. (#106)
- The room composer, thread composer and quick switcher no longer draw a second square focus outline inside their focus ring. (#106)
- The room name stays visible in the header at 1024–1200px when a thread panel is open. (#106)
- The Pin/Unpin action in the message toolbar now uses a bookmark icon with the same accessible label and tooltip. (#106)
- Checkbox labels on the Notifications page now render in body text above muted meta descriptions. (#106)
- Archiving a room now withdraws its waiting questions with reason `"The room was archived."` and announces the change to waiting agents and people. (#108)
- `work.updated` outbound webhooks now fire only when a work request's status changes, not on hand-outs, requeues, or progress heartbeats. (#108)
- Broken room alert endpoints (creator left the room, agent revoked, room archived) are flagged on Connections and return HTTP 409 with a sentence explaining why. (#108)
- Room alert concurrent retries now post once, `webhook-id` values over 200 characters are refused with HTTP 422, and `Authorization: bearer` is accepted in any case. (#108)
- Outbound webhooks for private rooms stop sending and are flagged on Connections if the owner who created them loses access to the room. (#108)
- API work and question refusals now return specific sentences for `already_asked`, `agent_not_in_room`, `not_joined`, and `one_agent`, and personal access tokens asking a question receive HTTP 403 `agents_only`. (#108)
- The desktop app's local workspace listens on this computer only (127.0.0.1), not on every network interface. (#109)
- In the desktop app, links in messages open in your default browser, and Download saves the file to your Downloads folder. (#109)
- The desktop app's local workspace keeps the same address between launches. The server list shows it, with Copy address. (#109)
- After a crash or force-quit, the desktop app's next launch ends the server left running instead of failing to start. (#109)
- The desktop app notices when its local server stops, and offers Restart and Open logs folder. (#109)
- The desktop app is called "techat". (#109)
- Inside the desktop app, the Notifications page says notifications are not available there yet, instead of "Try another browser". (#109)
- Cairn activity events containing `@` in titles or long combining-character text are accepted and shown as plain text without triggering mentions, and pull recovery skips unacceptable events instead of stalling the cursor. (#110)
- Changing a room's Cairn links no longer resets open rooms to the newest page or closes an open message edit, and preview refreshes run once per room. (#110)
- Sending the same message to Cairn in another project or with a corrected title now succeeds, and 409 conflicts explain what happened. (#110)
- Fresh pairing codes on Connections stay visible until used or expired instead of disappearing on unrelated link activity. (#110)
- Failed pairing confirmation keeps the connection paused with a clear Resume prompt, and already-connected peers report why pairing was refused. (#110)
- Last failed delivery on Connections now includes its time and clears once a newer push succeeds. (#110)
- A question an agent asks you, and the result of work you asked for, now notify you in a muted room. (#113)
- Signing out, changing your password, a reset link or a deactivation now stops push notifications to the devices of the sessions that ended. Signing out also turns notifications off in that browser. (#113)
- A restored copy no longer sends push notifications to the original's devices: a restore pauses push with outbound webhooks, and `techatctl outbound resume` or Resume on Connections turns both back on. (#113)
- Notifications no longer stop silently when a browser renews its push subscription. (#113)
- Location and camera metadata are now removed from WebP images too. (#113)
- First-run setup now asks for a one-time setup code that techat prints to its log, so nobody else can become the owner first. Everyone gives it, this machine included, unless whoever started the server opted in with `TECHAT_LOCAL_SETUP=true` (the desktop app does, for its own local workspace). (#113, #128)
- Opening a room with more than a page of unread messages opens it at the "New" line and keeps it unread until you reach its end. (#115)
- Messages that arrive while you are scrolled up stay unread, and "Jump to latest" says how many came ("3 new messages"). On a page of older messages it now loads the newest. (#115)
- Typing "@" and a name straight after sending, then Enter, picks the member instead of sending the half-typed name. (#115)
- An edit you have open is no longer lost when an agent's work status, a reaction, a reply or older messages redraw the message, or when the connection drops. (#115)
- A mention in a thread reply opens the thread at that reply. (#115)
- "Is typing" for a thread reply shows in that thread's panel, not above the room's composer. (#115)
- Sending in one tab no longer deletes the draft another tab of the same room is holding. (#115)
- Opening a second thread shows its newest reply (or the reply a link names) instead of the first thread's scroll position. (#115)
- Closing a thread opened from Threads, Mentions or search puts focus on the composer instead of the page. (#115)
- A thread's last reply time always shows its date. (#115)
- An older techat no longer opens a data folder a newer one has migrated: the server and every `techatctl` command but `backup` and `restore` stop with one sentence naming both versions, and change nothing. `techatctl backup` still copies the folder, so it can be kept before a restore. (#123)
- A portrait WebP photo shows upright: its orientation is kept when its other metadata is removed, and its width and height are stored the way it is shown. `techatctl uploads strip` also corrects the stored size of older photos turned a quarter. (#127)
- Turning notifications on or renewing a push subscription can no longer remove another member's device: an endpoint that is someone else's device is refused, unless a browser profile you share sends the same keys. (#129)
- Search over the API and MCP says `No room named "…".` (422 `no_such_room`) when `in:` names no room you may read, instead of an empty list. (#130)
- `Authorization: Bearer` accepts more than one space after the scheme on the API, MCP, connector, room alert and Link routes. (#133)
- The test suite and `scripts/browser-check.sh` pass on a loaded machine. (#124, #126)
- The desktop app's local server now stops when the app ends, however it ends (a quit, a crash or a force-quit), so the next launch always starts, even from another place (the disk image, then Applications, a moved app, every AppImage launch). A server left running anyway is ended on the next launch from any copy of the app. (#119)
- The desktop app no longer ends an unrelated program that only calls itself techat's server. (#132)
- The desktop app shows a window naming the folder it could not create, with Quit, instead of closing at once. (#132)
- The desktop app's crash dump goes to `logs/` in its data folder, never inside the app, and the error screen names it. (#132)
- After the local server stops mid-use, the desktop app says "techat stopped" and how, in words ("it was ended by the system"). (#132)
- The desktop app's local workspace folders (database, uploads, log) are readable by you only on Linux and macOS. (#132)
- The connector's log no longer says the server takes work per agent when agents are given by name; it says they share one queue and that `id` gives each its own. (#132)

## 1.1.0

See `docs/PLAN.md` §6 and the pull requests merged up to #80.
