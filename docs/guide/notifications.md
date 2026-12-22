# Notifications and the installed app

techat can tell your phone or computer when someone needs you, even when techat
is closed. You add techat to your home screen or dock like an app, and each
device you choose gets notifications. There is no account at anyone else's
service: your techat sends them with its own keys.

This page is for people using techat. The person who runs it has [a page of
their own](../NOTIFICATIONS.md) with the setup details, and notifications only
work if techat is served over HTTPS (the address starts `https://`).

## Add techat to your device

You can use techat in a browser tab, or install it so it opens in its own
window with its own icon.

- **iPhone and iPad** (iOS or iPadOS 16.4 or later): in **Safari**, tap
  **Share**, then **Add to Home Screen**, then **Add**. Open techat from the
  Home Screen icon. On an iPhone this is required: Safari only lets an
  installed app show notifications.
- **Android**: in the browser's menu, choose **Install app** (or **Add to Home
  screen**). It is optional but recommended.
- **Chrome and Edge on a computer**: use the install icon in the address bar.
  Optional.
- **Safari on a Mac** (Sonoma and later): **File**, then **Add to Dock**.
  Optional.
- **Firefox on a computer** does not install web apps, but notifications work
  in a tab.

The same steps are on the **Notifications** page under **Install the app**;
**Install the app** in your account menu goes there; the menu leaves it out once
techat runs installed.
The getting-started line in `general` ticks **Install the app** when techat
is open as an installed app.

## Turn notifications on for a device

1. Open your account menu at the bottom of the sidebar and choose
   **Notifications**.
2. Under **This device**, choose **Turn on notifications for this device**.
   Your browser asks for permission only now: choose **Allow**.
3. Choose **Send a test notification**. A notification reading "Notifications
   are working on this device." arrives in a few seconds. Tapping it opens
   this page.

Do this once in each browser or installed app you want notifications on. The
page says what this browser can do and what to do when it cannot:

- On an iPhone not yet opened from the Home Screen, it tells you to add techat
  first.
- If you once chose Block, it says notifications are blocked. Allow them in the
  browser's settings for this site, then reload the page.
- Over plain `http://`, it says techat must be opened over HTTPS and to ask
  whoever runs this techat.
- Some browsers cannot show notifications from a website at all; the page says
  so.

On a Mac, also allow the browser or installed app in System Settings, under
Notifications. On Android, check the browser's notification setting in
Settings.

### In the desktop app

The techat desktop app shows notifications itself while it is open: there
is nothing to turn on, and the Notifications page says so. It follows the
same choices (the kinds under **What to send**, **Show message text** and
each room's level), shows nothing for the room or thread on screen while
its window is focused, and a click opens the room or thread (on a Mac it
brings techat forward). After your computer sleeps, what came meanwhile
is one notification, such as "12 new messages while you were away". It
shows at most 10 in a minute; any more become one notification, such as
"5 more messages", when the minute is over. Only the
server on screen notifies, and nothing comes while the app is closed: turn
notifications on in a browser or on your phone for that. On a Mac, allow
techat when the system asks the first time.

## Your devices

**Your devices** lists each device with notifications on: its name (such as
"Firefox on Android"), when it was added and when it last received one, and a
**This device** badge on the one you are using. **Rename** changes its name;
**Remove** asks first and then stops that device getting notifications. You
can have up to 10 devices. To turn notifications off on this device, choose
**Turn off for this device**.

## What gets sent

Under **What to send**, four kinds, each with a switch, then **Save choices**:

| Switch | You get a notification when | Title | Tapping opens |
|---|---|---|---|
| **Mentions** | someone mentions you with `@` | "Sam in #general" | the room at that message, or its thread |
| **Direct messages** | a new message arrives in one of your direct messages | "Sam in a direct message" | the conversation at that message |
| **Questions** | an agent asks you a question and is waiting on you | "Claude · Sam is waiting on you" | the question's thread |
| **Work requests** | work you asked for finished or failed, or work for your agent failed | "Work request for Claude · Sam: finished" | the request's thread |

The body is the start of the message as plain text, at most 120 characters.

**Show message text** controls that body for direct messages and for messages
in private rooms. On, the notification shows the start of the message; off, it
says only who wrote and where, for when someone else can see your screen.
Messages in open rooms always show their start. Either way, nobody in between
can read it: the notification is encrypted for your device.

### What is not sent

- Nothing about your own messages and actions.
- Nothing about a room or thread you have open in front of you, in a window
  that has focus.
- Nothing about a room you can no longer read.
- Nothing to a deactivated member, and nothing to an agent.
- Messages close together in one conversation make one notification: at most
  one in 30 seconds per conversation, and the next says how many it stands for
  ("4 new messages. Latest: …"). It replaces the earlier one on your screen.

## Without notifications

Everything also shows in techat itself while it is open: counts in the sidebar
and in the browser tab's title, the **New** line in a room, and the
**Mentions**, **Threads**, **Questions** and **Work** pages. See [Mentions and
unread](mentions-and-unread.md). techat sends no email.

## Choose alerts for one room

Each room has its own level, and the kinds above apply within it. Open the
bell at the top of a room and choose one of four:

| Level | Push notifications | Unread |
|---|---|---|
| **Every message** | every message in the room by someone else | everything |
| **Default** | mentions and questions to you | everything |
| **Mentions only** | mentions and questions to you | only messages that mention you |
| **Muted** | nothing, except a question to you or the result of work you asked for | nothing |

A question to you notifies you at every level, but under **Mentions only**
and **Muted** it does not add to the room's unread count; it counts under
**Questions** in the sidebar.

**Every message** sends a notification for each message in the room's list
(a reply only in its thread notifies only when it mentions you), under the
same rules as the rest: nothing while you have the room open, and messages
close together make one notification. It needs no switch under **What to
send**: choosing the level is the choice, and in such a room a mention or a
question comes through even with its own switch off.

A direct message already notifies each message, so its bell has three
levels: **Default** (every message), **Mentions only** (only mentions count
as unread and notify) and **Muted**.

In the sidebar a room on any level but **Default** has a small mark after its
name: a bell with lines for **Every message**, `@` for **Mentions only** and a
crossed bell for **Muted**. These choices apply across your devices.
Changing the level leaves your reading position alone.

## The app's badge

When techat is installed, its icon shows how many messages you have not
read, the same total as the sidebar and the tab's title. It goes when
everything is read. A notification brings the new total with it, so the
badge stays right while techat is closed. Some systems show no badge, or
show it only after you allow it (on an iPhone, under Notifications in
Settings); techat works the same without it.

The desktop app shows the same total on its icon: on the Dock on a Mac, as
a dot over the taskbar button on Windows, and on Linux where the desktop
has a count.

## Signed-in devices

**Profile** lists each device you are signed in on: first the one you are
using, marked **This device**, then the rest, most recently active first.
Each row says what the device is ("Chrome on macOS", "Safari on iPhone",
"techat desktop app", or "A browser" when techat cannot tell), when it
signed in, when it was last active (to within a few minutes), and **Gets
notifications** when notifications are on there. A device signed in before
techat kept this shows what it is after its next visit.

**Sign out** beside a device asks first, then signs it out: its open pages go
to the sign-in page and it stops getting notifications. **Sign out everywhere
else** does that for every device but this one: afterwards only the device you
are using stays signed in and gets notifications, and nothing else does.
Changing your password does it too.

If notifications were turned on in a browser before techat tied each device
to the session that turned it on (before version 1.3), that device has no
session yet. The next time that browser opens techat it is tied to the
session it is signed in with, and lists like any other. Until then Profile
shows it as **A device from before this version**, with **Remove**, and
**Sign out everywhere else** removes it too.
