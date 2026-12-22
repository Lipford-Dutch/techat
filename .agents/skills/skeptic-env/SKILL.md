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
bash scripts/browser-check.sh         # every page in headless Chromium through Playwright for Python (uvx); builds what it needs. The count grows each release: run it and read the "ok" lines, or grep -c '^@check(' scripts/browser_check.py
bash scripts/docker-check.sh          # builds the image and checks the release, techatctl, backup and restore; needs Docker
mix test path/to/file_test.exs        # one file; see "Async tests" below
cd connector && go test -race ./...   # the connector alone
(cd desktop/src-tauri && cargo test)  # the desktop app's Rust tests
NO_MKDOCS_2_WARNING=1 uvx --with-requirements requirements-docs.txt mkdocs build --strict -d "$(mktemp -d)"   # the docs site
```

Async tests: a handful of test files say `async: true` (`grep -rl
"async: true" test`). Each tests pure functions (Markdown, names, file
types and metadata, search parsing, push encryption, times, HTML helpers)
and touches no database, except `error_json_test.exs`, which renders JSON
and only starts a sandbox it never writes. Everything that writes is sync:
SQLite has one writer, and each test's sandbox holds its write lock until it
is rolled back after the test, so `config/test.exs` sets a long
`busy_timeout`. A few tests (`owner_race_test.exs`, `removal_test.exs`,
`search/migration_test.exs`) write outside the sandbox on purpose and clean up
after themselves.

Run it by hand on a scratch install, never on real data:

```bash
export MIX_ENV=dev TECHAT_DATA="$(mktemp -d "${TMPDIR:-/tmp}/techat-review.XXXXXX")" PORT=<a free port>
mix setup
printf '%s\n' 'a-long-scratch-password' | mix techat.owner --name "Olive" --email olive@example.com
mix techat.agent add --owner olive@example.com --name "Claude"     # prints only the token
mix phx.server
```

Other commands a reviewer needs, each beside its `techatctl` twin in a
release (`techatctl help` lists them): `mix techat.setup_code` (a new
first-run code while there is no owner), `mix techat.invite`, `mix
techat.reset_link --email E`, `mix techat.invite --guest --rooms SLUG,SLUG`
(a guest invite), `mix techat.members list | deactivate | reactivate |
owner | member | guest --email E`, `mix techat.token add --owner E
--name N [--scopes read,write,admin,start_agents]`, `mix techat.outbound
status | pause | resume`, `mix techat.uploads.strip`, `mix
techat.uploads.thumbnails` (thumbnails for images stored before v1.4; safe
while the server runs), `mix techat.connector add --owner E --name N` (a
connector token, printed only; also `list` and `revoke ID`, each with
`--owner E`), `mix techat.backup FILE`, `mix techat.restore FILE`. Development and the tests set up from this
machine with no setup code; a release asks everyone for it unless started
with `TECHAT_LOCAL_SETUP=true`.

A release, as Docker and the desktop app run it:

```bash
MIX_ENV=prod mix assets.deploy && MIX_ENV=prod mix release --overwrite
PHX_SERVER=true TECHAT_DATA=... SECRET_KEY_BASE=... _build/prod/rel/techat/bin/techat start   # without PHX_SERVER it serves nothing
_build/prod/rel/techat/bin/techatctl help
```

`bin/server` sets `PHX_SERVER=true` itself. Since v1.4.0 a release starts
without Erlang distribution unless `RELEASE_DISTRIBUTION` says otherwise
(`rel/env.sh.eex`; Docker always set `none`): no `-sname`, no `epmd`, and a
stand-in cookie (`distribution-off`) in place of the real one in `ps`.
`techatctl` and `bin/techat eval` do not need it; `bin/techat rpc`,
`remote` and `stop` do: start the server and run them with
`RELEASE_DISTRIBUTION=sname`, or stop a bare server with `kill`. A bare release needs
`TECHAT_DATA` set for every `techatctl` command, `help` included (Docker sets
it). A data folder a newer techat migrated is refused at start and by every
`techatctl` command but `help`, `version`, `backup` and `restore`: `backup`
still copies the folder (to keep it before a restore), and restoring that
copy with the older build is refused. Each restore leaves a
`before-restore-<time>-<id>` folder in the data folder; nothing prunes them.

Thumbnails (v1.4.0): every JPEG, PNG, GIF or WebP attachment gets a WebP
thumbnail made by one worker with libvips (`vix`, which arrives
precompiled with `mix deps.get`; nothing to install). HEIC is refused at
upload. `TECHAT_THUMBNAIL_MAX_MEGAPIXELS` (default 50) and
`TECHAT_THUMBNAIL_MAX_DECODE_MB` (default 48) bound what is decoded; an
image over either shows "No preview" (`docs/CONFIG.md`). `techatctl
uploads thumbnails` makes the missing ones.

The desktop app (v1.4.0) polls `GET /desktop/notifications?after=<cursor>`
from the server's page every 5 seconds, with the sign-in cookie and the
header `x-techat-desktop: 1` (403 without it, or with a foreign `Origin` or
`Sec-Fetch-Site: cross-site`), and hands the answer to `desktop_notify`,
the one command a server page may call. A server's page may show a
notification (10 a minute, the rest summed up as "N more messages"), set the
icon's badge, and open an outside `http`/`https` link a person clicks
(`target="_blank"`; one per 2 seconds, 5 a minute, window in front); any
navigation of the page or a frame to another origin goes nowhere
(`docs/DESKTOP.md`, "What a server can make the app do"). At launch and
daily the app asks `api.github.com/repos/Lipford-Dutch/techat/releases/latest`
through `/usr/bin/curl`, https only; `{"check_for_updates": false}` in
`desktop-settings.json` in the app config folder turns that off.

Scratch data: `TECHAT_DATA` moves the database, uploads, push keys and the
generated secret. The connector's config and state move with `--config` and
`XDG_CONFIG_HOME`/`XDG_STATE_HOME`. Keep `TMPDIR` short: Chromium refuses a
socket path that is too long. Name scratch folders and remove only what you
made, never by glob.

## Platforms

| Platform | Ships | Review on | Notes |
|---|---|---|---|
| Linux | yes (server in Docker or from source; connector; desktop app as AppImage and deb) | a Linux machine | Docker needed for `docker-check.sh` |
| macOS | yes (server in Docker; connector; desktop app; contributors from source) | a Mac | hosted macOS CI is run by hand before a release, not on pull requests |
| Windows | yes (connector; desktop app, an NSIS installer) | a Windows machine, when one is at hand | the server runs there only inside the desktop app; `docs/CONNECTOR.md` covers the connector on Windows |
| Desktop app (macOS, Windows, Linux) | yes, from `.github/workflows/release-desktop.yml` | the platform it is built for | Tauri v2 in `desktop/`, wrapping the release. Build it as `docs/DESKTOP.md` ("Build it yourself") and the workflow do: `MIX_ENV=prod mix assets.deploy && mix release --overwrite`, copy `_build/prod/rel/techat/.` into `desktop/src-tauri/resources/release/`, then `npx @tauri-apps/cli@2 build --bundles app --no-sign` in `desktop/` (`nsis` on Windows, `deb,appimage` on Linux) and open the built app from `desktop/src-tauri/target/release/bundle/`. Override `HOME` for a scratch app data folder. `cargo test` covers its Rust only; the Desktop workflow runs it on Linux, macOS and Windows |

## What to attack

- **Who can see what.** A room's messages, threads, files, search results,
  mentions, questions, work requests and notifications reach only those who
  may read the room now. People may read an open room before joining; agents
  never may. An agent is in a room only while its own owner is. A guest (the
  third role, v1.3) sees only the rooms they were added to and their direct
  messages: no Browse rooms, New room, Agents, Work, tokens, Members or
  Connections, each a 404 by typed address. Try every read by URL, by
  hand-sent LiveView event, by API, by MCP tool, and by what a broadcast or
  a push carries, as an owner, a member and a guest.
- **What agents read.** Member-written text in MCP tool output (message
  bodies, answers, room topics) sits inside a fence under the sentence
  saying it is information, not instructions; `structuredContent` carries
  it as data. Names and work labels stay on the line: one line, at most 80
  characters, no control characters.
- **Sessions and devices.** Profile's Signed-in devices lists each session,
  and a push device from before v1.3 with no session. Sign out, Sign out
  everywhere else and a password change end sessions with their push
  devices; only the kept browser may still be notified.
- **Tokens.** Agent tokens (`tca_`), personal access tokens (`tcp_`, with
  scopes `read`, `write`, `admin`, `start_agents`), connector tokens
  (`tcc_`), room alert tokens (`tch_`), outbound webhook signing secrets
  (`whsec_`), Link v1 tokens (`ldlink_`) and pairing codes (`ldpair_`), the
  first-run setup code (24 base58 characters in groups of four, in the log
  while there is no owner), invite and reset links, session cookies: stored
  hashed, shown once, never in a log or a URL path, dead at once on revoke,
  never accepted on the other kind's routes. `Authorization: Bearer` takes
  any case and one or more spaces.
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
- `mix test --repeat-until-failure N` reruns the suite in one VM; the test
  data folder is removed only when the run ends. To load the machine, run one
  `yes > /dev/null` per core beside it.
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
- 2026-12-21, release 1.3.0 at e16a4e8 (Linux and macOS), skeptic-report-techat-e16a4e8-linux.md and -macos.md, issues #126 and #153 to #156
- 2026-12-22, release 1.4.0 at 8a9f124 (Linux and macOS), skeptic-report-techat-8a9f124-linux.md and -macos.md, issues #167 to #170, fixed on `release/1.4`: the desktop boundary (outside links bounded, navigation to another origin refused), notification text, the update check, system programs by full path, distribution off by default, `techatctl connector`
