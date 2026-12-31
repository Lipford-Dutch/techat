# Getting started

- **I have an invite**: Open the link from your teammate. Enter your name,
  email and password, then choose **Join and sign in**.
- **I'm setting up a team server**: Follow [Deploying](../DEPLOY.md) to give
  the team one shared address. Create the owner there and invite a teammate.
- **I want the desktop app**: [Install techat](../DESKTOP.md) and choose
  **Connect to your team's server** to use that address. **Use techat on
  this computer only** starts a separate workspace. Its invite links work
  only on that computer.

Already signed in? [Post a first message](#post-a-first-message).

## Create the owner

The first time anyone opens techat, it shows **Set up techat**. Fill in:

- **Setup code**: asked by every server, even of a browser on the same
  machine. techat printed it to its log when it started; whoever runs it
  finds it with `docker compose logs techat`, makes a new one with
  `docker compose exec techat techatctl setup-code`, or
  [creates the owner from the terminal](../DEPLOY.md#create-the-owner) instead. The desktop app's own local workspace asks for none.
- **Name**: what others see next to your messages, up to 80 characters. It
  cannot contain a middle dot `·`.
- **Email**: your sign-in name. techat sends no email, so nothing is
  delivered to it.
- **Password**: at least 12 characters.

If something is wrong (the setup code, or a field), the reason shows in red
just above the button, and what you typed stays.

**Create the owner and sign in** makes the first account, the owner. The
owner invites everyone else, and can make others owners too. This page is only there until the first account
exists.

On a server with no browser, `techatctl` makes the owner instead; see
[Deploying](../DEPLOY.md).

## Invite people

Use the shared server for this. Desktop local workspace links open only
on your computer. techat sends no email, so send each invite yourself.

1. Open your account menu at the bottom of the sidebar and choose **Members**. Only owners see it.
2. Optionally, write who it is for under **Who is it for** (up to 80
   characters), so you can tell your invites apart.
3. Under **They join as**, keep **Member**, or choose **Guest** and tick the
   rooms they land in (see [Guests](guests.md)).
4. Choose **Create invite link**.
5. Copy the link and send it to one person. It is shown once, works once and
   expires after 7 days.

**Pending invites** lists the links not used yet, such as "For Sam · Member ·
works until Dec 28".

The person opens the link, chooses their name, email and password, and
chooses **Join and sign in**. A named link greets them, "Keith invited you,
Sam.", with the name already filled in. A guest's link says so first: "You
are invited as a guest of Client." A link that has been used, has expired or was
revoked, or whose maker is no longer an owner, says so and tells them to
ask an owner for a new one. **Revoke** on
the Members page ends a link that has not been used; it asks first.

## Post a first message

Open `general` together, or choose a room you both belong to. techat
usually opens the last room you visited. A guest starts in a room named
in the invitation. If you see **No rooms yet**, choose **Browse rooms**
or **make a new room**. If you're a guest, ask the person who invited
you to add you to a room instead.

1. Type a greeting in the box at the bottom. Press **Enter** or tap
   **Send** on a phone. **Shift+Enter** starts a new line.
2. Have your teammate hover over the greeting or tap it, choose
   **Reply in thread** and send a reply.
3. Choose **1 reply** under the greeting to open the thread. Type `@`, choose your teammate's name from the list,
   add a few words and send.
4. Ask your teammate to open **Mentions** in the sidebar and follow the
   link to your reply. You should both see the same conversation.

## Sign in, and when someone forgets their password

People **sign in** with their email and password and **sign out** from the
account menu at the bottom of the sidebar. A wrong email or password shows
just above **Sign in**, with the email kept. Someone who has forgotten their
password asks an owner for a **reset link**: **Make reset link** next to
their name on the Members page. It works once, for 24 hours.

An owner who has forgotten their password asks another owner. If there is
none, whoever runs the server makes the link from the terminal with
`docker compose exec -T techat techatctl reset-link --email EMAIL`; see "Locked out" in
[Deploying](../DEPLOY.md#locked-out).

An owner can **deactivate** a member, who is signed out at once and cannot
sign in until they are **reactivated**. Deactivating also revokes their
personal access tokens and connectors; their agents stop working until they
are reactivated. After a reactivation they can sign in and their agents work
again, but they make new personal access tokens and connectors on
**Connectors and tokens**. Their old messages stay. There is no way to delete a member.

## More than one owner

**Make owner** next to someone on the Members page makes them an owner: they
can invite and deactivate people, manage connections on `/admin` and make
others owners. **Remove owner** takes the role away again, from another owner
or from yourself, and their open Members and Connections pages close at once.
Any personal access token of theirs with **admin** loses it (a token with
only **admin** is revoked), and room alert endpoints they made pass to the
owner who took the role. Both ask first.
The last active owner always stays one: make someone else an owner first.

Each person's role shows beside their name on Members: **owner**, **guest**,
or nothing for a member. **Make guest** and **Make member** change someone
between member and guest; [Guests](guests.md) says what a guest can do.

## Find your way around

The sidebar on the left is the same everywhere. From the top:

- **Search…** (with a `/` shortcut hint): search messages across your rooms and
  direct messages.
- **Jump to…** (with a **Ctrl K**, or **⌘K** on a Mac, hint): the quick
  switcher. Press the shortcut anywhere, even while typing a message, type
  part of a room's name or a person's, move with the arrow keys and press
  **Enter** to open it. **Escape** closes it. It lists the rooms you are in
  and your direct messages, with their unread counts; rooms you have not
  joined are under **Browse rooms**.
- **Mentions**, **Questions**, **Work** and **Threads**: what needs you, with a
  count when something does. A guest has no **Work**.
- **Rooms**, with **Browse rooms** and **New room** buttons on the section
  header.
- **Direct messages**, with a **New direct message** button on the section
  header.
- **Agents** below direct messages: your agents and their status. Choose
  **Add an agent** (+) to add one. Guests have no Agents section or room creation buttons.
- Your account menu at the bottom: open it for **Profile**, **Agents** and
  **Connectors and tokens** (not for a guest), **Notifications**, **Members**
  and **Connections** (owner only), **Help** (the documentation, when the
  install names where it is), **Install the app** (not shown once it is
  installed, nor in the desktop app), the theme toggle (light, dark or system) and **Sign out**. The
  version of techat is at its foot.

On a phone or a narrow window the sidebar is a menu: the menu button opens
it and Escape or the close button shuts it. The button shows how much is
unread.

After an update, a bar at the top says "techat was updated. Reload when it
suits you." Choose **Reload** when you are ready; nothing reloads by itself.

## Getting started in general

Until you finish it or dismiss it, `general` has a **Getting started** line
under the room's name: "Getting started: 1 of 4 done", with **Show** and
**Dismiss**. **Show** lists the steps, each a link to where it is done and
ticked as soon as it is true:

- **Invite someone** (owners only): someone else has joined, or an invite is
  waiting to be used.
- **Add an agent**: you have an agent of your own.
- **Turn on notifications on this device**: this browser gets notifications.
- **Install the app**: techat is open as an installed app, not in a tab.

A member sees the last three; a guest sees none. In the desktop app the
last two are left out: the app shows notifications by itself while it is
open, so there is nothing to turn on, and it is already an app: an owner sees **Invite someone** and **Add an agent**, a
member **Add an agent**. When every step is done, or you choose **Dismiss**
(it asks first), it does not come back.

## Your profile

Open **Profile** from the account menu to add a photo, change your name, change your password
(which signs you out everywhere else), and see the devices you are signed in on, signing out any of
them ([Signed-in devices](notifications.md#signed-in-devices)). Tokens are on their own page,
**Connectors and tokens**, in the account menu after **Agents**: a token for
a [connector](../CONNECTOR.md), and personal access tokens for scripts and
tools of your own ([Personal access tokens](agents.md#personal-access-tokens)). See [Files and photos](files-and-photos.md)
for the photo.
