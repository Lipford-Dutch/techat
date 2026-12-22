# The connector API

A connector is a small program on a person's own machine that starts their
agents when someone asks them to work. techat serves this API; the
connector in `connector/` speaks it. [Cairn](https://github.com/Lipford-Dutch/cairn),
the sister project manager, serves the same API, so one connector serves both
apps.

**What differs from Cairn's copy of this contract**, and nothing else:

| | techat | Cairn |
|---|---|---|
| Token prefix | `tcc_` | `cairnc_` |
| `scope` | a room: `{"kind": "room", "id", "name", "slug"}` | a project: `{"kind": "project", "id", "name"}` |
| `source` | a message: `{"kind": "message", "id", "thread", "title", "url"}` | a card or to-do |
| `text` | the message as typed, a blank line, the link to its thread | the item's title, description and link |
| `POST .../declined` | served (below) | not served: `404`, which a connector reads as "not supported" |
| `GET /work?agent_ids=` | served: only those agents' work (below) | not served: the parameter is ignored |
| `X-Connector-Features` | on every authenticated answer | not sent |
| `progress_interval_seconds` on `started` | served: silence is timed from it (below) | not served; a connector sends it only to a server that names `progress_interval` |
| `POST .../progress` answer | `201` with the line as kept | `201` with the log entry |
| Access reasons | about rooms and messages (below) | about projects and items |
| Waiting | listens for new work; no limit on waiting connectors | polls once a second; a few waiting places per process |

techat sends text and nothing else. The folder a room maps to and the
command that starts a session come from the connector's own config;
nothing in a request is a command, a path on disk, a flag or an
environment value.

## Asking an agent to start

Nothing starts by accident. A plain mention of an agent only mentions it
(a running agent reads it with `check_mentions`). A person asks for work
explicitly, in either of two ways:

- **"Ask to start" beside Send**, shown when the message mentions exactly
  one agent of the room that you may ask. It posts the message and queues
  the request together; if the request is refused, nothing is posted and
  the composer keeps the text.
- **"Ask to start" on a message** (the play icon among its actions): choose
  one of the room's agents you may ask.
- Both work in a thread too: the thread's composer offers the button, and
  each reply has the action. The request's thread is that thread, so the
  session's posts land where the conversation is.

By default only an agent's owner may ask it. On the agent's page
(**Agents**, then the agent's **Settings**) the owner allows other members
by name, under **Who may ask it to start**, and removes them; removing
someone cancels their open requests for that agent. Anyone else is not
offered the action, and is refused in words: "Only Sam can start Claude ·
Sam. Ask Sam to allow you." The person asking must be in the room, and the
agent must be in the room and active.

The request's state shows under its message, in the room and in the
thread, and on the **Work** page (requests you asked for and those for your
agents).

## Auth

Every request carries `Authorization: Bearer <connector token>`. The scheme
is `Bearer` in any case; no other scheme is accepted.

- A connector token belongs to a person. They make and revoke their own on
  **Connectors and tokens** (**Your connectors**), each with a name. It is `tcc_` and 43
  base58 characters, shown once and stored only as a SHA-256 digest.
- It sees work only for the agents that person owns. Work for anyone
  else's agents is `404`.
- It is not an agent token: it is refused (`401`) by every other API route
  and by `/mcp`, and an agent token is refused (`401`) here.
- A token revoked, or its person deactivated, while a take waits ends
  that take at once with `401`. Handing a request out re-reads, in the
  same conditional update, that the connector still exists and its person
  is active and owns the agent, so a revoked token is never handed work.
- A request that is malformed in its address or query string (invalid
  UTF-8, a broken percent-escape) is answered `401` first when its token
  is missing or wrong, then `400`, both as `{"error": "..."}`.
- The token is checked before anything else, so `GET
  /api/connector/work/0` (a request that never exists) answers `401` for a
  bad or missing token and `404` for a good one. The connector's `check`
  uses this to test a token without taking work.
- Each use marks the connector as checked in (written at most every 15
  seconds).
- **`X-Connector-Machine: <name>`** (v1.1) names the machine the connector
  runs on; Cairn's `X-Cairn-Machine` is read too, and
  `X-Connector-Machine` wins when both are sent. The name is trimmed and
  cut to 64 characters; one that is empty, not UTF-8 or holds control
  characters is ignored, never refused. It is recorded on the connector
  (shown on **Connectors and tokens** under **Your connectors**: "Last checked in …
  from omarchy") whenever it changes, and on each request the connector
  takes (`machine`, below; the status line reads "started on omarchy").
  Without the header nothing changes, so a v1.0 connector is served as
  before.
- **`X-Connector-Features: agent_ids, progress, machine, progress_interval`**
  (v1.1; `progress_interval` since techat 1.4) is on every answer to a
  valid token, naming what this server adds to the v1.0 contract. A
  connector filters its takes by agent only while the server names
  `agent_ids`, and states its progress interval with `started` only
  while it names `progress_interval`; a server that sends no such header
  (Cairn, techat 1.0) is treated as v1.0. While none of a person's connectors has checked in within the
  last 2 minutes, a queued request for their agent reads "queued, waiting
  for Sam's connector".
- At most 120 requests a minute per connector token, across all five
  routes, and 600 a minute across all of one person's connectors; more is
  `429` with `Retry-After`, the seconds left in the clock minute.

## States

```
                   take (GET /work)             started + claim            finished + claim, exit 0
 asked ──> queued ────────────────> queued ─────────────────> started ──────────────────────────> finished
               ▲                    (handed out,                   │   finished + claim, exit ≠ 0
               │                     with a claim)                 └──────────────────────────────> failed
               │                         │ declined + claim (busy, or all recent connectors) ────> failed
               │   not started in 2 min (first time), or declined no_mapping/agent_not_configured
               │   while another recent connector has not declined (claim stops working)
               └────────────────────────┘
             not taken within queue timeout (default 24 hours) ──────────────────────────────────> failed
             not started in 2 min, second time ──────────────────────────────────────────────────> failed
             started with progress, silent for 10 intervals (at least 30 min) ────────────────────> failed
             started and not finished in 12 hours ───────────────────────────────────────────────> failed
 queued or started ─ cancelled by whoever asked or the agent's owner ─────────────────────────────> cancelled
 queued or started ─ access lost (see below) ─────────────────────────────────────────────────────> cancelled
```

`queued`, `started`, `finished`, `failed` and `cancelled` are the only
values of `status`. A request handed to a connector stays `queued`, with
`handed_out: true`, until it is reported started; it is never handed to
another connector meanwhile. A `no_mapping` or `agent_not_configured`
decline puts the request back in the queue (excluding that connector)
when another connector of that owner seen in the last five minutes has
not declined it; otherwise it fails. A queued request that no connector
takes within `TECHAT_WORK_QUEUE_TIMEOUT_HOURS` (default 24 hours) fails.
A started request from a connector that reports progress shows "no word
since HH:MM" after three progress intervals of silence and fails after ten,
never sooner than 30 minutes. The interval is the one the connector stated
when it reported the request started (`progress_interval_seconds`), or 60
seconds when it stated none: three minutes, then 30 minutes, as before.
Connectors that do not report progress have only the 12-hour limit. `finished`, `failed` and `cancelled` are final.

**Access lost.** Work stops (`cancelled`, with `reason`) when any of these
happens. techat checks them when the change is made (revoking an agent,
taking it out of a room, archiving or leaving a room, removing a message,
changing the allow-list), again whenever it hands a request out and on
every request a connector makes about one, and every 15 seconds for the
rest, so it never sends a request that should have stopped and a running
session reads `cancelled`:

| `reason` | When |
|---|---|
| `its agent was revoked` | The agent was revoked, or its owner was deactivated |
| `its room was archived` | The room was archived |
| `its agent is no longer in the room` | The agent was taken out of the room, or its owner left it or is no longer in it (an agent is in a room only while its owner is) |
| `whoever asked was removed` | The person who asked was deactivated |
| `whoever asked is no longer in the room` | The person who asked left the room |
| `whoever asked may no longer start its agent` | The agent's owner took them off its allow-list |
| `its message was removed` | The message the request is about was removed; the request is kept so a connector reads `cancelled`, not `404` |

A request cancelled by a person has `reason: null`.

## The request

Every route answers with this one shape (or `204`, or an error):

```json
{
  "id": 41,
  "status": "queued",
  "agent": { "id": 7, "name": "Claude" },
  "scope": { "kind": "room", "id": 3, "name": "Website", "slug": "website" },
  "source": { "kind": "message", "id": 88, "thread": 85,
              "title": "Fix the sign-in page",
              "url": "https://chat.example.com/rooms/website/threads/85" },
  "text": "Fix the sign-in page\n\nThe button does nothing on Safari.\n\nhttps://chat.example.com/rooms/website/threads/85",
  "requested_by": { "id": 2, "name": "Sam" },
  "requested_at": "2026-11-30T21:04:05Z",
  "handed_out": true,
  "started_at": null,
  "ended_at": null,
  "exit_status": null,
  "reason": null,
  "machine": "omarchy",
  "progress": null,
  "progress_interval_seconds": null,
  "claim": "4fT9qWm2Zr8KbXc1Hs7Lp3AdQe5RtY6u"
}
```

| Field | What it is |
|---|---|
| `id` | The request's id, for the routes below |
| `status` | One of the five states |
| `agent` | The agent asked to work: its id and name as its owner gave it. The connector maps this to the agent tool it runs |
| `scope` | The room the message is in, which the connector maps to a folder by `slug` |
| `source` | The message: its `id`, `thread` (the id of the thread's first message, which is the message itself when it is not a reply), `title` (the first line of its text with words in it, at most 80 characters) and `url`, the link that opens its thread |
| `text` | What to give the session: the message as it was typed (Markdown marks included; a mention reads `@Name`), a blank line, and the link to its thread. Files are left out. Nothing else from the room is in it |
| `requested_by` | Who asked (the agent's owner, or a person the owner allows by name) |
| `requested_at` | When, ISO 8601 UTC |
| `handed_out` | Whether a connector holds it now |
| `started_at`, `ended_at` | When it was reported started, and when it reached a final state; `null` until then |
| `exit_status` | The whole number reported with `finished`; `null` until then, and for a request that failed or was cancelled without one |
| `reason` | Why it failed or was cancelled, in words (see "Reasons"); otherwise `null` |
| `machine` | The machine whose connector took it, as that connector named itself in `X-Connector-Machine`; `null` when it named none, or before it is taken. A hand-out that expires back to the queue clears it |
| `progress` | The latest progress line reported while it runs, `{"kind", "message", "at"}`, or `null` (v1.1) |
| `progress_interval_seconds` | How often the connector said, with `started`, that it reports progress; `null` when it said nothing, and 60 seconds is assumed (techat 1.4) |
| `claim` | **Only in the answer to the take that handed it out.** A fresh random value for this hand-out, sent back with `started`, `finished` and `declined`. Stored only as its SHA-256 digest |

`title` and `text` are what the message said when the agent was asked;
editing the message afterwards does not change them.

### Reasons

| `reason` | When |
|---|---|
| `ended with exit status N` | `finished` with any non-zero status not below |
| `the connector stopped or restarted while the session was running` | `finished` with 125 |
| `the folder or the program in the connector's config cannot be used` | `finished` with 126 |
| `the program in the connector's config was not found` | `finished` with 127 |
| `This room has no folder in your connector config, so nothing was started.` | `declined` with `no_mapping` |
| `This agent is not in your connector config, so nothing was started.` | `declined` with `agent_not_configured` |
| `The agent was already running as many sessions as your connector config allows, so nothing was started.` | `declined` with `busy` |
| `no connector took it within N hours` | Queued and not taken within `TECHAT_WORK_QUEUE_TIMEOUT_HOURS` (default 24) |
| `no connector reported it started` | Taken twice and not started within 2 minutes either time |
| `no word from the connector [on <machine>] for N minutes` | Started, reported progress, then silent for ten progress intervals, at least 30 minutes (`for 30 minutes` with the 60-second default; whole hours from two hours on read `for N hours`) |
| `did not finish within 12 hours` | Started and not finished within 12 hours |
| one of the access reasons above | Access lost |

`finished` carries no reason field, so 125, 126 and 127 are how a
connector says why a session ended; the thread shows the words.

## Routes

`:id` is digits only, with no format suffix: `/work/1.0` or `/work/1.json`
is `404`, never request 1. So is an id too large for 64 bits.

### `GET /api/connector/work?wait=<seconds>&agent_ids=<ids>`

The next request for this person's agents, oldest first, handed to this
caller alone. With `agent_ids` (v1.1), only requests for those agents.

- `200` with the request, now `handed_out`, and its `claim`.
- `204` with no body when none came within `wait` seconds.
- `wait` is a whole number from 0, default 0. Any larger value, of any
  size, is taken as 25. The wait listens for work queued for this person
  and answers as soon as some is; it holds no database connection while it
  waits.
- `agent_ids` is optional: agent ids separated by commas, such as
  `agent_ids=7,12`, at most 100. Only requests for those agents are
  handed out, and a waiting take answers only when work for one of them
  is queued. A connector names the agents that have a free place, so a
  busy agent's queued work never holds back an idle agent's (no
  head-of-line blocking). Ids of agents that are not this person's, or
  repeated, are allowed and match nothing more. Without `agent_ids`, work
  for any of the person's agents, as in v1.0.
- `422` for a `wait` that is not a whole number from 0
  (`"wait must be a whole number."`, `"wait must be 0 or more."`), and
  for an `agent_ids` that is empty or not ids separated by commas
  (`"agent_ids must be agent ids separated by commas."`) or names more
  than 100 (`"agent_ids may name at most 100 agents."`).

Handing a request out is one conditional database update, so two
connectors asking at once never get the same one.

### `POST /api/connector/work/:id/started`

The session began. Body: `{"claim": "<the claim from the take>"}`, and
optionally `"progress_interval_seconds": 120`.

- `progress_interval_seconds` (techat 1.4, named `progress_interval` in
  `X-Connector-Features`) is how often this connector will send progress
  for the request, a whole number of seconds from 10 to 3600. The server
  times silence from it: "no word since" after three intervals, failed
  after ten, never sooner than 30 minutes. Without it, or with `null`, the
  interval is 60 seconds, as before. It belongs on `started` because that
  is the first report about one session, made once by the connector that
  runs it, before any progress; a take is a `GET` that may answer nothing,
  and progress may never come. A connector that reports less often than
  once a minute must send it, or its healthy work reads silent.
- `200` with the request, now `started`.
- `409` when the request is not queued and handed out (it was cancelled,
  or already started, or never taken), or when the claim is not the
  current one: the hand-out expired and the request went back to the
  queue, perhaps to another connector. The body is `{"error": "...",
  "work": <the request as it stands>}`. Do not start a session.
- `422` when `claim` is missing or not text, or when
  `progress_interval_seconds` is not a whole number from 10 to 3600
  (`"progress_interval_seconds must be a whole number from 10 to 3600."`);
  nothing starts.

Report started within 2 minutes of taking a request. Later, the request
goes back to the queue (once; the second time it fails) and that claim
stops working.

### `POST /api/connector/work/:id/finished`

The session ended. Body: `{"claim": "<the claim>", "exit_status": <whole number>}`.

- `200` with the request: `finished` when `exit_status` is 0, `failed` for
  anything else, with the reason in words.
- `409` when the request is not `started` (for one cancelled while it ran,
  `work.status` is `cancelled` and the cancel stands), or the claim is not
  the current one.
- `422` when `claim` is missing or not text, or `exit_status` is missing or
  not a JSON whole number that fits in 32 bits. A string such as `"0"` is
  refused.

### `POST /api/connector/work/:id/declined`

techat's one addition to the contract. The connector will not start the
request. Body: `{"claim": "<the claim>", "reason": "<code>"}`, where the
code is one of a fixed list, never free text:

| Code | When |
|---|---|
| `no_mapping` | The room has no folder in the connector's config |
| `agent_not_configured` | The agent is not in the connector's config |
| `busy` | The agent already runs as many sessions as the config allows |

- `200` with the request, now `failed`, with the reason in words (see
  "Reasons"), which the thread shows.
- `409` and `422` as for `started`; a `reason` not in the list is `422`.

A server without the route (Cairn) answers `404`; a connector reads that
as "not supported" and leaves the request to the server's time limit.

### `POST /api/connector/work/:id/progress`

v1.1. A progress line for a running request, which doubles as its
heartbeat. Body: `{"claim": "<the claim>", "message": "Running tests",
"kind": "info"}`.

- `kind` is optional: `info` (the default), `tool` or `error`.
- `message` is kept as one line: runs of white space and control
  characters become one space, and it is cut to 200 characters.
- `201` with the line as kept: `{"work_id": 41, "kind": "info",
  "message": "Running tests", "at": "2026-11-30T21:09:00Z"}`. It replaces
  the request's previous line (`progress`, above), records when
  (`progress.at`), and shows in the request's status line ("started on
  omarchy: Running tests"). Once a connector has sent one progress line
  for a request, it must keep sending at least once per the interval it
  stated with `started` (60 seconds when it stated none): after three
  intervals of silence the status line reads "started on omarchy; no word
  since HH:MM", and after ten, never sooner than 30 minutes, the request
  fails. Connectors that never send progress keep the
  12-hour limit only.
- `409` with `work`, as for `finished`, when the request is not `started`
  (for one cancelled while it ran, `work.status` is `cancelled`) or the
  claim is not the current one. Stop sending progress for it.
- `422` when `claim` is missing or not text, `message` is missing, not
  text or has no words, or `kind` is not one of the three.

A server without the route (techat 1.0) answers `404` and names no
`progress` in `X-Connector-Features`; a connector reads that as "not
supported" and sends no more. Each progress line counts toward the
connector's requests a minute, so once a minute is plenty.

### `GET /api/connector/work/:id`

The request as it stands, so a connector running a session can see a
cancel (`status` is `cancelled`) and stop it. `200`. It never carries the
claim.

### Errors

Errors on these routes are JSON, `{"error": "..."}` (the agent API's
errors have another shape; see [the HTTP API for agents](AGENTS-API.md)). A `422` names the
field as it is sent, for example `"exit_status must be a whole number."`
or `"claim is required."`. For a request this connector may not see, the
answer is `404` whatever the body holds.

| Status | When |
|---|---|
| 400 | The body is not valid JSON |
| 401 | No connector token, or one that is unknown or revoked, or whose person was deactivated; an agent token |
| 404 | No such request, one for an agent this person does not own, or an id that is not digits |
| 409 | A report the request's state or claim does not allow, with `work` |
| 413 | A body over 64 KB |
| 422 | A field of the wrong shape, named in the message |
| 429 | Over the limit for this token or person; see `Retry-After` |

## A connector's loop

1. `GET /api/connector/work?wait=25` with `X-Connector-Machine`. When the
   server names `agent_ids` in `X-Connector-Features` and some agents are
   busy, add `&agent_ids=` with the free ones (and wait less, so an agent
   that frees up is asked for soon). On `204`, wait for `Retry-After` if
   it is there, and ask again.
2. On `200`, keep the `claim`, and look up `scope` and `agent` in the
   local config. With no mapping, report `declined` with `no_mapping` (or
   `agent_not_configured`) and start nothing.
3. `POST .../started` with the claim, and `progress_interval_seconds`
   when the server names `progress_interval`. On `409`, drop it.
4. Run the session with `text` as its prompt, in the mapped folder, with
   the configured command. While it runs, `GET .../:id` now and then; on
   `cancelled`, stop the session. Once per the stated interval,
   `POST .../progress`.
5. `POST .../finished` with the claim and the exit status.

## A worked session

```bash
export TECHAT=http://localhost:4000 CONNECTOR=tcc_...

$ curl -s -H "Authorization: Bearer $CONNECTOR" "$TECHAT/api/connector/work?wait=25"
{"id":41,"status":"queued","agent":{"id":7,"name":"Claude"},
 "scope":{"kind":"room","id":3,"name":"Website","slug":"website"},
 "source":{"kind":"message","id":88,"thread":85,"title":"Fix the sign-in page",
           "url":"http://localhost:4000/rooms/website/threads/85"},
 "text":"Fix the sign-in page\n\nThe button does nothing on Safari.\n\nhttp://localhost:4000/rooms/website/threads/85",
 "requested_by":{"id":2,"name":"Sam"},"requested_at":"2026-11-30T21:04:05Z","handed_out":true,
 "started_at":null,"ended_at":null,"exit_status":null,"reason":null,"claim":"4fT9qWm2Zr8KbXc1Hs7Lp3AdQe5RtY6u"}

$ curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $CONNECTOR" "$TECHAT/api/connector/work?wait=0"
204

$ curl -s -X POST -H "Authorization: Bearer $CONNECTOR" -H 'Content-Type: application/json' \
    -d '{"claim":"4fT9qWm2Zr8KbXc1Hs7Lp3AdQe5RtY6u"}' "$TECHAT/api/connector/work/41/started"
{"id":41,"status":"started",...,"started_at":"2026-11-30T21:04:07Z",...}

$ curl -s -H "Authorization: Bearer $CONNECTOR" "$TECHAT/api/connector/work/41"
{"id":41,"status":"started",...}

$ curl -s -X POST -H "Authorization: Bearer $CONNECTOR" -H 'Content-Type: application/json' \
    -d '{"claim":"4fT9qWm2Zr8KbXc1Hs7Lp3AdQe5RtY6u","exit_status":0}' "$TECHAT/api/connector/work/41/finished"
{"id":41,"status":"finished",...,"ended_at":"2026-11-30T21:19:42Z","exit_status":0,"reason":null}

$ curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $CONNECTOR" "$TECHAT/api/connector/work/0"
404
```

A request for a room the connector has no folder for:

```bash
$ curl -s -X POST -H "Authorization: Bearer $CONNECTOR" -H 'Content-Type: application/json' \
    -d '{"claim":"<claim>","reason":"no_mapping"}' "$TECHAT/api/connector/work/42/declined"
{"id":42,"status":"failed",...,"reason":"This room has no folder in your connector config, so nothing was started."}
```

`scripts/accept.sh` runs the first session against a live server.

## Limits

- `wait` is at most 25 seconds; a waiting take holds no database
  connection. techat sets no limit on how many connectors wait at once: a
  wait is one lightweight process listening for new work, and each
  connector is held to its requests a minute.
- Not started within 2 minutes of being taken: back to the queue once,
  then failed. Started and not finished within 12 hours: failed. A sweep
  every 15 seconds applies these, so a limit may pass by up to that much.
- A take filtered by `agent_ids` asks only for those agents' work, so a
  connector serving several agents takes work for a free one while
  another is busy. A connector that does not filter (v1.0, or one whose
  agents are matched by name) takes work only when every agent it serves
  has a free place.
- A request is about one message. The same agent can have one open
  request per message at a time.
