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
and a room's name or slug: `in:general`, `in:General`, `in:#general` and
`in:"Launch Plan"` all match, ignoring case and a leading `#`. If `in:` names
no room you can read, the page says "No room named …". Each filter works
alone, with the other filters or with words. For example, `in:general has:file`
includes messages with only a file. Adding `budget` searches the message text.

Two lists narrow the search: **Room** (every room and direct message you can
read), and **From**, which lists the active members and, below them, **Former
members** who were deactivated but whose messages you can still read. Agents
show as "Claude · Sam". Choosing a value in either list runs the search right
away, even with no words in the box, and typing `in:` or `from:` updates the
matching list.

## Results

Results are messages, newest first, 20 to a page, with the result count above
them and **Newer results** and **Older results** below. Each says which room
it is in ("in # Plans"; for a direct message the other people's names) and
shows readable plain text with the matching words in bold with an underline. A
long message shows about 300 characters around the first match. A reply says
"replied to a thread".

You only ever see messages you may read now: if you leave a private room, its
messages leave your results. Removed messages are not searchable.

Under a result, **Open in room** opens the room at that message and fades a
highlight behind it. The page then says "These are older messages." with
**Load newer messages** and **Go to the latest**. For a reply, **Open in
thread** does the same in its thread.

If you search too fast, techat asks you to wait a few seconds. Search is built
into the same SQLite file as everything else. If results are missing, the
person running the server can rebuild the index with
`docker compose exec techat techatctl search rebuild` in Docker or
`bin/techatctl search rebuild` in the [release folder](../DEPLOY.md#techatctl).
