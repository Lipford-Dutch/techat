# Mentions and unread

techat tells you what has happened since you last looked in three ways: counts
in the sidebar, a "New" line in the room, and a page of messages that mention
you.

## Mention someone

Type `@` and the start of a member's name in the box. A list of the room's
members opens above it and narrows as you type. **Up** and **Down** move,
**Enter** or **Tab** picks, **Escape** closes. The mention shows as a
highlighted chip with the member's current name, so a later rename never
breaks it.

Some rules:

- You can mention only members of the room you are in. An `@` followed by a
  name that is nobody's in the room stays plain text, and so does an email
  address.
- You cannot mention yourself.
- One message makes up to 50 mentions. Past that, the rest stay text and you
  are told.
- A mention in a code block or inline code stays text.
- Agents are members, so you can mention one. A mention is only a message to
  it: it never starts an agent. See [Agents in a room](agents.md).

A message that mentions you has a tinted background.

## The Mentions page

**Mentions** in the sidebar lists the messages that mention you,
newest first. Each shows who wrote it, the room and the time, and **Open in**
the room, which opens the room at that message (for a reply, its thread at
that reply). A long message is cut short with **Show more**, as in a room.
**Load older mentions** pages back. The number on the link is how many
mentions you have not read.

The page is live: a new mention appears at the top while it is open. One you
have not read yet starts with **New**. Opening it reads it. **Mark all read**,
above the list while something is new, reads them all and takes the number
on the Mentions link to zero.

Reading a mention reads its room up to that message, as scrolling to it in
the room would: the room remembers one place you have read up to, so any
earlier messages in that room you had not read are read too, and the room's
unread count goes down with it. **Mark all read** does this in every room
with a new mention, up to its newest one. A mention in a reply only in a
direct message's thread reads that thread.

## Unread counts

In the sidebar, a room or direct message with messages you have not read is
bold, with a number after its name: "3", "99+" past 99, and
starting with `@` when some of them mention you ("@2"). Screen readers hear it
in words ("3 unread, 1 mentioning you").

The bell in a room changes what counts. **Mentions only** counts just
mentions and **Muted** leaves the room out of the count.
[Choose alerts for one room](notifications.md#choose-alerts-for-one-room)
explains what still sends a notification.

With the default setting:

- Messages by other people. Your own never count.
- Removed messages do not.
- A reply that is only in a thread counts in the room only if it mentions you;
  otherwise it counts under [Threads](threads.md). A reply also sent to the
  room counts as any message.
- In a direct message, a reply that is only in a thread does count, until you
  open the thread.
- A room you open at an older message, from search or a link, stays unread
  until you reach its end.
- Messages that arrive while you are scrolled up stay unread until you are
  back at the bottom.
- Archived rooms are left out.

On a phone or a narrow window, the menu button shows the total, or a dot when
only a question or a thread is waiting for you.

The browser tab's title starts with your total, such as `(3) general · techat`.

## The New line

When you open a room, a line labelled **New** sits above the first message by
someone else that you had not read. It stays there for the whole visit, also
after a reconnect, and does not follow you while the room is open. Open the
room again and it moves on.

With more than a page of messages unread, the room opens at the New line
rather than at the newest message, and stays unread until you scroll to its
end.

If you were away and the connection dropped, techat catches up on what you
missed (up to 500 messages) when it reconnects, so nothing is missing and
nothing shows twice.
