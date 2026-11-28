# techat

A small self-hosted team chat (the name is short for "team chat") built for a
handful of people working with coding agents. People use rooms, threads, direct
messages and file uploads in a browser or an installed web app; agents are
members that post progress, ask a person a question and wait for the answer,
through an MCP server and an HTTP API the chat serves itself. Built with Elixir
and Phoenix LiveView on SQLite. "Done" for v1 is every row marked v1 in
`docs/PLAN.md` §3 passing `scripts/accept.sh` on Linux and macOS.

## Status
planned, no code yet. Last touched 2026-11-28. `docs/PLAN.md` is a draft:
the shape, stack and v1 features are decided; the research pass and M0 have
not happened.

## Commands
```bash
bash scripts/accept.sh   # the acceptance; passes once M0 lands (needs the generated Phoenix app)
```

## Pointers
- `docs/PLAN.md` — goal, feature matrix, architecture, contract, milestones, decisions.
- Origin of the idea: `~/Projects/project-ideas/ideas/team-chat/`.
- Session logs: `~/Projects/worklog/projects/techat.md` (not in this repo).

## Conventions & Gotchas
- This is Keith's first Elixir project. Prefer what Phoenix generates and the
  plain OTP way over a cleverer structure, and say why in `docs/PLAN.md` §4
  before adding a dependency. Explain an Elixir idiom in the PR when you use
  one a newcomer would not guess.
- Elixir and Erlang are not installed system-wide. M0 pins them with mise; use
  the pinned versions and never a system package.
- Nothing in the build or at runtime may need a paid service. Push
  notifications use the open Web Push protocol with the install's own keys.
- Agents are members, not a bolt-on. Anything a person can read or post in a
  room, an agent with access to that room can too, through the same context
  functions the LiveViews call.
- An agent never holds a connection open waiting for a person. It asks, gets a
  question id back, and checks for the answer.
- SQLite is the only database. Uploaded files live on local disk under the data
  folder.
- Stands alone: it must install and run without any other repo of Keith's.
- One milestone = one issue = one branch = one PR = one worker thread in its own worktree.
- Commits: `<type>: <description>`, author @ContractorKeith only.

## Out of Scope
- Voice and video calls: they need relay servers.
- Federation with other chat servers, several workspaces in one install, a
  hosted service.
- Native mobile or desktop apps. The installed web app is the client.
