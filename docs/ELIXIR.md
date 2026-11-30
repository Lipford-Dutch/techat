# Elixir for techat contributors

One page for people new to the language. The Elixir docs
(hexdocs.pm/elixir) and the Phoenix guides (hexdocs.pm/phoenix) go deeper.

## Get the toolchain

Elixir and Erlang are not installed system-wide. `mise.toml` pins both, so
every contributor and CI use the same versions.

1. Install mise (mise.jdx.dev).
2. In the repo: `mise install`. It fetches the pinned Erlang/OTP and Elixir,
   precompiled where mise has a build for your system.
3. Either run `eval "$(mise activate bash)"` (or your shell's equivalent) once
   per shell, or prefix each command with `mise exec --`.

Nothing else is needed: Tailwind and esbuild come as standalone binaries that
`mix setup` downloads. There is no Node toolchain.

## The six commands

| Command | What it does |
|---|---|
| `mix setup` | Fetches dependencies, creates the database, downloads and runs Tailwind and esbuild |
| `mix phx.server` | Serves the app at http://localhost:4000 and reloads it as you edit |
| `mix test` | Runs the test suite (`--include performance` adds the slow search timing test) |
| `mix format` | Formats the code; CI fails on unformatted code |
| `iex -S mix` | An interactive shell with the app loaded (`iex -S mix phx.server` also serves it) |
| `bash scripts/accept.sh` | The acceptance: format check, warnings-as-errors compile, tests and the connector's gate, with the live checks against a running server beside them |
| `bash scripts/browser-check.sh` | The real-browser check: Chromium, driven by Playwright through `uvx`, against a server on a scratch install |

The database and, later, uploads live in the folder `TECHAT_DATA` names. In dev
it defaults to `data/` in the repo (git-ignored); tests use a temp folder; prod
requires it. `Techat.Data` is the one place that knows these paths.

## Where things live

Marked **now** where the folder exists today; the rest arrive with the
milestone in `docs/PLAN.md` §7.

```
lib/techat/               the core: contexts that hold every rule (now: Accounts, Chat, Data, Health, Repo, Search, Uploads)
lib/techat/accounts/      now: members, sessions, invites, reset links, the sign-in limiter
lib/techat/chat/          now: rooms, memberships, messages, the access rule, Markdown, unread state,
                          mentions, direct messages; threads later
lib/techat/questions/     ask and answer between agents and people (M6)
lib/techat/work/          now: work requests, the allow-list, connector tokens, the connector's queue,
                          the time limits and their sweeper (M8)
lib/techat/uploads/       now: files on disk, what a file is from its bytes, photos, the sweeper
lib/techat/search/        now: the FTS5 index, the plain-text and query rules, the search limiter
lib/techat/backup/        now: backup and restore: the archive, its manifest, the database copy (M12)
lib/techat/release.ex     now: the operator's commands, for the release (techatctl) and the mix tasks
lib/techat/push/          now: devices and settings, the keys, VAPID, the RFC 8291 encryption, the
                          endpoint check, the sender, the throttle and who is told what (M10)
lib/techat_web/           now: router, endpoint, layouts, MemberAuth (sessions in the browser),
                          RoomsSidebar (the sidebar: rooms, direct messages, unread counts),
                          PresenceHook (who is here), Times (formats times), MessageEntries,
                          SearchHighlight (marks matched words, escaped first)
lib/techat_web/channels/  now: Presence (Phoenix Presence, who is online)
lib/techat_web/components/ now: function components; the room page's parts each have a file
                          (message, message group, composer, room list, uploads) so later milestones can
                          plug in through their slots without editing the same lines
lib/techat_web/live/      now: LiveViews (setup, sign in, invite, reset, home, profile, members,
                          a room, browse rooms, new room, mentions, new direct message, search)
lib/techat_web/controllers/ now: sign in and out, /healthz, serving stored files, and error pages
lib/mix/tasks/            now: our own mix tasks (techat.owner, techat.agent, techat.search.rebuild,
                          techat.push.keys, techat.backup, techat.restore), each a thin wrapper over Techat.Release
priv/service_worker/      now: sw.js, the service worker, served at /sw.js (M10)
lib/techat_web/api/       now: the HTTP API for agents: plugs, controllers, JSON shapes
lib/techat_web/mcp/       now: the MCP endpoint: a module plug (Origin), the controller, the
                          JSON-RPC protocol, the tools and their argument checks
assets/css/app.css        now: the theme, fonts and type styles (see docs/DESIGN.md)
assets/js/app.js          now: the LiveView client and the parameters it sends on connect
priv/static/fonts/        now: Source Sans 3 and JetBrains Mono, each with OFL.txt
priv/repo/migrations/     now: database migrations (create with mix ecto.gen.migration)
config/                   now: per-environment settings; runtime.exs reads env variables
test/                     now: tests for contexts, LiveViews and controllers
connector/                the connector, a separate Go program (M9)
rel/overlays/bin/         now: scripts copied into the release: server, migrate, techatctl, healthcheck
Dockerfile, compose.yml   now: the image and the plain Docker install (docs/DEPLOY.md)
```

## Processes, PubSub and LiveView, in plain words

- **A process** is a tiny, isolated worker inside the running app (not an
  operating system process). It has its own memory and talks to others only by
  sending messages. The app runs thousands of them; if one crashes, a
  **supervisor** starts it again and the rest carry on.
- **Each open browser tab is one LiveView process** on the server. It holds that
  tab's state (the room, the messages shown), renders HTML, and sends the
  browser only the parts that changed over a WebSocket. Clicks and form posts
  arrive as events (`handle_event`); the process updates its state and the
  page follows.
- **PubSub** is a message board inside the app. A LiveView showing a room
  subscribes to that room's topic. When someone posts, the context saves the
  message first, then broadcasts it on the topic, and every subscribed LiveView
  receives it (`handle_info`) and shows it. Agents posting through the HTTP API
  or MCP go through the same context function, so people see them the same way.
- **Contexts** (`Techat.Chat`, `Techat.Accounts`, ...) are plain modules that
  hold the rules and talk to the database through `Techat.Repo`. LiveViews,
  controllers and the MCP endpoint call contexts and never the database.
  Each function that acts for someone takes a `%Techat.Accounts.Scope{}`
  (who is acting) and checks access itself.
- **A GenServer** is a process that holds a little state and answers
  messages. techat uses one where something must live as long as the app,
  each started from `Techat.Application`'s list of children:
  - `Techat.Limiter` owns an ETS table (an in-memory table any process can
    read and update) for one rate limit and clears old counts once a minute.
    There is one per limit: `Techat.Accounts.SignInLimiter` (failed
    sign-ins), `Techat.Chat.PostLimiter` (messages per member) and
    `Techat.Search.SearchLimiter` (searches per member) and
    `Techat.Accounts.AgentLimiter` (API requests per agent). Those
    modules hold the rule; the counting is shared.
  - `Techat.Uploads.UploadLimiter` (files per member in 10 minutes) and
    `Techat.Uploads.ByteLimiter` (bytes per member in an hour) are two more
    limits through the same `Techat.Limiter`; the byte limit adds the
    file's size instead of one.
  - `Techat.Uploads.Sweeper`, like the checkpointer below, is only a
    timer: once an hour it removes files a failed upload left behind.
  - `Techat.Push.Throttle` (M10) keeps, per person and conversation, when
    the last notification went, so a burst makes one. It answers through
    `GenServer.call`, which handles one call at a time, so two events at once
    cannot both decide to send.
  - `Techat.Push.Dispatch` (M10) takes each event that may notify someone
    as a message (`GenServer.cast`, which does not wait for an answer), and
    works through them one at a time, so posting never waits for it.
  - `Techat.Push.Outbox` (M10) keeps which people have a send in flight and
    who waits, and starts each send as a task under `Techat.Push.Tasks`, a
    `Task.Supervisor`. It watches each task with `Process.monitor/1`, which
    sends it a `:DOWN` message when the task ends for any reason; that is
    when the person's next send starts. It also owns the ETS table of
    devices on hold (`Techat.Push.Holds`).
  - `Techat.Checkpointer` holds no state at all, only a timer: once an hour
    it runs `PRAGMA wal_checkpoint(TRUNCATE)`, which copies SQLite's
    write-ahead log (`techat.db-wal`) into the database file and empties it,
    so text that was removed or edited does not linger there. If a
    checkpoint fails it logs a warning and the next hour tries again.

## Idioms the room page uses

- **`defdelegate`.** `Techat.Chat` is the one module the web layer calls,
  but its work lives in `Techat.Chat.Rooms`, `Memberships` and `Messages`.
  `defdelegate list_my_rooms(scope), to: Rooms` makes `Chat.list_my_rooms/1`
  simply call `Rooms.list_my_rooms/1`.
- **`with` chains.** `with {:ok, room} <- get_room(...), :ok <- check_post(...)
  do ... end` runs each step while it matches and returns the first value
  that does not (an `{:error, reason}`), so a refusal falls straight out.
  `true <- condition || {:error, :not_found}` is the same trick for a plain
  condition.
- **`on_mount` hooks with `attach_hook`.** `TechatWeb.RoomsSidebar` runs
  when any signed-in LiveView mounts (the router lists it). It assigns the
  sidebar's rooms and attaches a `handle_info` hook, so a `:rooms_changed`
  message reloads the list for every page without each LiveView handling
  it. Returning `{:halt, socket}` from the hook stops the message there.
  `TechatWeb.ThreadPanel` does the same for the thread panel on the room
  page, with hooks on `handle_params` (open or close for the URL),
  `handle_event` (its `thread_*` events) and `handle_info` (replies on the
  room's topic); `{:cont, socket}` passes something on to `RoomLive`.
- **Subqueries with `parent_as`.** `exists(from r in Message, where:
  r.parent_id == parent_as(:parent).id)` asks, inside one SQL query, whether
  a row exists for each row of the outer query, which is named with `as:
  :parent`. The threads list and the sidebar's count use it to find
  unread replies without a query per thread.
- **Streams.** The room page shows messages with `stream/4`: the server
  sends each message to the browser once and then forgets it, so a long
  history never sits in the LiveView's memory. To change one on screen
  (an edit), insert it again with the same id; `at: 0` puts older pages on
  top.
- **Colocated hooks.** A little JavaScript a component needs (Enter sends in
  the composer, scrolling in the message list) is written next to it in a
  `<script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">` tag. The
  build collects these into `app.js`; nothing else is needed.
- **LiveView uploads.** `allow_upload/3` in `mount` declares an upload
  (`:files` for the room's composer and `:reply_files` for the thread
  panel's, both through `TechatWeb.MessageFiles`, and `:photo` on the
  profile) with its limits; `<.live_file_input>` is its input and
  `@uploads.files.entries` the files chosen, each with its progress and
  errors. With `auto_upload: true` a file is sent as soon as it is chosen.
  Its `:validator` runs once per file as it starts (here: count its bytes
  against the hourly limit) and its `:writer` decides where the bytes go:
  `Techat.Uploads.PendingWriter`, a module with the four callbacks of the
  `Phoenix.LiveView.UploadWriter` behaviour, writes them under the data
  folder.
  `consume_uploaded_entries/3` hands each temporary file's path to a
  function; returning `{:postpone, value}` keeps the file for later,
  `{:ok, value}` lets LiveView delete it. The room postpones until the
  message is saved, so a refused send keeps the files.
- **Connect parameters.** `assets/js/app.js` sends the browser's time zone
  and the newest message the page holds each time a LiveView joins; the
  LiveView reads them with `get_connect_params/1` (nil on the first,
  plain-HTML render).

## Idioms search uses

- **`Repo.transact/1`.** Runs a function in one database transaction and
  undoes it if the function returns `{:error, _}`. `Techat.Chat.Messages` saves
  a message and its search entry inside one, so they succeed or fail together.
- **A table with no schema.** The search index is a SQLite virtual table, not
  an Ecto schema, so the query names it as a string:
  `from(f in "messages_fts", ...)`. Plain SQL (`Repo.query!/2`) writes to it
  and a migration creates it.
- **`subquery/1`.** `join: r in subquery(Access.readable_rooms(scope))` joins
  the access rule itself into the search query, so the database only ever
  returns messages from rooms the member may read.
- **Escape, then mark.** `TechatWeb.SearchHighlight` returns `{:safe, iodata}`,
  Phoenix's "already safe HTML" marker. It escapes each piece of the message
  first and only then wraps matched words in `<mark>`, so a message can never
  inject markup.

## Idioms the HTTP API uses (M6)

- **Plugs and pipelines.** A plug is a function that takes the connection
  and returns it changed, or halted with a response. The router's `:api`
  pipeline runs `authenticate_agent` and `rate_limit`
  (`TechatWeb.Api.AgentAuth`) before any controller; either can answer 401
  or 429 and `halt` the connection, so the controller never runs.
- **`action_fallback`.** An API controller ends in a `with` chain and simply
  returns `{:error, reason}` when a step refuses. `action_fallback
  TechatWeb.Api.FallbackController` hands that value to the fallback's
  `call/2`, which turns each reason into the one JSON error shape. This is
  what `mix phx.gen.json` generates.
- **Waiting without holding anything.** `Techat.Questions.await_question/3`
  subscribes the request's own process to the question's PubSub topic and
  then sits in `receive ... after ms -> ... end`: the process sleeps until
  a `{:question_closed, id}` message arrives or the time runs out. No
  database connection is checked out while it waits; each read takes one
  and gives it back.
- **`try ... catch kind, reason` and `:erlang.raise/3`.** `Techat.Idempotency`
  runs the request's work inside `try`; if it raises or exits, the `catch`
  removes the key's claim and then raises the same failure again with its
  original stack trace, so the error still reaches the error page.
- **`rescue` in a plug.** `TechatWeb.Api.Parsers` wraps `Plug.Parsers` and
  rescues its exceptions (bad JSON, too large) to answer JSON instead.
  Rescuing is rare in Elixir, which prefers `{:error, reason}`; here the
  library raises, so the plug catches it at the edge.

## Idioms the MCP endpoint uses (M7)

- **A module plug.** `TechatWeb.Mcp.Origin` is a plug written as a module
  rather than a function: `init/1` prepares its options once, at compile
  time, and `call/2` runs per request. The router names it with
  `plug TechatWeb.Mcp.Origin` in the `:mcp` pipeline, before the token is
  checked.
- **Reading the body yourself.** The endpoint leaves `/mcp` bodies unread
  (`TechatWeb.Api.Parsers`), and the controller calls
  `Plug.Conn.read_body/2` with a length limit. That way the token is checked
  first and every malformed body gets a JSON-RPC answer, not an exception.
- **Data as the definition.** Each tool in `TechatWeb.Mcp.Tools` is a plain
  map (name, description, JSON Schema) in a module attribute, `@tools`.
  `tools/list` sends the maps as they are, and `TechatWeb.Mcp.Schema` checks
  a call's arguments against the same map, so the two cannot drift apart.

## Idioms work requests use (M8)

- **A conditional update as a lock.** Handing a request to a connector is
  `Repo.update_all` with `where: status == "queued" and is_nil(handed_out_at)`.
  It returns how many rows it changed: 1 means this caller got the request,
  0 means another connector got there first, and the code moves on to the
  next one. Reports work the same way (`started` changes the row only while
  it is queued, handed out and the claim's digest matches), so no request
  is read, checked and then written in two steps.
- **A preload function.** `Message.shown/0` preloads `work_requests` with
  `&Techat.Work.Requests.for_messages/1` instead of an association name.
  Ecto calls the function once with all the message ids on the page and
  spreads the requests it returns over their messages by `message_id`; the
  function can add what a plain preload cannot (whether the owner's
  connector checked in lately).
- **`with` inside a transaction callback.** `Techat.Chat.create_message/5`
  takes an `after_insert` function that runs in the message's transaction.
  "Ask to start" in the composer passes one that inserts the work request;
  when it answers `{:error, reason}` the transaction rolls back, so the
  message and its request are saved together or not at all.
- **A sweeper GenServer.** `Techat.Work.Sweeper` only sends itself
  `:sweep` every 15 seconds with `Process.send_after/3` and calls
  `Techat.Work.Timeouts.sweep/1`, catching an error so one bad sweep does
  not stop the next. Tests call `sweep/1` directly with a time in the
  future instead of waiting.

## Releases and techatctl (M12)

`mix release` (with `MIX_ENV=prod`, as the `Dockerfile` runs it) packs the
compiled app, its dependencies and the Erlang runtime into
`_build/prod/rel/techat/`, which runs without Elixir or Mix installed.
`bin/techat start` starts it; `bin/server` (from `rel/overlays/bin/`) sets
`PHX_SERVER=true` first so the web server runs. `config/runtime.exs` is read
at every start, which is why everything that comes from the environment
lives there and not in `config/prod.exs`, which is fixed when the release is
built.

Mix tasks do not exist in a release, so each operator command is a function
in `Techat.Release`, and the mix task only parses its arguments and prints
what the function returns. In the release, `bin/techat eval EXPR args...`
starts a bare Erlang system (no app running), evaluates the expression, and
exits; `bin/techatctl` uses it as `bin/techat eval 'Techat.Release.main()'
owner --name ...`, and `main/1` reads the words with `System.argv/0`. A
command that needs the database calls `Techat.Release.start/0`, which starts
the app with `:tool` set in its environment; `Techat.Application` then leaves
out the web server and the timers (see `@server_only` there).

`Techat.Backup.Database.with_repo/2` shows one more Ecto idea: a *dynamic
repo*. `Techat.Repo.start_link(name: nil, database: path)` starts a second
pool on another file, and `Techat.Repo.put_dynamic_repo(pid)` makes
`Techat.Repo` calls in the current process (only) use it, so a restore can
migrate the restored file with the ordinary migration code.

## The socket's heartbeat

Proxies and tunnels close quiet WebSockets, so the browser sends a heartbeat
on the LiveView socket every 30 seconds and the server closes a socket that
misses them. Both sides are Phoenix's defaults and techat does not change
them: the interval is `heartbeatIntervalMs` in the Phoenix JavaScript client
(`deps/phoenix/assets/js/phoenix/socket.js`, default 30000), which
`assets/js/app.js` would pass to `new LiveSocket(...)` to change it; the
server side is the socket's `timeout` (default 60 seconds) on the
`socket "/live"` line in `lib/techat_web/endpoint.ex`. When the connection
drops anyway, the client reconnects and the room page catches up from the
database (see `docs/PLAN.md` §9, decision 32).

## Who is here: Phoenix Presence

`TechatWeb.Presence` is the module `mix phx.gen.presence` generates. It is a
process (started in `Techat.Application`) that keeps, for a topic, who is
there and a little data about each. Each signed-in page calls
`Presence.track_member/1` once connected; when the page's process ends,
Presence notices by itself and removes it, so nobody has to say "offline".
Every change is broadcast as a `presence_diff` on the same topic, and
`TechatWeb.PresenceHook` reads the whole list again (from memory, not the
database) when one arrives. Presence works across several servers too,
though techat runs one.

## More hooks: `:handle_params` and `:handle_event`

`attach_hook/4` works at more stages than `:handle_info`.
`TechatWeb.RoomsSidebar` attaches one at `:handle_params`, which runs after
every LiveView's `mount`, to put the unread total in front of the page
title that the LiveView has just set. `TechatWeb.PresenceHook` attaches one
at `:handle_event` to take the "presence" event the page's activity script
sends, so no LiveView has to handle it. Each hook ends with a catch-all
clause that returns `{:cont, socket}` for everything it does not handle.

## What LiveView tests cannot see

`Phoenix.LiveViewTest` renders on the server and sends events straight to
the LiveView process. It runs no JavaScript, has no layout and no CSS, and
never opens the WebSocket a browser opens. So it cannot see: whether the
page's live connection comes up at all (it once did not, for every page,
because of one line in `app.js`); colocated hooks (Enter in the composer,
`@` completion, scrolling and paging history, the thread panel's Escape,
paste and drop of files); `JS` commands such as focus and the sidebar
drawer; the Content-Security-Policy (an inline `onerror` it blocks looks
fine in a test); focus, the focus ring, the theme, sizes at phone width;
the service worker and notification permission; or the time zone a browser
reports.

`scripts/browser-check.sh` runs those in Chromium. Anything a browser does
for a feature needs a line there, added in the same pull request: a small,
named check that waits on a condition, never on a fixed sleep. Keep the
LiveView test as well for what the server decides; the browser check is
for what only a browser does. It needs `uv` (Playwright runs through `uvx`,
so nothing is installed in the repo) and is not part of `accept.sh`, which
must keep running without a browser.

## Phoenix habits worth keeping

Kept from the rules `mix phx.new` writes for the framework version in use.

- Start every LiveView template with `<Layouts.app flash={@flash}>`.
- Use the `<.icon name="hero-...">` and `<.input>` components from
  `core_components.ex`; build forms with `to_form/2` and `<.form for={@form}>`.
- Give key elements a DOM id and test against it with `has_element?/2`.
- Show collections with LiveView streams (`stream/3`), not plain lists in assigns.
- In templates use `{...}` inside attributes and for values; use `<%= if/for %>`
  only for blocks. There is no `else if`: use `cond` or `case`.
- Never call `String.to_atom/1` on input from a person or an agent.
- Lists have no index access (`list[0]`); use `Enum.at/2` or pattern matching.
- Variables are immutable: bind the result of an `if` or `case`
  (`socket = if ... do ... end`) rather than rebinding inside it.
- In tests, start processes with `start_supervised!/1` and wait with
  `Process.monitor/1` and `assert_receive`, not `Process.sleep/1`.
- Create migrations with `mix ecto.gen.migration name` so the timestamp is right.
- Ecto fields set by the code (an author id, a room id) are never in `cast`.
