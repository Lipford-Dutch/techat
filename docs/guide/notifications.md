# Notifications and the installed app

**This version of techat has no push notifications and no installable app
yet.** Both are planned (the [plan](../PLAN.md) lists them as the last piece of
v1), and this page will say how they work when they arrive. Until then,
techat tells you about new things only while a techat page is open.

## What tells you today

- **Counts in the sidebar.** [Rooms and direct messages](mentions-and-unread.md)
  show how many messages you have not read, with an `@` when some mention you.
  **Mentions**, **Threads** and **Questions** carry their own counts, and
  **Questions** turns amber when an agent is waiting on you.
- **The browser tab.** The tab's title starts with your unread total, as in
  `(3) general · techat`, so you can see it from another tab.
- **Live updates.** A page you have open changes as things happen: new
  messages, replies, answers to questions, and the status line of a work
  request as it goes from queued to finished.
- **Pages to check.** **Mentions**, **Threads**, **Questions** and **Work**
  each list what is waiting for you.

techat sends no email. A person who is away finds everything in the sidebar
when they come back, and the room's **New** line shows where they left off.

## What is planned

Push notifications will use the open Web Push protocol with each install's own
keys, so they need no paid service and no account at anyone else's. They are
meant for mentions, direct messages, questions waiting on you and agent work
that finished or failed. Receiving them will need the installed web app on a
phone; that is how browsers deliver push on iPhone.

Until then, keep a techat tab open and watch the tab title.
