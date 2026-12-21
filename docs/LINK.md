# Connected apps

Techat runs on its own. Only an owner can pair another install, on
**Connections → Connected apps**. No account or database is shared.
Use the public HTTPS address of each install, with no path or trailing slash.
For development, HTTP works on localhost or loopback with **Allow private
addresses** selected. Select this only for a trusted private network. Each
side checks and pins the destination address for every request.

## Pair two installs

1. On one install, choose **Pair an app**, select the permissions to grant,
   and make a code. Give the other owner the address and code privately.
   The code works once, for ten minutes. Five failed attempts invalidate it.
2. On the other install, choose **Connect with a code**, enter the address
   and code, and choose the permissions to grant back.
3. Check the address and both sets of permissions. For Cairn, grant
   `previews:read`, `events:read` and `events:write` on both sides.
   Grant `items:write` in Cairn to enable sending cards and to-dos.

Pairing grants access to linked room and thread titles, the link event
feed and signed incoming activity, according to the permissions selected.
Connection tokens cannot sign in as members or start agents. Techat keeps
only digests of issued tokens. Keep the install's secret key base safe
across restores to decrypt signing secrets and peer credentials.

## Work with a Cairn project

In a room you belong to, choose **Link a Cairn project**, select the install
and enter the project ID or paste the project's address. Everyone who can read
the room can see the project preview. The Cairn team can see the room name.
Private rooms must be linked from Techat. Direct messages cannot be linked.
Use **Unlink** beside the project (which asks first) to remove the link.

Use **Send to Cairn…** on a message or **Send thread to Cairn…** in an
open thread. Choose the linked project and a card or to-do, write a title,
and optionally supply a column or list ID. Techat sends that title and a
team-only backlink. It sends no chat text or files. Retrying the same kind
of item for the same message or thread, project, title and target uses the
same idempotency key; sending to another project or with a different title
uses a new key. Only a person can submit the form.

Expand **Cairn activity (N)** under the room header for the last 20 summaries.
List completions, card moves, hill milestones, check-in counts and archived
projects appear quietly as plain text, without mentions, unread counts or
agent work. Previews refresh once per room after opening the room and on
changes, normally after five minutes of caching. A failed refresh leaves the
last preview and its time.

## Stop or restore

**Pause** stops Link traffic for that connection. **Resume** checks the
other install's identity and status. If initial confirmation fails during
pairing, the connection is saved as paused so you can press **Resume** once
the other app responds. **Disconnect** revokes locally and requests
revocation at the peer, retrying for up to a day. **Forget** only removes
local access. Existing project links remain ordinary URLs.

On **Connections → Connected apps**, each connection shows its last push,
last pull, skipped event count (events refused for their content on pull are
recorded as skipped so the cursor moves past them), and any delivery error
newer than the last successful push.

A [restore](DEPLOY.md) pauses each connection, clears unused pairing codes
and cancels pending disconnects unless you pass `--keep-connections`.
On a staging copy use **Forget** so the live peer stays connected.
Resuming ordinary [webhooks](WEBHOOKS.md) leaves Link connections paused.

## Wire contract

Techat implements [Link v1 at 3425444](https://github.com/Lipford-Dutch/link-protocol/blob/3425444/SPEC.md).
Discovery is public at `/.well-known/lipford-dutch.json`. Under
`/api/link/v1`, use POST on `/pair`, GET or DELETE on `/connection`,
POST on `/previews`, and GET or POST on `/events`. Push signatures cover
the original bytes and expire after five minutes. Pull with `after` set to
the previous page's `next_cursor`. The outbox and deduplication records
are retained indefinitely.
