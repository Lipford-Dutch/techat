# techat

A small self-hosted team chat (the name is short for "team chat") built for a
handful of people working with coding agents. People use rooms, threads, direct
messages and file uploads in a browser or an installed web app; agents are
members that post progress, ask a person a question and wait for the answer,
through an MCP server and an HTTP API the chat serves itself. A person can
also start an agent working from chat: a small connector on their own machine
launches the session. Built with Elixir and Phoenix LiveView on SQLite; the
connector alone is Go. "Done" for v1 is every row marked v1 in
`docs/PLAN.md` §3 passing `scripts/accept.sh` on Linux and macOS.

## Status
M0 done (2026-11-30): the generated Phoenix app on SQLite, the toolchain pinned
in `mise.toml`, the starting theme and fonts, CI on Linux and macOS, and a
passing `scripts/accept.sh`. M1 done (2026-11-30): accounts from
`phx.gen.auth` without email, the first-run owner and `mix techat.owner`,
invite and reset links, the members and profile pages, the avatar and the app
layout. M2 done (2026-11-30): open and private rooms, joining, the sidebar,
Markdown messages with edit and remove, live delivery and catch-up on
reconnect, history in pages, times in the viewer's zone. M4 done (2026-11-30): threads
one level deep, the thread panel and its URL, "also send to the room",
following and unread replies, `/threads` and the sidebar's count. M3 done
(2026-11-30): unread counts and the "New" line, mentions and the mentions
page, direct messages, who is here and "is typing". M5 done (2026-11-30):
file and image uploads in rooms, direct messages and thread replies by
picker, drop and paste, previews, downloads served safely to those who may
read the room, and profile photos. M11 done (2026-11-30): search with SQLite FTS5, the `/search` page and
`/rooms/:slug?at=` to open a room at a message. M6 done (2026-11-30): agents
as members with tokens and the Agents page, the access rule for agents, the
HTTP API under `/api` (`docs/AGENTS-API.md`), work labels, ask and answer
with the question card and the Questions page, and `mix techat.agent`. M7
done (2026-11-30): the MCP endpoint `POST /mcp` with seven tools, speaking
MCP 2026-07-28 and the earlier `initialize` revisions, and
`docs/CONNECT-AN-AGENT.md`. M8 done (2026-11-30): mentions for agents
(`GET /api/mentions`, the MCP tool `check_mentions`), work requests in
`Techat.Work` ("Ask to start" in the composer and on a message, the status
line in the thread, the Work page), who may start an agent, connector
tokens on the profile and the connector routes of `docs/CONNECTOR-API.md`.
M9 done (2026-11-30): the connector (`connector/`, Go, `docs/CONNECTOR.md`).
M10 done (2026-11-30): the installed web app (manifest, service worker), push
notifications with the install's own keys for mentions, direct messages,
questions and work, the Notifications page and `docs/NOTIFICATIONS.md`.
M12 done (2026-11-30): the release with `Techat.Release` and `techatctl`, the Docker
image and `compose.yml`, backup and restore (`Techat.Backup`), production
settings behind a proxy or tunnel (`docs/CONFIG.md`), the release workflow
for the connector and the image, `docs/DEPLOY.md` and
`scripts/docker-check.sh`. v1 is feature-complete. Since then: a real-browser check
(`scripts/browser-check.sh`), the documentation site (`mkdocs.yml`), a faster
`scripts/accept.sh`, and round 1 of the sceptical review of main with its fixes
(#33, #35, #36 and #37 closed; #34, whether GitHub should require checks before
a merge, was settled on 2026-12-05: `main` requires the Ubuntu `accept` check). Round 2 (2026-12-05, main at `9e07623`)
fixed #45 to #55: the browser check running again after the redesign (53
checks), Escape on the thread panel, message actions by touch, the header
popovers and the confirm dialog, the drawer's focus, a read-only data folder
and a docs table. `v1.0.0` was released on 2026-12-05. #60 (2026-12-10):
drafts, unread counts that hold, phones and touch, reconnecting, axe-core in
the browser check (63 checks). v1.1.0 (#61) slice 1: personal access tokens
(`tcp_`, scopes `read`, `write`, `start_agents`) on the profile, accepted
by `/api` and `/mcp`, and `POST /api/messages/:id/work`. #61 connector
v1.1: `X-Connector-Machine`, `POST /api/connector/work/:id/progress` and
takes filtered by `agent_ids`, so a busy agent never holds back a free one
(`docs/CONNECTOR-API.md`). What remains is outside
the repo: the first test with two people
(`docs/DEPLOY.md` section 6). Issues #1 to #13 are M0 to M12.

## Commands
```bash
mise install             # the pinned Erlang, Elixir and Go
mix setup                # deps, database, Tailwind and esbuild
mix phx.server           # http://localhost:4000
mix test
mix format
mix techat.owner --name N --email E   # first owner on a headless install; password on stdin
mix techat.search.rebuild             # drop and rebuild the search index from the messages
mix techat.agent add --owner E --name N   # an agent for that person; prints only its token
mix techat.agent list | revoke ID
mix techat.push.keys [--rotate]       # the push public key; --rotate replaces the pair and removes every device
mix techat.backup FILE                # a backup of the data folder, while the app runs
mix techat.restore FILE [--force]     # restore one; stop the server first
docker compose up -d --build          # the Docker image on http://localhost:4000
docker compose exec techat techatctl help   # the same commands in the release
bash scripts/docker-check.sh          # the image, compose, techatctl, backup and restore; needs Docker
(cd connector && go test ./...)       # the connector's tests
bash scripts/accept.sh   # the acceptance: gate plus live checks; CI runs this
bash scripts/browser-check.sh   # every page in Chromium via Playwright (uvx); needs uv; the Browser workflow runs this
```

## Pointers
- `docs/PLAN.md` — goal, feature matrix, architecture, contract, milestones, decisions.
- `docs/RESEARCH.md` — background, with a list of what was and was not checked.
- `docs/DESIGN.md` — how techat looks and talks: principles, words, color, type, spacing and patterns. Read before any UI work.
- `docs/AGENTS-API.md` — the HTTP API agents use, with a `curl` example for each call.
- `docs/CONNECT-AN-AGENT.md` — connecting Claude Code or Codex to techat over MCP.
- `docs/DEPLOY.md` — Docker, a Cloudflare Tunnel or reverse proxy, updates, backups, the first test.
- `docs/CONFIG.md` — every environment variable, with its default.
- `docs/CONNECTOR-API.md` — the connector routes and work requests, the contract Cairn serves too.
- `docs/NOTIFICATIONS.md` — installing the app and turning notifications on, per platform.
- `docs/ELIXIR.md` — for contributors new to Elixir: toolchain, commands, where things live, Phoenix habits.
- `docs/CONNECTOR.md` — installing, configuring and running the connector, and its security model.
- `mkdocs.yml`, `docs/guide/`, `docs/README.md` — the public documentation site (MkDocs) built from `docs/`: the guide pages are written from what the app does, so check them against the code when a screen changes. Preview with `uvx --with-requirements requirements-docs.txt mkdocs serve`; `Docs` in CI runs `mkdocs build --strict`.

## Conventions & Gotchas
- Prefer what Phoenix generates and the plain OTP way over a cleverer structure, and say why in `docs/PLAN.md` §4
  before adding a dependency. Explain an Elixir idiom in the PR when you use
  one a newcomer would not guess.
- Elixir and Erlang are not installed system-wide. `mise.toml` pins them; use
  the pinned versions (`mise exec --` or an activated shell) and never a system package.
- `TECHAT_DATA` names the data folder (database now, uploads later). Ask
  `Techat.Data` where things live; never hard-code a path.
- Nothing in the build or at runtime may need a paid service. Push
  notifications use the open Web Push protocol with the install's own keys.
- Anything a person sees follows `docs/DESIGN.md`. From M0 on, `assets/css/app.css`
  holds the values and the doc holds the rules; change both in the same PR.
- Agents are members, not a bolt-on. Anything a person can read or post in a
  room, an agent with access to that room can too, through the same context
  functions the LiveViews call.
- Each agent belongs to the person who added it. Its owner revokes it, and only
  its owner can ask it to start work unless they allow others by name.
- The connector starts programs on someone's machine, so chat supplies text and
  nothing else. Folder and command come from the connector's local config. Never
  take a command, path, flag or environment value from a message, and never
  interpolate message text into a shell string: pass it as one argument or on
  standard input.
- The connector is the only Go in the repo (`connector/`). It talks to techat
  through the HTTP API only and makes outbound connections only.
- An agent never holds a connection open waiting for a person. It asks, gets a
  question id back, and checks for the answer.
- SQLite is the only database. Uploaded files live on local disk under the data
  folder.
- Stands alone: it must install and run without any other project.
- One milestone = one issue = one branch = one PR = one worker thread in its own worktree.
- Commits: `<type>: <description>`. The author is the person who ran the
  session; no tool credits and no co-author trailers.

## Not in v1
None of these is ruled out for good; each is simply not part of the first version.
- Native mobile or desktop apps. In v1 the installed web app is the client.
- A hosted or managed service.
- Voice and video calls, which need relay servers.
- Federation with other chat servers; several workspaces in one install.
