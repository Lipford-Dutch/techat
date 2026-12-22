# techat: Design

How techat looks and talks. Status: **in use since M0** (2026-11-30). The theme
in `assets/css/app.css` is the source of truth for every value; this doc holds
the names and the rules. Change both in the same PR.

## 1. Principles

- **Agents are members, and you can always tell which ones are agents.**
  An agent looks like a person in the room (same message layout, same
  avatar spot) plus one consistent mark: the `agent` color and a badge
  reading "Claude · Sam". Never color alone; the badge always has text.
- **Two sides, two colors.** `brand` (emerald-teal) is the people side: send,
  links, unread, your mentions. `agent` (steel-indigo) only ever marks an agent.
  Emerald-teal and steel-indigo stay distinct for color-blind readers, and
  every agent mark also carries text and an icon.
- **What waits on you is amber.** Questions waiting on you and work in
  progress use `waiting`. You should be able to scan a room and find them.
- **Flat, not bubbly.** Messages sit in a list grouped by author, like
  Campfire or Slack. No chat bubbles.
- **Quiet chrome.** The conversation is the product; panels and borders stay
  neutral.
- **Light and dark from day one,** following the system setting, with
  Phoenix 1.8's theme toggle.
- **Use what Phoenix generates** (AGENTS.md): Tailwind, daisyUI themes and
  Heroicons as they come from `mix phx.new`. No extra UI library without a
  reason written in `docs/PLAN.md` §4.

## 2. Words

- Plain, short, sentence case.
- Agents: "Claude · Sam" (agent name, then owner). Never "bot",
  "integration" or "app".
- Use the plan's words: room, thread, direct message, member, agent, owner,
  guest, question, work request, connector, work label.
- Roles: "owner", "member" and "guest", lower case in a badge. A guest is
  "a guest of <rooms>" ("You are invited as a guest of Client."); the
  actions are "Make guest" and "Make member". A refusal says what to do
  first: "Revoke their agents on the Agents page first. A guest has no
  agents."
- Work request states, exactly: **queued, started, finished, failed,
  cancelled**. Question states: **waiting, answered, withdrawn**.
- Errors about files name the limit as configured: "Upload is over 25 MB.
  Try a smaller file." "Photo is over 5 MB. Try a smaller image."
- A removed message reads "This message was removed." An edited one says
  "edited". A composer error says why and what to do: "Write something
  before sending.", "This message is 10,001 characters. Shorten it to
  10,000 or fewer and try again.", "You are posting too fast. Wait a few
  seconds and send again.", "This message has too much nested formatting.
  Simplify it and send again." Leaving a private room as its last member:
  "You are the last member. Archive the room instead of leaving it."
- Errors say what happened and what to do: "Upload is over 25 MB. Try a
  smaller file." "This room has no folder in your connector config, so
  nothing was started." "That email and password do not match. Check both
  and try again."
- Accounts: "sign in" and "sign out" (never "log in"), "invite link",
  "reset link", "deactivate" and "reactivate" (never "delete" for a member).
- Dates and times read the way people say them, in the viewer's time zone
  and the browser's 12- or 24-hour clock (sent on connect alongside the
  zone; static renders default to UTC and 24-hour until connected).
  A time alone (a message's time): `11:43 AM` (no leading zero) or `11:43`.
  Day separators: `Today`, `Yesterday`, `Mon, Dec 21` within this year,
  and `Dec 21, 2025` beyond it (accessible name: the full date, e.g.
  `Monday, December 21, 2026`). A time in a list (a thread's last reply,
  Threads, Mentions, Search, Work, Agents, Members, Notifications, Cairn
  links): `11:43 AM` today, `Yesterday 11:43 AM`, `Dec 21, 11:43 AM` this
  year, and `Dec 21, 2025` beyond it. Every `<time>` keeps ISO 8601 UTC
  in `datetime` and the full local date and time with the zone's short
  name in `title` (`Monday, December 21, 2026 at 11:43:35 AM EST`).

## 3. Color

Each token has a light and a dark value in `assets/css/app.css`. Surfaces use
crisp gallery whites and cool stone in light mode and graphite/obsidian in dark
mode; `brand` is emerald-teal and `agent` is steel-indigo. Contrast checked
2026-12-03: every text token passes 4.5:1 on every surface and tint below, in
both themes. `line-strong` passes 3:1 for control borders. A new value keeps
those ratios.

| Token | Use |
|---|---|
| `surface-100` | Room background: message list, thread panel, composer |
| `surface-200` | Sidebar, settings, hovered message wash, work label chip |
| `surface-300` | Selected room, code blocks |
| `line` | Panel dividers, day separator. Decorative only |
| `line-strong` | Composer, input, checkbox borders |
| `ink` | Message text, author names |
| `ink-muted` | Timestamps, "edited", reply counts, presence |
| `brand` | Send, links, unread badge, focus ring, your @mention |
| `on-brand` | Text on a brand fill |
| `mention-tint` | Background of a message that mentions you |
| `agent` | Agent badge, avatar ring, "Ask to start" composer button |
| `on-agent` | Text on an agent fill |
| `agent-tint` | Agent badge and "Ask to start" composer button background |
| `waiting` | Question waiting on you; queued and started work |
| `waiting-tint` | Question card waiting on you |
| `success` | Finished, answered, online dot |
| `danger` | Failed, refused upload, delete |
| `avatar-1` to `avatar-6` | Avatar tints behind initials (M1). Decorative; `ink` on each passes 4.5:1 in both themes |

## 4. Type

Source Sans 3 and JetBrains Mono, both under the SIL Open Font License. The
woff2 files live under `priv/static/fonts`, each beside its `OFL.txt`, so
nothing depends on an outside font service. `font-sans` and `font-mono` name
them; the body uses `font-sans` by default.

Each style is a Tailwind class (size and line height) paired with a weight
class, for example `text-title font-semibold`.

| Style | Classes | Family | Size / line | Weight | Use |
|---|---|---|---|---|---|
| `display` | `text-display font-semibold` | Sans | 28 / 34px (`-0.025em`) | 600 | Sign-in, first run, empty rooms |
| `title` | `text-title font-semibold` | Sans | 18 / 24px (`-0.015em`) | 600 | Room header, thread panel title |
| `author` | `text-author font-semibold` | Sans | 15 / 22px | 600 | Author name above a message group; unread rooms |
| `body` | `text-body` | Sans | 15 / 22px | 400 | Messages, composer, room names |
| `meta` | `text-meta font-medium` | Sans | 12 / 16px | 500 | Timestamps, reply counts, agent badge, work state |
| `code` | `text-code font-mono` | Mono | 13 / 20px | 400 | Code in Markdown messages, work labels |

Timestamps (`<time>`) and unread count badges use `tabular-nums` so digits align
cleanly. Message text, lists, quotes, code blocks, tables, attachments, question
cards and work lines share one maximum width (`--measure`, `44rem`) in rooms,
the thread panel, Search and Mentions; the message's hover wash still spans the
full row.

## 5. Space and shape

4px base. Use only these steps.

| Token | Value | Use |
|---|---|---|
| `space-1` | 4px | Inside badges and chips; name to badge |
| `space-2` | 8px | Between messages in a group; sidebar row padding |
| `space-3` | 12px | Message padding; avatar to text |
| `space-4` | 16px | Composer padding; between message groups |
| `space-6` | 24px | Panel margins; around empty states |
| `radius-sm` | 4px | Inline code, agent badge, work label chip |
| `radius-md` | 8px | Buttons, inputs, composer, question cards, image previews |
| `radius-lg` | 12px | Dialogs, menus, thread panel on phones |
| `radius-full` | 9999px | Avatars, presence dots, unread badges |

## 6. Patterns (firm up as each milestone builds them)

- **Message group (M2):** avatar, `author` name, `meta` time, then each
  message as `body`. Hover gives a soft `surface-200` wash (`hover:bg-base-200/70`,
  `150ms`). A message mentioning you gets `mention-tint`. A flat list, no
  bubbles: a new group starts when the author changes, more than five minutes
  pass, or the day changes. Later messages in a group show their time in
  the avatar's gutter on hover. Scrolling more than 400px above the bottom of
  the room reveals a floating "Jump to latest" pill button centered above the
  composer that scrolls smoothly back to the bottom (instantly under reduced
  motion). Messages by others that arrive while scrolled up show it at once
  and it counts them: "1 new message", "3 new messages". On a page of older
  messages (opened at one, "These are older messages") it loads the newest,
  as "Go to the latest" does. Every time is a `<time>` with the full local
  date, time and zone short name in `title` and ISO 8601 UTC in `datetime`.
  Built in
  `lib/techat_web/components/message_group_components.ex`.
- **Reactions (#64):** a small palette of six, by stable key, each a
  Heroicon (`micro`, monochrome, `currentColor`) with a word: Done
  (`check`), Agree (`thumbs_up`), Looking (`eyes`), Thanks (`heart`),
  Celebrate (`celebrate`), Question (`question`). No custom emoji, no
  picker beyond the six, no animation. "Add a reaction" (`face-smile`) sits
  with the message's hover actions and opens a `<details>` popover holding
  the six as `btn-xs btn-square` buttons, each with its word as label and
  tooltip; yours are `mention-tint` and `aria-pressed`. Under a message
  that has any, one pill per reaction used (`.reaction` in `app.css`):
  icon and count in `meta` at 600 weight, `radius-full`, a `line` border on
  `surface-100`, 24px tall (32px on touch). Your own is `brand` on
  `mention-tint`, never color alone: it is `aria-pressed="true"`. The
  tooltip says who ("Done: You and Rae Lee"); the label adds the count.
  A pill is a button that toggles yours where you may post, plain text
  elsewhere. A removed message shows none. Built in
  `lib/techat_web/components/reaction_components.ex`.
- **Day separator (M2):** a `meta` line in `ink-muted` with the viewer's
  local date (`Today`, `Yesterday`, `Mon, Dec 21` this year, `Dec 21, 2025`
  beyond it) between two `line` rules, `role="separator"`, whose
  accessible name is the full date (`Monday, December 21, 2026`).
- **Message body (M2, #64):** Markdown as `body`; links in `brand`, underlined,
  opening in a new tab; inline code and code blocks in the `code` style on
  `surface-300` (`radius-sm` inline, `radius-md` blocks); a Markdown image
  shows as a link to it. Every rendered `<pre><code>` block carries a compact
  **Copy** button (`.code-copy-btn`, `surface-100` with `line` border) in its
  top-right corner — shown on hover, focus, or always on touch (`44px` on
  `pointer: coarse`) — that copies the raw code text and briefly confirms
  "Copied" with a polite screen-reader announcement. A message body taller than
  ~26rem (`460px` threshold) collapses to `26rem` with a transparent CSS mask
  fade at the bottom and a **Show more** / **Show less** toggle button
  (`aria-expanded`, `aria-controls`, `44px` on touch) whose expanded state is
  preserved across LiveView patches by message ID. What a collapsed body hides
  is `inert` until it is expanded (every block that starts below the fold,
  and any link or button below it): out of the Tab order and away from
  screen readers, in rooms, threads and Mentions alike. An edited message ends with
  "edited" in `meta` `ink-muted`. A removed one reads "This message was
  removed." in italic `ink-muted`. Message actions (react, pin, reply, start
  work, **Copy link**, and for the author: edit, remove) sit in a small bar
  floating slightly above the message's top right (`-top-3 right-3`,
  `shadow-sm`) on `surface-100` with a `line` border, shown with a `150ms`
  opacity fade on hover and on keyboard focus (on a device without hover, such
  as a phone, on a tap of the message; there it sits 36px up, clear of the
  text) so it never overlaps the first line of text; **Copy link** copies the
  canonical permalink (`/rooms/<slug>?at=<id>` or
  `/rooms/<slug>/threads/<parent_id>?at=<id>`) and briefly confirms "Copied";
  remove asks first and is in `danger`. Built in `message_components.ex`.
- **Composer (M2):** at the bottom of the room on `surface-100`, a
  `radius-md` box with a softened `line-strong` border (`border-line-strong/80`,
  transitioning to `brand` with a subtle `brand` focus ring while focused),
  the placeholder "Message <room>", and an icon-only `btn-primary` send button
  (a paper plane) labelled "Send" for screen readers, with the attach
  button (M5) on the box's other side. Dragging files over a drop target
  (`phx-drop-target`) highlights it with a dashed `brand` outline and light
  wash (`.phx-drop-target-active`); a file dropped anywhere else does nothing.
  Enter sends, Shift+Enter makes a new line; on a touch screen, which has no
  Shift+Enter, Enter makes a new line and the send button sends, keeping the
  keyboard open. Enter that picks an input method's candidate never sends.
  Text not sent yet is kept in this browser as a draft, one for each room
  and thread: it is there again after another room, a reload or a lost
  connection, and goes when it is sent or on signing out. The box grows to a
  limit. When a send fails, the text stays and the reason shows under the
  box in `meta` `danger`. Where posting is not possible the composer is
  replaced by one line saying why ("This room is archived, so it is
  read-only." or "Join this room to post in it." with a Join button). Built
  in `composer_components.ex`.
- **Room header:** The bell opens the room's notification levels, each a
  row with its name in `body` and one line under it in `meta` `ink-muted`,
  and a `brand` check beside the current one (`aria-pressed`): **Every
  message** ("Notify me about every message here."), **Default** ("Notify
  me about mentions and questions. Show everything as unread."),
  **Mentions only** ("Only mentions count as unread. A question to you
  still notifies.") and **Muted** ("Nothing, except a question to you or
  the result of work you asked for."). A direct message, which notifies
  each message already, has no Every message and its lines say so:
  Default "Notify me about every message.", Mentions only "Only mentions
  count as unread and notify.", Muted as above. The bell's icon
  follows the level (`bell-alert`, `bell`, `at-symbol`, `bell-slash`) and
  its accessible name says it in those words: "Room notifications: Every
  message". Mentions only counts only messages that mention the reader.
  “Pinned (N)” appears only with pins: each pin shows its plain-text first
  line (through `Techat.Search.PlainText`, cut to about 80 characters, never
  raw Markdown), then the author and date in `meta`, linking to `?at=<id>`,
  with Unpin alongside each for people who can post. A pinned message also
  carries a small "Pinned" label (bookmark icon and word, `meta`, `ink-muted`)
  on its name line after the time, in the room and in the thread panel, and a
  thread's parent can be pinned or unpinned from the thread panel's toolbar.
  When the header is narrow (such as on a phone or beside an open thread
  panel), Room settings and Members collapse to icons with their accessible
  names and tooltips so the room title stays visible.
- **Room list (M2):** in the sidebar under "Rooms", each room by name in
  `body`, `#` before an open room and a lock before a private one (with the
  text "Private room:" for screen readers). Rows use compact `py-1.5` padding
  and `size-4` icons. The room on screen is on `surface-300` with
  `aria-current="page"`. With no rooms it reads "You are in no rooms yet." in
  `meta` `ink-muted`. A room or direct message on a level other than
  Default has a small `ink-muted` mark after its name (`.level-indicator`,
  `size-4`, its words as `title` and for screen readers): `bell-alert` for
  Every message, `at-symbol` for Mentions only, `bell-slash` for Muted.
  One component, `<.level_indicator>`. "Browse rooms" and "New room" sit as compact icon
  triggers on the "Rooms" section header row (with `aria-label`, `title` and
  `sr-only` text). Built in `room_list_components.ex`.
- **Unread (M3):** sidebar room and direct message names are `ink-muted`;
  the room on screen and a room with unread messages are `ink`, the unread
  one in `author` weight (`.room`, `.room--unread`). After the name, the
  unread badge (`.unread`): the count in 12px at 600 weight in `on-brand`
  on a `brand` fill, `radius-full`, at least 20 by 20px, "99+" past 99,
  starting with "@" when some of them mention you, with the full sentence
  for screen readers ("3 unread, 1 mentioning you"). Your own messages
  never count. In a direct message a reply that is only in a thread counts
  on the conversation until its thread is read. A room opened at an older
  message (`?at=`) stays unread until its end is on screen, and so does one
  opened with more than a page unread, which opens at the New line.
  Messages that arrive while the list is scrolled up stay unread until its
  bottom is on screen again. Below 1024px the
  menu button carries the total in a small badge (`menu-unread`), or with
  nothing unread a `brand` dot when a question or a thread is waiting; its
  label says which ("Open the menu, 3 unread"). The browser tab title starts with the unread total:
  "(3) general · techat". Built in `sidebar_components.ex`.
- **New line (M3):** opening a room puts a `meta` "New" in `brand` with a
  `brand` rule above the first message by someone else you had not read,
  `role="separator"` labelled "New messages". It stays where it was for
  the visit, also after a reconnect, and does not follow you while the
  room is open. When the first unread message is older than the newest
  page, the room opens there, the New line at the top of the view
  (without the brief highlight a search result gets) and everything after
  it loaded.
- **Mention (M3):** a chip (`.mention`): `@` and the member's current name
  in `brand` at 600 weight on `mention-tint`, `radius-sm`, 3px each side,
  inside the message text. A message that mentions you sits on
  `mention-tint`, hover included (`.message-group--mention`), and its chips
  drop their own tint. You never mention yourself. Typing `@` in the
  composer opens a list of the room's members above the box
  (`surface-100`, `line` border, `radius-lg`), filtered as you type (asked
  of the server in a room of more than 50); the arrow keys move, Enter or
  Tab picks, Escape closes, and the box carries `aria-autocomplete="list"`,
  `aria-controls` and the active option for screen readers while it is open
  (never `aria-expanded`, which a text box may not have). Past 50
  mentions in one message the rest stay text and the sender is told.
- **Mentions page (M3):** "Mentions" sits first in the sidebar with the
  count of unread mentions as an unread badge. The page lists messages that
  mention you, newest first, as clean `divide-y divide-line` rows on
  `surface-100` (`rounded-md px-3 py-3`, soft `hover:bg-base-200/70` wash)
  with the author, "in" the room, the time, the message (where the inline
  `@mention` chip carries the `brand` highlight) and "Open in <room>", which
  opens the room at that message, or for a reply its thread at that reply,
  marked for a moment. Live: a new mention arrives at the top. A mention you
  have not read (past your read mark in its room, or for a reply only in a
  direct message's thread, past your mark in that thread) starts its row with
  "New" in `meta` `brand`, the New line's words. "Mark all read" (`btn-sm`,
  right-aligned above the list, only while something is new) reads each room
  up to its newest unread mention and each such thread, so the sidebar's
  count goes to zero, and its `title` says so: "Marks each room read up to
  its newest mention." (the rooms' own unread counts go down with it);
  opening one reads it the same way. A long body
  collapses with "Show more" as in a room. "Load older mentions" pages back.
  Empty, it says how a mention happens.
- **Direct messages (M3):** a sidebar section, "Direct messages", under the
  rooms, sorted by last message newest first (one with no message sorts by
  when it was started): each conversation with the `small` (24px) avatar of
  the first other member (with presence), the other members' names (sorted,
  joined by commas), an unread badge, and a "Close" control shown on hover
  and on keyboard focus ("Close this conversation") that hides the
  conversation from your sidebar until a new message arrives or you open it
  again from New direct message; "New direct message" sits as a compact `+`
  icon trigger on the "Direct messages" section header row, opening a page
  with one row per person (avatar and presence, name, guest badge, and a
  `btn-sm` **Message** that opens or makes the one-to-one conversation at
  once). Under the list, **Start a group** (`btn-sm`, user-group icon) swaps
  in checkboxes for up to seven other people and **Open group message**
  (`btn-primary`) with **Cancel** (#92). The room page of a direct message
  has the names as its title (with "Direct message with" for screen readers),
  no settings, and "Message <names>" in the composer.
- **Agents in the sidebar (#93):** a third sidebar section (never for a guest), "Agents", under
  "Direct messages", with the same header shape as "Rooms": the word, an
  "All agents" icon link (`/agents`) and a `+` icon link (`/agents?add=1`,
  focusing the name field). Lists only the signed-in person's own active
  agents (excluding room alert endpoints), by name: each row has the `small`
  (24px) agent avatar with its ring, the name, and at the right a `meta`
  state with a dot before it, never color alone — `working` (`waiting`),
  `queued` (`waiting`), `asking` (`waiting`), nothing when idle, or
  `not connected` (`ink-muted`), in that priority order — linking to
  `/agents/<id>` with accessible name `"Claude, working"` (or `"Claude"`
  when idle). With no agents, one row reads "Add an agent" linking to
  `/agents?add=1`, where the heading's `+` goes too. Updates live from work, question and agent events without
  polling. The phone drawer shows the same section, and the account menu
  keeps its Agents link. Built in `sidebar_components.ex` and `rooms_sidebar.ex`.
- **Presence (M3):** on the avatar (`.avatar-wrap`, `.presence`,
  `.presence--away`), in a room's member list ("Members (n)", a floating
  popover from the room header, active members only), the direct message list
  and the new direct message page: online is a 10px `success` dot at the
  avatar's lower right with a 2px `surface-200` border; away is the same
  dot on `surface-200` with a 2px `ink-muted` ring inside; offline shows no
  dot. The word ("Online", "Away", "Offline") is always there for screen
  readers and as a title. A group direct message shows the most present of
  its other members.
- **Is typing (M3):** one `meta` line in `ink-muted` above the composer
  (`.typing`: 16px tall at least, `space-4` at the sides, `space-1`
  below): "Sam is typing", "Lee and Sam are typing", "Several people are
  typing", announced politely (`aria-live`). It clears a few seconds after
  the last keypress and at once when the message arrives. Someone typing a
  reply shows the same line above that thread panel's composer
  (`#thread-typing`), only where that thread is open, never by the room's.
- **Room header (M2):** a single-line 56px (`min-h-14`) horizontal bar with a
  `line` border below: on the left, below 1024px the phone menu button (with
  its unread count), then `#` for an open room or a lock for a private room,
  the truncated room name in `title`, an optional one-line plain-text topic
  (up to 200 characters, in `ink-muted`, truncated with full text in `title`,
  hidden below 640px, never on direct messages), and an "archived" badge when
  archived. On the right, a compact `Join room` button (when not a member of
  an open, active room), plus `Pinned (n)`, room notifications, `Members (n)`
  and `Room settings` `btn-ghost btn-sm` triggers (no native disclosure
  triangles). Each opens a right-aligned floating popover (`surface-100`,
  `line` border, `radius-lg`, `shadow-lg`) over the message stream rather
  than pushing messages down, closing on outside click or `Escape` (before
  closing an open thread panel underneath). "Members" ends with "Add people"
  in a private room, "Anyone can join from Browse rooms." with a "Copy link"
  button (and "Add a guest" when guests can be added) in an open room, and
  "Add one of your agents" in any room you may post in (errors show as a
  sentence in the popover). "Room settings" holds name and topic ("Topic",
  Save; creator or owner), archive or unarchive (creator or owner) and leave.
  A guest sees no rename, topic, add, archive or pin controls.
- **Agent message (M6):** the message group's layout, with the agent ring
  on the avatar, the agent badge after the name and, when the post carries
  one, the work label chip after the badge. A later message from the same
  agent with a different work label starts a new group, so every label
  shows. A revoked agent's old messages keep the badge.
- **Agent badge (M6):** `.agent-badge` in the component reference. The chip
  icon (`hero-cpu-chip-micro`, 12px, `space-1` before the text), then
  "Claude · Sam" when shown standalone (work request status, agent chooser),
  or the compact owner attribution "· Sam" when placed immediately after the
  agent's printed name via `<.member_name>` (so the agent's name is never
  repeated), in `meta` at 600 weight, `agent` on `agent-tint`, `radius-sm`,
  20px tall, 6px each side, never wrapped, with `"Agent:"` (or `"Agent: Claude · Sam"`
  when compact) for screen readers and the full `"Claude · Sam"` in `title`.
  The icon and the text, never the color alone, say it is an agent, and no
  name may hold a middle dot or a look-alike (PLAN decision 89), so no
  person's name reads like a badge. The room's member list and `@` completion
  also say "agent" in `meta` `ink-muted` after the badge, the member list
  with "Last active <time>" (or "Not active yet") after it. One component,
  `<.agent_badge>`, used through `<.member_name>` wherever a member's name is
  printed: a message group, the room's member list, the thread line's latest
  replier, the threads, mentions and search pages, and the agents pages. `@`
  completion shows the compact owner badge after an agent's name, and the
  search page's "From" list and the avatar's label read "Claude · Sam". Built
  in `member_components.ex`.
- **Role badges (#98):** `.role-badge`, one component (`<.role_badge>` in
  `member_components.ex`) and one style for "owner" and "guest": daisyUI
  `badge badge-sm badge-ghost`, the role in lower case as its text, so the
  word, never a color, says it. Members shows it after every owner's and
  guest's name. "guest" also follows a guest's name wherever a member's
  name carries a badge, in the agent badge's place, through `<.member_name>`:
  a message group's name line, the room's member list, threads, mentions,
  questions and search, so people know who is reading. A guest is also
  marked where a member picks a person: "Name (guest)" in a private room's
  "Add a member" list, the badge in New direct message and in the `@`
  list (where an agent carries its label). "owner" shows only
  on Members.
- **Work label (M6, feature 9a):** `.work-label` in the component
  reference. Subtle inline monospace metadata in `font-mono` at `meta` size
  and 400 weight, `ink-muted` on `surface-200` with a `line` border,
  `radius-sm`, 20px tall, 6px each side, cut with an ellipsis; "Work label:"
  for screen readers. Only an agent's post carries one (40 characters at
  most). Built in `member_components.ex`.
- **Question card (M6):** `.question` in the component reference, in the
  room and as the thread's parent. For the person asked, while it waits: on
  `waiting-tint` with a crisp `warning/30` border, `radius-md`, `space-3`
  padding, `space-1` above, a "Waiting on you" label (`meta` 600, a
  question-mark icon) in `waiting` above the question, and a high-contrast
  `btn-warning btn-sm` "Answer in thread" button with a reply icon that opens
  its thread (in the thread panel it moves focus to the reply box). For
  everyone else it is a plain message with "Waiting on Sam" above it in
  `ink-muted`: amber means waiting on you, so nobody else's screen turns
  amber. Once answered every viewer sees a plain message with "Answered" (a
  check icon) in `success`; withdrawn, "Withdrawn" in `ink-muted`, and when it
  was withdrawn for the agent the reason under the label in `meta` `ink-muted`
  ("The person asked left the room."). Only the person asked sees suggested
  answers while waiting, on both the card and Questions page. Neutral buttons
  wrap above "Answer in thread". One tap posts the label as a reply.
  A question whose message was removed
  keeps its label and reads "This message was removed." Never a colored
  left-border stripe, and the state is always a word. It changes live for
  everyone when the question is answered or withdrawn. Built in
  `message_components.ex`.
- **Questions page (M6):** `/questions`. "Questions" sits in the sidebar
  under "Mentions" with the count of questions waiting on you in a
  `waiting` badge (`warning` fill, `warning-content` text, otherwise the
  unread badge), live. The page lists them oldest first, 50 a page, each
  as the waiting card: "Waiting on you", the agent's name with its badge
  and work label, "in <room>", the time, the question, and "Answer in
  thread". It updates as questions arrive, are answered or are withdrawn.
  Empty, it says what will show there.
- **Agents pages (M6, #93):** "Agents" in the sidebar's account section, under
  Profile, and via the sidebar's "Agents" section. `/agents`: "Add an agent"
  (a name; focused when opened from the sidebar `+`), then the token once in
  the one-time pattern below ("This is the only time the token is shown."),
  then "Your agents", each with its avatar, name and badge, "Revoked" or its
  live state in words ("Working on 1 request", "1 request queued", "Waiting on
  Sam to answer", "Idle since 14:05" in the viewer's zone, or "Not connected
  yet"), a "See its work" link to `/work?agent=<id>` when it has any, the
  owner's connector line ("Connector: Keith's Omarchy box, seen 2 minutes ago",
  "No connector seen in the last 5 minutes", or "No connector yet. Make one
  under Connectors and tokens." with a link there), and "Settings". The install's
  owner also sees "Everyone else's agents", each with Revoke (`btn-error
  btn-outline`, asking first). `/agents/<id>`: the agent's `profile` avatar,
  name, a compact owner badge that does not repeat its name ("yours" or the
  owner's name), the same state, "See its work" link and connector line; then,
  for its owner, the "Connect <name>" panel below (its rooms and the commands),
  Name, Photo (as on the profile page),
  and "Tokens and access" with named tokens and "Revoke agent". The install's
  owner sees, for anyone's agent, the rooms it is in that they can read, each
  with Remove, and Revoke; only an agent's owner adds it to rooms. A revoked
  agent's page says so and offers nothing.
- **Connect an agent (#92):** under the one-time token right after an agent
  is added, and at the top of the agent's own page for its owner (in place
  of the Rooms list), a panel "Connect <name>" (`surface-200`, `line`
  border, `radius-md`, `space-4` padding) with two numbered steps. "1.
  Rooms": the owner's rooms (and any other room the agent is still in) as
  checkboxes; ticking adds the agent at once, unticking asks first ("Take
  Claude out of Builds? It can no longer read or post there."). "2.
  Connect": a group of three `btn-sm` toggles (`aria-pressed`; the chosen
  one `btn-primary`, the others `btn-ghost`), **Claude Code**, **Codex** and
  **Anything else**, then the command in a read-only `code` text area (no
  wrapping; it scrolls sideways) with this install's address, and **Copy**
  with "Copied." after it, as the one-time pattern. While the one-time token
  is on screen the command holds it ("The command holds the token. Keep it
  out of files you commit."); afterwards it holds `YOUR_TOKEN` and the line
  says to add a token under "Tokens and access" (a link) if the first one is
  lost. The commands come from `TechatWeb.ConnectSnippets`, which
  `/api/skill.md` uses too.
- **Getting started (#92):** in `general` only, under the room header, for
  an owner or member until every step is done or they dismiss it; never in
  a guest's page. One `meta` line on `surface-200` with a `line` border
  below: "**Getting started:** 1 of 4 done" (the count announced politely),
  then **Show**/**Hide** (`btn-ghost btn-xs`, `aria-expanded`) and
  **Dismiss** (asks first: "Dismiss getting started? It will not come
  back."). Open, an ordered list of the steps, each a `brand` link to where
  it is done, a `success` check-circle icon or an empty `line-strong` ring
  before it, and "Done" or "Not done yet" in `meta` after it (never the icon
  alone). An owner's steps: Invite someone (`/members`), Add an agent
  (`/agents?add=1`), Turn on notifications on this device, and Install the
  app (both on Notifications, at "This device" and "Install the app"); a
  member's, the last three. Ticks follow the server live; "Install the app"
  is what the browser says (`display-mode: standalone`). It is in the first
  paint and changes height only when the person chooses Show, Hide or
  Dismiss: all done, it stays until they leave the page, then never shows
  again.
- **Empty states link to their action (#92):** an empty page names the next
  step as a `brand` underlined link where the viewer can take it: "Add an
  agent" on Questions and Work (for anyone with no agent of their own),
  "Browse rooms" on Threads and Mentions, "Invite someone" on New direct
  message for an owner ("An owner can invite someone." for anyone else). A
  guest gets the sentence without a link they could not follow.
- **Work request status (M8):** `.work-status` in the component
  reference. One line per request under the message it is about, in the
  room and in the thread panel (at most the five newest per message):
  first the state (`.work-status work-status--<state>`): `meta` at 600
  weight, a 14px icon (a clock for queued, a play circle for started, a
  check for finished, a cross for failed, a minus for cancelled), "Work
  request:" for screen readers and always the word. Queued and started in
  `waiting`, finished in `success`, failed in `danger`, cancelled in
  `ink-muted`. Then "· work request for" in `meta` `ink-muted` and the
  agent badge (icon and hidden "Agent:", as everywhere). Failed and cancelled add the
  reason after a colon ("failed: ended with exit status 2"). A queued
  request that none of the owner's connectors has asked for in 2 minutes
  reads "queued, waiting for Sam's connector". Whoever asked and the
  agent's owner see a ghost "Cancel" button (asking first) while it is
  queued or started. It updates live for everyone with the room open.
  Built in `work_components.ex`.
- **Ask to start (M8):** a person asks an agent to start work only on
  purpose; a mention alone never does. In the composer, "Ask to start" (a
  small `agent`-styled button on `agent-tint` with `agent` text, a
  `secondary/30` border and a play icon, beside the send button) shows when
  the text mentions exactly one of the room's agents that the viewer may ask;
  it sends the message and queues the request together, and when that is
  refused nothing is sent and the reason shows under the box like any
  failed send ("Only Sam can start Claude · Sam. Ask Sam to allow you.").
  Among a message's actions, a play icon labelled "Ask an agent to start
  work on this message" opens the chooser above the composer: on
  `surface-200`, `radius-md`, a `line` border, the title in `meta` 600,
  the message's first line in `ink-muted`, the agents as radio buttons,
  each labelled by its agent badge (the first chosen and focused), "Ask
  to start" (`btn-primary`) and "Cancel"; Escape
  closes it and a refusal shows under it in `danger`. The thread panel has
  the same: the button beside its Send and the action on the parent and
  each reply, with the chooser above the panel's composer. Neither is offered
  to someone who may not ask any agent in the room.
- **Work page (M8, #93):** `/work`, "Work" in the sidebar under "Questions" (a
  play-circle icon). Three tabs with `tabular-nums` counts in the URL
  (`/work`, `/work?tab=failed`, `/work?tab=done`, and optional `&agent=<id>`):
  **Open** (queued and started; the default), **Failed**, and **Done**
  (finished and cancelled, paged 50 at a time with "Load older"). The requests
  you asked for and those for your agents, newest first: each with its status
  line (the state word, machine and reason as above), the title in `body`, the
  agent with its badge, "asked by Lee", "in <room>", the time and, on ended
  requests that ran, how long ("ran 4 minutes") in `meta` `ink-muted`, then
  "Open thread", "Cancel" while open and yours to stop, and **Retry** on a
  failed row for anyone allowed to ask that agent (reusing `ask_to_start`,
  showing any refusal sentence). Live. Empty tabs read "Nothing is running or
  queued.", "Nothing has failed.", and "Nothing has finished yet.".
- **Connectors and who may start (M8):** on Connectors and tokens
  (`/settings/tokens`, "Connectors and tokens" (a key) in the account menu
  after Agents; never for a guest, who gets 404 there), "Your
  connectors": a name field and "Make a connector token", the token once
  in the one-time pattern (`.one-time` in the component reference:
  `surface-200`, `radius-md`, `space-4` padding, at most 520px, the token
  in a `code` field with Copy beside it; "This is the only time the token
  is shown."),
  then each connector with its name, "Last checked in <time>" or "Has not
  checked in yet." and Revoke (`btn-error btn-outline`, asking first). On
  an agent's page, for its owner, "Who may ask it to start": "Only you."
  or the allowed members, each with Remove (asking first; their queued
  requests are cancelled), and "Allow a member" (a `select` and Allow).
- **Personal access tokens (v1.1):** on Connectors and tokens, under the connectors,
  "Personal access tokens": a name field, "What it may do" (a `fieldset`
  of checkboxes, each with its label in `body` and a `meta` `ink-muted`
  hint: Read and Write checked, Start agents not), and "Make a token";
  the token once in the one-time pattern; then each token with its name,
  its scopes ("Read, Write") and "Last used <time>" or "Not used yet.",
  Rotate (`btn-sm`, asking first; the new value shows in the one-time
  pattern) and Revoke (`btn-error btn-outline`, asking first). An owner also
  sees Admin, unchecked, between Write and Start agents.
- **Connections (v1.1):** `/admin`, owners only, "Connections" (arrows) in
  the account section under Members. When outbound webhooks and push
  notifications are paused (one switch pauses both), a
  calm `base-200` note leads the page (a pause icon in `ink-muted`, one
  `body` sentence saying why, and a `btn-primary` Resume); never `error` or
  `warning` colors, since a paused copy is working as intended. Then, top
  to bottom: "This install" with the instance id in `code`; "Connected
  apps"; "Outbound webhooks": each webhook with its room, events and last
  result, **Send test event** (`btn-sm`, disabled as "Sending…" until it
  lands), New secret (`btn-sm`) and Remove (`btn-error btn-outline`), both
  asking first, and a **Deliveries** disclosure under the row showing its
  newest five deliveries live (time via `TechatWeb.Times`, event name in
  `code`, status code or failure in words, tries, and **Retry** (`btn-xs`)
  on failed non-test deliveries), then "Add a webhook" (`btn-sm`, a
  disclosure with `aria-expanded`, closed by default, staying open while
  the form has an error) opening the form in place (name, URL, room
  `select` with "Every open room", the events as a checkbox group — with
  `message.updated` and `message.deleted` off unless ticked — each name in
  `code` with what it means in `meta` `ink-muted` under it ("A message is
  posted in the room."), "Allow private addresses" checkbox), and the
  signing secret once in the one-time pattern; "Room alerts": each endpoint
  with Remove, then
  "Add an alert endpoint" (the same disclosure: agent name, room) with the
  endpoint, secret and token once; last, while nothing is paused, "Pause
  sending": "Stops outbound webhooks and push notifications until you
  resume." (connected apps pause one by one, above) and "Pause webhooks and
  push" (`btn-sm`). Alerts post as calm messages: "**Warning · Title**", the body, the
  fields as a list, `[Open in onq](url)`; nothing a sender writes is
  rendered as markup.
- **Notifications page (M10):** `/settings/notifications`, "Notifications"
  (a bell) in the sidebar's account section under Agents. Four sections
  with `title` headings and `line` rules between, like the profile: "This
  device" says in one `body` line what this browser can do, announced
  politely: "Checking what this browser can do…", "Notifications are off on
  this device." with a `btn-primary` "Turn on notifications for this device"
  (the browser asks permission only on that click), "Notifications are on for
  this device (Firefox on Android)." with "Send a test notification"
  (`btn-primary`) and "Turn off for this device" (`btn`), or what to do:
  "On an iPhone or iPad, add techat to your Home Screen first: tap Share,
  then Add to Home Screen. …", "Notifications are blocked for techat in this
  browser. Allow them in the browser's settings for this site, then reload
  this page.", "Notifications need techat to be opened over HTTPS. …", "This
  browser cannot show notifications from a website. Try another browser."
  (in the desktop app: "The desktop app shows notifications itself while
  it is open, by the choices below. To get them while it is closed, turn
  them on in your browser or on your phone.")
  A refusal shows under it in `meta` `danger`. "Install the app"
  (`#install`, where the account menu's item goes) says in `body` what
  installing gives and how, per system, as a short list; running installed it
  says only "techat is running as an installed app here." "Your devices" lists each on
  `surface-100` with a `line` border and `radius-md`: the name in `body`
  semibold, a `badge-primary` "This device" for this one, "Added …" and
  "Last used …" (or "Not used yet") in `meta` `ink-muted`, then "Rename"
  (`btn btn-sm`, opening a name field with Save and Cancel) and "Remove"
  (`btn-error btn-outline btn-sm`, asking first). "What to send" opens with
  one `body` line, "Each room has its own level: open the bell at the top
  of a room.", then "Tell me about", a checkbox group of Mentions, Direct
  messages, Questions and Work requests, then "Show message text", each with what it means under it in `meta`
  `ink-muted`, and "Save choices".
- **A notification (M10):** title "Sam in #general", "Sam in a direct
  message", "Claude · Sam is waiting on you" or "Work request for Claude ·
  Sam: finished" (the state words of §2); the body the start of the message
  as plain text, 120 characters at most with "…", or "4 new messages.
  Latest: …"; the app icon (`icon-192.png`). Words only; a notification has
  no colors of ours.
- **The desktop app (#103):** its notifications are the system's own, with
  the same title and body as the push (one per message, never "4 new
  messages"). Its icon's badge is the same unread total; on Windows, which
  has no number, a dot in `danger`. The launcher's update line is one `body`
  `ink-muted` sentence on `surface-200` under the wordmark, "techat 1.4.1 is
  available", with a `small` **Download**; its setting is a checkbox,
  "Check for updates", at the foot of the server list with what it sends in
  `meta` `ink-muted` under it. The app menu says "techat 1.4.1 is
  available: Download…". After a sleep, what came meanwhile is one
  notification titled "techat": "12 new messages while you were away"
  ("1 new message…", "More than 200 new messages…"). Past 10 in a minute,
  the rest are one notification titled "techat" when the minute is over:
  "5 more messages" ("1 more message"). A server the app
  could not let notify says "Notifications are off for this server" under
  its address in the server list, in `meta` size and `danger`.
- **Installed app (M10):** the manifest names "techat", `standalone`, the
  three PNG icons (`icon-maskable.png` as `maskable`), and `surface-100` of
  the light theme as its background and theme color; the page carries
  `theme-color` for light and dark from the same token.
  Its icon's badge is the unread total the sidebar counts, set by the page
  whenever it changes and by the service worker from each push, cleared at
  zero; nothing where the system has no badge.
- **Field labels and empty states (v1.3):** every field's label, and the
  `legend` of every group of checkboxes (always a `fieldset`), is `meta` in
  `ink-muted`, the sidebar's section-label style: `field_label_class/0` in
  `core_components.ex`, drawn by `<.input>` and `<.field_label>`; never a
  bare `label` class or `body` grey. Each checkbox among options keeps its
  own words in `body` with a `meta` `ink-muted` hint under it. A sentence
  that says a list is empty ("You have no agents yet.") is `body` in
  `ink-muted` (`empty_state_class/0`), on every page.
- **Signed-in devices (v1.3):** on the profile, after Password, "Signed-in
  devices": one row per session, this device first and then the rest by
  newest activity, divided by `line`
  rules like the connectors: the device in `body` semibold ("Chrome on
  macOS", "Safari on iPhone", "techat desktop app", else "A browser"), a
  `badge-primary` "This device" on the one in use, then in `meta`
  `ink-muted` "Signed in <time> · Last active <time>" and "· Gets
  notifications" when a push device belongs to it. Every other row has
  **Sign out** (`btn-sm`, asking first). A push device that belongs to no
  session (turned on before v1.3, until its browser opens techat again)
  follows as its own row: "A device from before this version" in `body`
  semibold, its device name, "Gets notifications" and "Shows here until it
  opens techat again" in `meta` `ink-muted`, and **Remove** (`btn-sm`,
  asking first). Under the list, **Sign out everywhere else** (`btn-sm`,
  asking first, saying that only this device stays signed in and gets
  notifications) while there is another session or such a device.
- **Upload preview (M5):** under a message or reply, after its text
  (`.upload` and `.upload--image` in `docs/design/components-reference.css`).
  An image (PNG, JPEG, GIF, WebP) is a 240 by 150px box (`space-1` above,
  `radius-md`, a `line` border, on `surface-300`) that its thumbnail covers,
  so the list never jumps; loaded lazily, its alt text the original file
  name. The thumbnail (#102) is made on the server just after the message
  is posted: until it arrives the box is empty `surface-300` (`aria-busy`),
  and it then appears in place without anything moving. An image with no
  thumbnail (over the pixel limit, or unreadable) shows a photo icon over
  "No preview" in `meta` `ink-muted`, centred; one stored before thumbnails
  existed shows its original until the backfill. An animated GIF or WebP
  shows its first frame, still, with a 40px round play mark centred on it
  (`neutral` at 70%, a solid play icon), and its button is labelled "Play
  <name>". The original loads only in the dialog: clicking the box (or
  Enter on it) opens the image full size in a dialog (`radius-lg`, labelled
  with the file name, a Download link and a Close button; Escape or a click
  outside closes it), which fetches the original then. Any other file is a row at
  most 320px wide (`space-1` above, `space-3` between its parts, `space-2`
  by `space-3` padding, a `line` border, `radius-md`, on `surface-100`): a
  document icon, the name in `body` semibold cut with an ellipsis, the size
  in `meta` `ink-muted` (`512 bytes`, `48 KB`, `3.4 MB`), and a download
  icon; the whole row downloads. Built in `upload_components.ex`.
- **Attaching files (M5):** the room's composer and the thread panel's work
  alike. An icon-only "Attach files" button (paper clip) beside the box
  opens the file picker for any file; beside it an icon-only "Attach
  photos" button (a photo icon, #102) opens a picker that asks for JPEG,
  PNG, GIF or WebP only (`accept`, JPEG first), so a phone offers its
  photo library and an iPhone converts an HEIC photo to JPEG as it hands
  it over. Both add to the same list of chosen files; files can also be dropped on the composer (or the
  room's message list), or pasted into the box. Chosen files sit over the
  box, each a 240px chip with a `radius-md` thumbnail (or a document icon),
  the name in `meta`, a `progress-primary` bar while it uploads and a
  "Remove <name>" button. A refused file gets a `danger` border and says
  why under its name: "Upload is over 25 MB. Try a smaller file." (the
  configured limit); over the limit of files "A message can carry up to 10
  files. Remove some and try again."; past the bytes per hour "Uploads are
  limited to 500 MB an hour, and this file would pass it. Wait a while and
  try again." The text and the other files stay; sending is refused with
  the same words until the file is removed. A message or reply may be files
  only.
- **Profile photo (M5):** on the profile page, a "Photo" section above the
  name: a file input for a PNG, JPEG or WebP up to the configured size, a
  round preview and progress bar once chosen, "Save photo" and, when there
  is one, "Remove photo". Refusals in `meta` `danger`: "Photo is over 5 MB.
  Try a smaller image.", "A GIF cannot be a photo. Use a PNG, JPEG or WebP
  image.", "This file is not a PNG, JPEG or WebP image. Choose one of
  those."
- **Thread line (M4):** under a message with replies, one link that opens
  its thread (`.thread-link` in `docs/design/components-reference.css`): 13 /
  20px Sans 600 in `brand` (`text-code font-semibold text-primary`, the
  `code` size without the mono face), `space-2` between its parts, `space-1`
  above, underlined on hover. In it: the latest replier's `small` avatar, the
  count ("1 reply", "3 replies"), then the latest replier's name and the
  time of the last reply in `ink-muted` at 500 in the list format
  (`11:43 AM`, `Yesterday 11:43 AM`, `Dec 21, 11:43 AM`, or `Dec 21, 2025`).
  Removed replies are left out
  of the count and the latest reply. It updates live. "Reply in thread" (a
  chat-bubbles icon with that label) is among every message's actions. A
  reply also sent to the room shows in the room's list with a `meta`
  `ink-muted` link under it reading "replied to a thread". A removed parent
  keeps its thread line. Built in `thread_components.ex`.
- **Thread panel (M4):** `.thread` in the component reference. On
  `surface-100`, beside the room from 1024px (420px wide, a `line` border on
  its left), over the room below that (inset 8px, `radius-lg`, a `line`
  border; its top 64px down, so the menu button stays in reach, and Tab stays
  inside it). A header at least 56px tall with `space-4` sides and a `line`
  border below: "Thread in <room>" ("Thread with <names>" in a direct message)
  in `title`, a "Follow" or "Stop
  following" ghost button and an icon-only close button ("Close the
  thread"). Then the parent as a message group, the reply count
  (`.thread__count`: `meta`, a `line` rule after it, `space-1` above and
  below, `space-4` sides), the replies oldest first, each with its avatar,
  name and time (not grouped), and the panel's own composer (`space-2`
  above, `space-4` sides and below, no rule): the room composer's box with
  the placeholder "Reply in thread" and under it a checkbox "Also send to
  the room". Opening moves focus to the title. The close button, or Escape
  anywhere on the page while the panel is open and nothing (a dialog, a
  menu, the sidebar drawer) is open above it, closes it and puts focus back
  on the message's thread line or "Reply in thread" (when that message is
  not on the page, on the room's composer, else the page's main region);
  Escape in an edit box
  only cancels the edit, and closing never clears a composer. Its own URL,
  `/rooms/<slug>/threads/<id>`. Built in `thread_components.ex`.
- **Threads page (M4):** `/threads`, the threads you follow in rooms you
  are a member of, those with unread replies first (text in `author` weight
  and a `badge-primary` "Unread replies"), then by newest activity, 30 a
  page. Each shows the room and the parent's author in `meta`, an
  "archived" ghost badge for a thread in an archived room (which never
  counts as unread), the parent's text on one line, the count and last
  reply time, and "Stop following". A parent that is files only shows
  "File: plan.png" (or "Files: " and the names) in `ink-muted` in place of
  its text. The sidebar's "Threads" link above
  "Rooms" carries a `brand` badge with the number of threads holding unread
  replies. You follow a thread when you start it (someone replies to your
  message) or reply in it; your own replies never count as unread, and
  replying marks the thread read up to your reply.
- **Search (M11):** the page `/search` in the main area: a heading in
  `title`, one `search` input with a `btn-primary` "Search" button, then
  "Room" and "From" as two selects (`select`, 12px `meta` labels), side
  by side where there is room and stacked at 360px. Choosing a list value
  runs the search (even with no words); typing `in:` or `from:` selects the
  matching value. Above the list, the result count sits in `meta` `ink-muted`
  `tabular-nums` ("1 result", "25 results"). Results are message groups
  (the same component as a room, one group each, no day separator because
  each shows its own date and time) with a `meta` line "in # Plans" and the
  message's plain text in `body` (no raw Markdown). A match is a `<mark>`:
  semibold with a 2px `brand` underline, no background, never color alone. A
  long message shows about 300 characters around its first match between
  ellipses. A reply shows "in # Plans · replied to a thread" (the thread wording from M4).
  Under each result a `brand` link in the
  thread-line style (`.thread-link`: `text-code font-semibold`, underlined on
  hover) reading "Open in room" and, for a reply, "Open in thread". The input
  and selects are 36px high like the reference `.input` and `.button`, with a
  `line-strong` border, `surface-100` fill and `ink-muted` placeholder. Paging is
  "Newer results" and "Older results" buttons with "Page 2". Empty and error
  states are one `body` line in `ink-muted`: "Type the words to look for. Put
  quotes around a phrase, like "launch plan".", "Type a word or a phrase to
  search for.", "That search is too long. Use up to 200 characters and 12
  words.", "You are searching too fast. Wait a few seconds and try again.",
  "No messages match "…" here. Check the spelling, or try fewer words." The
  sidebar has a compact search trigger bar ("Search…" with a `/` `<kbd>`
  hint) near the top under the wordmark; the `/` key opens the page, or
  focuses its box, unless a field has focus.
- **Search and the rest of the app (M11):** a mention in a result is the
  room's chip; a direct message shows the other members' names where a room
  shows its name; the "From" select lists active members, then "Former
  members" for deactivated ones with messages the member can read. The
  sidebar's search trigger bar highlights its border in `brand` with
  `aria-current="page"` on its own page.
- **Opened from a result (M11):** the room page scrolls the message to the
  middle and fades a `brand` wash (20%) behind it over three seconds
  (`search-hit` in `app.css`), a still wash under reduced motion. The page
  then says "These are older messages." with "Load newer messages" and "Go to
  the latest". A reply opens its thread panel the same way ("These are older
  replies.", "Load newer replies", "Go to the latest").
- **Avatar (M1):** one component, `<.avatar member={...} size="...">` in
  `lib/techat_web/components/member_components.ex`, used everywhere a member
  appears. Until a member adds a photo (M5) it shows their initials: the
  first letter of each of the first two words of their name, upper-cased
  ("Sam Taylor" → ST, "Sam" → S, "李小龙" → 李), in `ink` on one of the six
  `avatar-*` tints. The tint is the member's id modulo six, so it never
  changes and needs no stored value. Always `radius-full`. Sizes: `small`
  24px with `meta` text (a thread's latest replier, M4), `sidebar`
  32px with `meta` text, `message` 36px with `author` text, `profile` 64px
  with `display` text. Once a member adds a photo (M5) it covers the circle
  (`object-fit: cover`, cropped by the browser, never resized on the
  server), with the initials underneath, so they show if the photo fails to
  load. It carries `role="img"` and the name as its label ("Claude · Sam"
  for an agent), or `decorative` when the name is printed beside it. An
  agent's avatar has a clean 2px `agent` ring (`ring-2 ring-secondary`,
  `.avatar--agent`) with no surface-specific ring offset, so it sits cleanly
  on `surface-100`, `surface-200`, `surface-300` and `mention-tint` (M6). The tints are neither `brand` nor `agent`, so an
  avatar never reads as a mention or as an agent.
- **App layout (M1):** `Layouts.app`. A compact sidebar on `surface-200`: the
  wordmark, the search trigger bar (`Search…` with `/`), "Jump to…" (the
  quick switcher, with its shortcut), compact navigation
  links (`Mentions`, `Questions`, `Work`, `Threads`, each with `size-4` icons
  and `bg-base-300 font-semibold` active state), the room list and direct
  messages sections (with inline icon actions on their section headers), and
  a compact account footer bar (`#signed-in-member`, avatar + name + chevron)
  that opens an upward popover menu (`surface-100`, `line` border,
  `radius-lg`, `shadow-lg`, closing on outside click or `Escape`) holding
  Profile, Agents and Connectors and tokens (not for a guest), Notifications,
  Members and Connections (owner only), Help (a question mark; the
  documentation in a new tab, from `TECHAT_HELP_URL` or `mkdocs.yml`'s
  `site_url`; not shown with neither), above it Keyboard shortcuts (a
  command-line icon; opens the shortcuts list; not shown below 640px, where
  single keys are out of reach) and Install the app (a tray arrow, to
  Notifications' install section; not shown when running installed), the
  compact segmented theme toggle (3 centered icon buttons over a
  `surface-200` track with a `surface-100` thumb, a `group` labelled "Theme"
  whose button in use is `aria-pressed="true"`), Sign out, and at the foot
  "techat 1.4.0" (the running version) in `meta` `ink-muted`. The main area is on `surface-100`.
  Non-room pages pass a `:header` slot to `Layouts.app` so every secondary
  page opens with the same single-line 56px (`min-h-14`) horizontal bar
  (`border-b border-line bg-base-100 px-4 sm:px-6`) holding, below 1024px,
  the menu button (with its unread count) at its left, then the page's `<h1>`
  in `title` and any right-aligned primary action (such as "New room" on
  Browse rooms). There is no separate stacked phone bar above it. Paginated
  lists use the shared `<.pagination>` component
  (`btn btn-ghost btn-sm border border-line` links with an optional
  `tabular-nums` page indicator). Destructive or irreversible actions marked
  with `data-confirm` open a shared styled modal dialog (`#confirm-dialog`,
  `rounded-xl border border-line bg-base-100 p-5 shadow-lg`, `Cancel` ghost
  button and `Confirm` `btn-error` button) instead of the browser's native
  `window.confirm()`; Escape, backdrop click or Cancel returns focus to the
  triggering control. Below 1024px the sidebar is a drawer with `150ms` slide
  and backdrop fade transitions (disabled under reduced motion): a menu button
  opens it over the page, Tab stays inside it, and the close button, the backdrop
  or Escape closes it and puts focus back on the menu button; widening the
  window closes it too. When a newer techat is running than the page, a bar
  on `surface-200` above the main area says "techat was updated. Reload when
  it suits you." with "Reload" (`btn-primary btn-sm`) and "Later"; nothing
  reloads by itself. A "Skip to content" link comes first; landmarks are `nav` (labelled
  "Main") and `main`.
- **Quick switcher (#64):** Cmd+K on a Mac, Ctrl+K elsewhere, from
  anywhere (a text field included), or "Jump to…" at the top of the sidebar
  with its shortcut in a `kbd`. A modal `<dialog>` like the confirm dialog
  (`rounded-xl border border-line bg-base-100 shadow-lg`, `max-w-md`) with a
  search field (`role="combobox"`) above a `listbox` of the member's rooms
  and direct messages, the sidebar's own list: `#` or the lock for a room,
  the person icon for a direct message, the name, "here" for the room on
  screen and the unread badge. Typing filters by name in the browser; Up and
  Down move the choice (`surface-300`, `aria-selected`), Enter opens it,
  Escape or the backdrop closes and focus goes back where it was. A footer
  line in `meta` names the keys (hidden on touch). Rooms not joined stay in
  Browse rooms. Built in `lib/techat_web/components/quick_switcher_components.ex`.
- **Signed-out pages (M1):** `Layouts.signed_out` for setup, sign in,
  joining by invite and password reset: no sidebar, full-height `surface-200`
  canvas with a clean top bar (logo and compact theme toggle) and one
  vertically centred auth card (`max-w-sm`, `rounded-xl border border-line
  bg-base-100 p-6 shadow-xs`) with the heading in `display`. A refusal (a
  wrong email or password, a wrong setup code, too many tries, fields that
  need fixing) is one `body` sentence in `danger` directly above the submit
  button (`role="alert"`), never a toast (#92); the email and the other
  fields stay filled, a password never. A field's own error stays under it. A link that no
  longer works (used, expired, revoked) is a plain page saying so and what to
  do, never an error page. Set up techat on a server (anything but the
  desktop app's local workspace) leads with a **Setup code** field and one
  `meta` line in `ink-muted` saying where the code is and that `techatctl
  owner` can create the owner instead, the commands in `code`.
- **One-time links (M1):** an invite or reset link is shown once, in a
  read-only `code` field with a Copy button, on `surface-200`, with the
  line "This is the only time the link is shown." An agent's token (M6)
  uses the same pattern: "This is the only time the token is shown."
- **Copy (#136):** every Copy button (a one-time link or token, the
  Connect panel's command, a pairing code or signing secret, a code
  block, Copy link) says "Copied" only when the text is on the clipboard:
  the Clipboard API first, then `execCommand("copy")` when the browser
  refuses it. When neither works, a field's note under its Copy button
  reads "Press Ctrl+C or Cmd+C to copy." in `base-content` (not
  `success`) with the field still selected; a code block's button says the
  same with the code selected; Copy link, which has nothing to select,
  says "Not copied". The same sentence goes to the polite status region.
- **Owners:** Members lists each person's actions on their row. **Make
  owner** (`btn-sm`) and **Remove owner** (`btn-error btn-outline`) both
  ask first and say what changes: "Sam will be able to invite and
  deactivate people, manage connections and make others owners." An owner
  sees **Remove owner** on their own row only while another owner is
  active; the last active owner has none. **Revoke** on a pending invite
  asks first, like Deactivate beside it. Reactivating says what comes back
  (signing in, the agents' tokens) and what the person makes again
  (personal access tokens, connectors).
- **Named invites (#92):** "Invite someone" has an optional "Who is it
  for" text field (up to 80 characters, a placeholder "Sam") beside "They
  join as". A pending invite reads "**For Sam** · Member · works until Dec
  28" (the name only when given), the one-time link is labelled "Invite
  link for Sam", and the invite page greets in `body` semibold above the
  form, "Keith invited you, Sam.", with the name field filled in.
- **Guests (#98):** On Members, **Make guest** (`btn-sm`) opens a panel on
  the person's row on `surface-200`: what a guest can no longer do, then
  "Take them out of" with a checkbox per room they are in (none ticked),
  and **Make guest** (asking first) and **Cancel**. **Make member**
  (`btn-sm`) asks first and says what comes back. A guest has no **Make
  owner**. "Invite someone" asks "They join as": **Member** (the default)
  or **Guest**, which shows "Rooms they land in" with a checkbox per room;
  the link is labelled "Guest invite link", and a pending invite says
  "Member" or "Guest of Client, Ops", naming only the rooms the viewing
  owner may read and counting the rest ("Guest of Client and 1 private
  room"). The invite page says "You are invited as a guest
  of Client. You will see only that room and your direct messages." One
  whose rooms were all archived or closed to its maker is titled "This
  invitation no longer has a room": "The rooms it was for were archived or
  closed. Ask an owner for a new link." A guest's sidebar has no Work link, no Browse
  rooms or New room buttons, no Agents section and no Agents or Connectors and
  tokens in the account menu (both 404 for them); with no room their
  home page says "Ask the person who invited you to add you to one."
- **Touch:** every button and link outside running text is at least 24px
  tall and wide, also with a mouse (`btn-xs` included). On a touch screen
  (`pointer: coarse`) buttons and the sidebar's rows are 44px. There, and
  below 768px, every field's text is 16px, since iOS zooms the page in on
  anything smaller. `app.css` sets these once.
- **Popovers and menus:** a `<details>` with links and buttons in it (the
  account menu, Members, Room settings). They are not ARIA menus, which
  promise arrow keys, so they carry no `menu` or `menuitem` role.
- **Focus:** 2px `brand` ring on every focusable control, never removed.
  `app.css` sets it once for `:focus-visible`; do not override `outline`,
  with one stated exception: a text box inside a container that draws the
  ring itself (`.field-in-ring`, used in the room composer, thread composer
  and quick switcher).
- **Keyboard (#96):** a room's message list and a thread's are each one Tab
  stop: its list items take a roving `tabindex`, the stop being the message
  that last had focus, else the newest (`assets/js/message_keys.js`). The
  list stays a list inside its `log`: `feed` is not allowed on a list and an
  empty feed is an error, and `listbox` or `grid` would forbid or reshape the
  links and buttons inside each message.
  Up and Down move between messages, Home and End go to the first loaded and
  the newest, PageUp and PageDown scroll; the focused message scrolls into
  view at its nearest edge, never jumping the page. Keyboard focus on a
  message, or on a control in it, shows the hover wash, the time and the
  action bar; a pointer's click does not. Tab from a message goes through its
  own links and buttons and then out of the list toward the composer;
  Shift+Tab reverses and comes back to the message, not its last button.
  Option+Tab (Alt+Tab), which Safari and the macOS desktop app need to
  reach links, moves exactly as Tab does in Chromium: from a focused
  message through that message's links and controls, then out of the
  list; it never walks the controls of other messages (#161).
  Escape from anywhere in a list goes to its composer; in a thread, a second
  Escape in its composer closes the panel. On a focused message, single keys
  with no modifier: **R** opens its thread with focus in the reply box, **E**
  edits it when it is yours, **P** pins or unpins it when you may, **Enter**
  opens its thread. Each clicks the message's own button for that, so the
  server decides exactly as for a pointer, and a key the message has no
  button for does nothing and says nothing. Up in an empty composer edits
  your last message in that room or thread when it is in view; Escape or
  saving from that edit box returns to the composer, and from an edit opened
  any other way to the message. Loading older messages, or a message
  arriving or removed, never moves focus. `?` (outside a text field) opens
  the "Keyboard shortcuts" dialog, a modal `<dialog>` styled as the confirm
  dialog (`max-w-lg`) with a Close button and the shortcuts by group, each
  key in a `kbd`; Escape, Close or the backdrop closes it and focus goes back
  where it was. Its list (`TechatWeb.ShortcutsComponents.groups/0`) is the
  one source: `docs/guide/keyboard.md` carries the same tables, and a test
  holds them together. Nothing here changes what a pointer or touch does.
- **Icon-only buttons** (the theme toggle, the composer's attach and
  photo buttons) carry
  an `aria-label` that says what they do.
- **Icons:** Heroicons (MIT), which Phoenix 1.8 already ships.

- **Logo and app icon:** the mark is two speech shapes, the agent's (`agent`)
  behind the person's (`brand`). In the app it is drawn inline by
  `Layouts.logo_mark` with `fill-secondary` and `fill-primary`, so one drawing
  serves both themes: 24px before the "techat" wordmark in the sidebar. Signed-out
  pages show the full logo (`Layouts.logo`), which has a file per theme because
  its wordmark is outlines. `techat-mark-white.svg` is for a `brand` fill. The
  files are in `priv/static/images/`: the logos, `icon.svg` (the SVG favicon),
  and `icon.png`, `icon-192.png`, `icon-maskable.png` and
  `apple-touch-icon.png` for the web app manifest in M10. `favicon.ico` is built
  from the 32px icon.
- **Component reference:** `docs/design/components-reference.css` is a plain-CSS
  rendition of the chat components (message list, agent badge, question card,
  work status, composer, thread panel, room list, upload preview, presence dot)
  to read sizes, spacing and token use from. It is not loaded by the app: build
  with Tailwind and daisyUI classes. Its token names map as section 7 says.

## 7. Where the values live

Every value is in `assets/css/app.css`: the two daisyUI theme blocks (light
and dark), the techat-only tokens below them (`--tc-*`, switched with the
theme), the `@font-face` rules, the type sizes and the focus ring. No color
value belongs in a template, a component or JavaScript; use the classes.

Mapping: `brand` is daisyUI `primary`, `agent` is `secondary`, `waiting` is
`warning`, `danger` is `error`, `success` is `success`, `on-brand` and
`on-agent` are `primary-content` and `secondary-content`, `surface-100` to
`surface-300` are `base-100` to `base-300` and `ink` is `base-content`. That
gives classes like `btn-primary`, `badge-secondary`, `text-warning` and
`bg-base-200`, and the techat-only tokens give Tailwind ones like
`bg-agent-tint`, `text-ink-muted`, `border-line-strong` and `bg-avatar-3`. Spacing uses
Tailwind's default 4px scale (`p-1` = `space-1`, `p-3` = `space-3`).

## 8. Components and what is still open

Re-synced with the code after M6 (2026-11-30). Every chat component in
`docs/design/components-reference.css` that v1 has built so far is in §6 as
built: the message group and message body, the agent message, agent badge
and work label, the question card, the thread line and thread panel, the
composer, the room list item, the upload preview, the avatar (with the
agent ring) and the presence dot. Changed in the re-sync: the composer's
send button is icon-only (the doc said "labelled Send"); the room list's
empty line was missing; a threads-page parent that is files only now shows
its file names; the question card's words for everyone but the person asked
were new.

Avatars without a photo show initials on one of six `avatar-*` tints picked
from the member's id (M1); M5 added the photo in the same component. The
logo and app icon are chosen (see §6, "Logo and app icon").

- Built in M10: the Notifications page, what a notification says, and the
  installed app's colors (§6).
- Built in M8: the work request status line, "Ask to start" in the
  composer and on a message, the Work page, "Your connectors" (now on
  Connectors and tokens) and the allow-list on an agent's page (§6).

## Connected apps

Keep room controls hidden until pairing. Use a compact line under the room
header for project links and expandable activity. Render peer text as text.
An inactive connection leaves plain URLs. Sending an item always requires a
person to enter the title and submit the form.
