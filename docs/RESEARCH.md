# Research notes

Gathered 2026-11-28 by a web-research model working from a written brief, then
spot-checked by the orchestrating session. Treat anything not listed under
"Checked independently" as a lead with a source link, not as established fact:
follow the link before relying on it. Prices, limits and version numbers go stale.

## Checked independently

- Campfire's source is public at `basecamp/once-campfire` with an MIT licence file, release v1.5.13, pushed 2026-11-27 (GitHub API and the licence file).
- Hex package versions on 2026-11-28: Phoenix 1.8.17, Phoenix LiveView 1.2.15, `ecto_sqlite3` 0.26.0, `ex_mcp` 1.8.1, `web_push_elixir` 0.8.0, all MIT (hex.pm API).
- mise offers Elixir 1.20.5 and Erlang/OTP 29.1.3 on this machine.

## Not checked

- What Campfire includes beyond its README's list, and the shape of its bot API.
- Licences, stacks and sizing of Zulip, Mattermost, Rocket.Chat and Matrix, much of which comes from one comparison article.
- Slack prices and limits.
- The agent-in-chat projects in section 4 and how each waits for a person.
- `ecto_sqlite3`'s caveats, the LiveView upload details and the FTS5 pattern: confirm each in the milestone that uses it.
- Web Push support on iOS and the idle timeout for WebSockets through Cloudflare.
- That `ex_mcp` is well maintained and conformant: only its version and date were checked.

---

## Research: self-hosted team chat with AI agent members (2026-11-28)

## 1. Existing self-hosted team chat

**Campfire (37signals / ONCE)** — Source is public at [github.com/basecamp/once-campfire](https://github.com/basecamp/once-campfire) under **MIT** ([MIT-LICENSE](https://github.com/basecamp/once-campfire/blob/main/MIT-LICENSE)). Stack: **Ruby on Rails**, **SQLite** (DB + FTS), single Docker image (`ghcr.io/basecamp/once-campfire`) with web, jobs, cache, files, optional TLS ([docs/self-hosting.md](https://raw.githubusercontent.com/basecamp/once-campfire/main/docs/self-hosting.md)). Includes rooms with access control, DMs, file attachments, search, Web Push, @mentions, bot API ([README](https://github.com/basecamp/once-campfire)). Leaves out Slack-scale enterprise SSO/compliance/omnichannel. Closest existing match for ~5 people on one machine.

**Zulip** — **Apache 2.0** ([ssdnodes comparison citing Zulip](https://www.ssdnodes.com/learn/self-hosted-slack-alternatives), 2026-11-26). Stack: Python/Django; production needs PostgreSQL, Redis, RabbitMQ, Memcached ([zulip.readthedocs.io production requirements](https://zulip.readthedocs.io/en/stable/production/requirements.html)). Min **2 GB RAM + 2 GB swap** (&lt;100 users); 4 GB / 2 CPUs at 100+. Over-built: five services, topic-centric UX, email/SMTP required.

**Mattermost** — Compiled Team builds under **MIT**; source **AGPLv3 or commercial**; some parts under Mattermost Source Available License ([github.com/mattermost/mattermost LICENSE.txt](https://github.com/mattermost/mattermost/blob/master/LICENSE.txt); summary in [ssdnodes](https://www.ssdnodes.com/learn/self-hosted-slack-alternatives)). Stack: Go + PostgreSQL. Vendor sizing cited for 1–1,000 users at **1 vCPU / 2 GB** ([ssdnodes](https://www.ssdnodes.com/learn/self-hosted-slack-alternatives)). Over-built for five: playbooks, marketplace plugins, enterprise SSO/guests/group calls gated.

**Rocket.Chat** — Content outside `ee/` / `apps/meteor/ee/` is **MIT**; those directories use a proprietary **EE license** requiring a paid subscription for production EE features ([Rocket.Chat LICENSE](https://github.com/RocketChat/Rocket.Chat?tab=License-1-ov-file)). Stack: TypeScript/Meteor + **MongoDB**. Smallest published tier often cited as **~4 GiB app + 4 GiB Mongo** ([ssdnodes](https://www.ssdnodes.com/learn/self-hosted-slack-alternatives)). Over-built: omnichannel, federation options, heavy DB.

**Matrix + Element** — Synapse moved to **AGPLv3** (with commercial exceptions sold by Element) ([ssdnodes](https://www.ssdnodes.com/learn/self-hosted-slack-alternatives)). Stack: Python Synapse + PostgreSQL (+ LiveKit etc. for calls). Docs: ≥1 GB free RAM for large public rooms; small-org deployments commonly 2–4 GB ([ssdnodes](https://www.ssdnodes.com/learn/self-hosted-slack-alternatives)). Over-built: federation, E2EE device verification, multi-container ops.

**Smaller servers** — **Conduit**: Matrix homeserver, single binary, embedded RocksDB, low requirements ([conduit.rs](https://conduit.rs/), note: beta). **Ergo**: modern IRC server in Go, MIT, history/accounts ([selfhostyourself listing](https://selfhostyourself.com/alternative-to/campfire-37signals)). IRC/Matrix clients differ from Slack-like rooms.

## 2. Slack free tier and cheapest paid plan

From [slack.com/pricing](https://slack.com/pricing) (fetched 2026-11-28) and [Usage limits for free workspaces](https://slack.com/help/articles/115002422943-Usage-limits-for-free-workspaces):

- **Free:** view/search messages and files for the **last 90 days**; Customer Data older than **one year** may be permanently deleted (rolling, from 2024-08-26); **up to 10** third-party or custom apps; 1:1 huddles / Slack Connect.
- **Pro (smallest paid):** **$7.25** per user/month billed annually, **$8.75** billed monthly; unlimited history and app integrations.

## 3. How bots and integrations join

**Slack** — Incoming webhooks: `POST` JSON `{"text":"..."}` to a unique `hooks.slack.com` URL ([Slack incoming webhooks docs](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks/), dated 2026-11-24). Post-only. Two-way needs a Slack app (Events API / Socket Mode) or bot token.

**Campfire** — README lists “API, with support for bot integrations”; release notes mention bot key authentication ([v1.5.13](https://github.com/basecamp/once-campfire/releases)). Full public bot API surface not documented in the short `docs/` set (only self-hosting + development). **Not verified** in detail beyond README/release mentions.

**Mattermost** — Incoming webhook: `POST` JSON with `text` to `/hooks/{key}` ([Mattermost incoming webhooks](https://docs.mattermost.com/developers/integrate/webhooks/incoming), 2026-11-21). Outgoing webhooks / bot accounts for replies.

**Zulip** — Incoming webhooks and REST “send message” API; Slack-compatible webhook option ([Zulip incoming webhooks overview](https://zulipchat.com/api/incoming-webhooks-overview), 2026-11-19).

**Simplest two-way pattern:** bot user + secret token; agent `POST`s messages; agent **polls** or **long-polls** for @mentions/replies (or receives an outgoing webhook). Incoming webhook alone cannot receive replies.

## 4. AI agents as chat members

| Project | What it does | Waiting for humans |
| --- | --- | --- |
| [claude-threads](https://claude-threads.run/) (Apache-2.0) | Claude Code streams into Slack/Mattermost threads; per-session MCP tools | Steer via thread replies / emoji reactions |
| [claude-slack-bridge](https://github.com/tomeraitz/claude-slack-bridge) | MCP `ask_on_slack`: pause, post question, resume on thread reply | Blocks until reply (`thread_ts` routing) |
| [agent-communication-mcp](https://github.com/mkXultra/agent-communication-mcp) | Rooms + `wait_for_messages` long poll | `timeout: 0` waits indefinitely; no LLM tokens while waiting |
| [Switch](https://github.com/sandbox-quantum/switch) | Agents as teammates in Slack/Teams/Discord/Telegram/Mattermost; MCP | Channel as shared room (details in project docs) |
| [mcp-server-mattermost](https://github.com/cloud-ru-tech/mcp-server-mattermost) | MCP tools to read/post/search Mattermost | Tool-driven; wait pattern is client-side |

Anthropic/OpenAI also ship cloud “agent in Slack” products; those depend on paid vendor clouds ([claude-threads comparison table](https://claude-threads.run/)).

## 5. Elixir and Phoenix today

| Component | Version / date | Source |
| --- | --- | --- |
| Elixir | **1.20.0** released **2026-06-03**; **1.20.5** listed **2026-10-29** | [elixir-lang.org blog](https://elixir-lang.org/blog/2026/06/03/elixir-v1-20-0-released/); [endoflife.date/elixir](https://endoflife.date/elixir) (updated 2026-11-16) |
| Erlang/OTP | **29.1.3** (latest on downloads page when fetched) | [erlang.org/downloads](https://www.erlang.org/downloads) |
| Phoenix | **1.8.17**, Hex **2026-11-20** | [hex.pm/packages/phoenix](https://hex.pm/packages/phoenix) |
| LiveView | **1.2.15**, Hex **2026-11-21** | [hex.pm/packages/phoenix_live_view](https://hex.pm/packages/phoenix_live_view) |

**PubSub** — `subscribe` / `broadcast` topics across a node or cluster; default adapter PG2 ([Phoenix.PubSub docs](https://phoenix-pubsub.hexdocs.pm/Phoenix.PubSub.html)).

**Presence** — Track processes/users on a topic; `list`, join/leave diffs via PubSub ([Phoenix.Presence](https://phoenix.hexdocs.pm/Phoenix.Presence.html) in Phoenix 1.8.17).

**ecto_sqlite3** — **0.26.0** on Hex (**2026-10-20**), MIT, actively released ([hex.pm/packages/ecto_sqlite3](https://hex.pm/packages/ecto_sqlite3)). Docs list caveats: one writer at a time, no async Sandbox, weak foreign-key constraint naming, schemaless queries awkward; defaults WAL, busy_timeout 2000 ([Ecto.Adapters.SQLite3](https://ecto-sqlite3.hexdocs.pm/Ecto.Adapters.SQLite3.html)). Suitable for single-node chat; not a multi-writer horizontal scale story. SQLite’s own guidance: [When to use SQLite](https://www.sqlite.org/whentouse.html).

**Docker release** — Multi-stage image: build with Hex Elixir image → `mix deps.get` → compile assets → `mix release` → copy `_build/prod/rel/...` into slim runtime (Alpine/openssl). Pattern documented across Phoenix deploy guides and community Dockerfiles.

**LiveView uploads** — `allow_upload/3` then `consume_uploaded_entries/3` with `File.cp!` to e.g. `priv/static/uploads` ([LiveView uploads guide](https://github.com/phoenixframework/phoenix_live_view/blob/main/guides/server/uploads.md)). Local disk works on one node; multi-node needs shared storage or `:external` (S3).

## 6. Web Push without a paid service

**Protocol:** server holds a **VAPID** key pair; browser `pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })`; server encrypts (RFC 8291) and `POST`s to the push service endpoint with VAPID JWT ([Apple: Sending web push…](https://developer.apple.com/documentation/usernotifications/sending-web-push-notifications-in-web-apps-and-browsers), page date 2026-11-23).

**Browsers:** Chrome/Firefox/Edge desktop and Android Chrome: standard. **iOS Safari:** Home Screen web app, **iOS 16.4+**; not in a Safari tab; permission from a user gesture; visible notifications required or permission revoked ([Apple docs](https://developer.apple.com/documentation/usernotifications/sending-web-push-notifications-in-web-apps-and-browsers); [WebKit Declarative Web Push](https://webkit.org/blog/16535/meet-declarative-web-push/), 2025-03-27). No Apple Developer Program needed for web push.

**Elixir libs:** `web_push_elixir` **0.8.0** (Hex last update **2026-05-04**) ([hex.pm](https://hex.pm/packages/web_push_elixir)); `ex_nudge` **1.0.2** (RFC 8291, last update **2025-07-28**) ([hex.pm](https://hex.pm/packages/ex_nudge)); `web_push_ex` (encryption helper) ([kenichi/web-push-ex](https://github.com/kenichi/web-push-ex)). Campfire itself generates VAPID keys in its Docker secrets script ([self-hosting.md](https://raw.githubusercontent.com/basecamp/once-campfire/main/docs/self-hosting.md)).

## 7. WebSockets through Cloudflare Tunnel / proxies

Cloudflare proxies WebSockets on all plans ([developers.cloudflare.com/network/websockets](https://developers.cloudflare.com/network/websockets/), modified **2026-08-14**). Idle connections are closed after inactivity; **Enterprise** can set a custom idle timeout; apps should send **keepalive/heartbeat**. Network restarts can drop sockets—clients must reconnect. Nginx defaults (`proxy_read_timeout` 60s) need raising for long-lived chat; set `Upgrade`/`Connection` headers. Tunnel origin params include `connectTimeout`, `keepAliveTimeout` ([cloudflared origin parameters](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/cloudflared-parameters/origin-parameters/)). Exact free-plan idle seconds are often cited as ~100s in community guides; Cloudflare’s current docs state idle close without publishing a single public number for all plans—**treat heartbeat as mandatory**.

## 8. SQLite FTS5 from Elixir

`ecto_sqlite3` has **no** first-class FTS helpers. Usable pattern: `execute/1` in migrations to `CREATE VIRTUAL TABLE … USING fts5(...)` plus triggers; query with `fragment("… MATCH ?", ^q)` ([Tobias Mikula guide](https://tobiasmikula.com/posts/sqlite3-full-text-search-elixir/), 2023-05-26). Campfire’s Rails stack uses the same FTS5 approach ([openapps.pro Campfire analysis](https://openapps.pro/apps/campfire)).

## 9. Elixir MCP SDK

**No official Elixir SDK** appears on the MCP org SDK list (TypeScript, Python, C#, Go, Java, Rust, Swift, Ruby, PHP, Kotlin) ([modelcontextprotocol.io/docs/sdk](https://modelcontextprotocol.io/docs/sdk), 2026-06-24; [github.com/modelcontextprotocol](https://github.com/modelcontextprotocol)).

Well-maintained community option: **`ex_mcp`** on Hex (**1.8.1**, updated **2026-10-31**), MCP + ACP, stdio/HTTP/SSE/BEAM, claims conformance suites ([hex.pm/packages/ex_mcp](https://hex.pm/packages/ex_mcp); [hexdocs](https://hexdocs.pm/ex_mcp/readme.html)). Other Hex packages (`mcp`, `mcp_elixir_sdk`) exist with far less recent activity.

## What this means for the plan

- Campfire already ships the operational shape you want (MIT, SQLite, one container, bots, Web Push); building anew mainly pays off if agent-as-first-class-member and MCP are core, not bolt-ons.
- Zulip / Mattermost / Rocket.Chat / Synapse are over-provisioned for five people (multi-service stacks, enterprise license splits, or federation).
- Design agents as bot users with token auth: `POST` to publish; long-poll or dedicated “wait for reply” API (pattern proven by claude-slack-bridge and agent-communication-mcp).
- Elixir/Phoenix/LiveView versions are current and fit chat (PubSub + Presence); package as `mix release` in Docker; keep SQLite single-node with WAL.
- Use ecto_sqlite3 in production for this scale, with documented writer limits; add FTS5 via raw SQL.
- Ship VAPID Web Push yourself; require iOS users to install the PWA; pick `web_push_elixir` or `ex_nudge`.
- Behind Cloudflare Tunnel or nginx, implement WebSocket heartbeats and raised proxy read timeouts.
- There is no official Elixir MCP SDK; plan on `ex_mcp` or a thin HTTP MCP surface, and re-check the official SDK list before locking the choice.
