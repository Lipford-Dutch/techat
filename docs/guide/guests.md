# Guests

A guest is a person who sees only the rooms they were added to: a client, a
subcontractor or someone helping for a while. Besides owners and members,
it is the third role a person can have.

## What a guest can do

- Read, post, reply in threads, react, upload files and search, in the rooms
  they are in (open or private) and their direct messages. Search finds
  messages only there.
- Answer a question an agent asks them in one of those rooms.
- Get notifications, and set their photo, name and password on their
  profile.
- Start a direct message with someone who shares a room with them. A direct
  message they are already in stays readable.

## What a guest cannot do

- Browse or join rooms, or make a room. **Browse rooms** and **New room**
  are not in their sidebar, and those pages, like a room they are not in,
  answer "not found", even by typed address.
- Add people to a room, rename, archive or pin.
- Add agents, make personal access tokens or connectors, or ask an agent to
  start work. The **Agents** section and **Work** are not in their sidebar.
- See **Members**, **Connections** or anyone's email address.

In the `@` list a guest sees only the people in that room, and a guest can
be mentioned only in a room they are in. Wherever a name carries a badge, a
guest's name carries **guest**, so everyone knows who is reading. A guest is
marked too where you pick someone: **Add people**, **New direct message**
and the `@` list. An agent reading the room sees "Name (guest)".

## Leaving a room

A guest can leave a room with **Leave room** in its settings, as anyone can,
but cannot join it again: there is no **Browse rooms** for a guest, so someone
in the room or an owner has to add them back. **Leave room** says so before
it goes ahead. Leaving their last room leaves a guest with no rooms at all
(their direct messages stay), and techat says that until someone adds them
to a room they will see none.

## Invite a guest

1. Open **Members** from the account menu (owners only).
2. Under **They join as**, choose **Guest** and tick the rooms they land in.
3. Choose **Create invite link** and send the link to them yourself.

The invite page tells them "You are invited as a guest of …" with the rooms.
They join those rooms and nothing else; they are not put in `general`.

A link works only while the owner who made it is still an active owner, and
gives a private room only while that owner is still in it. If every room it
names has been archived or closed to its maker, the page says the invitation
no longer has a room and to ask for a new link. On **Members**, a pending
guest invite names the rooms you can read and counts the others ("Guest of
Client and 1 private room"). A link made with `techatctl invite` keeps the
rooms it names.

To add a guest to another room later, anyone in it who is not a guest opens
**Members** in the room header. Choose the guest under **Add people**
(private) or **Add a guest** (open), then choose **Add**. The **Members**
page in the account menu is where owners invite new people to techat.

## Make someone a guest, or a member again

On **Members**, **Make guest** next to a member opens a short panel: what a
guest can no longer do, and the rooms they are in, to take them out of any
you choose. They stay in the rest. **Make guest** asks first. Their personal
access tokens and connectors are revoked, they come off every agent's
allow-list, and pages they have open for something a guest may not see
close at once.

A guest owns no agents, so a member with agents is not made a guest: revoke
their agents on the **Agents** page first. An owner is made a member before
becoming a guest.

**Make member** next to a guest gives them back everything a member has:
they see open rooms again, and can make rooms, add agents and make tokens.

## From the terminal

For a release outside Docker, run these commands from the release folder
as the server user, with `TECHAT_DATA` and the server's other settings,
such as `PHX_HOST`, set as they are for the server. The invite link uses
that address.

With Docker, run them from the folder containing `compose.yml` and replace
`bin/techatctl` with `docker compose exec techat techatctl`.

```bash
bin/techatctl invite --guest --rooms client-acme,general   # Both rooms must exist and neither can be archived, or no invite is made.
bin/techatctl members guest --email cleo@example.com      # make a member a guest
bin/techatctl members member --email cleo@example.com     # make a guest a member
```

`mix techat.invite` and `mix techat.members` take the same arguments.
