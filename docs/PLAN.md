# techat — Build Plan

Status: **draft**, no code yet (2026-11-28). Written from the idea brief in
`project-ideas/ideas/team-chat/`, Keith's answers the same day (§9) and the research
in `docs/RESEARCH.md`, which says what was checked and what was not.

## 1. Goal

A self-hosted chat for a handful of people who build software together and work
with coding agents. People talk in rooms, threads and direct messages and share
files. An agent is a member of a room like anyone else: it posts what it is doing,
asks a named person a question, and picks up the answer when it arrives. The chat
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
which Campfire's feature list does not mention. It is also how Keith learns Elixir.
If neither reason mattered, the right answer would be to install Campfire.

## 3. Feature matrix

**v1** = in scope now. **Later** = after v1. **Drop** = deliberately never.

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
| 9 | Agents as members: an agent account with a token, added to rooms by a person, shown as an agent wherever it appears | v1 | M6 | |
| 10 | HTTP API for agents and scripts: post, read a room, read a thread | v1 | M6 | |
| 11 | Ask and answer: an agent asks a named person a question, gets an id, and later fetches the answer; the person sees it flagged as waiting on them | v1 | M6 | No connection is held open while waiting |
| 12 | MCP endpoint served by the chat: list rooms, read, post, ask, check for an answer | v1 | M7 | Streamable HTTP with the agent's token |
| 13 | Installed web app and push notifications for mentions, direct messages and questions waiting on you | v1 | M8 | Web Push with the install's own keys |
| 14 | Search across messages you can see | v1 | M9 | SQLite FTS5 |
| 15 | Docker image, compose file, tunnel and reverse-proxy notes, backup and restore | v1 | M10 | |
| 16 | Emoji reactions | Later | | |
| 17 | Email notifications when someone has been away | Later | | Needs the owner's SMTP |
| 18 | Incoming webhooks in the shape other tools already send | Later | | The HTTP API covers scripts in v1 |
| 19 | Roles beyond owner and member; message retention rules | Later | | |
| 20 | Voice and video calls | Drop | | Need relay servers |
| 21 | Federation, several workspaces, a hosted service | Drop | | |
| 22 | Native mobile or desktop apps | Drop | | The installed web app is the client |

## 4. Architecture

**Elixir with Phoenix and LiveView on SQLite**, chosen by Keith; it is his first
Elixir project. Phoenix is used the way it generates: LiveView for every page,
`phx.gen.auth` for sign-in, Phoenix PubSub to fan messages out, Phoenix Presence
for who is online, Ecto for data. Tailwind and esbuild come as the standalone
binaries Phoenix ships with, so there is no Node toolchain.

```
lib/techat/accounts/      people and agents, sessions, invites, tokens
lib/techat/chat/          rooms, memberships, messages, threads, unread state
lib/techat/questions/     ask and answer between agents and people
lib/techat/uploads/       files on local disk
lib/techat/search/        FTS5 index and queries
lib/techat/push/          Web Push subscriptions and sending
lib/techat_web/live/      LiveViews for rooms, threads, direct messages, settings
lib/techat_web/api/       HTTP API controllers for agents
lib/techat_web/mcp/       the MCP endpoint
test/                     contexts, LiveViews, API, MCP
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
- Clients must survive a dropped connection. Proxies and tunnels close idle
  WebSockets, so the socket keeps a heartbeat and a reconnecting client catches
  up from the database.

### Dependencies and why

To be pinned in M0. Versions are as of 2026-11-28: Elixir 1.20.5 on Erlang/OTP 29,
Phoenix 1.8.17, LiveView 1.2.15.

| Package | Why |
|---|---|
| Phoenix, Phoenix LiveView, Ecto and the rest of what `mix phx.new` generates | The framework as generated |
| `ecto_sqlite3` (0.26.0) | SQLite for Ecto, so there is no database server to run. One writer at a time, which suits one small server; tests cannot use the async sandbox |
| A Markdown renderer with HTML sanitising | Messages are Markdown; rendering untrusted text safely is not worth hand-rolling |
| A Web Push library | Signing and encrypting push messages. `web_push_elixir` and `ex_nudge` are the candidates; chosen in M8 |
| `ex_mcp`, or no library | There is no official Elixir SDK for MCP. `ex_mcp` (1.8.1) is the community option; M7 evaluates it against writing the small HTTP endpoint directly |

## 5. Data model

- **Member**: a person or an agent. People sign in with a password; agents hold
  tokens. Both have a display name and appear in rooms the same way, marked by kind.
- **Room**: open, private or direct. A direct room is a room with a fixed member
  list and no name.
- **Membership**: member, room, and the last message that member has read.
- **Message**: room, author, body in Markdown, optional parent message (a thread
  reply), edited and deleted marks, attachments.
- **Question**: a message an agent marks as needing an answer from a named person,
  with a status (`waiting`, `answered`, `withdrawn`). The answer is the first reply
  from that person in the message's thread.
- **Upload**: file on disk, original name, type, size, the message it belongs to.
- **Push subscription**: a person's browser endpoint and keys.

Ids are integers; rooms also have a short slug used in URLs and by agents.

## 6. HTTP API and MCP contract

Agents authenticate with `Authorization: Bearer <token>`.

```
GET  /api/rooms                         rooms the agent belongs to
GET  /api/rooms/:room/messages          recent messages; ?before= and ?after= to page
POST /api/rooms/:room/messages          post; optional thread parent
GET  /api/messages/:id/thread           a message and its replies
POST /api/rooms/:room/questions         ask a named person; returns a question id
GET  /api/questions/:id                 status and, once given, the answer
POST /mcp                               MCP over streamable HTTP
GET  /healthz
```

MCP tools: `list_rooms`, `read_room`, `read_thread`, `post_message`,
`ask_question`, `check_answer`. `check_answer` may wait a short, bounded time for
an answer and then returns "still waiting"; it never blocks without limit.

Mix tasks for the owner: `mix techat.owner` (first owner on a headless install),
`mix techat.agent add|list|revoke`, `mix techat.backup`, `mix techat.restore`.
Configuration is by environment variables; `TECHAT_DATA` sets where the database
and uploads live.

## 7. Milestones

Each milestone is one GitHub issue, one branch, one PR, one worker thread in its own
worktree. `Depends on` tells the orchestrator which milestones can run in parallel.

| M | Deliverable | Depends on | Done when |
|---|---|---|---|
| M0 | `mix phx.new` on SQLite, toolchain pinned with mise, CI on Linux and macOS, `scripts/accept.sh` passing | – | `accept.sh` passes on the generated app |
| M1 | Accounts: sign-in, first-run owner, invites | M0 | §3 row 1 |
| M2 | Rooms and live messages | M1 | §3 rows 2–3 |
| M3 | Presence, typing, unread, mentions, direct messages | M2 | §3 rows 4–6 |
| M4 | Threads | M2 | §3 row 7 |
| M5 | Uploads | M2 | §3 row 8 |
| M6 | Agents as members, HTTP API, ask and answer | M4 | §3 rows 9–11 |
| M7 | MCP endpoint | M6 | §3 row 12 |
| M8 | Installed web app and push notifications | M3, M6 | §3 row 13 |
| M9 | Search | M2 | §3 row 14 |
| M10 | Docker, deployment notes, backup and restore | all of the above | §3 row 15 |

M3, M4, M5 and M9 can run side by side once M2 lands. Each milestone is a GitHub
issue: M0 is #1 through M10 is #11.

## 8. Acceptance

`scripts/accept.sh` is the acceptance. It runs the gate (format check, compile with
warnings as errors, the test suite), then the live checks a unit test cannot
express: it starts the app on a scratch port with a scratch data folder, signs in,
posts through the HTTP API with an agent token and reads the message back, asks a
question and answers it, and confirms a request with no token or a token for
another room is refused. LiveView behaviour is covered by LiveView tests; two
clients in one room are simulated in tests, not by hand.

## 9. Decisions

Made by Keith on 2026-11-28:

1. **Stack: Elixir and Phoenix.** He wanted something outside what he has built
   before; realtime chat is what the platform was made for.
2. **Agents are the point.** v1 includes agents as real members with an MCP
   endpoint and an ask-and-answer flow. This is what sets techat apart from the
   existing small chats.
3. **v1 also includes** direct messages, threads, file and image uploads, and
   phone notifications through an installed web app.
4. **Licence: MIT.** Keith considered a licence that reserves paid hosting and
   resale, then decided on 2026-11-28 that he only needs the licence and attribution
   to stay with the code. Anyone, including Lipford-Dutch, may charge for hosting or
   premium features. Paid extras, if any, can live in a separate repository.
6a. **Home: the Lipford-Dutch organisation**, moved from Keith's personal account
   on 2026-11-28.
5. **Name: techat**, short for team chat.

Mine, open to challenge:

6. **Agents need nothing installed.** The chat serves MCP and HTTP itself, so an
   agent on any machine joins with an address and a token.
7. **Waiting is polling.** An agent asks, then checks back. Nothing holds a
   connection open for minutes while a person thinks.

Still open:

8. **Visibility.** The repo is private until Keith says to publish it. Lipford-Dutch
   members have write access by the organisation's default.
9. **Where it runs for the first real test** with a second person: which machine
   and which address.

## 10. Process

- One milestone per worker thread (`worker-brief`), draft PR, orchestrator reads the
  full diff and reruns `scripts/accept.sh`, `pr-stress` when the diff touches its
  table, then `gh pr ready` and squash merge.
- Before the tag: `skeptic-review` on main from a fresh session per platform; one
  labelled issue per confirmed bug.
- Release through `ship`.
- Tracking: GitHub issues are the truth; the Basecamp card for this repo has one
  step per milestone.
- The orchestrator writes the worklog entry after each merge; workers report only.
