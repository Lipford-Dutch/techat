# Getting started

This page takes you from a running techat to a first message. If techat is
not running yet, [Deploying](../DEPLOY.md) starts it with Docker in a few
minutes.

## Create the owner

The first time anyone opens techat, it shows **Set up techat**. Fill in:

- **Name**: what others see next to your messages, up to 80 characters. It
  cannot contain a middle dot `·`.
- **Email**: your sign-in name. techat sends no email, so nothing is
  delivered to it.
- **Password**: at least 12 characters.

**Create the owner and sign in** makes the first account, the owner. The
owner invites everyone else. This page is only there until the first account
exists.

On a server with no browser, `techatctl` makes the owner instead; see
[Deploying](../DEPLOY.md).

## Invite people

techat sends no email, so you send each invite yourself.

1. Open your account menu at the bottom of the sidebar and choose **Members**. Only the owner sees it.
2. Choose **Create invite link**.
3. Copy the link and send it to one person. It is shown once, works once and
   expires after 7 days.

The person opens the link, chooses their name, email and password, and
chooses **Join and sign in**. A link that has been used, has expired or was
revoked says so and tells them to ask the owner for a new one. **Revoke** on
the Members page ends a link that has not been used.

## Sign in, and when someone forgets their password

People **sign in** with their email and password and **sign out** from the
account menu at the bottom of the sidebar. Someone who has forgotten their password asks the owner for a
**reset link**: **Make reset link** next to their name on the Members page.
It works once, for 24 hours.

The owner can **deactivate** a member, who is signed out at once and cannot
sign in until they are **reactivated**. Their old messages stay. There is no
way to delete a member.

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
  count when something does.
- **Rooms**, with **Browse rooms** and **New room** buttons on the section
  header.
- **Direct messages**, with a **New direct message** button on the section
  header.
- Your account menu at the bottom: open it for **Profile**, **Agents**,
  **Notifications**, **Members** (owner only), the theme toggle (light, dark or
  system) and **Sign out**.

On a phone or a narrow window the sidebar is a menu: the menu button opens
it and Escape or the close button shuts it. The button shows how much is
unread.

After an update, a bar at the top says "techat was updated. Reload when it
suits you." Choose **Reload** when you are ready; nothing reloads by itself.

## Post a first message

Opening techat takes you to the room you had open last. The first time, that
is `general`: every install has it, and everyone who arrives is put in it. Type in the box at the bottom and press **Enter**
to send (on a phone, tap **Send**); **Shift+Enter** starts a new line. [Rooms and
messages](rooms-and-messages.md) has the rest.

## Your profile

Open **Profile** from the account menu to add a photo, change your name, and change your password
(which signs you out everywhere else). It is also where you make a token for
a [connector](../CONNECTOR.md), and personal access tokens for scripts and
tools of your own ([Personal access tokens](agents.md#personal-access-tokens)). See [Files and photos](files-and-photos.md)
for the photo.
