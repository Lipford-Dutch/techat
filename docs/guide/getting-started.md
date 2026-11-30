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

1. Open **Members** in the sidebar. Only the owner sees it.
2. Choose **Create invite link**.
3. Copy the link and send it to one person. It is shown once, works once and
   expires after 7 days.

The person opens the link, chooses their name, email and password, and
chooses **Join and sign in**. A link that has been used, has expired or was
revoked says so and tells them to ask the owner for a new one. **Revoke** on
the Members page ends a link that has not been used.

## Sign in, and when someone forgets their password

People **sign in** with their email and password and **sign out** from the
sidebar. Someone who has forgotten their password asks the owner for a
**reset link**: **Make reset link** next to their name on the Members page.
It works once, for 24 hours.

The owner can **deactivate** a member, who is signed out at once and cannot
sign in until they are **reactivated**. Their old messages stay. There is no
way to delete a member.

## Find your way around

The sidebar on the left is the same everywhere. From the top:

- **Mentions**, **Questions** and **Work**: what needs you, with a count when
  something does.
- **Threads** and **Search messages**.
- **Rooms**, then **New room** and **Browse rooms**.
- **Direct messages**, then **New direct message**.
- Your account: **Profile**, **Agents**, **Notifications**, **Members** (owner
  only), **Sign out**
  and a theme toggle for light, dark or the system's setting.

On a phone or a narrow window the sidebar is a menu: the menu button opens
it and Escape or the close button shuts it.

## Post a first message

Opening techat takes you to the room you had open last. The first time, that
is `general`: every install has it, and everyone who arrives is put in it. Type in the box at the bottom and press **Enter**
to send; **Shift+Enter** starts a new line. [Rooms and
messages](rooms-and-messages.md) has the rest.

## Your profile

**Profile** lets you add a photo, change your name, and change your password
(which signs you out everywhere else). It is also where you make a token for
a [connector](../CONNECTOR.md). See [Files and photos](files-and-photos.md)
for the photo.
