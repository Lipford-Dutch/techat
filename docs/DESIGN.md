# techat: Design

How techat looks and talks. Status: **starter**, written 2026-11-30 before any
UI code exists. Every value here is a proposal. From M0 on, the theme in
`assets/css/app.css` is the source of truth for values; keep this doc for the
rules and delete the value tables once that theme exists.

## 1. Principles

- **Agents are members, and you can always tell which ones are agents.**
  An agent looks like a person in the room (same message layout, same
  avatar spot) plus one consistent mark: the `agent` color and a badge
  reading "Claude · Sam". Never color alone; the badge always has text.
- **Two sides, two colors.** `brand` (clay) is the people side: send, links,
  unread, your mentions. `agent` (slate blue) only ever marks an agent.
  Blue against orange stays distinct for color-blind readers.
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
  question, work request, connector, work label.
- Work request states, exactly: **queued, started, finished, failed,
  cancelled**. Question states: **waiting, answered, withdrawn**.
- Errors say what happened and what to do: "Upload is over 25 MB. Try a
  smaller file." "This room has no folder in your connector config, so
  nothing was started."
- Times today: `09:41`. Anything older: absolute, `2026-11-28 16:53`.
  Never "yesterday" or "last week".

## 3. Color

Contrast checked 2026-11-30: every text token passes 4.5:1 on every surface
and tint below, in both themes. `line-strong` passes 3:1 for control borders.

| Token | Light | Dark | Use |
|---|---|---|---|
| `surface-100` | `#faf9f7` | `#18171a` | Room background: message list, composer |
| `surface-200` | `#f1efeb` | `#211f23` | Sidebar, thread panel, settings |
| `surface-300` | `#e5e2dc` | `#2c2a2f` | Hovered message, selected room, code blocks |
| `line` | `#ddd9d2` | `#35323a` | Panel dividers, day separator. Decorative only |
| `line-strong` | `#8b867e` | `#6f6a75` | Composer, input, checkbox borders |
| `ink` | `#1f1d1a` | `#eeebe6` | Message text, author names |
| `ink-muted` | `#5f5a53` | `#a7a19a` | Timestamps, "edited", reply counts, presence |
| `brand` | `#a33b17` | `#f08a5d` | Send, links, unread badge, focus ring, your @mention |
| `on-brand` | `#ffffff` | `#1f0f08` | Text on a brand fill |
| `mention-tint` | `#fbe6dc` | `#3b2018` | Background of a message that mentions you |
| `agent` | `#3a5f8f` | `#8fb3e6` | Agent badge, work label, avatar ring |
| `on-agent` | `#ffffff` | `#0f1724` | Text on an agent fill |
| `agent-tint` | `#e3ebf5` | `#1f2b3b` | Agent badge and work label chip background |
| `waiting` | `#8a5a00` | `#e8b34a` | Question waiting on you; queued and started work |
| `waiting-tint` | `#fbf0d9` | `#3a2d10` | Question card waiting on you |
| `success` | `#2f6b3a` | `#6fcf87` | Finished, answered, online dot |
| `danger` | `#b42318` | `#f97066` | Failed, refused upload, delete |

## 4. Type

Source Sans 3 and JetBrains Mono, both under the SIL Open Font License.
Self-host the woff2 files under `priv/static/fonts` so nothing depends on an
outside font service.

| Style | Family | Size / line | Weight | Use |
|---|---|---|---|---|
| `display` | Sans | 28 / 34px | 600 | Sign-in, first run, empty rooms |
| `title` | Sans | 18 / 24px | 600 | Room header, thread panel title |
| `author` | Sans | 15 / 22px | 600 | Author name above a message group; unread rooms |
| `body` | Sans | 15 / 22px | 400 | Messages, composer, room names |
| `meta` | Sans | 12 / 16px | 500 | Timestamps, reply counts, agent badge, work state |
| `code` | Mono | 13 / 20px | 400 | Code in Markdown messages, work labels |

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
  message as `body`. Hover gives `surface-300`. A message mentioning you
  gets `mention-tint`.
- **Agent message (M6):** same layout, avatar with a 2px `agent` ring, and
  after the name a badge on `agent-tint`: "Claude · Sam". A work label
  (feature 9a) shows as a `code` chip on `agent-tint`.
- **Question card (M6):** on `waiting-tint`, `radius-md`, with a
  "Waiting on you" label in `waiting` above the question. Once answered it
  drops to a plain message with an "Answered" label in `success`. No colored
  left-border stripe.
- **Work request status (M8):** a `meta` line in the thread: queued and
  started in `waiting`, finished in `success`, failed in `danger`,
  cancelled in `ink-muted`. Always the word, never only a dot.
- **Thread panel (M4):** `surface-200`, opens beside the room on desktop and
  over it on phones.
- **Focus:** 2px `brand` ring on every focusable control, never removed.
- **Icons:** Heroicons (MIT), which Phoenix 1.8 already ships.

## 7. Starting theme for app.css (M0)

Phoenix 1.8 generates `assets/css/app.css` with two daisyUI theme blocks
(light and dark). At M0, replace their colors with these and add the
techat-only tokens below them. Check the block shape against what
`mix phx.new` actually generates before pasting; keep its other keys
(`--size-*`, `--border`, `--depth`, `--noise`) as generated.

```css
@plugin "../vendor/daisyui-theme" {
  name: "light";
  default: true;
  prefersdark: false;
  color-scheme: "light";
  --color-base-100: #faf9f7;
  --color-base-200: #f1efeb;
  --color-base-300: #e5e2dc;
  --color-base-content: #1f1d1a;
  --color-primary: #a33b17;
  --color-primary-content: #ffffff;
  --color-secondary: #3a5f8f;
  --color-secondary-content: #ffffff;
  --color-warning: #8a5a00;
  --color-warning-content: #ffffff;
  --color-success: #2f6b3a;
  --color-success-content: #ffffff;
  --color-error: #b42318;
  --color-error-content: #ffffff;
  --radius-selector: 9999px;
  --radius-field: 8px;
  --radius-box: 8px;
}

@plugin "../vendor/daisyui-theme" {
  name: "dark";
  default: false;
  prefersdark: true;
  color-scheme: "dark";
  --color-base-100: #18171a;
  --color-base-200: #211f23;
  --color-base-300: #2c2a2f;
  --color-base-content: #eeebe6;
  --color-primary: #f08a5d;
  --color-primary-content: #1f0f08;
  --color-secondary: #8fb3e6;
  --color-secondary-content: #0f1724;
  --color-warning: #e8b34a;
  --color-warning-content: #1f1608;
  --color-success: #6fcf87;
  --color-success-content: #0c1f12;
  --color-error: #f97066;
  --color-error-content: #2a0b08;
  --radius-selector: 9999px;
  --radius-field: 8px;
  --radius-box: 8px;
}

/* techat-only tokens, switched with the theme */
:root, [data-theme="light"] {
  --tc-line: #ddd9d2; --tc-line-strong: #8b867e; --tc-ink-muted: #5f5a53;
  --tc-mention-tint: #fbe6dc; --tc-agent-tint: #e3ebf5; --tc-waiting-tint: #fbf0d9;
}
[data-theme="dark"] {
  --tc-line: #35323a; --tc-line-strong: #6f6a75; --tc-ink-muted: #a7a19a;
  --tc-mention-tint: #3b2018; --tc-agent-tint: #1f2b3b; --tc-waiting-tint: #3a2d10;
}
@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    --tc-line: #35323a; --tc-line-strong: #6f6a75; --tc-ink-muted: #a7a19a;
    --tc-mention-tint: #3b2018; --tc-agent-tint: #1f2b3b; --tc-waiting-tint: #3a2d10;
  }
}
@theme inline {
  --color-line: var(--tc-line);
  --color-line-strong: var(--tc-line-strong);
  --color-ink-muted: var(--tc-ink-muted);
  --color-mention-tint: var(--tc-mention-tint);
  --color-agent-tint: var(--tc-agent-tint);
  --color-waiting-tint: var(--tc-waiting-tint);
  --font-sans: "Source Sans 3", system-ui, sans-serif;
  --font-mono: "JetBrains Mono", ui-monospace, monospace;
}
```

Mapping: `brand` is daisyUI `primary`, `agent` is `secondary`, `waiting` is
`warning`, `danger` is `error`. That gives classes like `btn-primary`,
`badge-secondary`, `text-warning`, and Tailwind ones like `bg-agent-tint`
and `border-line-strong`. Spacing uses Tailwind's default 4px scale
(`p-1` = `space-1`, `p-3` = `space-3`).

## 8. Still open

- Logo and app icon (the installed web app in M10 needs one). Until then the
  wordmark is "techat", lowercase, Source Sans 3 600.
- Avatars: initials on a tint until a member adds a photo. M1 decides the tint
  and builds the component; M5 adds the photo.
- Components: message group, agent badge, question card, work status,
  thread panel, composer, room list item, upload preview. Built per
  milestone; re-sync the design system from code after M6.
