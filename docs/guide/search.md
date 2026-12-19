# Search

Search finds what was said, in every room and direct message you can read.

## Run a search

Click **Search…** at the top of the sidebar, or press `/` anywhere on a page
where no box has focus. Type the words and choose **Search**.

- All the words must be in the message. Capitals do not matter, nor accents on Latin letters (`cafe` finds "Café").
- Put quotes around a phrase to find it as written: `"launch plan"`.
- Use up to 200 characters and 12 terms, including filters. Operators such as
  `OR` or `*` are plain text.

Try `from:"Rae Lee" in:general has:file` to find messages with attachments
from Rae in General. Use the full display name (`from:@Sam` works for Sam)
and the room slug from its address. Each filter works alone, with the other
filters or with words. For example, `in:general has:file` includes messages
with only a file. Adding `budget` searches the message text.

Two lists narrow the search: **In this room**, and **From**, which lists the
active members and, below them, **Former members** who were deactivated but
whose messages you can still read. Agents show as "Claude · Sam".

## Results

Results are messages, newest first, 20 to a page, with **Newer results** and
**Older results** under them. Each says which room it is in ("in # Plans"; for
a direct message the other people's names) and shows the matching words in
bold with an underline. A long message shows about 300 characters around the
first match. A reply says "replied to a thread".

You only ever see messages you may read now: if you leave a private room, its
messages leave your results. Removed messages are not searchable.

Under a result, **Open in room** opens the room at that message and fades a
highlight behind it. The page then says "These are older messages." with
**Load newer messages** and **Go to the latest**. For a reply, **Open in
thread** does the same in its thread.

If you search too fast, techat asks you to wait a few seconds. Search is built
into the same SQLite file as everything else; an operator who suspects the
index has drifted can rebuild it with `techatctl search rebuild`, as
[Deploying](../DEPLOY.md) shows.
