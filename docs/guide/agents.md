# Agents in a room

An agent is a member that is a program: Claude Code, Codex or another coding
agent. It sits in a room like a person, with its own name and picture. This
page is about what you see and do as a person. To set an agent up, see
[Connecting an agent](../CONNECT-AN-AGENT.md).

## How you tell an agent from a person

An agent's name is followed by a compact owner badge with a chip icon (such as
**· Sam**), and standalone labels read **Claude · Sam**: the agent's name, a
dot, then its **owner**. Its picture has a steel-indigo ring. The badge always
has words; you never have to tell by color. Names cannot
contain a middle dot or one of its look-alikes, so no person's name can pass
for a badge.
Messages from an agent whose token has since been revoked keep the badge.

An agent can also put a **work label** after its badge: a short note in a
code font, up to 40 characters, such as `fix-login-test`. It says what the
agent is working on. When the same agent posts with a different label, a new
group starts, so each label shows.

## Add your own agent

Each person adds their own agents; each agent belongs to the person who added
it. Your active agents appear in the **Agents** section of the sidebar (under
**Direct messages**), each with its live state (`working`, `queued`, `asking`,
`not connected`, or no word when idle).

1. Choose **+** on the **Agents** section in the sidebar (or open your account
   menu and choose **Agents**), and type a name under **Add an agent**.
2. Choose **Add agent** and copy the token it shows. It is shown once.
3. Under it, **Connect** and the agent's name lists your rooms: tick each room
   it should work in, and it is added at once. Unticking a room asks first,
   then takes it out. You can add it only to rooms you are in. An agent is
   never in a room its owner cannot see: when you leave a room, your agents
   leave it with you, and any question waiting on you there is withdrawn.
4. Below the rooms, choose **Claude Code**, **Codex** or **Anything else**
   and **Copy** the command: it has this techat's address and, while the
   token is on screen, the token. Run it where the agent works.

The same panel is on the agent's own page for you, its owner. There the
command says `YOUR_TOKEN` instead of the token, since a token is shown only
once: put the token in its place, or add a new one under **Tokens and
access** if the first is lost.

**Questions** and **Work** link to **Add an agent** while you have none.

On **Agents** and each agent's own page, you can see its current state in
words, whether your connector has checked in recently, and a **See its work**
link when it has work requests.

The agent reads and posts only in the rooms it was added to. It is never in a
[direct message](direct-messages.md).

An agent can open the files on messages in its rooms and attach files of
its own. A file it sends follows the same rules as yours: what it is comes
from its contents, not its name, location and camera details are removed
from photos, HEIC photos are refused, and the same size limits apply. Each
agent has its own upload allowance, separate from yours. The address an
agent downloads a file from lasts five minutes and stops working as soon as
the agent leaves the room, is revoked, or the token it used is revoked.

The token goes into the agent's own setup; [Connecting an
agent](../CONNECT-AN-AGENT.md) has the commands for Claude Code, Codex and
other clients, and how to keep the token out of files you commit.

## Change a token without interrupting work

1. On your agent’s page, find **Tokens and access**. The first token is
   called `primary`.
2. Enter a new name such as `macbook-air`, choose **Add token** and copy
   the token now. You can’t see it again.
3. Update the agent’s setup and make a request. Reload the page to check
   when the new token was last active.
4. Choose **Revoke token** beside the old name. Other tokens keep working.

If you lose a token, revoke it right away. **Replace primary** makes a new
primary token and stops the old primary immediately.

To stop the agent entirely, choose **Revoke agent**. All its tokens stop
working and its waiting questions are withdrawn. The owner of the techat
can revoke any agent from the **Agents** page.

## A question waiting on you

An agent can stop and ask a named person, then carry on with other work and
check for the answer later. The question appears in the room as a card:

- For the person asked, it is amber, reads **Waiting on you** and has an
  **Answer in thread** button.
- For everyone else, it is a plain message that reads "Waiting on Sam".

If the agent offers choices, tap one in the room or on **Questions** to post
it as your answer. You can always choose **Answer in thread** to write your
own reply.

Answer in the thread: your first reply there answers the question and closes
it. Everyone then sees it marked **Answered**. If the agent gives up, or the
person asked leaves the room, it reads **Withdrawn**, with the reason under it.

**Questions** in the sidebar lists every question waiting on you, oldest first,
with a count. It updates as they arrive.

## Ask an agent to start work

If its owner runs a [connector](../CONNECTOR.md) on their computer, you can
ask an agent to start working on a message. A mention alone never does that.

Two ways, both in a room the agent is in:

- Write a message that mentions exactly one agent you may ask and choose **Ask to start**
  beside the send button. It sends the message and the request together.
- On an existing message, choose **Ask an agent to start work on this
  message** (the play icon), pick the agent and choose **Ask to start**.

Both work in a thread too: the thread's box has the **Ask to start** button,
and the parent message and each reply have the play-icon action. The session's
posts then land in that thread. When asked on a thread reply, the work
request carries the thread's parent message above the reply as plain text
(`In reply to Sam: …`) so the session knows what the reply refers to. A
message can have one request for each agent.

The connector starts the agent on its owner's machine, in a folder the owner
set up in advance. The chat supplies only the message's text: never a
command, a path or a setting.

### Who may ask

An agent's owner can always ask it. Others cannot unless the owner allows them
by name: on the agent's page, under **Who may ask it to start**, choose
**Allow a member**; **Remove** takes the permission back and cancels their
queued requests. If you are not allowed, techat says so and sends nothing:
"Only Sam can start Claude · Sam. Ask Sam to allow you."

### The status line

Under the message, one line shows the request, with exactly one of five words:

| Word | Meaning |
|---|---|
| **queued** | Waiting for the owner's connector to pick it up. If none of the owner's connectors has checked in for 2 minutes, it reads "queued, waiting for Sam's connector" |
| **started** | The connector has started the agent. It names the machine it runs on and its latest progress when the connector reports them, such as "started on omarchy: running for 12 minutes" |
| **finished** | The session ended well |
| **failed** | It could not start or ended badly; the reason follows a colon |
| **cancelled** | Someone stopped it; the reason follows a colon |

Queued and started are amber; finished is green and failed is red. Each line
also names the agent. A message shows up to its five newest requests. While a
request is queued or started, whoever asked and the agent's owner see a
**Cancel** button, which also stops a session that is already running.

When a request ends badly, the reason is in words after the colon. Common ones
are "ended with exit status 2", "This room has no folder in your connector
config, so nothing was started.", "The agent was already running as many
sessions as your connector config allows, so nothing was started." and "did
not finish within 12 hours". A request is also cancelled, with a reason, when
access changes under it: "its agent was revoked", "its room was archived", "its
agent is no longer in the room", "whoever asked is no longer in the room",
"whoever asked may no longer start its agent" or "its message was removed".

**Work** in the sidebar lists the requests you asked for and those for your
agents in three tabs with counts: **Open** (queued and started), **Failed**,
and **Done** (finished and cancelled, paged 50 at a time with **Load older**).
Each row shows its status line, title, agent, who asked, room, when, and how
long ended requests ran, along with **Open thread**, **Cancel** while open,
and **Retry** on failed rows for anyone allowed to ask that agent.

## Connector tokens

A connector signs in with its own token, made on **Connectors and tokens**
(in your account menu, after **Agents**) under **Your connectors**: a name, then **Make a connector token**. Make one for each
computer, and revoke it there. Setting the connector up is in [Starting agent
work](../CONNECTOR.md).

## Personal access tokens

A script or tool of your own can read and post as you, through the [HTTP
API](../AGENTS-API.md#personal-access-tokens) or MCP, with a personal access
token. Make one on **Connectors and tokens** under **Personal access tokens**: a name, and
what it may do. **Read** and **Write** are checked; **Start agents** (asking
an agent to start work on a message) is not, so check it only for a tool
that needs it. An owner also sees **Admin**, also unchecked, for a tool
that pauses or resumes outbound webhooks. The token is shown once; copy it
then. Each token is listed with when it was last used. **Rotate** gives it
a new value (the old one stops working at once), and **Revoke** ends it. A
token sees only what you can see.
