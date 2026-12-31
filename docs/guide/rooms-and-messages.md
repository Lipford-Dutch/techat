# Rooms and messages

A room is where a conversation lives. Everything a team says to each other
that is not a [direct message](direct-messages.md) is said in a room.

## Open and private rooms

There are two kinds, chosen when the room is made and never changed:

- **Open**: listed in **Browse rooms**, and any member can join it. Shown
  in the sidebar with a `#` before the name.
- **Private**: not listed. Only the people in it can see it, and members other
  than guests can add others. Shown with a lock.

To make one, choose **New room**, give it a name of up to 80 characters (no
middle dot `·`, which is kept for agent badges), pick
a kind and choose **Create room**. The creator is in it. **Browse rooms**
lists the open rooms with **Join** or **Leave** beside each, and the archived
ones below them.

An open room can be read by every member even before they join; they join to
post. A private room reads as if it does not exist to anyone who is not in it,
the owner included.

## The room page

The room header bar at the top shows the room's name (and its optional
one-line topic on wider screens) on the left, with **Pinned**, room
notifications, **Members** and **Room settings** buttons on the right. Each
opens a popover over the message stream. **Members** lists who is in the room
and who is online, away or offline, and when each agent was last active. At
the bottom of **Members** you can:

- Choose a person under **Add people** in a private room or **Add a guest**
  in an open room, then **Add**. These choices appear when someone can
  be added. Only owners can [invite someone new](getting-started.md#invite-people)
  from the account menu. [Guests](guests.md) cannot add people.
- **Copy link** to share an open room ("Anyone can join from Browse rooms.").
- **Add one of your agents** in any room you can post in.

**Room settings** holds:

- **Room name** and **Topic** (an optional one-line plain-text topic up to
  200 characters, also shown under the room's name in **Browse rooms**), for
  the person who made the room and for the owner. Links to the room keep
  working after a rename.
- **Archive room** and **Unarchive room**, for the person who made the room
  and for the owner. An archived room is read-only and leaves everyone's
  sidebar; it stays under Browse rooms.
- **Leave room** (which asks first, as **Leave** in **Browse rooms** does).
  The last person in a private room cannot leave it: archive it instead. Your
  [agents](agents.md) leave with you.

Messages are grouped by author: a new group starts when the author changes,
more than five minutes pass or the day changes. Day separators show `Today`,
`Yesterday`, `Mon, Dec 21` within the year and `Dec 21, 2025` beyond it.
Times show in your own time zone and your browser's 12- or 24-hour clock
(`11:43 AM` or `11:43`); hover any time for the full date, time and zone. History loads 50 messages at a
time, with a button to load older ones. When you scroll up in a room, a
floating **Jump to latest** button appears above the composer to bring you back
to the bottom. Messages that arrive while you are scrolled up stay unread,
and the button counts them ("3 new messages").

## Write a message

Click the box at the bottom, type, and press **Enter**. **Shift+Enter** starts
a new line. On a phone or tablet, **Enter** starts a new line and the
**Send** button sends. The box grows as you type. When a message cannot be
sent, your text stays and the reason shows under the box.

Text you have not sent is kept as a draft in that browser, one for each room
and thread. It is there when you come back, also after a reload or a lost
connection, until you send it or sign out. Sending in one tab does not remove
a different draft that another tab of the same room is holding.

An edit you have started is kept the same way: it stays open with your text
while the message changes under it (a reaction, a reply, an agent's work
status) and comes back after a lost connection.

A message can be up to 10,000 characters. You can post up to 30 messages in
any 10 seconds; past that, techat says "You are posting too fast. Wait a few
seconds and send again."

You can only post in a room you have joined, and not in an archived one. In
those cases the box is replaced by a line saying why, with a **Join room**
button where that helps.

## Markdown

Messages are Markdown: `**bold**`, `*italic*`, `~~strikethrough~~`, lists,
quotes, tables, `` `inline code` `` and fenced code blocks. Web addresses
become links on their own.

Every fenced code block has a **Copy** button in its top-right corner (shown on
hover, focus, or always on touch devices) that copies the raw code and briefly
confirms **Copied**. If the browser does not allow copying, the code is
selected instead and the button says "Press Ctrl+C or Cmd+C to copy." Very long messages collapse gracefully with a subtle fade
and a **Show more** / **Show less** button so one long post does not take over
the room. Until you choose **Show more**, the links in the hidden part are
skipped by **Tab** and by screen readers.

Things that are deliberately not allowed:

- Raw HTML is shown as typed, not run.
- A Markdown image shows as a link to the picture; nothing is fetched from
  another site. To share a picture, [attach it](files-and-photos.md).
- Links open only for `http`, `https` and `mailto`, in a new tab.
- Very deeply nested quotes are refused with "This message has too much
  nested formatting. Simplify it and send again."

## Copy link, edit and remove

Hover a message, focus it with the keyboard, or tap it on a phone or tablet,
and a small bar shows at its top right:

- **Copy link** copies a direct link to the message (or thread reply) and
  briefly confirms **Copied**, or says **Not copied** when the browser does
  not allow copying.
- **Edit this message** opens the text in place. **Save** keeps the change;
  **Cancel**, or **Escape**, drops it. An edited message ends with "edited".
- **Remove this message** asks first. The message stays in its place and reads
  "This message was removed."; its text is deleted for everyone and its files
  are deleted from the server.

You can edit and remove only your own messages. Nobody else can, the owner
included.

## React

Hover a message, focus it with the keyboard, or tap it on a phone, and
choose **Add a reaction** (the smiling face) in the bar at its top right.
There are six, each with a word: **Done**, **Agree**, **Looking**,
**Thanks**, **Celebrate** and **Question**. There are no others and no
custom emoji.

Reactions show under the message as small pills with a count. Hover one to
see who reacted. Click a pill to add yours or, when it is highlighted, take
it off. Everyone with the room open sees the change at once. You can react
where you can post: in rooms you have joined and your direct messages, not
in an archived room. Removing a message removes its reactions.

## Unread

Rooms with messages you have not read are bold in the sidebar with a count.
[Mentions and unread](mentions-and-unread.md) says how that works.

## Pin a message

Choose **Pin** on a top-level message (in the room or on a thread's parent in
the thread panel) to keep it handy for everyone in the room. Pinned messages
show a small **Pinned** label after their time. Open **Pinned** in the header
to read each pin's plain first line, author and date, jump to the message, or
unpin it. Anyone who can post, except a guest, can manage the five pins.
Removing a message also removes its pin. The list disappears when the last
pin goes away.
