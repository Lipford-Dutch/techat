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
planned, no code yet. Last touched 2026-11-30. `docs/PLAN.md` is a draft:
the shape, stack and v1 features are decided and researched
(`docs/RESEARCH.md`); M0 has not happened. Issues #1 to #13 are M0 to M12.

## Commands
```bash
bash scripts/accept.sh   # the acceptance; passes once M0 lands (needs the generated Phoenix app)
```

## Pointers
- `docs/PLAN.md` — goal, feature matrix, architecture, contract, milestones, decisions.
- `docs/RESEARCH.md` — background, with a list of what was and was not checked.
- `docs/DESIGN.md` — how techat looks and talks: principles, words, color, type, spacing, patterns and the starting theme for M0. Read before any UI work.

## Conventions & Gotchas
- Prefer what Phoenix generates and the plain OTP way over a cleverer structure, and say why in `docs/PLAN.md` §4
  before adding a dependency. Explain an Elixir idiom in the PR when you use
  one a newcomer would not guess.
- Elixir and Erlang are not installed system-wide. M0 pins them with mise; use
  the pinned versions and never a system package.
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
