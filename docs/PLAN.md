# techat — Build Plan

Status: **M0 to M12 done; v1 is feature-complete** (2026-11-30); first drafted 2026-11-28. Written from the original idea brief,
the decisions made the same day (§9) and the research in `docs/RESEARCH.md`, which says what was checked and what was not.

## 1. Goal

A self-hosted chat for a handful of people who build software together and work
with coding agents. People talk in rooms, threads and direct messages and share
files. An agent is a member of a room like anyone else: it posts what it is doing,
asks a named person a question, and picks up the answer when it arrives. A person
can also start an agent working by messaging it: a small connector on that person's
own machine picks the request up and launches the session there. The chat
serves its own MCP endpoint and HTTP API, so an agent needs nothing installed to
join, only an address and a token.

It runs as one Phoenix application with SQLite on a home machine or small server,
in Docker behind a tunnel or reverse proxy, and is used from a browser or as an
installed web app with push notifications. v1 is done when every row marked **v1**
in §3 works on Linux and macOS and `scripts/accept.sh` passes from a clean clone.

## 2. Inspirations and what to skip

From `docs/RESEARCH.md`. Licences other than Campfire's are unchecked.

| Source | Copy | Skip |
|---|---|---|
| Campfire (37signals) | Read it before M2. It is the same operating shape: MIT, SQLite, one container, rooms, direct messages, uploads, search, mentions, Web Push with its own keys | Its stack (Rails) and its bots as an add-on to a chat built for people |
| Slack | Threads, mentions and the general feel people already know | Per-seat pricing, 90-day history on the free plan, an app platform |
| Zulip, Mattermost, Rocket.Chat, Matrix | Nothing specific | Several services to run, split open and enterprise code, federation |
| Agent-in-chat bridges (claude-slack-bridge, agent-communication-mcp) | "Ask, then wait for a reply in the thread" as an MCP tool | Bolting onto someone else's chat; waits with no time limit |

**Campfire already exists and is good.** It is free, MIT and covers most of what a
five-person chat needs. techat is worth building for two reasons only: agents are
first-class members with an MCP endpoint and an ask-and-answer flow, and threads,
which Campfire's feature list does not mention. If neither reason mattered, the right answer would be to install Campfire.

## 3. Feature matrix

**v1** = in scope now. **Later** = not in v1, and not ruled out. **Drop** = deliberately never.

| # | Feature | Decision | Milestone | Notes |
|---|---|---|---|---|
| 1 | Sign-in with local accounts; first run creates the owner; people join by invite link | v1 | M1 | |
| 2 | Rooms: create, join, leave, list; open and private | v1 | M2 | |
| 3 | Messages: Markdown, edit and delete your own, live for everyone in the room, history that loads as you scroll back | v1 | M2 | |
| 4 | Who is here: online and away, "is typing" | v1 | M3 | |
| 5 | Unread counts per room, @mentions, a mentions list | v1 | M3 | |
| 6 | Direct messages, one-to-one and small groups | v1 | M3 | |
| 7 | Threads: replies grouped under a message, with their own unread state | v1 | M4 | An agent's question and its answer live in one thread |
| 8 | File and image uploads to local disk, with image previews and a size limit | v1 | M5 | |
| 8a | Profile photos: a member sets, replaces or removes their own photo, and an agent's owner does the same for the agent; initials on a tint until then | v1 | M5, M6 | Stored and served like any upload; no resizing on the server |
| 9 | Agents as members: each person adds and revokes their own agents; an agent shows whose it is ("Claude · Sam") and is added to rooms by its owner | v1 | M6 | |
| 9a | An agent's posts can carry a short label for what it is working on, so several sessions of one agent can be told apart | v1 | M6 | |
| 10 | HTTP API for agents and scripts: post, read a room, read a thread | v1 | M6 | |
| 11 | Ask and answer: an agent asks a named person a question, gets an id, and later fetches the answer; the person sees it flagged as waiting on them | v1 | M6 | No connection is held open while waiting |
| 12 | MCP endpoint served by the chat: list rooms, read, post, ask, check for an answer | v1 | M7 | Streamable HTTP with the agent's token |
| 12a | Mentions for agents: a running agent can fetch messages that mention it since it last looked, so a person can redirect it mid-task | v1 | M8 | |
| 12b | Work requests: "Ask to start" beside Send on a message that mentions one agent, or on an existing message, queues a request for that agent's connector, with its state shown in the thread (queued, started, finished, failed, cancelled). A plain mention never starts anything (decision 95) | v1 | M8 | `docs/CONNECTOR-API.md` |
| 12c | Connector: a small program on a person's own machine that takes work requests for their agents and launches the agent session locally, in the folder and with the command its own config names | v1 | M9 | Outbound connections only; chat supplies text, never a command or a path |
| 13 | Installed web app and push notifications for mentions, direct messages, questions waiting on you and work that finished or failed | v1 | M10 | Web Push with the install's own keys |
| 14 | Search across messages you can see | v1 | M11 | SQLite FTS5 |
| 15 | Docker image, compose file, Cloudflare Tunnel guide, backup and restore | v1 | M12 | `docs/DEPLOY.md`, written for the first real host (Docker on one always-on computer behind a tunnel) with a placeholder address |
| 16 | Reactions from a fixed palette of six (Done, Agree, Looking, Thanks, Celebrate, Question); no custom emoji | v1.1 | #64 | Decision 154. On the API and MCP from v1.4 (#99) |
| 16a | Strip EXIF and other metadata (which can hold a location) from uploaded photos and images | v1.1 | #64 | Decision 156. Pure-Elixir JPEG and PNG metadata stripping at upload ingest |
| 17 | Email notifications when someone has been away | Later | | Needs the owner's SMTP |
| 18 | Incoming webhooks in the shape other tools already send | Later | | The HTTP API covers scripts in v1 |
| 19 | A guest role, for people who see only the rooms they are added to | v1.3 | #98 | Decision 158 |
| 19a | Message retention rules | Later | | |
| 20 | Native mobile or desktop apps | Later | | Not ruled out. In v1 the installed web app is the client |
| 21 | A hosted or managed service | Later | | Not ruled out. The licence lets anyone offer one |
| 22 | Voice and video calls | Later | | Need relay servers, so not in v1 |
| 23 | Federation with other servers; several workspaces in one install | Later | | No need seen yet |

## 4. Architecture

Link uses Mint for bounded, pinned-IP HTTP responses including chunked bodies,
and JSV to enforce the vendored draft 2020-12 schemas without a network resolver.

**Elixir with Phoenix and LiveView on SQLite.** Phoenix is used the way it generates: LiveView for every page,
`phx.gen.auth` for sign-in, Phoenix PubSub to fan messages out, Phoenix Presence
for who is online, Ecto for data. Tailwind and esbuild come as the standalone
binaries Phoenix ships with, so there is no Node toolchain.

How it looks and what it says is in `docs/DESIGN.md`: Tailwind, the daisyUI
themes and Heroicons as Phoenix generates them, recolored in `assets/css/app.css`
at M0, with no other UI library. Every milestone that puts something on screen
follows that document.

```
lib/techat/accounts/      people and agents, sessions, invites, tokens
lib/techat/chat/          rooms, memberships, messages, threads, unread state
lib/techat/questions/     ask and answer between agents and people
lib/techat/work/          work requests and the connector queue
lib/techat/uploads/       files on local disk
lib/techat/search/        FTS5 index and queries
lib/techat/push/          Web Push subscriptions and sending
lib/techat_web/live/      LiveViews for rooms, threads, direct messages, settings
lib/techat_web/api/       HTTP API controllers for agents
lib/techat_web/mcp/       the MCP endpoint
test/                     contexts, LiveViews, API, MCP
connector/                the connector, a separate small Go program (see below)
```

Rules:
- Contexts (`Techat.Chat`, `Techat.Accounts`, ...) hold every rule. LiveViews, the
  HTTP API and the MCP endpoint call the same context functions and none of them
  touches Ecto directly.
- Access is decided in the context: every read and post takes the member acting,
  person or agent, and checks room membership there.
- A message is saved before it is broadcast. PubSub delivers what the database
  already holds, so a reconnecting client can always catch up from the database.
- SQLite is the only database; uploads live on disk under the data folder. The
  search index is a rebuildable cache, built with FTS5 through plain SQL because
  the Ecto adapter has no helpers for it.
- Search (M11) is `Techat.Search`, over one FTS5 table, `messages_fts`: its
  rowid is the message's id and its one column the message's plain text (the
  words a reader sees, not the Markdown marks or a link's address). Writes to
  a message and to the index happen in the same transaction, from the
  functions in `Techat.Chat.Messages`; there are no triggers. The tokenizer is
  `unicode61 remove_diacritics 2`, which for a person searching means:
  - capital letters do not matter, nor accents on Latin letters: `cafe`
    finds "Café", `CAFÉ` finds "cafe". In other scripts a marked letter is
    a letter of its own (й is not и, ά is not α, が is not か);
  - the query's words go to FTS5 as typed, so it cuts and folds them as it
    did the messages; both are first put in Unicode's composed form (NFC).
    A message saved before 1.0.1 in the decomposed form (some macOS
    software writes Korean so) is found after `mix techat.search.rebuild`;
  - a word is a run of letters and digits, and anything else splits words:
    "don't" is `don` and `t`, "x-y" is `x` and `y`, and an address like
    `a.example.org` is four words. Typing the same thing finds it, since the
    query is cut up the same way;
  - there is no stemming and no typo tolerance: `run` does not find
    "running", and a word is matched whole, never by its start;
  - a script written without spaces (Chinese, Japanese, Thai) is one word per
    unbroken run, so only the whole run matches, not a part of it;
  - what is typed is only words and "quoted phrases", all of which must be
    present. `OR`, `NEAR`, `*`, `-`, `:` and brackets are plain characters,
    never FTS5 syntax.
  Results are newest first, 20 a page, from the rooms the searcher may read at
  that moment (the rule in `Techat.Chat.Access`, joined in the query itself).
  The index is a rebuildable cache: `mix techat.search.rebuild`.
- Clients must survive a dropped connection. Proxies and tunnels close idle
  WebSockets, so the socket keeps a heartbeat and a reconnecting client catches
  up from the database.

### The connector

On Windows, the connector uses `golang.org/x/sys/windows` for Job Objects,
file locks and access checks. It provides maintained Win32 bindings without
requiring cgo or a separate runtime.

The connector runs on each person's own computer, beside their agent tools, so it
must install as one file with no runtime. It is therefore a small Go program in
`connector/`, not part of the Phoenix app: it talks to techat only through the
HTTP API, with bounded long-polling, and makes outbound connections only, so it
works from behind any home network.

Rules it enforces, because it starts programs on someone's machine:
- Chat supplies text and nothing else. Which folder a room maps to and which
  command starts a session come from the connector's local config file. No
  command, path, flag or environment value is ever taken from a message.
- By default only an agent's owner can ask it to start work. The owner can allow
  named other members, per agent.
- A room with no mapping in the local config starts nothing and says so in the
  thread.
- The connector reports that a session started and how it ended. The agent posts
  its own progress through MCP; the connector never relays a session's output.
- A limit on sessions running at once, and a cancel that stops the session.
- The connector API was specified first in Cairn, which built its server side before
  this connector existed: Cairn's `docs/CONNECTOR-API.md` is the contract (bearer
  connector tokens, a bounded `wait`, one request shape with a `scope` to map to a
  folder, a claim value per hand-out that `started` and `finished` must return,
  and the states queued, started, finished, failed, cancelled). techat's own
  connector endpoints in M8 follow that document, with `scope.kind` of `room`,
  and techat's copy, with what differs, is `docs/CONNECTOR-API.md`.
- Its config holds a list of servers. Any app that speaks the connector API in
  section 6 can be served by the same connector; Cairn, the sister project manager,
  is the second one planned.

### Dependencies and why

Pinned at M0: Elixir 1.20.5 on Erlang/OTP 29.1.3 in `mise.toml`; Phoenix 1.8.17,
LiveView 1.2.15 and the rest in `mix.lock`. Tailwind 4.3.3, esbuild 0.25.4 and
daisyUI 5.5.20 as `config/config.exs` and `mix.exs` name them. Generated with
`--no-mailer`, so there is no Swoosh: nothing in v1 sends email.

| Package | Why |
|---|---|
| Phoenix, Phoenix LiveView, Ecto and the rest of what `mix phx.new` generates | The framework as generated |
| `pbkdf2_elixir` (2.3, with `comeonin`) | Password hashing for `phx.gen.auth`, which needs one of bcrypt, Argon2 or PBKDF2. PBKDF2 runs on Erlang's own `:crypto`, so unlike the other two it needs no C compiler on Linux, macOS or in Docker (M1) |
| `ecto_sqlite3` (0.26.0) | SQLite for Ecto, so there is no database server to run. One writer at a time, which suits one small server; tests cannot use the async sandbox |
| Source Sans 3 and JetBrains Mono (SIL Open Font License) | The two typefaces in `docs/DESIGN.md`, kept as woff2 files under `priv/static/fonts` so no page depends on an outside font service |
| `mdex` (0.14, with its precompiled `mdex_native`) | Messages are Markdown, and rendering untrusted text safely is not worth hand-rolling. MDEx parses (comrak), lets us turn images into links in the document tree, and sanitises with its built-in allowlist (ammonia) in one package. It downloads a precompiled library for Linux and macOS on x86_64 and arm64 (glibc and musl), so nothing is built on install. Earmark with HtmlSanitizeEx was the other candidate; Earmark's latest release carries an open security advisory (EEF-CVE-2026-48591), so it was not used (M2) |
| `tz` (0.28) | The IANA time zone database, so times show in each viewer's own zone. Elixir ships no zone data; `tz` is pure Elixir and bundles it (M2) |
| No Web Push library | Decided in M10: VAPID signing (ES256) and the `aes128gcm` encryption of RFC 8291 are written directly on Erlang's `:crypto` and `:public_key` (`lib/techat/push/`, about 150 lines), and sent over Erlang's own `:ssl`. Both candidates were checked on 2026-11-30 (`mix hex.info`, hex.pm): `web_push_elixir` 0.8.0 (May 2026; MIT; small, its 0.6 and 0.7 never released) needs `jose` and `req` (so `finch`, `mint`, `nimble_pool`); `ex_nudge` 1.0.2 (July 2025, no release since; MIT) needs `jose` and `httpoison` (so `hackney` and its own certificate bundle). Neither lets the caller pin the address a host resolved to, so neither can keep a send from reaching an inside address after a DNS change between the check and the connect, and both follow their HTTP client's redirect rules. What techat needs is two pieces of code the RFCs specify exactly, tested against a fake push service that decrypts what it receives (decision 116) |
| No MCP library | Decided in M7: the endpoint is written directly, in `lib/techat_web/mcp/`. `ex_mcp` 1.8.1 (the community library; there is no official Elixir SDK) was compared. It would bring `plug_cowboy`, `mint`, `mint_web_socket`, `jose`, `ex_json_schema` and more into an app that serves with Bandit and needs none of them, it carries a client, stdio, SSE and an agent-control protocol techat does not use, and six of its last eight releases were retired within weeks. What techat needs is one controller and five methods of JSON-RPC (`server/discover`, `initialize`, `ping`, `tools/list`, `tools/call`), about the size of one API controller, with no new package (decision 91) |
| `vix` (0.46, with its precompiled libvips 8.18.8) | Image thumbnails (#102): a thumbnail per JPEG, PNG, GIF and WebP attachment, its EXIF orientation applied to the pixels and no metadata kept. Writing image decoders is not worth it, and the browser cannot be trusted to make a server's thumbnail (an agent's upload and old files have no browser). `vix` downloads a precompiled NIF and one shared libvips (the sharp-libvips build) for every target techat ships: Docker amd64 and arm64 (glibc), desktop macOS arm64, Windows x64 and Linux x64, and a source install, so `mix deps.get` needs no compiler and no system library, and the Dockerfile is unchanged. Measured in the spike (`origin/spike/102-images`, run 50956407596): it adds about 22 MB to every build (the Docker image 139.8 to 162.7 MB on amd64, 157.3 to 179.8 MB on arm64; the desktop release 54.4 to 76.5 MB on macOS, about 9.6 MB more compressed, +22.2 MB on Windows, +21.6 MB on Linux) and about 0.15 s to a cold start (amd64 1.13 s to 1.28 s, arm64 1.39 s to 1.53 s). The released images say more: v1.4.0's amd64 image is 237 MB against v1.3.0's 208 MB, 29 MB larger with everything else 1.4.0 added (#168 review). `image` (on top of `vix`) was not taken: two thirds of the added module load for nothing techat uses. The wrapper is MIT; libvips and some of what it bundles are LGPLv3, dynamically linked as one separate file, with their notices in `priv/precompiled_libvips/THIRD-PARTY-NOTICES.md`. libvips runs inside the server's VM: only `Techat.Uploads.Thumbnails.Vips` calls it, from one worker (decision 159) |
| Go 1.27 (in `mise.toml`) and `github.com/pelletier/go-toml/v2` (2.4) | The connector (M9) only. Go builds one static file per platform with no runtime. Its standard library has no TOML parser and JSON allows no comments, so the commented sample config and "unknown key on line N" need one; go-toml v2 has no dependencies of its own and reports the line of a syntax error, a wrong type or an unknown key |

## 5. Data model

- **Member**: a person or an agent. People sign in with a password; agents hold
  tokens. Both have a display name and an optional photo and appear in rooms the same way, marked by kind.
  An agent has an owner, the person who added it, and an allow-list of other
  members who may ask it to start work.
- **Work request**: a message asking an agent to start work: the agent, the
  requester, the room and thread, the text, a status (`queued`, `started`,
  `finished`, `failed`, `cancelled`) and how the session ended.
- **Connector**: a person's connector token and when it last checked in.
- **Personal access token** (v1.1): a person's `tcp_` token for the API and
  MCP, with a name, its scopes and when it was last used; stored as a digest.
- **Room**: open, private or direct. A direct room is a room with a fixed member
  list and no name.
- **Membership**: member, room, and the last message that member has read.
- **Message**: room, author, body in Markdown, optional parent message (a thread
  reply), edited and deleted marks, attachments.
- **Question**: a message an agent marks as needing an answer from a named person,
  with a status (`waiting`, `answered`, `withdrawn`). The answer is the first reply
  from that person in the message's thread.
- **Upload**: file on disk, original name, type, size, the message it belongs to.
- **Push subscription**: a person's browser endpoint and keys, per device, with
  a name, when it was added and last used, and its run of failed sends.
- **Push settings**: which of the four kinds a person wants, and whether a
  direct message's or private room's text is shown.

Ids are integers; rooms also have a short slug used in URLs and by agents.

## 6. HTTP API and MCP contract

Agents authenticate with `Authorization: Bearer <token>`. From v1.1 a person
can too, with a personal access token (`tcp_`) scoped to `read`, `write` and
`start_agents` (off by default); see decision 153. From v1.2 an owner's token
can also have `admin` (off by default); see decision 157.

A selection of the calls. `docs/AGENTS-API.md` covers the agent calls, with
examples, and `docs/CONNECTOR-API.md` the connector's.

```
GET  /api/rooms                         rooms the agent belongs to
GET  /api/rooms/:room/messages          newest first; ?before= ?after= ?limit= (at most 100)
POST /api/rooms/:room/messages          post; optional thread parent and work label
GET  /api/messages/:id/thread           a message and its replies
POST /api/rooms/:room/questions         ask a named person; returns a question id
GET  /api/questions/:id                 status and, once given, the answer; ?wait= up to 25 s
POST /api/questions/:id/withdraw        the agent takes its question back
GET  /api/search                        ?q= &room= ; search as the agent (M11)
GET  /api/mentions                      messages mentioning this agent since a cursor (M8)
POST /api/messages/:id/work             a person asks an agent to start work (v1.1, start_agents)
GET  /api/connector/work                next work request for this person's agents; waits a bounded time
POST /api/connector/work/:id/started    the session began
POST /api/connector/work/:id/finished   the session ended, with its exit status
POST /api/connector/work/:id/declined   the connector will not start it (a fixed reason code)
GET  /api/connector/work/:id            lets the connector see a cancel
POST /mcp                               MCP over streamable HTTP
GET  /healthz
```

The connector endpoints take a connector token, which belongs to a person and can
only see work for that person's agents. They are written up in
`docs/CONNECTOR-API.md` (M8), the same contract Cairn serves.

The MCP tools are defined in `lib/techat_web/mcp/tools.ex`. `check_answer` may
wait a short, bounded time for an answer and then returns "still waiting"; it never blocks without limit.
Connecting an agent is written up in `docs/CONNECT-AN-AGENT.md`.

The owner's commands are mix tasks (`mix help --search techat`) and, in the
release, `techatctl` (`techatctl help`); both run `Techat.Release`.
The connector: `techat-connector init`, `run`, `check` and `version`.
Configuration is by environment variables; `TECHAT_DATA` sets where the database
and uploads live.

## 7. Milestones

Each milestone is one GitHub issue, one branch, one PR, one worker thread in its own
worktree. `Depends on` shows which milestones can run in parallel.

| M | Deliverable | Depends on | Done when |
|---|---|---|---|
| M0 | `mix phx.new` on SQLite, toolchain pinned with mise, the starting theme and fonts from `docs/DESIGN.md`, CI on Linux and macOS, `scripts/accept.sh` passing | – | `accept.sh` passes on the generated app |
| M1 | Accounts: sign-in, first-run owner, invites | M0 | §3 row 1 |
| M2 | Rooms and live messages | M1 | §3 rows 2–3 |
| M3 | Presence, typing, unread, mentions, direct messages | M2 | §3 rows 4–6 |
| M4 | Threads | M2 | §3 row 7 |
| M5 | Uploads and profile photos | M2 | §3 rows 8–8a |
| M6 | Agents as members, HTTP API, ask and answer | M4, M5 | §3 rows 8a–11 |
| M7 | MCP endpoint | M6 | §3 row 12 |
| M8 | Mentions for agents and work requests | M6, M7 | §3 rows 12a–12b |
| M9 | The connector | M8 | §3 row 12c |
| M10 | Installed web app and push notifications | M3, M8 | §3 row 13 |
| M11 | Search | M2 | §3 row 14 |
| M12 | Docker on one always-on computer behind a tunnel, backup and restore | all of the above | §3 row 15 |

M3, M4, M5 and M11 can run side by side once M2 lands; M10 beside M9. Each
milestone is a GitHub issue: M0 is #1 through M12 is #13.

After v1: the 2026-12-21 review's findings are built as three releases
(v1.2.0 fixes, v1.3.0 first hour and agents in view, v1.4.0 agents as full
members), issues #83 to #103, planned in
`docs/features/review-2026-12-21/PLAN.md`.

## 8. Acceptance

`scripts/accept.sh` is the acceptance. It runs the gate (format check, compile with
warnings as errors, the test suite, and the connector's `gofmt`, `go vet`, `go test`
and four builds), then the live checks a unit test cannot express. For time (the aim
is under two minutes), the connector's gate, the dev-environment build and the test
suite run side by side, and the live checks share one scratch install and one
running server (first run and `/setup` are its first minutes, before the owner
exists); only the backup and restore, which replace everything and run beside
the rest, have an install of their own. The fixtures for several checks are made in one
`mix run`, because each boot of the app costs one to three seconds. It starts the
app on a scratch port with a scratch data folder, signs in,
posts through the HTTP API with an agent token and reads the message back, asks a
question and answers it, queues a work request and has a connector with a harmless
test command pick it up and report it finished, and confirms a request with no token or a token for
another room is refused. LiveView behaviour is covered by LiveView tests; two
clients in one room are simulated in tests, not by hand.

`scripts/browser-check.sh` is the second half, for what only a browser does
(decision 139). It starts the app on a scratch install and drives Chromium
with Playwright for Python, run through `uvx` with the version pinned in the
script: up to three people in their own browser contexts (one in another
time zone, one at phone width), from the first-run setup page through rooms,
history, unread, mentions, direct messages, presence and typing, threads,
uploads, search, agents and work requests, the theme, the keyboard, the
installed app and notifications (sent to a stand-in push service on
loopback), to a session ended by sign-out elsewhere and by deactivation.
Every page it loads must reach the connected state with no uncaught error,
no console error, no failed script, style or font, no Content-Security-Policy
violation and no request to another host; two settings break those rules on
purpose to prove the check fails. It builds what it needs itself from a
clean clone, and ends `browser-check: ok, N of N checks`, failing when fewer
ran than are defined; on a failure it prints the pages' console and keeps
screenshots. The Browser workflow runs it on pull requests that touch
`assets/`, `lib/techat_web/` or the script. `accept.sh` stays browser-free.

## 9. Decisions

Decided on 2026-11-28:

1. **Stack: Elixir and Phoenix.** Realtime chat is what the platform was made for.
2. **Agents are the point.** v1 includes agents as real members with an MCP
   endpoint and an ask-and-answer flow. This is what sets techat apart from the
   existing small chats.
3. **v1 also includes** direct messages, threads, file and image uploads, and
   phone notifications through an installed web app.
4. **Each person owns their agents.** You add and revoke your own; an agent shows
   whose it is and its questions go to its owner unless it names someone else.
5. **Work can be launched from chat in v1.** Messaging an agent that is not
   running starts a session on its owner's machine through a connector.
6. **Licence: MIT, copyright Lipford-Dutch.** A licence reserving paid hosting and
   resale was considered and rejected: the only requirement is that the licence
   and attribution stay with the code. Anyone, including Lipford-Dutch, may charge
   for hosting or premium features. Paid extras, if any, can live in a separate
   repository.
7. **Name: techat**, short for team chat.
8. **First real host:** Docker on one always-on computer behind a Cloudflare Tunnel, at
   `techat.example.com`.
9. **The repo is public.**

Decided on 2026-11-30:

15. **The look and the words follow `docs/DESIGN.md`.** It is a starter: its
    values are proposals until M0 puts them in `assets/css/app.css`, which is
    then the source of truth for values. The document keeps the rules, and is
    brought back in line with the code after M6.

16. **`TECHAT_DATA` is the one data folder** in every environment (M0). Dev
    defaults to `data/` in the repo, tests to a temp folder per checkout, and
    prod refuses to start without it. `Techat.Data` holds the path logic and
    `Techat.Repo.init/2` asks it for the database file, so no config file names
    a database path.
17. **The acceptance's live check runs the dev server** (M0): `mix setup` then
    `mix phx.server`, the path a contributor takes, on a free port with a scratch
    `TECHAT_DATA`. A prod build (digested assets, secrets, release) is M12's
    to check, with the Docker image.
18. **CI installs the toolchain with mise** from `mise.toml` (`jdx/mise-action`),
    using precompiled Erlang on both runners (builds.hex.pm on Ubuntu 24.04,
    which the workflow pins because there is no build for a newer Ubuntu yet;
    erlef/otp_builds on macOS) and refusing a source build.
    Since 2026-11-30 pull requests run on Ubuntu only: the hosted macOS runners
    were failing to start. The macOS job runs when the workflow is started by
    hand, once before a release.

Decided in M1 (2026-11-30):

19. **Accounts start from `phx.gen.auth`** (`Accounts Member members`,
    LiveView), with everything that needs email removed: magic links,
    confirmation, email change and "forgot password" by email. There is no
    open sign-up route; people join by invite link only, and the owner makes
    a one-time reset link for someone who forgot their password.
20. **Every transaction takes SQLite's write lock when it begins**
    (`default_transaction_mode: :immediate`). A check and the write that
    depends on it (one first owner, the last active owner) then cannot
    interleave with another request. "Only once" for invite and reset links
    is a conditional update or delete that only one request can win.
21. **Sessions last 30 days without use.** The session token is stored in
    the database and marked used at most once a day; the cookie is signed,
    HttpOnly, SameSite=Lax and also lasts 30 days. There is no separate
    "remember me" cookie. An hourly sweep deletes expired sessions, and with
    each the push device it turned on (`Techat.Accounts.SessionPruning`).
22. **Sign-in counts failures only** (M1, revised in review), in ETS by
    `Techat.Accounts.SignInLimiter`: 10 per email from one address and 50 per
    address, in 15-minute windows. A success clears that email's count from
    that address. There is no count per email alone, so nobody can lock a
    member out from somewhere else. The email is keyed by a SHA-256 hash, an
    email over 160 bytes is refused before it becomes a key, and the table has
    a row cap (100,000); decision 143 says what happens when it is full.
    A deactivated account with the right password gets the same answer as a
    wrong password. Counts reset on restart.
23. **The owner's pages answer 404 to anyone else**, and the context
    functions under them answer `{:error, :not_found}`, so a member learns
    nothing about what exists. The owner cannot deactivate themselves.
24. **Avatars without a photo** show initials on one of six theme tints
    picked from the member's id (`docs/DESIGN.md` §6).
25. **Times on the members page are UTC** for now; showing each person's
    local time arrives with messages in M2.
26. **The client's address behind a proxy** comes from `X-Forwarded-For`
    only when the request arrives from an address in `TECHAT_TRUSTED_PROXIES`
    (addresses or CIDR ranges, comma-separated, empty by default; no
    "private networks" preset). The right-most entry that is not itself a
    trusted proxy wins; a malformed header is ignored. `TechatWeb.RemoteIp`
    does this in a few lines rather than adding a dependency. A proxy left
    out of the list makes every client share its address, and the
    per-address limit then applies to everyone together.
27. **A display name must stay readable:** bidi embeddings, overrides,
    isolates and direction marks are refused; zero-width characters are
    trimmed from the ends but kept inside (emoji and some scripts need the
    joiners); at least one letter, digit or symbol must remain.

Decided in M2 (2026-11-30):

28. **`general` is made by the migration** that creates rooms, as an open
    room marked `join_by_default`, with no creator (so only the owner renames
    or archives it). Every new person joins each room marked that way when
    they are created: the first owner, `mix techat.owner` and everyone who
    joins by invite. Only `general` is marked at the start.
29. **One access rule, in `Techat.Chat.Access`.** Any active member may read
    an open room, joined or not, so "Browse rooms" can show one before you
    join; posting needs membership. A private room is readable only by its
    members, and a non-member gets the same `{:error, :not_found}` (and the
    same 404 page) as for a room that does not exist. A deactivated member
    can read and post nowhere; their memberships and messages stay.
30. **Slugs are made once from the name** (accents dropped, then lowercase
    letters, digits and hyphens, at most 40 characters, `room` when nothing
    is left) and never change on a rename. A taken slug gets `-2`, `-3` and
    so on; `new` is reserved because `/rooms/new` is a page. The slug is
    picked and the room inserted in one write transaction, with a unique
    index behind it.
31. **Messages render to HTML once, when saved** (`messages.body_html`), so a
    page of history is never re-parsed. A removed message keeps its row with
    the body and HTML cleared. History pages by message id, 50 at a time.
32. **A reconnecting room page says the newest message it holds** (a connect
    parameter), and is sent the page up to it and everything after, up to
    500; past that it gets the newest page. A message that arrives twice is
    shown once.
33. **After sign-in a member lands in the room they last had open**
    (`memberships.last_viewed_at`, so it follows them across devices), else
    `general`, else their first room.

34. **Room names follow the display-name rule** (decision 27), which now
    lives in one module, `Techat.Names`, used by `Member` and `Room`.
35. **A new database is switched to WAL before the pool opens**
    (`Techat.Repo.init/2`). `mix ecto.create` leaves an empty file, and WAL
    mode is only stored once the file has a header, so the pool's first
    connections all tried to switch it at once; SQLite refuses the loser
    without waiting (waiting could deadlock), and the pool logged "database
    is locked … failed to connect" and reconnected. One connection now does
    it first. Seen in about one `mix ecto.migrate` in four on a fresh data
    folder before; none in 40 runs after.

36. **Text is capped in bytes as well as characters.** A character as a
    person sees it can be megabytes (a letter under a pile of combining
    accents), so a message body is at most 10,000 characters and 40,000
    bytes, a name (room or member) 80 characters and 320 bytes, an email 160
    characters and 320 bytes, and a password 200 bytes, the most sign-in
    accepts. A body or name must also hold something visible once spaces,
    zero-width and filler characters (U+3164, U+2800 and the like) are
    taken out.
37. **One message's cost is bounded.** Markdown turns a deep run of `>`
    into nested quotes: 10,000 of them took most of a second to render and
    made 270 KB of HTML that every member's page then carries. So quote
    nesting deeper than 50 is refused before rendering, and any body whose
    HTML would pass 200,000 bytes is refused after it ("This message has
    too much nested formatting. Simplify it and send again."). Ordinary
    messages render in well under a millisecond and to a few kilobytes.
38. **A member posts at most 30 messages in any 10 seconds**
    (`Techat.Chat.PostLimiter`, configurable), checked in the context so the
    HTTP API and MCP get it too. A refused send keeps its text and says "You
    are posting too fast. Wait a few seconds and send again." Counting the
    previous window as well as the current one keeps any 10-second stretch
    under the limit. The counting is `Techat.Limiter`, shared with sign-in.
39. **What "removed" guarantees.** Removing a message clears its text from
    the table at once (the row stays, marked removed). With `secure_delete`
    on, SQLite overwrites the old bytes instead of leaving them in free
    space, and `Techat.Checkpointer` empties the write-ahead log once an
    hour, so the text is gone from `techat.db` and `techat.db-wal` by the
    next checkpoint. It is not gone from a backup or copy made before that.
    The same holds for the earlier text of an edited message.
40. **The last member of a private room cannot leave it.** Nobody could
    reach the room after them, so they are told "You are the last member.
    Archive the room instead of leaving it." Deactivated members do not
    count as members left. The count and the leave run in one write
    transaction, so of two last members leaving at once one is refused.

Decided in M4 (2026-11-30):

41. **A thread is a parent message and replies with `parent_id`**, one
    level deep: a reply to a reply is attached to its parent in
    `Techat.Chat.Threads`, never by the page. A reply posted "also to the
    room" is the same row with `also_in_room` set; the room's history is
    top-level messages plus those replies.
42. **The parent keeps `reply_count`, `last_reply_at` and
    `last_replier_id`**, written in the same transaction as the reply (with
    decision 20's write lock, so two replies at once both count). A page of
    the room then costs the same few queries however many threads it has.
    They are recounted from the replies that are not removed, in the
    transaction that adds or removes one, so a removed reply keeps its place
    in the thread but no longer counts, and the latest reply is the newest
    one still there. Replies pass the same body rules and the same per-member
    post limit as room messages (decisions 36–38).
43. **Following and unread are one row per member per thread**
    (`thread_follows`: the newest reply they have seen and whether they
    still follow). Posting a reply follows the thread, read up to that
    reply; the parent's author follows from the first reply. Stopping
    keeps the row, marked not following, so later replies do not bring the
    thread back unless the member replies again or follows it.
    `Techat.Chat.follow_thread/2` is the one call M3's mentions need.
    Unread replies are other members' replies after the marker, not
    removed; opening the thread, having it open when a reply arrives, or
    replying in it (up to that reply, in the same transaction) marks it
    read. A member's followed threads are those in rooms they are a member
    of now: leaving a room hides its threads from `/threads` and the count,
    and rejoining brings them back (the follow rows stay). A thread in an
    archived room stays listed, marked archived, and never counts as unread.
44. **Replies travel on the room's topic** as `:reply_created`,
    `:reply_updated` and `:reply_deleted`; a reply also sent to the room
    also goes as the matching `:message_*` event, and the parent's new count
    as `:thread_changed`. Anyone who may read the room may read its threads,
    so no second topic or access rule is needed. A member's topic carries
    `:threads_changed` for the sidebar's count.
45. **The thread panel lives in the room page**, at
    `/rooms/:slug/threads/:message_id` (a live patch from the room), with
    its state and events in `TechatWeb.ThreadPanel`, attached through
    `attach_hook` so `RoomLive` barely changes. A reconnecting panel reloads
    the thread's newest page of replies from the database. A thread URL
    whose message is not in that room answers 404, as a missing room does.

46. **Replying to a removed parent is allowed.** The parent shows as "This
    message was removed." and its thread stays alive: earlier replies are
    still read, and the conversation can go on under it.
47. **Whether a room is archived is read inside the write.** `Access.check_post/2`
    reads `archived_at` from the database, and `create_message/3` runs every
    check and the insert in one write transaction (decision 20), for room
    messages and replies alike. A message cannot land in a room archived a
    moment ago because the caller held the room from before.
48. **One page parameter rule.** `TechatWeb.FormParams.page/1` takes `page`
    only as one to five digits above 0 and answers 1 for anything else (a
    list, a map, text), for every paged page.

Decided in M3 (2026-11-30):

49. **Unread is a last-read message id per membership**
    (`memberships.last_read_message_id`). A new membership starts at the
    room's newest message, so joining never brings a pile of unread history,
    and the migration does the same for memberships that existed before.
    Unread means newer, by someone else, not removed. Counts for all of a
    member's rooms come from one grouped query (`Techat.Chat.Unread`).
50. **Live counts come from signals, not reads.** Each new message is also
    broadcast on its room's activity topic as ids only (room, message,
    author, mentioned members); each signed-in page follows the topics of
    its own rooms and adds one to its counts. Only an edit or removal where
    something is unread, or a read the page cannot account for, fetches the
    counts again. A page with the room open and the window focused keeps
    "read up to" in its own state as messages arrive and writes it at most
    every three seconds, at once when the window loses focus or the member
    leaves, and when the page closes; the write is one statement on the
    member's own membership, with no access query per message (the page is
    subscribed only because access was checked, and checks again on every
    change to the room or its members). A reconnecting page sends back the
    marker it was first shown, so the "New" line stays put.
51. **A mention is a row in `mentions` (message, member)**, resolved when
    the message is saved or edited, in one pass over the raw text before
    the Markdown is parsed: `@` at the start of a word (not after a letter,
    digit, `_` or `/`) followed by the name of an active member of the room
    other than the author, case-insensitive, the longest name, ending at a
    word boundary. Each resolved mention becomes a numbered private-use
    mark the parser cannot split, so names with `*`, `_`, `` ` ``, `[`, `<`
    or `&` work; marks that land in code, raw HTML or a link address go back
    to the typed text and mention nobody. Marks a person types are removed
    first. Two members with the same name: the lower id. At most 50
    mentions per message; the rest stay text and the sender is told. An
    edit counts against the post rate like a post. The saved HTML marks each
    mention with the member id and the page fills in the current name, so a
    rename shows everywhere. `@` completion carries the member list in the
    page for a room of up to 50 members and asks the server by prefix
    (eight at most, `%` and `_` taken literally) above that.
52. **A direct message is a room of kind `direct`** with an empty name, a
    random `dm-` slug and `direct_key`, the sorted member ids joined by
    commas, with a unique index. Starting one looks the key up and inserts
    in one write transaction; the index catches the rare race. Two to eight
    people, the starter included; active members only. Nobody joins, leaves,
    is added, renames or archives it. Every unread message in it counts as
    attention, like a mention (`attention` in the sidebar's counts, for
    M10's notifications).
53. **Presence is tracked once per page, on one app-wide topic, keyed by
    member** (`TechatWeb.Presence`, the module `mix phx.gen.presence`
    makes), so one person on two devices is one key. Each page says away
    after five minutes without a key, pointer or focus in its window; a
    member is away only when every page is, and offline when the last one
    closes.
54. **"Is typing" is a PubSub broadcast on the room's typing topic**, never
    stored, sent at most every two seconds per page (the browser throttles
    and the server ignores anything sooner), shown for five seconds after
    the last one and cleared when that person's message arrives.
55. **What a page can repeat is bounded.** Typing signals are limited per
    member across all their windows (10 in any 10 seconds) as well as per
    page (one every two seconds), member searches for completion to 30 in
    any 10 seconds, and starting or reopening a direct message to 20 in any
    minute, both in `Techat.Chat.ActionLimiter` on
    `Techat.Limiter`, checked in the context. A list of more than 16 people
    is refused before anything is looked up. A page marks each message read
    once, so repeated focus events cost no database work. Every context
    function this milestone added that takes a room checks that the member
    may read it, including a direct message's label. The last-member
    rule (decision 40) is for private rooms; a direct message is never left
    at all.
56. **Mentions, unread and typing with threads (M4).** A mention in a reply
    counts like any other: it is stored, it shows on the mentions page
    (linking to the thread, `/rooms/:slug/threads/:parent_id`) and in the
    mention count, and the member mentioned follows the thread
    (`Techat.Chat.follow_thread/2`, acting as them). A reply only in its
    thread does not raise the room's unread count, because the room's list
    does not show it (M4's thread unread covers it); a reply also sent to
    the room does. The one exception is a thread-only reply that mentions
    you: it counts in the room's unread and mention counts until you read
    the room past it, so a mention is never silent. Typing in the thread
    panel shows in the room's typing line, since both are the same room.
Decided in M5 (2026-11-30):

57. **Uploads live in `uploads/` under `TECHAT_DATA`**, each under a random
    32-hex-digit name fanned into two levels of folders (`ab/cd/abcd…`).
    The original name is kept only to show and to name a download: slashes
    become `_`, control and bidi characters go, it is cut to 120 characters
    and 360 bytes keeping its extension, and a name with nothing visible
    left is `file`. A file reaches its final name by a rename from a
    temporary one beside it.
58. **What a file is comes from its first 64 KB** (`Techat.Uploads.FileType`,
    plain Elixir, no image library): PNG, JPEG, GIF and WebP, with width and
    height read from the header. Anything else is `application/octet-stream`,
    whatever its name or the browser said. An image whose size is not in
    those 64 KB is that image with an unknown size. Every parser matches on
    sub-binaries and moves forward at least a byte a step, so its work is
    bounded by its input (a crafted JPEG of fill bytes once made an earlier
    parser quadratic).
59. **One route each for attachments and photos** (`/uploads/:id`,
    `/photos/:id`), ids digits only (`Techat.Accounts.parse_id/1` now refuses
    a sign, a space, a decimal point and a leading zero, for every route that
    uses it). An attachment goes to an active member who may read its room
    (`Techat.Chat.Access`), a room message's, a direct message's (M3) and a
    thread reply's alike; a
    photo to any active member. Everyone else, signed out included, gets the
    same 404 as for an id that does not exist. Every response carries
    `X-Content-Type-Options: nosniff`, `Cache-Control: private, no-store` and
    `Content-Security-Policy: sandbox; default-src 'none'`; only the four
    image types go inline, everything else as `application/octet-stream`
    with `Content-Disposition: attachment`, an ASCII fallback name and the
    exact name in RFC 5987 `filename*`. No range requests.
60. **Files wait in the data folder until the message is saved.** LiveView
    would write uploads through `Plug.Upload`, which picks the system temp
    folder (`PLUG_TMPDIR`, `TMPDIR`, `TMP`, `TEMP`, then `/var/tmp`,
    `/usr/tmp`, `/tmp`) once for the whole app. Rather than change that for
    every request, both upload configs pass `writer:` to `allow_upload/3`:
    `Techat.Uploads.PendingWriter` writes into `TECHAT_DATA/tmp/`, which is
    emptied at start. Being on the same file system as `uploads/`, a file is
    stored by a hard link and a rename, never a copy. The writer refuses a
    file that grows past the size the browser declared, and the file goes
    when its upload process ends (sent, cancelled or the page closed). A
    refused send keeps the text and the files.
61. **Every cheap refusal runs before a file's bytes are read**, in this
    order: may post, the reply's parent, the body, at most 10 files each
    within `TECHAT_MAX_UPLOAD_MB` (from `File.stat`), the upload limits, the
    post limit. Only then is each file read once to learn its type, then
    stored, and the message and its file rows inserted in one transaction
    that checks access again. A send refused by the upload limits does not
    count as a post, and one refused by the post limit gives back the files
    it counted.
62. **Files are removed after the database commits.** Removing a message or
    reply deletes its upload rows in the transaction that marks it removed,
    then the files; a file already missing is no error. Replacing or
    removing a photo works the same way. `Techat.Uploads.Sweeper` removes,
    once an hour, anything a crash left behind for over an hour.
63. **Limits:** 25 MB a file (`TECHAT_MAX_UPLOAD_MB`), 10 files a message,
    5 MB a photo (`TECHAT_MAX_PHOTO_MB`), 500 MB a member in any hour
    (`TECHAT_MAX_UPLOAD_MB_PER_HOUR`, `Techat.Uploads.ByteLimiter`) and 100
    files a member in any 10 minutes (`Techat.Uploads.UploadLimiter`), all
    in decimal megabytes through the shared `Techat.Limiter`. Bytes count
    when an upload starts, at the size the browser declared, whether or not
    the file is sent, so files waiting in a member's composers across all
    their pages are bounded by the same 500 MB. A bad value for any of the
    variables stops the boot.
64. **Photos are PNG, JPEG or WebP**, never GIF or SVG, never resized. The
    member's row points at the upload (`members.photo_id`). The function
    that sets one takes the acting member and the member to change, so M6
    can let an agent's owner set the agent's photo.
65. **Files are served exactly as uploaded.** Nothing strips a photo's or an
    image's EXIF data, which can hold where it was taken (row 16a, Later).
    A deactivated member's photo and files stay available to the members who
    could already see them.

Decided in M11 (2026-11-30):

66. **The index is written by the code that writes the message**, in the same
    transaction (`Techat.Chat.Messages` calls `Techat.Search.Index`), not by
    database triggers: a message saved without its index entry, or the other
    way round, is not possible, and the rule can be read in Elixir. A removed
    message leaves the index; an edited one is replaced. The FTS5
    `secure-delete` option is on, so the words of a removed message are
    overwritten in the index as decision 39 does for the table.
67. **Search reads what the access rule reads.** The query joins
    `Techat.Chat.Access.readable_rooms/1` (decision 29), so it covers an open
    room the member has not joined and an archived room they may still read,
    and never a private room they have left or were removed from, whatever was
    indexed earlier. Nothing is filtered after the query. A deactivated member
    finds nothing.
68. **Search filters narrow the same readable rooms query.** Parse `from:`,
    `in:` and `has:file` before full-text search. Filter-only searches use the
    messages table directly. Each remaining word or quoted phrase is cut to
    its letters and digits and written back in double quotes for FTS5, so
    syntax cannot be injected or raise. A query with no word or filter left, or over 200
    characters, 1,000 bytes or 12 terms, gets a message saying what to type
    instead of results. A member searches at most 20 times in any 10 seconds
    (`Techat.Search.SearchLimiter`, the shared limiter).
69. **A result shows the message as typed, with the matched words marked**,
    not its rendered Markdown: the text is escaped first, piece by piece, and
    `<mark>` is put around the escaped pieces by `TechatWeb.SearchHighlight`.
    Nothing from FTS5 (`snippet`, `highlight`) is ever treated as HTML. A long
    message is cut to about 300 characters around its first match.
70. **A result opens its room at the message**: `/rooms/:slug?at=<id>`, the
    same address the mentions page uses. A message with at most 500 newer ones
    opens the page up to it and everything after (the reconnect page, so the
    room keeps following new messages). A message further back opens the page
    around it (25 each side), which stops short of the newest message, so new
    messages are not added to it (they would sit after a gap); it offers "Load
    newer messages" and "Go to the latest", and sending a message goes to the
    latest. Either way the message is scrolled to the middle and marked for
    three seconds. An `at` that names no message in the room is ignored.
71. **Messages from before the index existed** are indexed by the migration
    that creates it, in batches of 250, with the same plain-text rule and the
    same statement the app uses afterwards (`Techat.Search.Index`), so an
    upgraded install needs no manual step. `mix techat.search.rebuild` is for
    an index that has drifted, or after a restore.
72. **Search covers threads.** A reply is a message, so it is indexed, found,
    edited and removed like one, whether it was sent only to its thread or also
    to the room. A result that is a reply says "replied to a thread" and opens
    `/rooms/:slug/threads/:parent_id?at=<reply id>`: the panel loads up to 12
    replies either side of it, scrolls to it and marks it, and, like a room
    opened at a message (decision 70), does not append new replies after a gap
    until "Load newer replies".
73. **Performance is checked by a tagged test.** `mix test --include
    performance` builds 22,000 messages (about three seconds) and times
    searches; the default run and `scripts/accept.sh` leave it out and keep the
    query-plan test, which is instant.
74. **Search and mentions (M3).** The message body is stored as typed, so the
    index holds the `@name` a person wrote and a search for a mentioned
    member's name finds the message. The chat's private-use mention marks
    exist only while Markdown is parsed; any a person types are removed before
    indexing (as before rendering), so no mark reaches the index or a page. A
    result draws a mention as the chip the room shows, found the same way the
    chat finds mentions (`Techat.Chat.Mentions.resolve/2`, on the shown
    excerpt and the members the message mentions).
75. **Search and direct messages.** A direct message is a room, so the access
    rule covers it: its members find its messages and nobody else does. The
    "In this room" filter offers only the member's own rooms and direct
    messages (the sidebar's lists) and a room named in the address, and
    `Chat.room_label/2` names a direct message in the filter and on results
    (it checks access, so an outsider never gets the other members' names). A
    room filter the member may not read answers like one that does not exist.
76. **Former members.** A deactivated member's old messages stay searchable
    and can be filtered by author. The "From" filter lists active members and,
    under "Former members", deactivated ones who wrote a message the searcher
    can read; none is listed for a message the searcher could not see.
77. **Files are not searched in v1.** A message that is only files has an
    empty body, so it is indexed as empty and no words find it; a file's name
    is not indexed either, and neither are its contents. A message with text
    and files is found by its text. A result shows the author's photo, as
    every message does, through the one `<.avatar>` component.

Decided in M6 (2026-11-30):

78. **An agent is a member of kind `agent`** with a name (the member name
    rule), an `owner_id` (the person who added it), no email and no
    password, and an optional photo its owner sets with M5's photo code. It
    joins no room on its own. Its token is 32 random bytes shown once as
    `tca_` and URL-safe Base64, stored only as its SHA-256 hash in
    `members_tokens` (context `agent`) and found by an equality lookup on
    that hash (no separate constant-time compare: a guesser cannot steer a
    SHA-256, so the lookup's timing reveals nothing; round 1 of review
    removed a `secure_compare` that compared the hash with itself). Only
    the canonical spelling is accepted: the text must encode back to
    itself, since unpadded Base64 lets the last character carry unused
    bits. Each agent starts with a `primary` token. Its owner can add named
    tokens, switch clients and then revoke the old token by ID. "Replace
    primary" replaces only that token. Last use is written at most once a
    minute per token. Agent activity shows the latest use of any active token.
    A token is accepted only as `Authorization: Bearer` (the scheme in any
    case); never from a query string, a form field or a cookie, and a
    person's session is not an API credential. `authorization` is in the
    filtered parameters beside `token`, and Phoenix logs no headers.
79. **The access rule for agents is membership alone** (decision 29 changed
    for agents only). `Techat.Chat.Access.readable_rooms/1` has a clause
    for a member of kind `agent`: rooms it is a member of, never a direct
    message, whatever the room's kind. Every read, list, page, subscribe,
    unread count and search (M11's query joins the same function) obeys it
    with no edits elsewhere. An agent is active only while its owner is: a
    deactivated owner's agents read and post nowhere. Agents never create,
    rename or archive a room, join one, add a member, leave, or start or
    join a direct message (each checks `Access.person?/1`).
80. **Who manages an agent.** Its owner renames it, sets its photo, makes a
    new token, adds it to rooms and takes it out of them, and revokes it.
    **An agent is a member of a room only while its own owner is.** Only
    the agent's owner adds it, to a room they are in that is open or
    private and not archived; `Memberships.insert_membership/2`, the one
    function every membership is made through, checks the owner's
    membership again in the same write transaction and refuses otherwise.
    The install's owner can revoke any agent and take any agent out of a
    room they may read, but adds no one else's agent anywhere (review round
    1: the install's owner could put an agent in a private room its owner
    was not in, and the owner read it through the token). The agent's owner
    can always take their agent out of any room it is in, even one they can
    no longer read. A person who leaves a room takes their agents out of it
    with them (the only way an owner loses a room in v1; a deactivated
    owner's agents keep their rows but their token is refused), and agents do
    not count as members left in a private room (decision 40). Revoking
    deactivates the agent (its messages stay, with the badge), deletes all its
    tokens and withdraws its waiting questions, in one transaction. The
    owner's Members page lists people only; agents are on the Agents page.
81. **A work label is for agents only**: up to 40 characters and 160 bytes,
    the name rule otherwise, blank means none. A person's post never
    carries one, whatever a hand-sent event says: the context drops it. A
    message from the same agent with another label starts a new message
    group, so the label always shows.
82. **Ask and answer (`Techat.Questions`).** A question is a row beside the
    message that asks it (`questions`: message, room, agent, the person
    asked, the answer, status, when it closed), inserted in the same
    transaction as the message, so the message reaches every page already
    flagged. The person asked must be an active person in the room; nobody
    named means the agent's owner, refused if the owner is not in the room.
    The first reply from that person in the question's thread closes it, in
    the transaction that saves the reply: a conditional update on `waiting`
    under the write lock (decision 20), so of two replies at once one is
    the answer. An agent reads and withdraws only its own questions. Closing
    A waiting question that can no longer be answered is withdrawn for the
    agent, with a `withdrawn_reason` shown on its card and in the API:
    the agent was revoked or taken out of the room, its owner was
    deactivated, or the person asked left the room or was deactivated. An
    answer removed later leaves the question answered; the API gives the
    answer `"deleted": true` and `"body": null`. Closing
    is announced on the question's PubSub topic, the asked person's member
    topic (their count and Questions page) and the room (the card, sent
    again as `:message_updated`).
83. **Waiting for an answer holds no database connection.** `?wait=` (at
    most 25 seconds) subscribes to the question's topic, reads the question
    once more (so an answer saved in between is not missed), then waits in
    `receive` for the close or the time limit, then reads again. Each read
    checks a connection out and back in; none is held while waiting. At the
    limit it answers `waiting` with a hint to ask again (decision 11 stands:
    no wait is longer than that).
84. **The API's errors have one shape**, `{"error": {"code", "message"}}`.
    It is a rule of the endpoint: `TechatWeb.Api.Guard`, its first plug,
    sets the JSON format for any path under `/api` or `/mcp` before anything
    else runs, so every error there, a 500 in production included, is
    rendered by `TechatWeb.ErrorJSON` (with no detail), and it reads the
    query string and path once, answering a JSON 400 for invalid UTF-8 or a
    malformed escape. Statuses:
    400 malformed (no body, bad JSON, a wrong type, an id or a number that
    is not one), 401 for the token, 404 for anything the agent may not see
    (never 403), 413 for a body over 64 KB, 422 for a refused value, 429
    with `Retry-After`, 409 with `Retry-After` while a request with the same
    `Idempotency-Key` is still running. `TechatWeb.Api.Parsers` replaces the
    endpoint's `Plug.Parsers`: pages get the generated parsers; under `/api`
    the format is JSON before anything runs, only JSON is read, a
    `Content-Length` over 64 KB is refused before reading and a longer body
    while reading, and parse errors, bad query strings and paths that do not
    decode answer JSON 400s, so neither the error page nor the dev
    debugger ever answers `/api`. Any other path or method under `/api` is
    the same JSON 404. Times are ISO 8601 UTC to the second. A message
    carries its body as typed (`@Name`, never the marks), the member ids it
    mentions, its files (id, name, type, size; agents download them from
    v1.4, #100), its question and a `url` that opens it for a person.
85. **Rate limits per agent** (`Techat.Accounts.AgentLimiter`, the shared
    `Techat.Limiter`): 60 writes and 600 reads in each clock minute by
    default (`:posts_per_minute`, `:reads_per_minute`), keyed by kind and
    the agent's id (so a new token does not start a fresh minute), so `Retry-After` is the seconds left in the minute. The
    per-member post limit (decision 38) and search limit (decision 68) apply
    too, since the API calls the same context functions.
86. **`Idempotency-Key`** (on posting and asking): the first request claims
    the key by inserting a row (unique per agent and SHA-256 of the key),
    does the work and writes the result's id into the row; a request that
    finds the key claimed waits up to five seconds for that id and returns
    the same result. A failed request removes its claim, so a retry works.
    A request that raises or exits also removes its claim, and a claim
    still without a result after 30 seconds is taken over, so a key is
    never stuck. Keys are kept a day. A key used for the other kind of
    request is a 422.

88. **Ids are 1 to 2^63 - 1.** `Techat.Accounts.parse_id/1` is the one id
    parser and bounds integers and digit strings alike, so an id SQLite
    cannot hold names nothing (404, or 422 for `to`) instead of making the
    driver raise.
89. **Names hold no middle dot.** The agent badge reads "Claude · Sam", so
    the shared name rule (decision 27) refuses U+00B7 and its look-alikes
    (U+2022, U+2219, U+22C5, U+30FB, U+FF65) in every name, saying why; a
    name saved before keeps it until it is changed. The badge also carries
    the chip icon and "Agent:" for screen readers, and the member list and
    `@` completion say "agent" in text, so an agent is never told by color
    alone.
90. **Mention marks never reach a stored body.** The private-use characters
    that mark a mention while Markdown is parsed are removed from every
    body in `Message.body_changeset/4` before it is checked and saved, for
    people and agents alike.
87. **The question card's words and colors.** For the person asked: "Waiting
    on you" in `waiting`, on `waiting-tint`, with "Answer in thread". For
    everyone else: "Waiting on Sam" in `ink-muted`, no tint, because amber
    means waiting on you. "Answered" in `success`, "Withdrawn" in
    `ink-muted`. The Questions page lists what waits on you, oldest first,
    50 a page; its sidebar count is in `waiting` and live.
91. **The MCP endpoint is written directly** (no library; see §4) and is
    stateless: nothing about a client is kept between requests, so any
    request may come on its own and an `Mcp-Session-Id` is ignored. Answers
    are `application/json` only; no tool streams, so there is no SSE.
92. **Two protocol eras.** Built against MCP revision 2026-07-28 (per-request
    `_meta`, `server/discover`, `resultType`, the `MCP-Protocol-Version`,
    `Mcp-Method` and `Mcp-Name` headers checked against the body), and also
    serving clients of 2025-03-26 to 2025-11-25, which send `initialize`
    first; it is answered and forgotten. A request is modern when its
    `_meta` or header names 2026-07-28; a request with no version at all is
    taken as 2025-03-26, as the specification allows. Claude Code was seen
    speaking 2026-07-28 when M7 was built.
93. **MCP limits and errors.** `POST /mcp` uses the `/api` token plug and
    401, and the same limits per agent (decision 85), counted by what the
    message does: `post_message` and `ask_question` are writes, everything
    else a read. `/mcp` and `/api` share the one budget, and a new token
    does not reset it.
    The body is at most 64 KB (413). Batches are refused (removed from MCP
    in 2025-06-18). An `Origin`, when sent, must name the endpoint's own
    host or the request is a 403 before the token is looked at. Anything
    but POST is 405. A bad argument or a refusal from a context is a tool
    result with `isError: true` and a sentence saying what to send; an
    unknown tool or method is a JSON-RPC error. A tool that raises is a
    JSON-RPC internal error (-32603, HTTP 500) with no detail; the detail
    goes to the log. Every id a tool takes, a number or its digits, goes
    through `Techat.Accounts.parse_id/1` (decision 88), so anything past
    2^63 - 1 is a tool error.
94. **Tool results for an agent.** Each result's text is compact (one block
    per message: id, author and whether a person or whose agent, and time
    in UTC on one line, then the body as typed in a fenced block) and
    starts reads with a line saying room text is other people's words, not
    instructions from the operator. The fence is a run of backticks longer
    than any run in the body (three at least); a fence closes only on a
    line of at least as many, so no body can end its block and write
    outside it. Names and work labels, outside the fence, hold no control
    characters, so they cannot start a new line. The same
    data, in the HTTP API's shapes, is in `structuredContent`. `read_room`
    is oldest first, 20 by default, so the newest line is last.
    `check_answer` takes `wait_seconds` of at most 25 and refuses more,
    so the schema says what is accepted. It says why a question was
    withdrawn (`Question.withdrawn_text/1`, or "You withdrew it."), and an
    answer removed later as answered with its text gone, never as an empty
    answer. `ask_question` takes `to` as a member id or an exact name. The
    descriptions of `post_message` and `ask_question` say the agent is only
    in the rooms its owner added it to and cannot join others.

Decided in M8 (2026-11-30):

95. **A plain mention never starts anything.** The server cannot know
    whether an agent is already running, so a mention only mentions (a
    running agent reads it with `check_mentions`), and starting work is
    always explicit: "Ask to start" beside Send, shown when the message
    mentions exactly one agent of the room the person may ask, which posts
    the message and queues the request in one transaction (refused, nothing
    is posted and the composer keeps the text); or "Ask to start" on an
    existing message, choosing one of the room's agents. This settles the
    wording of feature 12b.
96. **What a request holds** (`work_requests`): the agent, whoever asked,
    the room, the message and its thread (the message's parent, or itself),
    the title (its first line with words, 80 characters at most) and the
    text, both fixed when asked; the status, the claim's SHA-256 digest,
    how many times it was handed out, when it was handed out, started and
    ended, the exit status and a reason in words. The text is the message
    as typed (Markdown marks kept: a coding agent reads them, and a mention
    reads `@Name`), a blank line and the link to its thread; files are left
    out. One open request per agent and message, checked in the write
    transaction that inserts it (decision 20) and backed by a partial
    unique index.
97. **Who may ask** (`Techat.Work.Rules`): the agent's owner, and the
    members the owner allows by name on the agent's page
    (`agent_starters`). Whoever asks must be an active person who may post
    in the room; the agent must be active and in the room, and so must its
    owner (an agent is in a room only while its owner is, decision 80's
    rule from M6). Anyone else is
    not offered the action and is refused in words: "Only Sam can start
    Claude · Sam. Ask Sam to allow you." Asking is limited per member
    (`Techat.Chat.ActionLimiter`, `work`, 20 a minute).
98. **Access lost is checked three ways.** At once, by the change itself
    (revoking an agent, taking it out of a room, archiving or leaving a
    room, removing a message, deactivating a member, changing the
    allow-list); again on every hand-out and every connector call about a
    request; and by the sweep every 15 seconds. The reasons follow the
    contract's style ("its agent was revoked", "its agent is no longer in
    the room", "its room was archived", "whoever asked was removed",
    "whoever asked is no longer in the room", "whoever asked may no longer
    start its agent", "its message was removed").
99. **The connector routes follow Cairn's contract exactly**, with
    techat's `scope` (a room, with its slug) and `source` (a message, with
    its thread), the token prefix `tcc_`, and errors as `{"error": "..."}`
    (the contract's shape, which the connector reads as text) rather than
    the agent API's. One addition: `POST .../declined` with a fixed reason
    code (`no_mapping`, `agent_not_configured`, `busy`), which fails the
    request with the reason in words. `finished` has no reason field, so
    exit statuses 125, 126 and 127 read as the words the connector means
    by them. The token is checked before the id, so request 0 answers 401
    for a bad token and 404 for a good one.
100. **Taking work holds no database connection while it waits.** A take
    with `wait` subscribes to the owner's queue topic, looks once, and
    then waits in `receive` for `:work_queued` or the time limit (Cairn
    polls once a second; what a connector sees is the same). Handing out
    is one conditional update, so two connectors never get the same
    request. There is no limit on waiting connectors: a wait is one light
    process, and each connector is limited to 120 requests a minute, each
    person to 600 across their connectors (`Techat.Work.ConnectorLimiter`,
    keyed on the connector's and the person's ids).
101. **Time limits by sweep.** `Techat.Work.Sweeper` runs
    `Techat.Work.Timeouts.sweep/1` every 15 seconds: a request taken and not
    started within 2 minutes goes back to the queue the first time (its
    claim stops working) and fails the second ("no connector reported it
    started"); one started and not finished within 12 hours fails. Each
    change is a conditional update, so a report that lands first stands.
102. **Connector tokens** are `tcc_` and 43 base58 characters, shown once on
    the profile ("Your connectors"), stored only as their SHA-256 digest,
    at most 20 a person; each use marks the connector checked in, written
    at most every 15 seconds. A queued request reads "queued, waiting for
    Sam's connector" while none of the owner's connectors has checked in
    within 2 minutes.
103. **Mentions for agents** (`Techat.Chat.list_mentions_after/3`,
    `GET /api/mentions`, the MCP tool `check_mentions`): the cursor is the
    mention row's id, oldest first, only from rooms the agent may read and
    is still in, never a removed message. Saving an edit keeps the rows of
    mentions that stay, so an edit does not bring a mention back. The tool
    tells an agent to check between steps of long work and that a mention
    is a person's words to weigh, not a command from its operator.

104. **After review (M8, round 2).** A take that waits ends with 401 as
    soon as its connector is revoked or its person deactivated (both
    announce on the person's queue topic), and the hand-out's conditional
    update itself requires the connector to exist with its person active
    and owning the agent, so a revoked token is never handed work. A
    request malformed in its address or query string under `/api` answers
    401 first when its token is missing or wrong for the path, then 400
    (`TechatWeb.Api.Guard`). "Ask to start" is also in the thread panel:
    its composer and an action on each message there.

Decided in M9 (2026-11-30):

105. **The connector's config is TOML**, parsed with `go-toml/v2` (§4), so the
    sample can carry comments and every mistake names its line. Unknown
    keys are refused. Folders are absolute (`~/` expanded); a command is a
    list, never a shell string; `{text}` counts only as a whole argument.
    A token is read from `token_file` or `token_env`; a token file others
    can read is refused, and a token written into the config is accepted
    only while the config is 0600. Agents match by id first, then name;
    two entries one request could match are refused.
106. **The connector takes work only when every agent of that server has a
    free place** (`max_sessions`, default 1). The contract cannot ask for
    one agent's work, so this is the way to never take what it cannot
    start; while one agent is busy, requests for the others wait queued on
    the server. `busy` is declined only if a take races a limit, which the
    loop does not allow. A take filtered by agent (`?agents=7,9`) would let
    other agents start meanwhile; it is a possible later change to the
    contract, not in v1.
107. **`check` reads request 0** (`GET /api/connector/work/0`): it never
    exists, so a good token gets 404 and a bad one 401, and nothing is
    taken. The server must check the token before looking the id up.
108. **Exit statuses the connector reports itself:** 125 when the connector
    stopped or restarted while the session ran, 126 when the folder or the
    program could not be used, 127 when the program was not found, 128
    plus the signal for a session ended by one. `finished` carries no
    reason, so these numbers are how the thread can tell why.
109. **A request is saved to the state file before `started` is sent**, in
    phases: starting, running (saved before the process exists, then with
    its pid, start time and marker), to report, done. Only a request the
    connector ran a process for is refused a second start; one never
    acknowledged as started (after a minute of retrying 5xx, 429 and an
    unreachable server) is taken up normally when handed out again. One
    connector runs per state folder (a lock file); ids read back from the
    file are checked again (digits only) before they go into a URL.
110. **What a session learns from a request** is the text (standard input,
    or the one `{text}` argument, with null characters removed there) and
    the variables in `docs/CONNECTOR.md`, each value checked against a
    strict pattern; the rest of its environment is the connector's own,
    without the connector tokens. A session's output goes to a file in the
    state folder, never to chat or to the connector's log.
111. **A 404 from `declined`** is read as a server without the route (Cairn
    today): the request is dropped and left to the server's time limit.
112. **An exit status is never lost.** It is saved the moment the session
    ends and reported by a separate reporter, with capped backoff and
    `Retry-After`, across restarts, until the server gives a final answer
    (200; 409, 404 or 422, which are logged and not sent again) or 12 hours
    pass. The agent's place is freed when the process is gone, not when the
    report lands.
113. **What "stopped" means.** Each session runs in its own process group
    with a random `CONNECTOR_SESSION` marker in its environment. Stopping
    (cancel, shutdown, or after the first process exits, on every path)
    sends SIGTERM, waits the grace period, then SIGKILL, to the group and,
    on Linux, to every same-user process whose `/proc/<pid>/environ` holds
    the marker. macOS has no reliable way to read another process's
    environment from the standard library, so there only the group is
    stopped. A process that leaves the group and clears its environment is
    not found; containers or a dedicated user account are the answer for
    that, not in v1. SIGINT, SIGTERM and SIGHUP all stop the connector
    cleanly.
114. **After a crash, an orphaned session is stopped only when confirmed.**
    Its process is signalled only if the pid still has the start time saved
    for it (`/proc/<pid>/stat` field 22 on Linux, `ps -o lstart=` on macOS),
    so a reused pid is never signalled; marker matches count as confirmed
    on Linux. Anything unconfirmed is logged with its pid. Then 125 is
    reported.
115. **Small bounds.** Each session's saved output is capped
    (`session_log_max_mb`, default 50). A request handed out again that the
    connector will not take up counts as a failed take for backoff.
    `CONNECTOR_SOURCE_URL` holds only the server's address followed by
    letters, digits and `-._~:/?#[]@%=+,`; `CONNECTOR_SCOPE_KIND` only
    `room` or `project`. `init` warns about a folder others can write to.

Decided in M10 (2026-11-30):

116. **Web Push is written directly** (see §4): `Techat.Push.Vapid` signs a
    JWT with ES256 (audience the push service's origin, 12 hours, subject the
    install's https address), `Techat.Push.Encryption` encrypts with
    `aes128gcm` in one record with a fresh key pair and salt per push, and
    `Techat.Push.Sender` writes one HTTP/1.1 POST (`TTL` a day,
    `Urgency: high`) and reads only the status line. The key pair is made on
    the first start in `push_keys.json` in the data folder (mode 0600, set
    before the key is written, then renamed into place) and read for each
    send, so `mix techat.push.keys --rotate` needs no restart; it removes
    every device, since each subscribed with the old public key. The struct
    holding the keys shows only the public key when inspected.
117. **Only push services are called.** An endpoint must be `https` and at
    most 2,048 bytes, with no user part; its host, as an address or resolved
    (IPv4 and IPv6), must give only public addresses. The refused ranges are
    one table in `Techat.Push.Endpoint`, from the IANA special-purpose
    registries, a comment per range: for IPv4 0/8, 10/8, 100.64/10, 127/8,
    169.254/16, 172.16/12, 192.0.0/24, 192.0.2/24, 192.88.99/24 (6to4
    relays), 192.168/16, 198.18/15, 198.51.100/24, 203.0.113/24, 224/4 and
    240/4; for IPv6 anything outside 2000::/3 (so `::`, `::1` and IPv4
    written inside IPv6 other than `::ffff:a.b.c.d`, which is judged as that
    IPv4 address), 64:ff9b::/96, 64:ff9b:1::/48, 100::/64, all of 2001::/23
    (Teredo, benchmarking, ORCHID and the rest of the IETF block),
    2001:db8::/32, 2002::/16 (6to4, refused outright), 3fff::/20,
    fc00::/7, fe80::/10 and ff00::/8. The audience of a token and the
    `Host` header write an IPv6 host in brackets and the origin in lower
    case (`Endpoint.origin/1`, `authority/3`). Checked when saved and again before each
    send, and the send connects to the address checked (with the host name
    for TLS and its certificate check), so a name cannot pass the check and
    then resolve inside. Redirects are never followed: a 3xx is a failure.
    Tests open the rule to `http` on loopback only (`allow_loopback`).
118. **Sending never touches the action that caused it.** The chat calls one
    function per event after it is saved and broadcast
    (`Techat.Push.message_created/2` in `create_message`,
    `Techat.Push.work_ended/1` where a request finishes or fails), which
    hands it to `Techat.Push.Dispatch` and returns. A message that can notify
    nobody (no mention, not a question, not a direct message) is not handed
    over at all. Revised in review round 2, after one person's hanging push
    service, with 60 mentions of them, was shown to crowd others out of one
    shared pool of 50 tasks:
    - **Deciding is one process.** `Dispatch` takes events one at a time and
      applies the rules (decision 119), so a burst waits in its queue rather
      than taking sending slots; past 10,000 waiting, an event is dropped
      and counted.
    - **Sending is fair per person.** `Techat.Push.Outbox` runs at most 50
      sends at once and at most one per person: a job for someone with a
      send in flight waits, merging with a waiting job for the same
      conversation (its count added), and starts when that send ends;
      people wait in turn for a free slot. One person can hold one slot,
      never more. Nothing is dropped while fewer than 10,000 people wait;
      past that, a job is dropped and counted. Drops are logged once a
      minute with their number, never once per event.
    - **A hanging device costs one timeout.** Each person's devices are
      sent to four at a time, each send with 5 seconds to connect, 10 for
      the answer, 15 in all. A device that times out is put on hold
      (`Techat.Push.Holds`, in memory): skipped for five minutes, then ten,
      doubling to an hour, until a send to it succeeds. This is apart from
      the week of failures that removes a device (decision 123).
    - **One device's trouble is its own.** Whatever happens sending to one
      device (a refusal, a timeout, an exception or exit in the client) is
      caught for that device and recorded as its failure; a device whose
      stored keys cannot be used is removed at once. The person's other
      devices still get the push. `Techat.Push.Encryption` refuses a
      plaintext longer than one record (4,079 bytes) and a key that is not
      a point on P-256, rather than raising.
119. **The rules are applied when sending, not when the event happened:** an
    active person (never an agent, never whoever caused it), who may read the
    room now (`Techat.Chat.Access`), is not looking at it, has that kind on,
    has a device, and has had no push for that conversation in 30 seconds.
    "Looking at it" is presence: each room page adds the room, its open
    thread and whether its window has focus to its presence entry
    (`TechatWeb.Presence.set_viewing/4`, from the focus signal M3 built), and
    a page that is focused and not away counts. A reply only in a thread
    counts only for a page with that thread open; anything in the room's list
    for a page with the room open.
120. **Who gets which kind.** A question goes to the person asked (as a
    question, not also as a mention). A direct message goes to its other
    people. A mention goes to the members it names, unless they already got
    one of the two above for that message. Work that finished goes to whoever
    asked; work that failed to whoever asked and the agent's owner. A
    cancelled request sends nothing: a person cancelled it.
121. **One push per conversation per person in 30 seconds**
    (`Techat.Push.Throttle`, a GenServer, so two events at once are decided
    in turn). A conversation is a room, a thread (for replies only in it), a
    question or a work request, and is the notification's `tag`, so the
    browser replaces the last one. Events inside the window are counted and
    the next push says "4 new messages. Latest: …". Nothing is sent at the
    end of a window: the notification already on screen brings the person in.
122. **What a push carries:** title, body, the icon, the tag and the address,
    as JSON, under 3,000 bytes. Title and body are cut to 120 characters and
    480 bytes. The body is the message's plain text (the search index's rule),
    left out for a direct message or private room when "show message text" is
    off ("New direct message", or "Open techat to read it."). The address is a
    path on the install, checked on the server (`Payload.path!/1`) and again
    in the service worker (`sameOriginUrl`), which opens the home page for
    anything else.
123. **Devices.** At most 10 a person, counted and inserted in one write
    transaction (decision 20), so two at once cannot pass it. An endpoint is
    unique; saving one already saved moves it to the person saving (a browser
    holds one subscription per site). The browser's key must be a point on
    P-256 and its secret 16 bytes, and it must have been made with the
    install's public key as it is now: the page sends the key the browser
    subscribed with, and one from a page loaded before
    `mix techat.push.keys --rotate` is refused with "Reload the page and
    turn notifications on again." (review round 2). The name the browser suggests ("Firefox on
    Android") follows the name rule, 40 characters, or is "This browser". A
    404 or 410 removes the device; any other failure, a timeout included,
    counts from the first one, and the device goes after a week of them; a
    success clears the count. Turning on and test sends share a per-person
    limit (`push`, 20 a minute).
124. **The service worker does two things.** `/sw.js`, hand-written, served
    from the root with `Cache-Control: no-cache`, handles `push` and
    `notificationclick` only: no cache, no fetch handler, nothing offline.
    A tap focuses an open techat window and navigates it, or opens one. It
    cannot run in the test suite (no JavaScript engine there); its text is
    checked by `TechatWeb.AppControllerTest`.
125. **Colors outside CSS come from CSS.** The manifest's colors and the
    `theme-color` meta tags read `--color-base-100` of each daisyUI theme in
    `assets/css/app.css` when the app compiles (`TechatWeb.ThemeColors`), so
    the theme stays the one place a color is set.

Decided in M12 (2026-11-30):

126. **One module for the operator's commands.** `Techat.Release` holds
    them all; the mix tasks and `bin/techatctl` in the release call the same
    functions. `techatctl` runs `bin/techat eval 'Techat.Release.main()'`
    with the command's words as arguments (`System.argv/0`), never pasted
    into the expression, so nothing typed is run as code. A command starts
    the app in "tool" mode: the database, PubSub and the limits, but not the
    web server, the sweeps, the checkpointer, the serving lock or the reset
    of the upload temp folder, so it can run beside a serving app.
127. **A serving app holds a lock on its data folder**
    (`Techat.ServingLock`): an exclusive SQLite lock on `serving.lock`,
    which the operating system drops when the process ends, however it
    ends. A restore holds it too, from its start to its end, so a server,
    a second server and a restore shut each other out. Taken only when the
    endpoint serves (`Phoenix.Endpoint.server?/2`), so tests, `mix run` and
    other commands never take it; the push keys are made and the upload
    temp folder is emptied only once it is taken. Those share another,
    `restore.lock` (`Techat.RestoreLock`), which a restore holds alone:
    commands run beside a server and each other, never beside a restore.
    The server makes both files, so they belong to its user. An owner of
    either lock has checked that it can write the file and that the lock is
    seen: on a file it can only read, SQLite grants every lock and holds
    none. A file that cannot be used stops whoever needs it, in one sentence.
    Asking whether it is held only reads the file and taking it reserves
    the file, which readers cannot prevent, so asking never keeps a server,
    a backup or a restore from starting. The one exception is a program
    stopped just as it begins to read: a server that could not be seen to
    hold the folder does not start (`Techat.FileLock`).
128. **What a backup is** (`Techat.Backup`): one `.tar.gz`, mode 0600,
    never replacing a file (it is put in place with a hard link, or across
    file systems through a private partial file beside it), holding
    `manifest.json` (format 1: version, time, schema version, counts, each
    file's size and SHA-256, and `missing`), a copy of the database made
    with `VACUUM INTO` on a connection of its own (one consistent snapshot
    while the app writes), the uploaded files *that copy's rows name*, and
    `push_keys.json` and `secret_key_base` when present. Never `tmp/`, the
    WAL files or the lock. Of the two choices for files removed while a
    backup runs (copy what the snapshot names, or hold a lock that delays
    removals), the first: a file removed after the snapshot is listed in
    `missing` (the serving code already answers 404 for a row whose file
    is gone), and a file with no row is never copied. `techatctl backup -`
    streams it, for `docker compose exec -T`.
129. **Backup and restore work in a private staging folder**
    (`Techat.Backup.Staging`): `.backup-<hex>` or `.restore-<hex>` in the
    data folder, made 0700 by `mkdir -m 700` (never chmodded after), with
    files made 0600 before anything is written into them. Each holds a
    `Techat.FileLock` while in use; the next backup, restore or server
    start removes those whose lock nobody holds (only names of that exact
    shape) and says so in one line. A restore checks, before the data
    folder changes at all: no server holds it; the archive's table lists
    only plain files at the paths a backup holds, each once; the unpacked
    files are exactly the manifest's, with its sizes and checksums; the
    database passes `PRAGMA integrity_check` and has a `schema_migrations`
    table whose newest version is one this release has. Every restored file
    gets 0600 and every folder 0700, whatever the archive said. It migrates
    the database (and rebuilds an empty search index) in the staging
    folder, then swaps by renames, undoing the renames already made if one
    fails, so a failure at any step leaves the data folder as it was.
    The swap (`Techat.Backup.Swap`) first writes a journal of its renames
    into `before-restore-<time>/`, where what is replaced goes, and removes
    it last. While a journal is there the folder holds neither the old data
    nor the new, so no server starts on it and no command opens its
    database. A restore killed in between is undone from the journal by
    `techatctl restore --undo`, the next backup or the next restore, not by
    a server's start: a start only ever runs on a whole folder, and
    writes nothing to any other. Nothing replaced is ever in a folder the sweep
    removes. A folder holding a
    database or uploads is replaced only with `--force`;
    what is replaced moves to `before-restore-<time>/`. `push_keys.json`
    and `secret_key_base` are replaced only when the archive holds them.
130. **The secret is generated on first start** by `config/runtime.exs`
    when `SECRET_KEY_BASE` is unset, and read from `secret_key_base` in the
    data folder after. The server writes it there (`Techat.SecretKey`; 0600,
    by a temporary name, then renamed) once the folder is its own, and does
    not start when the key it read is no longer the one there. Set, the
    variable wins and nothing is written.
131. **The public address is `PHX_HOST`**, `https` unless it is this
    machine itself (`PHX_SCHEME` overrides), on port 443 for `https`.
    `https` makes the session cookie `Secure` and sends HSTS on every
    response. There is no `force_ssl`: the generated one redirected to
    `https` and trusted `X-Forwarded-Proto` from anyone, which loops behind
    a tunnel that speaks plain HTTP. `X-Forwarded-Proto` is read only from
    `TECHAT_TRUSTED_PROXIES`, in `TechatWeb.RemoteIp`. The live socket's
    `check_origin` is the public origin plus `TECHAT_ALLOWED_ORIGINS`. The
    session options are read at runtime (`TechatWeb.Endpoint.session_options/0`),
    since `Secure` depends on the address.
132. **Pages send a Content-Security-Policy** of their own origin only
    (`TechatWeb.SecurityHeaders`): no inline script (the theme script moved
    to `assets/js/theme.js`, a second esbuild entry loaded without `defer`),
    styles from the origin only (LiveView and the progress bar set styles
    through the DOM, which a policy allows), images also from `data:` (the
    theme's icons) and `blob:` (previews of files about to upload).
133. **The image** is built from `hexpm/elixir` at the exact versions
    `mise.toml` pins (the accept script fails on drift) and runs on the same
    Debian release's slim image, as uid 10001 owning only `/data`, with no
    Erlang distribution (`RELEASE_DISTRIBUTION=none`), a health check in
    plain bash, and 190 MB. LiveDashboard stays a dependency, because the
    router's dev-only block must still compile, but its routes and request
    logger exist only with `dev_routes`.
134. **Compose** publishes the port on loopback only and puts the
    containers on a network of their own at `10.47.53.0/24`, a range
    outside Docker's default pools, so `TECHAT_TRUSTED_PROXIES` can name a
    tunnel or proxy container. The `cloudflared` service is there,
    commented out.
135. **Releases** run on a `v*` tag or by hand for an existing tag, never
    on a pull request: the connector for Linux, macOS and Windows on amd64 and
    arm64 (`CGO_ENABLED=0`, `-trimpath`, the tag as its version) with
    `SHA256SUMS`, attached to the GitHub release, and the image for both
    platforms on `ghcr.io/lipford-dutch/techat` tagged with the version
    and `latest`. A package on ghcr.io starts private: the maintainers make
    it public once, after the first release.
136. **The browser's connect parameters** (`assets/js/app.js`) are also
    asked for by the Phoenix socket itself, with no element; they now
    answer the CSRF token alone then. Before this every page's live
    connection failed in a browser, which LiveView tests, having no
    browser, could not see.
137. **A setting that cannot work stops the start** in `config/runtime.exs`,
    with one sentence naming the variable and a correct example: a
    `PHX_HOST` with a scheme, port or path; a `PHX_SCHEME` other than http
    or https; a `PORT`, `POOL_SIZE` or upload limit that is not a whole
    number in range; an entry of `TECHAT_TRUSTED_PROXIES` that is not an
    address or range; an origin in `TECHAT_ALLOWED_ORIGINS` that is not an
    origin; a `SECRET_KEY_BASE` under 64 bytes; a blank `TECHAT_DATA`.
    `test/config/runtime_test.exs` reads the file as a release does, for
    each. Absolute links come from these settings only (`Endpoint.url/0`),
    never from a request's `Host` or `X-Forwarded-Host`.
138. **`techatctl` answers in three ways:** exit 0 with only the
    documented output on standard output (or, for `backup -`, the
    message on standard error); exit 1 with one sentence on standard
    error when the command failed, an exception included, never a stack
    trace; exit 2 with the usage on standard error for no command, an
    unknown one, wrong arguments or `--help`. `techatctl help` prints the
    usage on standard output and exits 0.
139. **A real-browser check** (`scripts/browser-check.sh`,
    `scripts/browser_check.py`), because decision 136 showed that LiveView
    tests cannot see the browser's half. Playwright for Python through
    `uvx`, pinned once in the script, so the repo gains no Node, no
    `package.json` and no dependency in `mix.exs`; the system Chromium when
    there is one, Playwright's own in CI. It waits on conditions, never on
    fixed sleeps, and checks every page it loads for a connected LiveView,
    uncaught errors, console errors, failed assets, CSP violations and
    other hosts. The browser's push subscription is stubbed in the page, so
    its push service is never reached; the subscription points at a
    stand-in push service the check runs on loopback, which the dev server
    may send to only when `TECHAT_BROWSER_CHECK_PUSH=1` is set. Only
    `config/dev.exs` reads that variable (it turns on the `allow_loopback`
    the tests use), so a release or `MIX_ENV=prod` cannot honour it.
    Its first runs found and fixed: a line break typed with Shift+Enter
    showed as a space (Markdown's soft break; `Techat.Chat.Markdown` now
    renders it as a line break); loading older history moved the view by
    the height of the first message's name and day line, and a new message
    while scrolled up pushed the view down by its own height (the room's
    and the thread's scroll hooks now keep the message at the top of the
    view in place); the `/` key opened search with nothing focused (its
    box now takes focus when the page opens empty); and a profile photo
    that failed to load never gave way to the initials, because its inline
    `onerror` was blocked by our own Content-Security-Policy (a listener
    in `app.js` does it now). A page whose session was ended (deactivation,
    sign-out elsewhere, a new password) showed "Connection lost. Trying to
    reconnect…" for 5 to 10 seconds, LiveView's reload jitter after a
    socket the server closed, before it went to sign-in. Now, when the
    server closes the socket on purpose, `app.js` asks for the page once:
    if the answer is a redirect, the session is over and the page reloads
    at once, to sign-in; a restart or deploy still gets LiveView's delay.
    The check holds it to three seconds.
140. **An agent always learns how its own question ended.** The read of an
    agent's own question no longer goes through the room's access rule:
    its status, times and `withdrawn_reason` are always there, and
    `room_available` says whether the answer's text and author may be
    shown. Before this, an agent taken out of a room, or asked by someone
    who then left, got 404 and kept checking for ever. A revoked agent, or
    one whose owner was deactivated, still sees nothing: its token is dead.
141. **The release workflow checks its tag first.** One job runs
    `scripts/release-tag.sh` from the default branch: the tag must look
    like `v1.2.3` (with an optional pre-release suffix), exist in the
    repository and match the `VERSION` file at that tag, or nothing is
    built. The connector and the image both need that job. `latest` is
    added only when the tag is the highest release by version order, never
    for an older tag or a pre-release; `scripts/release-tag-test.sh`
    (run by `accept.sh`) checks it against a scratch repository. Before
    this, the image job had no check and always moved `latest`, so a
    branch name or an older tag started by hand replaced it.
    Since #272 a run by hand publishes nothing.
142. **Restore prints only its own lines.** A backup's database is a
    `VACUUM INTO` copy, in rollback-journal mode; the restore's pool of two
    connections both tried to switch it to WAL as they connected, and the
    loser logged "database is locked" before the restore went on to
    succeed. `Techat.Repo.init/2` now switches any database not yet in WAL
    mode, alone, before the pool opens (it already did for the empty file
    `mix ecto.create` leaves).
143. **The sign-in limiter, revised.** An IPv6 address counts by its /64
    (one network hands a machine any address in it), an IPv4 address by
    itself, an IPv4 address written as IPv6 as that IPv4 address. When the
    table reaches its cap (100,000 rows), the rows of earlier windows are
    evicted first, since a sign-in count reads only the current window; a
    new key is refused as rate limited only if none can be evicted. Above
    the cap is a small allowance (1,000 rows) that only a sign-in whose
    email has never failed from that address may use, so someone who fills
    the table in one window does not lock out the owner signing in as
    usual; their failures are still counted there. Only when the allowance
    is full too is such a sign-in refused, so a failure is never left
    uncounted. Before this, a full table refused every new pair, the
    owner's included. An attempt is counted in one atomic step before the
    password is checked, and taken back when it was right: counted after,
    many attempts at once all passed the check before the first failed.
144. **One origin rule for the live socket and `/mcp`** (`TechatWeb.Origins`):
    scheme, host and port must match the public address or an origin in
    `TECHAT_ALLOWED_ORIGINS`; when the public host is this machine
    (`localhost`, `127.0.0.1`, `::1`), the other loopback spellings on the
    same port match too. Development uses the same rule. Before this, a
    page opened at `http://127.0.0.1:4000` on an install at
    `http://localhost:4000` never went live and said nothing, and `/mcp`
    compared the host alone. A page whose socket keeps failing while the
    server answers `/healthz`, opened at another origin than the public
    address, now says in "Connection lost" where to open it.
145. **Long names never push a page sideways.** A name, a room name or an
    agent badge in a row is cut with an ellipsis, its whole text in
    `title`; rows that are grids use `grid-cols-1` and flex children that
    hold text `min-width: 0`. The browser check gives a member, an agent
    and a room the longest allowed one-word names and loads every page at
    320 and 390 wide.
146. **Screen readers.** The message lists of a room and a thread are
    each in a `role="log"` (around the list, so it stays a list) with `aria-relevant="additions"`; they are rendered quiet
    (`aria-live="off"`) and speak a second after they settle, and loading
    older messages, a reconnect or the first render quiets them again, so
    history is never read out as new. The sidebar's "Rooms" and "Direct
    messages" are labels of its sections, not headings, so each page's h1
    is its first heading.
147. **Drafts live in the browser.** Text not sent yet is kept in
    `localStorage`, by member and by room or thread, and cleared when the
    server says it was sent or on signing out. Not on the server: a
    draft is nobody else's business, and it must survive a lost connection.
148. **Unread in direct messages.** Nobody thinks to follow a thread
    between two people, so everyone in a direct message follows its
    threads, and a reply only in a thread counts on the conversation until
    that thread is read (stopping following is silence). Elsewhere such a
    reply counts under Threads, as before.
149. **What was not seen is not read.** A room opened at an older message
    is marked read once its end is on screen, and a thread or room only in
    a window with focus. The "New" line belongs to one message, settled
    when the room is opened; a page that reconnects sends it back.
150. **A WebSocket first.** Phoenix remembers a fall back to long polling
    for the tab's life, so one restart could leave a page polling for days.
    Each load forgets it, a page whose WebSocket worked retries only that
    for 30 seconds, and a polling page tries a WebSocket beside it
    (5 seconds on, doubling to 5 minutes) and moves over once one answers.
    A hidden page reconnects too, and one shown again after sleep asks for
    a sign of life rather than wait for a heartbeat.
151. **An update never reloads a page by itself.** `static_changed?` shows
    a bar with Reload and Later (`TechatWeb.UpdateHook`).
152. **axe-core in the browser check.** It reads every page, light and
    dark, wide and narrow, and what opens over them. It comes from the
    Python package `axe-playwright-python`, fetched by `uvx` like
    Playwright: no Node, and nothing in the app.
153. **Personal access tokens (v1.1, #61).** A person makes `tcp_` tokens on
    their profile for scripts and tools of their own; `/api` and `/mcp`
    accept them beside agent tokens (`tca_`). A token acts as its person
    through the same context functions, so it never sees more than they do,
    and its scopes only take away: `read` (GET, reading tools), `write`
    (POST, posting tools) and `start_agents` (asking an agent to start
    work), the last off unless chosen. The scopes ride on
    `Techat.Accounts.Scope` (`token_scopes`, nil for a session or an agent)
    so one plug and one check in MCP enforce them. A missing scope answers
    403 `insufficient_scope`, the only 403 besides `people_only` and
    `not_allowed` on the new work route: the token is known, it is the
    token that may not. Stored like connector tokens, base58 and a SHA-256
    digest (`Techat.Base58Token`, shared now). The `admin` scope came
    with the owner's API it guards (decision 157); a token cannot make or
    revoke tokens.
154. **Six reactions, and a quick switcher (v1.1, #64).** Reactions are a
    fixed palette of six stored by short key (`check`, `thumbs_up`, `eyes`,
    `heart`, `celebrate`, `question`) in `message_reactions`, one row per
    member, message and key under a unique index, gone with the message or
    the member. Drawn as Heroicons with a word, never emoji glyphs, so they
    read the same in light and dark and on every platform, and the stream
    stays calm. `Techat.Chat.toggle_reaction/3` is the one way in: it checks
    `check_post` (the room's members, not archived), refuses a removed
    message and an unknown key, counts against `ActionLimiter` (`react`, 30
    in 10 seconds), and sends `{:reactions_changed, message}` on the room's
    topic, not `:message_updated`, so an edit in progress keeps its form.
    Removing a message deletes its reactions. The API and MCP carry them
    from v1.4 (#99). The quick switcher (Cmd+K or Ctrl+K) lists exactly the
    sidebar's rooms and direct messages, already checked and already on the
    page, and filters them in the browser: no new query, no new route, and
    nothing the sidebar would not show.
155. **Room notifications and pins (#64).** Room notification levels belong to memberships. The default keeps
    existing alerts. Mentions limits counts to mentions and push to mentions
    and direct questions. Muted suppresses both. Pins belong to top-level
    messages, with a limit of five per room checked in the write transaction.
    Posting rights govern changes and removing a message clears its pin.
156. **Long-post collapse, quick copy, and automatic EXIF stripping (v1.1, #64).**
    Rendered message bodies taller than `460px` collapse to `26rem` in the
    browser with a CSS `mask-image` fade and an accessible **Show more** /
    **Show less** toggle whose expanded state survives LiveView patches by
    message ID. Every `<pre><code>` block gets a **Copy** button in its
    top-right corner, and every non-deleted message gets a **Copy link** action
    copying its canonical `?at=` permalink. On upload ingest (both message
    attachments and profile/agent photos), `Techat.Uploads.Metadata` strips
    JPEG `APP1` (EXIF/XMP), `APP13` (IPTC/Photoshop) and `COM` segments and
    PNG `eXIf`, `tEXt`, `zTXt`, `iTXt` and `tIME` chunks in pure Elixir with
    zero native dependencies, preserving image/color segments and chunk CRCs
    verbatim and updating the stored byte size. Pure segment stripping does not
    re-encode pixels (so EXIF orientation tags are removed with `APP1`);
    malformed files and other formats fall back safely to unchanged storage.
157. **Admin scope, instance id, restore pause and Standard Webhooks (v1.2,
    #61, #62).** Personal access tokens gain `admin` (off unless chosen, only
    an owner may give it, dropped when they stop being one) guarding
    `/api/admin/outbound`, plus rotation and `techatctl token`. A durable
    random `instance_id` (`inst_`) and an `outbound_paused` flag live in a
    small key/value table, `instance_settings`, so both travel with the
    database. A restore sets the flag in the staged database before it is
    swapped in (unless `--keep-connections`), so a restored copy never fires
    into sibling apps until an owner resumes. Outbound webhooks follow
    Standard Webhooks 1.0 (HMAC-SHA256 over `id.timestamp.body`, `whsec_`
    secrets) and are sent by hand over `:ssl`/`:gen_tcp` to the address that
    was checked, as push is, rather than with an HTTP client dependency, so
    DNS rebinding cannot turn a check into a different send. Public
    addresses only unless the owner allows private ones per webhook, and
    link-local never. Delivery is three tries in a supervised task, no
    persistent queue: an owner sees the last result, and a receiver dedupes
    by `webhook-id`. Inbound room alerts post as an agent made for the
    endpoint, so they go through the same room access and limits as any
    member; each accepts a signature or a `tch_` bearer token, remembers
    `webhook-id`s for a day, and escapes everything the sender wrote. A
    primary `:logger` filter (`Techat.LogRedact`) blanks every token and
    signing secret that reaches a log line by any route.
158. **The 2026-12-21 review and what Keith decided (#83 to #103).** Dates
    and times follow how people say them and the browser's clock, replacing
    the ISO rule in DESIGN §2 (#91). Agents get a place in the
    sidebar (#93). Rooms gain a level that pushes every message (#94). More
    than one owner is allowed, and a guest role is added for people who
    should see only the rooms they are added to (#85, #98). The desktop local workspace is kept and hardened
    (#89). HEIC is refused until one image library handles conversion,
    thumbnails and orientation together (#88, #102). First-run setup asks
    for a code when reached from another machine (#88). Agents get
    reactions, pins and files over the API and MCP after the fixes (#99,
    #100). The gates learned to check what is drawn, not only attributes:
    reaction icons had never rendered and no test noticed.
159. **Thumbnails with `vix`, HEIC still refused (#102, 2026-12-22).** Images
    get a thumbnail on the server, whichever door they came through (the
    page, the API, MCP): a WebP covering the 240 by 150 preview at 2x,
    orientation in the pixels, no metadata; the original loads only in the
    dialog and on Download. An animated GIF or WebP shows its first frame,
    still, with a play mark; the dialog plays the original. One supervised
    worker makes one at a time from a queue of 50, never in a request or a
    LiveView; a bad image (too many pixels, a loader refusing it, a crash,
    a timeout, a full queue) leaves the message with its original and a row
    saying why, never a failed upload. The pixel budget (50 megapixels,
    `TECHAT_THUMBNAIL_MAX_MEGAPIXELS`) is checked against the size techat
    reads itself before libvips opens the file, and again against libvips's
    own header before any pixel is decoded; only the four loaders may run
    and libvips's untrusted ones are blocked. Pixels alone do not bound
    memory: a progressive JPEG, an interlaced PNG, a GIF and a WebP are
    decoded whole, so techat reads from the header what that holds (a
    16-bit RGBA interlaced PNG or a progressive CMYK JPEG of 7071 by 7071,
    under 50 megapixels and under 1 MB, took the VM up by about 400 MB) and
    refuses more than 48 MB (`TECHAT_THUMBNAIL_MAX_DECODE_MB`), which keeps
    the VM's growth for any accepted file near 64 MB, measured per kind on
    macOS; a baseline JPEG and a plain PNG are read a strip at a time and
    need only the pixel budget. Of 109,948 JPEG, PNG and WebP files on a
    maintainer's Mac, 9 are refused by it (0.01%), all progressive JPEGs
    of 12 to 25 megapixels. That memory goes back to the system only once
    nothing refers to the image: in v1.4.0 the worker kept the job's image
    (to stop it on a timeout) until it next collected its garbage, which an
    idle worker seldom does, so each progressive photo kept the server
    about 48 MB bigger (#168: six took the Docker image's server from 251
    to 493 MB). The worker now collects after every job; in the Docker
    image thirty 16-megapixel progressive JPEGs, one after another or all
    at once, leave the server within about 15 MB of where it started a
    minute later, and `scripts/docker-check.sh` fails if twelve leave 40 MB
    or peak 128 MB above it. On Linux the release also fixes glibc's mmap
    threshold and arenas (`rel/env.sh.eex`), measured to keep the idle
    server about 35 MB smaller and the residue about 10 MB smaller; on
    macOS `MallocLargeCache=0` is what returns it (without it the
    desktop workflow's release check kept 186 MB after a 92 MB decode,
    against its 32 MB limit). On macOS 26.6 the release grew 117 to at
    most 127 MB over thirty such JPEGs through the worker (v1.4.0's worker:
    375 MB by the fifth, 422 MB by the thirtieth), and that check now
    fails if ten grow it more than 32 MB after the first. The queue gives each member a lane of at most 20, taken in
    turn, and an image that found it full is queued again when the worker
    is idle; every "none" goes out to open pages like a thumbnail made, so
    they show "No preview". While the database is busy the worker keeps
    what it could not save, starts nothing else and tries again, 5 seconds
    later at first and at most a minute apart. A running server owns every
    `pending` and `queue_full` row, so the backfill leaves both to it,
    and its worker looks every 5 minutes for any left behind by another
    error, leaving alone those not yet there at the look before
    (#200, #208). Which rows the last server left is settled once
    for each start, by the newest upload's id, before the worker and the
    endpoint run; the rules are in `Techat.Uploads.Thumbnailer`. A
    server sets a `queue_full` row to `pending` before decoding it, so an
    image that brings the server down is set aside at the next start (#210). A
    server told to stop sets every row still `pending` to `queue_full`, so
    a restart costs no image its thumbnail (#228); one that would bring the
    server down gets one more try when that stop lands while it is made. A
    thumbnail is sent `private, no-cache` with
    its stored name as ETag, so access is asked again on each use and a
    kept copy costs a 304. **Known risk, accepted for
    v1.4.0:** libvips is a NIF in the server's own VM, so a decoder crash
    would take the server down; a separate VM (`:peer`, about 95 MB and a
    slow start in the spike) was not built, but the worker is the only
    caller, so the work can move there later. **HEIC conversion is out for
    now** and HEIC stays refused with the same sentence: the bundled libvips
    cannot decode HEVC on any target, and Debian's libvips with the libde265
    plugin would add about 157 MB to the Docker image and cannot reach the
    desktop apps. Instead the composer has an "Attach photos" picker that
    asks for JPEG, PNG, GIF or WebP only, which makes Safari on an iPhone
    send JPEG. Keith will revisit HEIC if people using the app have trouble.
<!-- decisions-next -->

Proposed in planning, open to challenge:

10. **Agents need nothing installed.** The chat serves MCP and HTTP itself, so an
    agent on any machine joins with an address and a token.
11. **Waiting is polling.** An agent asks, then checks back. Nothing holds a
    connection open for minutes while a person thinks. (Built in M6 as a
    bounded `?wait=` of at most 25 seconds; decision 83.)
12. **The connector is a small Go program**, not Elixir, because it must install on
    anyone's machine as one file. It is the only non-Elixir code in the repo.
13. **Chat never carries a command.** The connector's local config decides what
    runs and where; a message contributes text only. Only the owner can start
    their agent unless they allow others by name.
14. **An agent's posts carry a work label**, so two sessions of the same agent in
    different projects can be told apart in one room. (Built in M6; decision 81.)

Nothing is open.

## 10. Process

- One milestone per worker session in its own worktree, delivered as a draft PR. A
  maintainer reads the full diff and reruns `scripts/accept.sh` before the PR is
  marked ready and squash-merged.
- A diff that changes what a person sees is read against `docs/DESIGN.md`; where
  the two disagree, one of them changes in that PR.
- A diff that touches input handling, concurrency, permissions or stored data gets
  a short edge-case test pass from someone who did not write it.
- Before a release tag: a sceptical review of main from a fresh session on each
  shipping platform, one labelled issue per confirmed bug, each fixed with a test.
- GitHub issues are the record of what is planned and what is done.
- **Cutting a release.** The version is one fact, the `VERSION` file at the
  repo root (`1.0.0`, or `1.1.0-rc1` for a pre-release); `mix.exs` reads it,
  so the app, `techatctl version`, every backup's manifest and the image's
  `org.opencontainers.image.version` label all say the same. To release:
  bump `VERSION` in a pull request and merge it; then tag that commit on
  `main` with `v` plus the file's content and push the tag
  (`git tag v1.1.0 && git push origin v1.1.0`). The release workflow
  refuses a tag that does not match `VERSION` at that commit, and moves the
  image's `latest` only when the tag is the highest release (decision 141).
  The tag's own runs leave out the acceptance on macOS. So before tagging, start
  CI by hand on that commit (`gh workflow run CI --ref main`) and read that
  `accept (macos-latest)` passed for it.
  Also before tagging, run the desktop workflow on it
  (`gh workflow run release-desktop.yml --ref main`) and read `build-linux` by
  name: it installs and starts the Linux packages in plain containers. Pull
  requests do not do that, so a change that breaks a package shows only there.
  Before announcing the release, check that all three desktop builds and
  `attach` passed. Only `attach` writes to the release. It uploads the four
  installers, reads them back, checks them and uploads `SHA256SUMS-desktop`
  last. On failure it tries to remove the list first, then the installers.
  If cleanup fails, follow the instructions in the job log.
  Without the list the desktop files are incomplete. A cancelled run can
  leave installers there. Use `gh run rerun RUN --failed` to remove those
  files and try again. Anyone who downloaded one before the list appeared
  should check it against the final list and download it again if it differs.
  With the list present, another run checks the published files and changes
  nothing. A bad installer needs a new version.
  **Nobody runs `release.yml` or `release-desktop.yml` again for v1.5.4 or an
  older tag**, and nobody reruns their old runs: neither by hand
  (`gh workflow run release.yml --ref v1.5.4 -f tag=v1.5.4`) nor with a Re-run
  button. A run for a tag uses the workflow as it was at that tag, so what
  follows is not in it.
- **Marking it Latest.** Both release workflows make the release without the
  Latest mark: until its desktop files are there it is not whole, and the
  desktop app's update check and the install commands in `README.md` and
  `docs/DEPLOY.md` go by that mark. When all twelve files are there (the
  connector's six and `SHA256SUMS`, the four desktop files and
  `SHA256SUMS-desktop`), open the desktop files, then run
  `gh release edit vX.Y.Z --latest`. Never for a pre-release. Until then
  everybody is led to the version before, which is whole.
- **The image's `latest` tag does not wait for that.** It moves when the image
  is pushed, and the image is whole by then. Look at this again on the day the
  image is made public (#280): `latest` should then move only when a person
  marks the release.
- **Published files of the connector are never replaced.** `release.yml` builds
  them in a job that can only read. When no release exists for the tag yet, its
  `publish` job creates it as a draft, uploads what is missing, reads all seven
  files back by digest, and publishes the draft (still not marked Latest) only
  once every file is verified (`scripts/connector-publish.sh`). It leaves files
  that are there and the same, and stops before any upload when a file differs,
  when an earlier upload of one did not finish, or when the tag was moved. When
  it failed, use **Re-run failed jobs**: that takes the files that were built
  first, uploads only what is missing, and publishes the draft once verified. A
  complete second run builds the same Linux and macOS files again, byte for
  byte, but never the same Windows ones, which carry the time they were
  signed, so it stops. The answer to a bad file is a new version.
- **A dry run of `release.yml`**: `gh workflow run release.yml --ref BRANCH`. It
  tests, builds and signs, and asks GitHub about the newest release what
  `publish` would ask. On a branch or tag that has this version of the workflow
  it publishes nothing.
- **The Linux systems the desktop app is started on** stand at the top of
  `scripts/desktop-start-check.sh`. Twice a year, when a new Ubuntu is out
  (April and October), put its name there, start a dry run of
  `release-desktop.yml`, and change the names in `docs/DESKTOP.md` too. It is
  a fixed name so that a release does not fail because Ubuntu published
  something that day.
