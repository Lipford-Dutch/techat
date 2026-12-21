# Review 2026-12-21: the build plan

A whole-application review of `main` at `49f38b4` found 46 bugs and a list of
UI/UX problems, half-built features and enhancements. This is the plan that
builds all of it. The findings, with how each was checked, are in the report
kept outside this repository (the maintainers' worklog,
`reports/techat-full-review-2026-12-21.md`); each issue below carries what a
contributor needs.

## Decisions (Keith, 2026-12-21)

1. Dates and times read the way people say them: "Today", "Yesterday",
   "Mon Dec 21", and the browser's 12 or 24-hour clock (#91).
2. Agents are in the sidebar (#93).
3. A room level that pushes every message is added (#94).
4. More than one owner is allowed (#85). A guest role is added: a guest sees
   only the rooms they are added to, and has no agents, tokens or room
   browsing (#98).
5. The desktop app's local workspace is fixed, not removed (#89).
6. HEIC photos are refused for now (#88); conversion comes with the images
   library (#102).
7. First-run `/setup` asks for a setup code when it is reached from another
   machine (#88).
8. Reactions, pins and files for agents over the API and MCP come after the
   fixes (#99, #100).

## Releases

One issue is one branch, one pull request and one worker thread in its own
worktree, as in `docs/PLAN.md` §7.

### v1.2.0: review fixes

| Issue | What | Depends on |
|---|---|---|
| #83 | What the browser shows: reaction icons, photo orientation, composer focus ring | – |
| #84 | Unread and composer correctness | #83 (rebase) |
| #85 | Owner recovery and more than one owner | – |
| #86 | Cairn link: bad events, people's place, pairing | #84 |
| #87 | Work requests, questions, room alerts, webhooks | – |
| #88 | Push, sessions, upload privacy, the setup code | #83 |
| #89 | Desktop hardening | – |
| #90 | Search results and filters; mentions inside links | – |

### v1.3.0: first hour and agents in view

| Issue | What | Depends on |
|---|---|---|
| #91 | Dates and times people read | v1.2.0 |
| #92 | First hour: getting-started card, connect-an-agent panel | #85 |
| #93 | Agents in the sidebar; a Work page you can scan | #87 |
| #94 | "Every message" level, app badge, signed-in devices | #88 |
| #95 | Rooms and direct messages: pins, topics, adding from the room | #84 |
| #96 | Keyboard: move between messages, shortcuts | #84, #95 |
| #97 | Mentions page live; Profile, Connections and labels | #86, #87 |
| #98 | Guest role | #85 |

### v1.4.0: agents as full members

| Issue | What | Depends on |
|---|---|---|
| #99 | Agent parity over MCP and REST | #87 |
| #100 | Files for agents | #99 |
| #101 | Webhook events, test event, delivery log, retention | #87 |
| #102 | Images: thumbnails, HEIC conversion, orientation by one library | #88 |
| #103 | Desktop: native notifications, update check | #89 |

## How a pull request lands

1. The worker proves each bug with a test that fails, fixes it, and runs
   `scripts/accept.sh`, `scripts/browser-check.sh` and the strict docs build.
2. The maintainer reads the whole diff and reruns the gates.
3. A change to who may do what (roles, sessions, tokens, setup, the desktop
   app's network surface) gets an adversarial pass by a reviewer that did not
   write it.
4. Squash merge on green CI. The changelog is written on `main` after each
   merge, from the pull request's `## Changelog` section.
5. Before a tag: a skeptic review of `main`, the macOS CI run started by
   hand, and the live install updated from a fresh backup.

## What the review taught the gates

Reaction icons were invisible from the day they shipped: every test asserted
attributes, none asserted what is drawn. From #83 on, `browser_check.py`
checks that an icon has a mask image, that a focused field shows one ring and
that a title has width. A new visible element gets a check of that kind.
