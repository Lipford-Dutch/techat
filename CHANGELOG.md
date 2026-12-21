# Changelog

What changed in each version of techat. The version is in `VERSION`.

## Unreleased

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
