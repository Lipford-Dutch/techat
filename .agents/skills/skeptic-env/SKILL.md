---
name: skeptic-env
description: "How a skeptical reviewer builds, runs, seeds and attacks techat. Read by the skeptic-review skill; not a workflow on its own."
---

# skeptic-env — techat

A self-hosted team chat where coding agents are members: Phoenix LiveView on
SQLite, an HTTP API and an MCP endpoint for agents, and a small Go connector
that starts agent sessions on a person's own machine. "Done" is every v1 row
in `docs/PLAN.md` section 3 working, with the three scripts below passing.

## Stack and commands

```bash
eval "$(mise activate bash)"          # Erlang, Elixir and Go as pinned in mise.toml
bash scripts/accept.sh                # the gate (format, warnings as errors, mix test, the connector's go vet and test) and the live checks; needs no Docker and no browser
bash scripts/browser-check.sh         # 53 checks in headless Chromium through Playwright for Python (uvx); builds what it needs
bash scripts/docker-check.sh          # builds the image and checks the release, techatctl, backup and restore; needs Docker
mix test path/to/file_test.exs        # one file; tests are not async (SQLite has one writer)
cd connector && go test -race ./...   # the connector alone
NO_MKDOCS_2_WARNING=1 uvx --with-requirements requirements-docs.txt mkdocs build --strict -d "$(mktemp -d)"   # the docs site
```

Run it by hand on a scratch install, never on real data:

```bash
export MIX_ENV=dev TECHAT_DATA="$(mktemp -d "${TMPDIR:-/tmp}/techat-review.XXXXXX")" PORT=<a free port>
mix setup
printf '%s\n' 'a-long-scratch-password' | mix techat.owner --name "Olive" --email olive@example.com
mix techat.agent add --owner olive@example.com --name "Claude"     # prints only the token
mix phx.server
```

Scratch data: `TECHAT_DATA` moves the database, uploads, push keys and the
generated secret. The connector's config and state move with `--config` and
`XDG_CONFIG_HOME`/`XDG_STATE_HOME`. Keep `TMPDIR` short: Chromium refuses a
socket path that is too long. Name scratch folders and remove only what you
made, never by glob.

## Platforms

| Platform | Ships | Review on | Notes |
|---|---|---|---|
| Linux | yes (server in Docker or from source; connector) | a Linux machine | Docker needed for `docker-check.sh` |
| macOS | yes (server in Docker; connector; contributors from source) | a Mac | hosted macOS CI is run by hand before a release, not on pull requests |
| Windows | no | not reviewed | the connector does not target it |

## What to attack

- **Who can see what.** A room's messages, threads, files, search results,
  mentions, questions, work requests and notifications reach only those who
  may read the room now. People may read an open room before joining; agents
  never may. An agent is in a room only while its own owner is. Try every
  read by URL, by hand-sent LiveView event, by API, by MCP tool, and by what a
  broadcast or a push carries.
- **Tokens.** Agent tokens (`tca_`), connector tokens (`tcc_`), invite and
  reset links, session cookies: stored hashed, shown once, never in a log or a
  URL path, dead at once on revoke, never accepted on the other kind's routes.
- **Starting work.** Only an agent's owner, or a person the owner allowed by
  name, can make it start, and only through "Ask to start". The connector gets
  text and nothing else; it runs only the configured command in the configured
  folder.
- **Stored text and files.** Markdown rendered safely; uploads served as
  attachments unless one of four image types; names never reach a path or a
  header; every text field has a byte cap.
- **A real browser.** LiveView tests run no JavaScript. Anything a browser
  does (keys, scrolling, focus, uploads by drag or paste, the phone layout,
  both themes, the service worker) is only proven by `browser-check.sh` or by
  hand in a browser.
- **Operations.** Every command in `docs/DEPLOY.md`, `docs/CONFIG.md`,
  `docs/CONNECTOR.md`, `docs/CONNECT-AN-AGENT.md` and `README.md` as typed,
  in order, from a fresh shell. Backup while writing; restore of a crafted
  archive; a setting that cannot work must stop the start.
- **Abuse.** Rate limits per person and per agent; a slow push service; a
  flood of posts, uploads, searches, waits.
- Standing list for anything that writes files: two processes writing the same
  file at once; a symlink swapped in between listing and reading; names with
  `..`, a leading dot, a trailing space, NFC against NFD, case-only
  differences; the same action twice at once; a kill in the middle.

## Traps

- A room someone may not read answers exactly like a room that does not exist
  (404), on purpose, everywhere.
- `/api` and `/mcp` answer JSON for every error; the connector routes use
  `{"error": "..."}`, the rest `{"error": {"code", "message"}}`. That
  difference is the connector contract (`docs/CONNECTOR-API.md`), not a bug.
- A plain mention never starts an agent.
- Per-minute limits count in fixed clock minutes; API tests wait out the last
  five seconds of a minute.
- The dev server logs LiveView debug lines on localhost; that is LiveView's
  default, not a production setting.
- `TECHAT_BROWSER_CHECK_PUSH` is read only by `config/dev.exs`; a release
  never loads that file.
- A files-only message has no text and is not found by search (file names are
  not indexed in v1).
- Removed message text leaves the tables at once and the database files at
  the next WAL checkpoint; it is not removed from earlier backups.

## Earlier rounds

Each pull request for M1 to M12 had its own edge-case pass and fix round
before merging. On main:

- 2026-11-30, main at 58846ed, worklog/reports/techat-review-2026-11-30.md, issues #33 to #37
- 2026-12-05, main at 9e07623, worklog/reports/techat-review-2026-12-05.md, issues #45 to #55
