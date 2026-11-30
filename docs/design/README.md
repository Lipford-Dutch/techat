# Design reference

Reference material for `docs/DESIGN.md`. Nothing here is loaded by the app.

- `components-reference.css` — a plain-CSS rendition of the chat components
  (message list, agent badge, work label, work status, question card, composer,
  thread panel, room list, upload preview, avatar and presence dot) over the
  token names in `docs/DESIGN.md`. Read sizes, spacing and token use from it,
  then build with Tailwind and daisyUI classes.
- `techat-logo-sheet.png` — the logo, mark and app icon on light, dark and
  brand backgrounds.

Token names in the reference map to classes like this: `surface-100..300` is
`bg-base-100..300`, `ink` is `text-base-content`, `ink-muted` is
`text-ink-muted`, `brand` is `primary`, `agent` is `secondary`, `agent-tint` is
`bg-agent-tint`, `waiting` is `warning`, `waiting-tint` is `bg-waiting-tint`,
`mention-tint` is `bg-mention-tint`, `danger` is `error`.

The logo and icon files the app serves are in `priv/static/images/`.
