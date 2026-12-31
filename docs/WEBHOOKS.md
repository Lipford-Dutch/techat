# Webhooks and room alerts

techat runs on its own. Webhooks are off until an owner adds one, and none
needs any other service. Both kinds are set up on **Connections** (`/admin`),
a page only owners can open.

- **Outbound webhooks:** techat sends a signed request to an address you
  choose when a message is posted, someone is mentioned or a work request
  changes.
- **Room alerts:** another app (onq, rapport, datum, penciled or anything
  else) posts a short alert into one room.

Both use [Standard Webhooks 1.0](https://www.standardwebhooks.com): every
request carries `webhook-id`, `webhook-timestamp` and `webhook-signature`.

## This install's id

Every install has a durable random id, `inst_` and 24 characters. techat
makes it once and keeps it in the database, so it survives restarts and is
in backups. It names no one. It is on **Connections**, in
`GET /.well-known/techat.json` (`instance_id`) and in every outbound
webhook.

## Outbound webhooks

On **Connections**, under **Outbound webhooks**, the webhooks you have come
first. Choose **Add a webhook** to open the form, and give:

- a name, and the URL to send to;
- the room: **Every open room**, or one room you are in. Direct messages are
  never sent;
- the events, each with what it means beside it: `message.created` (a
  message is posted in the room), `message.updated` (a message is edited;
  off unless ticked), `message.deleted` (a message is removed; off unless
  ticked), `mention.created` (a message mentions someone), `work.updated`
  (an agent's work is queued, starts, finishes, fails or is cancelled);
- **Allow private addresses**, only for a receiver on the same machine, the
  LAN or a Tailscale network.

The signing secret (`whsec_...`) is shown once, when you add the webhook.
Give it to the receiving app. **New secret** makes another one. The old
secret stops working at once.

### What is sent

```http
POST /in HTTP/1.1
content-type: application/json
user-agent: techat-webhooks/1.5.4
webhook-id: msg_2Lq...
webhook-timestamp: 1766156400
webhook-signature: v1,K5o...=

{"type": "message.created",
 "timestamp": "2026-12-19T15:00:00Z",
 "instance_id": "inst_...",
 "data": {
   "message": {"id": 42, "body": "Deploy is green", "parent_id": null,
               "author": {"id": 3, "name": "Sam", "kind": "person"},
               "inserted_at": "2026-12-19T15:00:00Z"},
   "room": {"id": 1, "slug": "general", "name": "general"},
   "url": "https://chat.example.com/rooms/general#message-42"}}
```

`message.updated` carries the same `data` as `message.created`, after the
edit, with `edited_at` on `message`. An edit that changes nothing the
payload shows sends nothing. `message.deleted` carries only what identifies
the removed message — `message` (`id`, `parent_id`, `deleted_at`) and
`room` — never the removed body. Both follow every rule `message.created`
follows: never a direct message, never a private room whose creator lost
access, nothing while sending is paused, and never sent to webhooks that did
not tick them.

`mention.created` carries the same `data` with `mentioned`, a list of
`{id, name, kind}`. `work.updated` carries `work` (`id`, `status`, `title`,
`agent`, `message_id`), `room` and `url`. The status is one of `queued`,
`started`, `finished`, `failed` or `cancelled`. `work.updated` is sent
only when `status` changes (not on hand-outs, requeues or progress
heartbeats). A webhook for a private room stops sending — and is flagged
on **Connections** — if the owner who made it can no longer read that
room.

`webhook.test` is sent when an owner chooses **Send test event** on a
webhook row on **Connections**. Its `data` carries `webhook` (`id`, `name`)
and `sent_at`. It is signed and delivered through the same sender as every
other event, is never retried, does not update the webhook's failure state,
is refused while sending is paused, and is rate-limited per owner.

### Checking the signature

The signed content is `webhook-id`, `webhook-timestamp` and the raw body,
joined by dots. The key is the secret's part after `whsec_`, base64-decoded.
The signature is HMAC-SHA256, base64-encoded, after `v1,`. Every Standard
Webhooks library does this for you. By hand, in Python:

```python
import base64, hashlib, hmac
key = base64.b64decode(secret.removeprefix("whsec_"))
signed = f"{msg_id}.{timestamp}.{body}".encode()
expected = base64.b64encode(hmac.new(key, signed, hashlib.sha256).digest()).decode()
ok = any(hmac.compare_digest(s.removeprefix("v1,"), expected)
         for s in signature_header.split() if s.startswith("v1,"))
```

Refuse a timestamp more than five minutes from now. If a `webhook-id` comes
again, it is the same event sent again.

### Delivery

Each request is sent once. A network error, a `429` or a `5xx` is tried
again after 2 seconds, then after 10: three tries in all. Any other answer
ends it. Nothing is queued across a restart.

**Connections** shows each webhook's last result and a **Deliveries**
disclosure with its newest five deliveries (time, event name, status code or
failure in words, and tries), updated live as deliveries land. A failed
non-test delivery has **Retry**, which queues that same delivery again with
the same `webhook-id` so receivers de-duplicate on it. No message text is
stored in the delivery log: every try (automatic or manual **Retry**)
rebuilds the payload from current state under the original `webhook-id`,
with a fresh timestamp and signature, and re-checks that the subject still
exists and the webhook may still export the room. A removed message cannot
be retried as `message.created` or `message.updated` (the row says "Its
message was removed."). Any delivery left pending by a server restart is
marked failed ("interrupted by a restart") at startup so it can be retried.

### Retention

An hourly background sweeper prunes old delivery and Link records in batches
so the database stays bounded without holding the write lock for long. These
windows are built-in constants, not settings:

- **Delivered webhook deliveries:** removed after **7 days**, always keeping
  each webhook's newest five deliveries.
- **Failed webhook deliveries:** removed after **30 days**.
- **Link outbox rows:** delivered rows removed after **7 days**.
- **Link activities:** removed after **90 days**, always keeping the newest
  20 per room (what each room's Cairn strip shows).
- **Link receipts:** kept permanently. Signed pushes have a 5-minute window,
  but pull recovery after a `410` resets the cursor and pulls the peer's
  entire retained outbox again. Because techat does not know how long a peer
  keeps events, no receipt age is safe to prune; keeping each small receipt
  row prevents re-applying old links, archives or activities.

### Which addresses

A webhook URL must be `https`, and its host must resolve only to public
addresses. That way a webhook cannot make techat call inside its own
network. With **Allow private addresses**, `http` works too, and so do
private, loopback and Tailscale (`100.64.0.0/10`) addresses. Link-local
addresses (`169.254.0.0/16`, `fe80::/10`, where cloud metadata services
live) are always refused, and so are the metadata services kept elsewhere
(AWS, Google Cloud, Azure, Alibaba Cloud and Oracle Cloud). So are
unspecified, multicast and broadcast addresses. techat checks the address when the webhook is saved and again
before every send. It connects to the address it checked, and never follows
a redirect.

## A restore pauses outbound webhooks

A restored copy, such as a staging machine or a restore drill, must not
send to the apps the original talks to, nor to people's phones: it has the
same push keys and devices. By default, [restoring a backup](DEPLOY.md#restore-for-real)
pauses outbound webhooks and push notifications in the restored database.
Until an owner resumes them, nothing is sent, and **Connections** says so:

> Outbound webhooks and push notifications are paused because this copy
> was restored from a backup. Nothing is sent to other apps or to anyone's
> devices until you resume.

To turn them back on, press **Resume** there, or run:

```bash
docker compose exec techat techatctl outbound resume
```

Outside Docker, run `bin/techatctl outbound resume` in the
[release folder](DEPLOY.md#techatctl) as the server user with the server's settings.
In either command, replace `resume` with `status` to print the instance id
and see whether outbound webhooks and push notifications are paused.
Replace it with `pause` to pause them, or choose **Pause sending** at
the bottom of **Connections** while nothing is paused
(connected apps have their own **Pause**, each). Restoring
onto the machine that will replace the original? Pass `--keep-connections`
to `restore` to leave webhooks as they were in the backup. An owner's token
with the `admin` scope can do the same over the API, with
`GET /api/admin/outbound` and `POST /api/admin/outbound/pause` or `/resume`
([The agents' API](AGENTS-API.md#owner-calls)).

## Room alerts

On **Connections**, under **Room alerts**, choose **Add an alert endpoint**,
give an agent name (such as "onq alerts") and choose a room. techat makes:

- an **endpoint**, `https://chat.example.com/hooks/alerts/ID`;
- a **signing secret** (`whsec_...`);
- a **token** (`tch_...`), for an app that cannot sign.

The secret and token are shown once. The endpoint posts as a new agent
member of that room, owned by you. It works for that room only. Removing
the endpoint revokes its agent.

If you stop being an owner or are deactivated, your endpoints pass to the
owner who made that change (from `techatctl`, or when you take the role
from yourself, to the longest-standing other owner). An agent is in a room
only while its owner is, so when the new owner is not in the endpoint's
room its agent leaves it and **Connections** shows the endpoint as broken,
saying so. An endpoint's agent is never given a token of its own.

Send the alert as JSON, either signed with Standard Webhooks headers or with
`Authorization: Bearer tch_...`:

```bash
curl -sS -X POST "$TECHAT/hooks/alerts/7" \
  -H "Authorization: Bearer $ALERT_TOKEN" \
  -H "content-type: application/json" \
  -d '{"source": "onq", "title": "Deploy failed", "severity": "warning",
       "body": "Stopped at step 3.", "url": "https://onq.example/runs/42",
       "fields": {"Service": "api"}}'
```

| Field | | |
|---|---|---|
| `title` | required | at most 200 characters |
| `severity` | `info` (default), `warning`, `critical` or `resolved` | shown as Note, Warning, Critical or Resolved |
| `body` | optional | at most 4,000 characters |
| `source` | optional | letters, digits, `-` or `_`; names the link |
| `url` | optional | `http` or `https` |
| `fields` | optional | at most 10, short text values |

A Standard Webhooks envelope, with the alert under `data`, works too. The
alert above appears in the room as:

> **Warning · Deploy failed**
>
> Stopped at step 3.
>
> - Service: api
>
> [Open in onq](https://onq.example/runs/42)

Everything the sender writes is escaped, so it reads as text and never as
markup. The answer is `201` with `{"message_id": ...}`, and `200` with
`{"duplicate": true}` for a `webhook-id` the endpoint already took
(including concurrent retries). `Authorization: Bearer` accepts `bearer`
in any case. A bad or missing signature or token, an unknown endpoint, or
a signature more than five minutes old answers `401`. If the endpoint's
agent was revoked, is no longer in the room (for instance after its
creator left) or the room is archived, the answer is `409`
(`endpoint_broken`) with a sentence saying why, and **Connections** marks
the endpoint broken. A malformed alert or a `webhook-id` over 200
characters answers `422` with a sentence, a body over 64 KB answers `413`,
and too many alerts answer `429`.
