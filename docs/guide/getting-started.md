# Getting started

This page takes you from a running techat to a first message. If techat is
not running yet, [Deploying](../DEPLOY.md) starts it with Docker in a few
minutes.

## Create the owner

The first time anyone opens techat, it shows **Set up techat**. Fill in:

- **Setup code**: asked only when techat runs on another machine (or in
  Docker). techat printed it to its log when it started; whoever runs it
  finds it with `docker compose logs techat`, or makes a new one with
  `techatctl setup-code`. On the computer techat runs on, as with the
  desktop app, there is no code to give.
- **Name**: what others see next to your messages, up to 80 characters. It
  cannot contain a middle dot `·`.
- **Email**: your sign-in name. techat sends no email, so nothing is
  delivered to it.
- **Password**: at least 12 characters.

**Create the owner and sign in** makes the first account, the owner. The
owner invites everyone else, and can make others owners too. This page is only there until the first account
exists.

On a server with no browser, `techatctl` makes the owner instead; see
[Deploying](../DEPLOY.md).

## Invite people

techat sends no email, so you send each invite yourself.

1. Open your account menu at the bottom of the sidebar and choose **Members**. Only owners see it.
2. Under **They join as**, keep **Member**, or choose **Guest** and tick the
   rooms they land in (see [Guests](guests.md)).
3. Choose **Create invite link**.
4. Copy the link and send it to one person. It is shown once, works once and
   expires after 7 days.

The person opens the link, chooses their name, email and password, and
chooses **Join and sign in**. A guest's link says so first: "You are invited
as a guest of Client." A link that has been used, has expired or was
revoked, or whose maker is no longer an owner, says so and tells them to
ask an owner for a new one. **Revoke** on
the Members page ends a link that has not been used; it asks first.

## Sign in, and when someone forgets their password

People **sign in** with their email and password and **sign out** from the
account menu at the bottom of the sidebar. Someone who has forgotten their
password asks an owner for a **reset link**: **Make reset link** next to
their name on the Members page. It works once, for 24 hours.

An owner who has forgotten their password asks another owner. If there is
none, whoever runs the server makes the link from the terminal with
`techatctl reset-link --email EMAIL`; see "Locked out" in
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
- Your account menu at the bottom: open it for **Profile**, **Agents** and
  **Connectors and tokens** (not for a guest), **Notifications**, **Members**
  and **Connections** (owner only), **Help** (the documentation, when the
  install names where it is), **Install the app** (not shown once it is
  installed), the theme toggle (light, dark or system) and **Sign out**. The
  version of techat is at its foot.

On a phone or a narrow window the sidebar is a menu: the menu button opens
it and Escape or the close button shuts it. The button shows how much is
unread.

After an update, a bar at the top says "techat was updated. Reload when it
suits you." Choose **Reload** when you are ready; nothing reloads by itself.

## Post a first message

Opening techat takes you to the room you had open last. The first time, that
is `general`: every install has it, and every member who arrives is put in it
(a guest lands in the rooms their invite names). Type in the box at the bottom and press **Enter**
to send (on a phone, tap **Send**); **Shift+Enter** starts a new line. [Rooms and
messages](rooms-and-messages.md) has the rest.

## Your profile

Open **Profile** from the account menu to add a photo, change your name, change your password
(which signs you out everywhere else), and see the devices you are signed in on, signing out any of
them ([Signed-in devices](notifications.md#signed-in-devices)). Tokens are on their own page,
**Connectors and tokens**, in the account menu after **Agents**: a token for
a [connector](../CONNECTOR.md), and personal access tokens for scripts and
tools of your own ([Personal access tokens](agents.md#personal-access-tokens)). See [Files and photos](files-and-photos.md)
for the photo.
