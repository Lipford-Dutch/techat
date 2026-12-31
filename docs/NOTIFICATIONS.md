# Notifications and the installed app

techat can tell your phone or computer when someone needs you, even when
techat is closed. It uses the open Web Push standard with the install's own
keys: no account with any company, no paid service.

## First: the install must be on HTTPS

Browsers allow notifications and installing only for a site served over
HTTPS (or `localhost` on the same machine). If techat is reached as
`http://192.168.1.20:4000`, none of this works; put it behind a reverse
proxy or tunnel with a certificate first ([Deploying](DEPLOY.md) covers a
Cloudflare Tunnel). Set `PHX_HOST` to that name, so the address techat gives push
services as its contact is right.

The server must also be able to reach the push services below over HTTPS
(outbound port 443), and trust their certificates (the system's CA bundle;
the Docker image includes it).

## Turn notifications on

On every device, open techat, then **Notifications** in the sidebar (under
Agents), and **Turn on notifications for this device**. The browser asks
for permission only then. Do this in each browser you use; each shows under
"Your devices", where you can rename it, remove it or send it a test.

### iPhone and iPad (iOS / iPadOS 16.4 or later)

Safari on an iPhone only lets an installed web app show notifications.

1. Open techat in **Safari**.
2. Tap **Share**, then **Add to Home Screen**, then **Add**.
3. Open techat **from the Home Screen icon** (not from Safari).
4. Sign in, open **Notifications**, tap **Turn on notifications for this
   device**, and tap **Allow**.

Until techat is opened from the Home Screen, the Notifications page says to
add it first. To turn them off later: Settings → Notifications → techat, or
remove the device on the Notifications page.

### Android (Chrome, Edge, Firefox, Samsung Internet)

1. Open techat in the browser.
2. Optional but recommended: the browser menu → **Install app** (or **Add to
   Home screen**). It then opens in its own window.
3. Open **Notifications**, tap **Turn on notifications for this device**,
   and **Allow**.

If Android has notifications off for the browser or the app, turn them on in
Settings → Apps → (browser or techat) → Notifications.

### Desktop

- **Chrome and Edge** (Windows, macOS, Linux): optionally install techat
  with the install icon in the address bar. Then Notifications → Turn on →
  Allow.
- **Firefox**: Notifications → Turn on → Allow. Firefox does not install web
  apps on the desktop; notifications work in the tab.
- **Safari on macOS** (Sonoma and later): optionally File → **Add to Dock**.
  Then Notifications → Turn on → Allow.
- On macOS, the system must also allow the browser (or the installed app) to
  show notifications: System Settings → Notifications.

### The techat desktop app

The desktop app (`docs/DESKTOP.md`) has no Web Push and needs nothing
turned on: while it is open, it shows the same notifications itself, for
the server on screen, by the same rules (each room's level and your choices
on the Notifications page), and its icon shows the unread total. It asks
the server with your sign-in, so nothing here (HTTPS, push services, keys)
applies to it, and it shows nothing while it is closed: for that, turn
notifications on in a browser or on your phone as well. On macOS, allow
techat in System Settings → Notifications the first time it asks.

### Blocked?

If you once chose Block, the page says notifications are blocked. Allow them
in the browser's settings for this site (often the icon left of the address),
then reload the page.

## What is sent

Four kinds, each on until you turn it off on the Notifications page:

| Kind | When | Title | Opens |
|---|---|---|---|
| Mentions | Someone mentions you with `@` | "Sam in #general" | The room at the message, or its thread |
| Direct messages | A message in one of your direct messages | "Sam in a direct message" | The conversation at the message |
| Questions | An agent asks you a question and waits on you | "Claude · Sam is waiting on you" | The question's thread |
| Work requests | Work you asked for finished or failed; work for your agent failed | "Work request for Claude · Sam: finished" | The request's thread |

The body is the start of the message as plain text, at most 120 characters.
For a direct message or a private room it is shown only while **Show message
text** is on (it is on until you turn it off); otherwise the notification
says only who and where. A message in an open room always shows its start.

Nothing is sent:

- about your own messages and actions;
- to a deactivated member, or to an agent;
- about a room you can no longer read at the moment it is sent;
- about a room (or thread) you have open in front of you, in a focused
  window, right then.

A room's level (the bell at the top of the room) decides too. **Every
message** sends a notification of each message in the room's list by
someone else, whatever the switches say (a mention or question in such a
room comes through even with its switch off); **Default** sends the kinds
above; **Mentions only** sends mentions and questions; **Muted** sends only a
question to the person and the result of work they asked for. A direct
message has no **Every message**: it notifies each message already.

Each notification also carries the person's unread total, and the service
worker puts it on the installed app's icon (`navigator.setAppBadge`), as the
open page does whenever the total changes; it clears the badge at zero.
Where a system has no badge, nothing happens.

Several messages in one conversation close together make one notification:
at most one push per conversation per person in 30 seconds, and the next one
says how many it stands for ("4 new messages. Latest: …"). It replaces the
earlier one on screen.

## What a push service learns

A push goes from techat to the push service your browser chose, which
delivers it to your device:

- Chrome, Edge (on Android), Samsung Internet and other Chromium browsers:
  **Google** (Firebase Cloud Messaging).
- Edge on Windows: **Microsoft** (Windows Push Notification Services).
- Firefox: **Mozilla** (Mozilla Push Service).
- Safari on macOS, iPhone and iPad: **Apple** (Apple Push Notification
  service).

The payload is encrypted for your device's browser (RFC 8291); the push
service cannot read it. It does learn that this install sent your device a
push, when, how big it was, and the install's public key and contact
address. techat sends nothing else to anyone.

## For the install's owner

- The key pair (VAPID, P-256) is made on the first start and kept in
  `push_keys.json` in the data folder, mode 0600. Back it up with the
  database: without it, every device must turn notifications on again.
- To print the public key, run `docker compose exec techat techatctl push-keys`
  in Docker, `bin/techatctl push-keys` in the [release folder](DEPLOY.md#techatctl)
  or `mix techat.push.keys` in a source checkout. Adding `--rotate` makes
  a new pair and removes every device subscribed with the old key.
  Each person must turn notifications on again.
- A device the push service reports gone (404 or 410), or whose keys cannot
  be used, is removed at once; a device that keeps failing otherwise is
  removed after a week. A device goes with its sign-in, which ends after 30
  days without opening techat; after signing in again, turn notifications on
  for that device again. A device whose push service does not answer in time
  is skipped for five minutes, doubling to an hour, until it answers again.
- Each person has at most one send in flight, so one person's slow push
  service never holds up anyone else's notifications.
- After `--rotate`, a Notifications page that was open before it refuses to
  turn notifications on until it is reloaded.
- techat only calls push services: an endpoint must be `https`, and one whose
  name resolves to a private, loopback or link-local address is refused, both
  when it is saved and each time it is sent to. Redirects are not followed.

## Checking it on real phones

The automated tests use a fake push service. Delivery to a real iPhone and a
real Android phone needs the install on HTTPS and a person holding the
phones:

1. With techat on HTTPS, sign in on the iPhone as above (installed to the
   Home Screen) and turn notifications on; do the same on the Android phone
   in Chrome. Both show under "Your devices".
2. On each, **Send a test notification**: it arrives within a few seconds
   with the techat icon. Tap it: techat opens on the Notifications page.
3. Lock both phones. From a computer, as another member, mention the phone
   owner in an open room: the notification shows "<you> in #room" and the
   start of the message. Tap it: the room opens at the message.
4. Start a direct message with them and send three messages quickly: one
   notification arrives (the later ones are counted into the next).
5. Turn **Show message text** off, send another direct message after 30
   seconds: the notification has no text.
6. Have an agent ask them a question (`POST /api/rooms/:room/questions`):
   "… is waiting on you" arrives; tapping opens the thread.
7. Open the room on the phone and keep it in front: a new mention there
   brings no notification.
8. Remove the device on the Notifications page: nothing more arrives.
