# Deploying techat

This guide takes techat from nothing to a chat your team reaches at its own
HTTPS address, on one machine you control: a Linux server, or a Mac. Every
step is a command in a terminal, so you can do all of it over `ssh` with no
one at the machine's screen.

The guide uses `chat.example.com` as the public address. Put your own name
wherever you see it.

1. [Run it with Docker](#1-run-it-with-docker)
2. [Reach it through a Cloudflare Tunnel](#2-reach-it-through-a-cloudflare-tunnel)
3. [Or reach it through a reverse proxy](#3-or-reach-it-through-a-reverse-proxy)
4. [Update, and roll back](#4-update-and-roll-back)
5. [Back up on a schedule, and practise a restore](#5-back-up-on-a-schedule-and-practise-a-restore)
6. [First test with your team](#6-first-test-with-your-team)

Every setting is listed in [Configuration](CONFIG.md).

## What you get

- One container running techat, with everything it stores in one Docker
  volume (the database, uploaded files, its generated key and its push
  keys).
- techat listening on the machine's own loopback address only
  (`127.0.0.1:4000`). Nothing outside the machine can reach that port; your
  team comes in through a Cloudflare Tunnel (section 2) or a reverse proxy
  (section 3), which ends HTTPS.
- `techatctl`, inside the container, for the owner's account, people,
  agents, backups and restores.

The machine needs no inbound port open to the internet. It does need to
make outbound HTTPS connections (port 443): to Cloudflare for the tunnel,
and to the browsers' push services (Google, Apple, Mozilla) to deliver
notifications. Notifications also need techat on its HTTPS address:
browsers allow them, and the installed app, only on `https` pages (or
`localhost`).

## 1. Run it with Docker

### Install Docker

**Linux.** Install Docker Engine and the Compose plugin from your
distribution or from Docker's own packages, then let your user run it and
make it start at boot:

```bash
sudo usermod -aG docker "$USER"     # then log out and back in
sudo systemctl enable --now docker
docker compose version              # needs Compose v2
```

**Mac.** Docker on a Mac runs inside a small Linux virtual machine. Over
`ssh`, with no one signed in at the screen, use Colima, which needs no
desktop session (Docker Desktop also works, but it starts only when someone
signs in at the screen):

```bash
brew install colima docker docker-compose
mkdir -p ~/.docker/cli-plugins
ln -sfn "$(brew --prefix)/opt/docker-compose/bin/docker-compose" ~/.docker/cli-plugins/docker-compose
colima start --cpu 2 --memory 2 --disk 20
brew services start colima          # start it again after a reboot
docker compose version
```

On Apple silicon the image runs natively (it is built for `linux/arm64` as
well as `linux/amd64`).

### Get techat

The first command asks GitHub which release is the latest. Git fetches
that release. The “detached HEAD” message is expected. The warning that
`refs/tags/<tag>` “is not a commit!” is harmless. On Windows, use
Git Bash. Without Git, download **Source code (zip)** from the
[latest release](https://github.com/Lipford-Dutch/techat/releases/latest)
and unpack it. Rename the folder `techat` if you used a zip.
For a zip, open that folder in your terminal and skip to [Start it](#start-it).

```bash
release=$(curl -fsSL -o /dev/null -w '%{url_effective}' https://github.com/Lipford-Dutch/techat/releases/latest | sed -n 's|^.*/releases/tag/\(v[0-9][0-9.]*\)$|\1|p') && printf '%s\n' "$release"
git clone --branch "${release:?No release found}" https://github.com/Lipford-Dutch/techat.git
cd techat
```

### Start it

The first build takes a few minutes.

```bash
docker compose up -d --build
docker compose ps                   # wait for "healthy", about 30 seconds
curl http://127.0.0.1:4000/healthz  # prints: ok
```

Wait for `healthy`. If the server was still starting, run the health check
again and look for `ok`.

That is a working install on this machine. Its data is in the Docker volume
`techat_data`, which survives `docker compose down` and rebuilds (only
`docker compose down -v` deletes it). The container restarts by itself if
it stops and when Docker starts after a reboot.

### Create the owner

The owner is the first account; the owner invites everyone else. On a
machine with no browser, create it from the terminal. The password is read
from standard input, so it never shows in your shell history:

```bash
read -rs PASSWORD                   # type the password (12 characters or more), then Enter
printf '%s\n' "$PASSWORD" | docker compose exec -T techat techatctl owner --name "Sam" --email sam@example.com
unset PASSWORD
```

It prints `Created the owner Sam <sam@example.com>.` You can also skip
this step and create the owner on the first page techat shows in a browser,
**Set up techat**. That page asks for a one-time **setup code**, so whoever
finds a fresh install first cannot make themselves its owner. It asks a
browser on the same machine too: a forwarder on the host (`ssh -R`,
`socat`, a proxy that adds no `X-Forwarded-For`) looks just like one, so a
server never assumes it is not one (`TECHAT_LOCAL_SETUP` in
[Configuration](CONFIG.md) is for the desktop app's own local server). The
code is in the log, or use `techatctl owner` above. techat prints the code
to its log each time it starts while there is no owner:

```bash
docker compose logs techat | grep "setup code"
```

`docker compose exec techat techatctl setup-code` prints a new code, which
replaces the one in the log. It works until the server next starts: the
server prints a new code to its log at each start while there is no owner,
so after a restart the newest code in the log is the one that works. The
code stops working once the owner exists.
Ten wrong codes from one address in 15 minutes and that address waits.

To try it from your own computer before setting up the tunnel, forward the
port over `ssh` and open `http://localhost:4000`:

```bash
ssh -L 4000:127.0.0.1:4000 you@the-server
```

### Settings

Settings go in a file named `.env` beside `compose.yml`. Start from the
example:

```bash
cp .env.example .env
```

Nothing in it is needed for a first try on this machine. Sections 2 and 3
say which lines to set. After changing `.env`, apply it with
`docker compose up -d`.

### techatctl

Choose the command for your install. For example, to list members:

- **Docker**: in the folder with `compose.yml`, run
  `docker compose exec techat techatctl members list`. Add `-T` after
  `exec` when piping input or output. To restore a backup, follow the
  [restore steps](#restore-for-real) instead.
- **Release outside Docker**: in the release folder, run
  `bin/techatctl members list` as the server user. Use the same environment
  as the server, including `TECHAT_DATA`. `invite` and `reset-link` print
  a link made from the server's [address settings](CONFIG.md#the-address).
  Without `PHX_HOST` the link says `localhost` and works only on that machine.
  For `bin/techatctl backup -`, send the backup to a new file with `>`,
  or into a pipe, and its messages to another file, for example
  `2>> backup.log`. On Linux, versions up to 1.5.3 replace what the file holds
  when you use `>>`, and with `2>&1` their summary line overwrites the start of
  the backup.

For other commands, replace `members list` with the words after
`techatctl` in the table.

| Command | What it does |
|---|---|
| `techatctl owner --name NAME --email EMAIL` | Creates the first owner; the password on standard input |
| `techatctl setup-code` | Prints a new one-time code for **Set up techat** opened from another machine, while there is no owner; it replaces the code in the log and works until the server next starts |
| `techatctl reset-link --email EMAIL` | Prints a one-time password reset link for that person (works once, for 24 hours); see [Locked out](#locked-out) |
| `techatctl invite` | Prints a one-time invite link (works once, for 7 days), so a server with no browser can bring in its first person |
| `techatctl members list` | Every person: id, name, email, `owner` or `member`, `active` or `deactivated` |
| `techatctl members deactivate \| reactivate --email EMAIL` | Deactivates a person (they cannot sign in; personal access tokens and connectors revoked) or lets them sign in again. Pages they have open on the running server close within 30 seconds |
| `techatctl members owner \| member --email EMAIL` | Makes a person an owner, or takes the role away; never from the last active owner. A former owner's open Members and Connections pages close within 30 seconds |
| `techatctl agent add --owner EMAIL --name NAME` | Adds an agent for that person and prints its token, once |
| `techatctl agent list` | Every agent: id, name, owner, active or revoked |
| `techatctl agent revoke ID` | Revokes an agent |
| `techatctl search rebuild` | Rebuilds the search index |
| `techatctl uploads strip` | Removes location, camera and other metadata from JPEG, PNG and WebP files stored before techat removed it on upload; says how many it changed |
| `techatctl uploads thumbnails` | Makes thumbnails, one at a time, for images attached before techat made them and for images set aside after a crash: techat does not try those again by itself, and they show "No preview" until you run this. It works while techat runs; with techat stopped, it also makes those still waiting. Says how many it made and, of the rest, how many were too large, not an image it makes a thumbnail of, missing their file, or failed. Running it again makes only what is missing. See [If the thumbnail command stops](#if-the-thumbnail-command-stops) |
| `techatctl push-keys [--rotate]` | Prints the push public key; `--rotate` makes a new pair and removes every device, so each person turns notifications on again |
| `techatctl backup FILE` | Backs up everything; `-` writes to standard output |
| `techatctl restore FILE [--force] [--keep-connections] [--backup N]` | Restores a backup; `-` reads standard input. Stop techat first. `--backup` says which one, when the file holds several. Outbound webhooks and push notifications are paused afterwards unless `--keep-connections` |
| `techatctl restore --undo` | Puts the data folder back as it was before a restore that was killed while it moved files ([Restore for real](#restore-for-real)) |
| `techatctl outbound status \| pause \| resume` | The instance id, and whether outbound webhooks and push notifications are paused; pauses or resumes both |
| `techatctl token add --owner EMAIL --name NAME [--scopes ...]` | Makes a personal access token and prints it, once; `token list`, `token rotate ID` and `token revoke ID` take `--owner EMAIL` too |
| `techatctl connector add --owner EMAIL --name NAME` | Makes a connector token for that person and prints it, once, for a computer with no browser (`docs/CONNECTOR.md`); `connector list` (id, name, last check-in, machine) and `connector revoke ID` take `--owner EMAIL` too |
| `techatctl migrate` | Runs the database migrations (techat also runs them at each start) |
| `techatctl version` | Prints the version of techat this is, like `1.0.0` |
| `techatctl help` | Lists the commands |

Each exits 0 when it worked, 1 with one sentence on standard error when it
failed, and 2 with the usage on standard error when the command or its
arguments were wrong, so a script can tell them apart.

### Erlang distribution

Erlang distribution, the way one Erlang VM connects to another over the
network, is off in every techat release unless you turn it on: the image
sets `RELEASE_DISTRIBUTION=none`, and so does the release's own start
script (`rel/env.sh.eex`) when nothing else has, so a release started
without Docker (`bin/server`, or `PHX_SERVER=true bin/techat start`) opens
the web port only: no `epmd` on port 4369, no distribution port, and no
node name. Its cookie, which would let anyone who knows it run any code in
the server, is then a stand-in, so the real one never shows in the process
list. Nothing techat itself runs needs distribution: `bin/server`, every
`techatctl` command and `bin/techat eval` start a VM of their own, and the
desktop app starts and stops its server through the process itself.

Only `bin/techat rpc`, `bin/techat remote` (a shell inside the running
server) and `bin/techat stop` need it. Without it, stop a server you
started yourself with `kill` (SIGTERM), which stops it cleanly, or Ctrl+C
twice in its terminal. To use them, start the server and run them with the
same setting, for a node on this machine only:

```bash
RELEASE_DISTRIBUTION=sname PHX_SERVER=true bin/techat start
RELEASE_DISTRIBUTION=sname bin/techat remote
RELEASE_DISTRIBUTION=sname bin/techat stop
```

`epmd` then listens on every network interface on port 4369, and the
node on a port of its own: keep both closed in your firewall, and turn
distribution off again when you are done.

### Locked out

Anyone who forgets their password asks an owner for a reset link on the
Members page. When the owner is the one locked out and there is no other
owner, make the link from the terminal: the shell is the authority, so no
owner is needed.

```bash
docker compose exec -T techat techatctl reset-link --email sam@example.com
```

It prints only the link, for example
`https://chat.example.com/reset-password?token=...`. Open it and choose a new
password. Like a link made on Members, it works once, for 24 hours, and an
earlier unused link for that person stops working. Choosing the new
password signs that person out everywhere else.

To keep this from happening again, make a second owner: **Make owner** on
Members, or `techatctl members owner --email EMAIL`. `techatctl members list`
shows who is an owner. A deactivated owner is reactivated with `techatctl
members reactivate --email EMAIL` first.

## 2. Reach it through a Cloudflare Tunnel

A Cloudflare Tunnel gives techat a public HTTPS address without opening a
port on your router: a small program, `cloudflared`, runs beside techat and
connects out to Cloudflare. You need a Cloudflare account (the free plan is
enough) with your domain, here `example.com`, on it.

### Create the tunnel

1. In the Cloudflare dashboard, open **Zero Trust**, then **Networks** →
   **Tunnels**, and choose **Create a tunnel**.
2. Choose **Cloudflared** as the connector type, and name the tunnel
   `techat`.
3. On the install page, choose **Docker**. The command shown ends with
   `--token` and a long value: copy that value only. It is the tunnel's
   token. Do not run the command; compose runs `cloudflared` for you.
4. Under **Public hostnames**, add one:
   - **Subdomain** `chat`, **Domain** `example.com`
   - **Service** type `HTTP`, URL `techat:4000`

   `techat` is the name of the techat service on the compose network, and
   `HTTP` is right: HTTPS ends at Cloudflare, and the tunnel itself is
   encrypted.

### Switch on the cloudflared service

On the server, in the `techat` folder, add to `.env`:

```bash
PHX_HOST=chat.example.com
TECHAT_TRUSTED_PROXIES=10.47.53.0/24
TUNNEL_TOKEN=the-token-you-copied
```

`TECHAT_TRUSTED_PROXIES` is the range of the compose network that
`cloudflared` connects from, so techat believes the client address and the
`https` that `cloudflared` reports, and nobody else's.

Then, in `compose.yml`, remove the leading `# ` from each line of the
`cloudflared` service (from `# cloudflared:` to its last
`#     - techat`), and start it:

```bash
docker compose up -d
docker compose logs cloudflared     # "Registered tunnel connection" four times
curl -sS -o /dev/null -w '%{http_code}\n' https://chat.example.com/healthz   # from anywhere: 200
```

### The Cloudflare settings that matter

In the dashboard for `example.com`:

- **Network → WebSockets: On.** It is on by default. techat's pages stay
  connected over a WebSocket; with it off, pages fall back to slower
  long-polling.
- **SSL/TLS → Edge Certificates → Always Use HTTPS: On**, so `http://`
  links go to `https://`. techat itself never redirects.
- **Agents and connectors must not meet a browser check.** Cloudflare's
  browser checks answer a script with a challenge page, so an agent or a
  connector gets a 403 instead of techat. Add one rule under **Security →
  WAF → Custom rules → Create rule**:
  - **Rule name** `techat agents and connectors`
  - **Expression** (choose **Edit expression**):

    ```
    (http.host eq "chat.example.com" and (starts_with(http.request.uri.path, "/api/") or http.request.uri.path eq "/mcp"))
    ```

  - **Action** `Skip`, with **All Super Bot Fight Mode Rules** and, under
    **More components to skip**, **Browser Integrity Check** and
    **Security Level** ticked.
  - Place it first, and **Deploy**.

  `/api/` covers the HTTP API and the connector's routes
  (`/api/connector/...`); `/mcp` is the MCP endpoint.
- **Security → Bots → Bot Fight Mode: Off.** On the free plan, Bot Fight
  Mode cannot be skipped by a rule, and it challenges agents and
  connectors. (On a paid plan, Super Bot Fight Mode can stay on: the rule
  above skips it.)
- **Do not put Cloudflare Access in front of `/api/` or `/mcp`.** Agents
  authenticate with their own tokens and cannot pass an Access login.
- **Under Attack Mode** challenges every request; turn it on only for
  pages, never for the paths above.

### Timeouts

A page keeps its connection open by sending a heartbeat every 30 seconds,
and Cloudflare closes a WebSocket only after 100 seconds of silence, so
open pages stay connected. An agent waiting for an answer or a connector
waiting for work holds a request open for at most 25 seconds, well under
Cloudflare's 100-second limit. There is nothing to change.

## 3. Or reach it through a reverse proxy

Use this instead of section 2 when the server has a public address of its
own and you run a web server on it that ends HTTPS. The proxy runs on the
host and reaches techat on `127.0.0.1:4000`. Docker passes those
connections in from the compose network's gateway address, so trust that
network's range in `.env`:

```bash
PHX_HOST=chat.example.com
TECHAT_TRUSTED_PROXIES=10.47.53.0/24
```

Then `docker compose up -d`. The proxy must pass WebSocket upgrades, send
`X-Forwarded-For` and `X-Forwarded-Proto`, and wait longer than the
heartbeat (30 seconds) and the longest request (25 seconds) before closing
an idle connection.

### Caddy

Caddy gets and renews the certificate itself, passes WebSockets, sends the
forwarded headers and sets no idle limit on proxied connections, so this is
the whole site:

```
chat.example.com {
	reverse_proxy 127.0.0.1:4000
}
```

### nginx

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    server_name chat.example.com;
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    http2 on;
    server_name chat.example.com;

    ssl_certificate     /etc/letsencrypt/live/chat.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/chat.example.com/privkey.pem;

    # Files people attach (25 MB each by default) travel over the WebSocket
    # in small pieces; this bounds the plain requests.
    client_max_body_size 30m;

    location / {
        proxy_pass http://127.0.0.1:4000;
        proxy_http_version 1.1;

        # WebSockets: the live connection of every page.
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;

        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        # nginx closes a connection after 60 seconds without data by
        # default. Longer than the 30-second heartbeat is enough; 120
        # leaves room.
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;

        # Answers to long waits arrive at once, not when a buffer fills.
        proxy_buffering off;
    }
}
```

Check from anywhere: `curl https://chat.example.com/healthz` prints `ok`.

**Other proxies and load balancers** need the same four things: WebSocket
upgrades on, the two forwarded headers, an idle timeout above 30 seconds
(raise it if it is 60 seconds or less, as on many load balancers), and a
request timeout above 25 seconds.

## 4. Update, and roll back

### Keep the image you are running

Before each update, give the running image a second name so you can
[go back](#roll-back) without rebuilding it. This name and the backup file
below are reused on the next update.

```bash
cd techat
docker tag "$(docker compose images -q techat)" techat:before-update
docker run --rm --entrypoint cat techat:before-update /app/releases/start_erl.data
```

The second number is the techat version. Check that it is the version
you want to keep. Docker lists the image at about 237 MB. In our tests,
102 to 134 MB of that was its own. The rest was shared with other images.

### Back up before updating

Keep a backup even if you kept the image. The image holds the program.
The backup holds your messages and files.

```bash
(
  umask 077 && mkdir -p backups &&
  docker compose exec -T techat techatctl backup - > backups/before-update.tar.gz
)
```

Go on only if it says `Backed up`. A failed backup can still leave a file
with that name. Look for a summary like `Backed up 6 members, 4 rooms, 312
messages and 9 uploads to standard output.`

Run this, and every `techatctl` command, as the user the server runs as: with
Docker as shown, never with `-u 0`; without Docker, not as root. A command
run as root can leave a lock file that the server's user cannot use, and the
next restore, or the server itself, is refused until you give it back
([Restore for real](#restore-for-real) has the command).

### Update

If you used a zip, skip to [Update from a zip](#update-from-a-zip).

If you used Git, record your current commit for rollback.

```bash
git rev-parse HEAD > backups/before-update.commit
```

If you used to update with `git pull`, your copy may be newer than the latest
release. Check before switching so you never start an older version on
updated data.

```sh
git fetch --tags
release=$(curl -fsSL -o /dev/null -w '%{url_effective}' https://github.com/Lipford-Dutch/techat/releases/latest | sed -n 's|^.*/releases/tag/\(v[0-9][0-9.]*\)$|\1|p') && printf '%s\n' "$release"
git diff --name-only --diff-filter=D HEAD "$release" -- priv/repo/migrations
```

The second line prints the release name. If it prints nothing, check your
connection and try again. Stop if any command reports an error.
Check the third line's output:

- **No output**: go ahead with the update.
- **Any file name**: your copy has database changes the release does not
  include, so wait for the next release.

Continue in the same terminal so Git uses the release you just checked.

```sh
git checkout "$release"
```

Continue at [Start the update](#start-the-update).

#### Update from a zip

Download **Source code (zip)** from the [latest release](https://github.com/Lipford-Dutch/techat/releases/latest).
Keep the old folder. Your backups are there, and the nightly backup job
still runs from there if you set it up. Unpack the new zip separately.
Copy your `.env` if you use one. Keep the same Compose project name so
the new version uses the same data volume. Open the new folder in your
terminal.

#### Start the update

In the updated folder, edit `.env` if you use one. **Remove
`TECHAT_IMAGE=techat:before-update` before building.** Otherwise the new
build overwrites the image you kept. Then run:

```bash
docker compose up -d --build
docker compose ps
```

Wait for `healthy` before signing in.

The old container keeps serving until the new image is built, then is
replaced; the migrations run as the new one starts.

Updating to 1.4.0 or later from an earlier version: images attached before
then show their original in the room until they have a thumbnail. Make
them once the new version runs (it is safe while people use it):

```bash
docker compose exec techat techatctl uploads thumbnails
```

#### If the thumbnail command stops

If the command stops without a message while making a preview, **run it
again**. The previews it finished are still there. The next run makes the
other missing previews first, even if you stopped the command yourself.

Before trying the interrupted image again, the command prints its name
and upload number on standard error. Here is one example.

```text
The others are done. Now "photo.png" (upload 2) again: an earlier run ended while it made this preview.
```

If it stops again, you get no summary. A completed run counts only the
previews it made on that run. A missing file counts once under
`File missing` and drops out of later counts.

#### If techat names the install folder and stops

If the message says “This install of techat is damaged”, install the
same version again.

Outside Docker, if the message says “This techat cannot use the database
migrations”, look at the path it gives. If a folder name contains a
backslash (`\`), move the installation to a path without one and start
techat there. Brackets and braces are fine from 1.5.4.

In either case, leave your data folder in place. If you use `TECHAT_DATA`,
keep it pointing there.

### Roll back

If a restore was interrupted, finish or undo it with the version you run now before you go back.

Whether you need a restore depends on whether the database changed
between the two versions.

- **Between 1.4.0, 1.5.0, 1.5.1, 1.5.2, 1.5.3 and 1.5.4** it did not. Start the
  old version without restoring. You keep messages and files added since
  the update.
- **1.1.0, 1.2.0, 1.3.0 and 1.4.0 each changed it.** To go back to a
  version before one of these, restore.
- **For releases after 1.5.4**, read the [release notes](changelog.md)
  of every release after the version you want to return to, up to the one
  you run now. Go back without a restore only if each says there is no
  database migration.

To restore, use the backup you made before updating. **This replaces
everything written since that backup.** If you need to keep that, back up
the current data first, under another file name. An older version that
lacks those database changes refuses that copy (“it was made by a newer
version of techat”). Only a version that knows all its database changes
can restore it.

If you start an older version (1.2.0 or later) on a database a newer
version has migrated, techat refuses to start and leaves the data alone.
In Docker the container keeps restarting. `docker compose ps` shows
`Restarting`. Run `docker compose logs techat` to see the message.
Here is what 1.3.0 prints on data from 1.5.3:

```
This data folder was last opened by a newer techat (its database is at 20261222160000, this techat knows up to 20261222120000). Install that version or newer, or restore a backup taken before the update; `techatctl backup` still works here, to keep a copy of this folder first.
```

The numbers are the newest database change each version knows. Restore
the backup as below, or start the newer version again. To keep a copy of
the current data first, use the same `TECHAT_IMAGE` setting you started
it with. Choose a new file name if `after-update.tar.gz` already exists.

```bash
(
  umask 077 && mkdir -p backups &&
  docker compose run --rm -T techat techatctl backup - > backups/after-update.tar.gz
)
```

Versions 1.0.0 and 1.1.0 do not check the database version, so never
start them on data from a later version without restoring.

Going back from 1.5.3 without a restore was tested with 1.5.2 and 1.4.0
built from source, and with a kept 1.5.2 image. The 1.4.0 test used a
newer build tool to build the image.

#### Use the image you kept

Run these commands from the folder with `compose.yml` and your
`backups` folder. If you updated from a zip, use the old folder.
Choose **one** of the following two paths.

**Without a restore**, stop techat and start the kept image:

```bash
docker compose stop techat
TECHAT_IMAGE=techat:before-update docker compose up -d --no-build
```

**With a restore**, stop the server first. The old version must do the
restore. From 1.2.0 on, use `--keep-connections` on the original server
to keep webhooks and push notifications working. Omit that flag on
earlier versions.

```bash
docker compose stop techat
TECHAT_IMAGE=techat:before-update docker compose run --rm -T techat techatctl restore - --force --keep-connections < backups/before-update.tar.gz &&
  TECHAT_IMAGE=techat:before-update docker compose up -d --no-build
```

If the restore fails, leave the server stopped and read
[Restore for real](#restore-for-real). After a successful start, wait
for `healthy` in `docker compose ps` and check recent messages and files.

**To stay on the old version**, edit `.env` beside `compose.yml`. Set
`TECHAT_IMAGE=techat:before-update` on its own line, replacing any
existing `TECHAT_IMAGE` line. The setting on the command line lasts for
one command only. Without the file setting, a plain `docker compose up -d`
can put the newer version back.

Before the [next update](#start-the-update), remove that line so the build
does not overwrite the kept image. Once you are running the new version
and no longer need the old image, remove its name with
`docker rmi techat:before-update`.

#### Rebuild the old version if you did not keep an image

This works for 1.5.0 and later. 1.4.0 no longer builds from source, and
earlier versions use the same build tool. If you have no image of them,
go back to 1.5.0 instead. It uses the same database as 1.4.0.

For Git, run `git checkout "$(cat backups/before-update.commit)"`. For a zip,
return to the old folder. If you are rebuilding 1.5.1 or 1.5.2 after an
update with `umask 077` left on, first run
`chmod -R a+rX assets config lib priv rel`.

Remove any `TECHAT_IMAGE=techat:before-update` line from `.env`. Run
`docker compose build techat` **before stopping the server**. If the
build fails, stop here. The running server stays up.

If the build succeeds and no restore is needed, run `docker compose up -d`.
If you need to restore, use the old build with the server stopped:

```bash
docker compose stop techat
docker compose run --rm -T techat techatctl restore - --force --keep-connections < backups/before-update.tar.gz &&
  docker compose up -d
```

If the restore fails, leave the server stopped. On success, check the
restored messages and files. See [Restore for real](#restore-for-real)
for where techat keeps the replaced data and when to remove it.

## 5. Back up on a schedule, and practise a restore

### What a backup is

`techatctl backup` writes one `.tar.gz` file holding a consistent copy of
the database, made while techat keeps running, every uploaded file and its
thumbnail, the push keys and the generated key, with a manifest of counts and checksums. It
never holds the upload temp folder. **It holds the install's secrets**:
keep backups where only you can read them, and copy them off the machine.

Run it as the user the server runs as. `docker compose exec -T techat`, as in
every command here, does that; do not add `-u 0`, and without Docker do not
use `sudo` or root's crontab. A backup made as root can leave a lock file in
the data folder that belongs to root. The next restore is then refused, and
the server may be too, until you give the file back
([Restore for real](#restore-for-real) has the command).

Never back up by copying the volume's files while techat runs: a copy of a
database being written can be broken.

### Every night

As the user who runs Docker, open the crontab with `crontab -e` and add
(with your own path to the `techat` folder):

```
15 3 * * * cd /home/you/techat && (umask 077 && mkdir -p backups && docker compose exec -T techat techatctl backup - > backups/techat-$(date +\%F).tar.gz 2>> backups/backup.log) && find backups -name 'techat-*.tar.gz' -mtime +14 -delete
```

On a Mac, replace `docker` in the job with the full path printed by
`command -v docker` so cron can find it. Look in `backups/backup.log`
now and then for the `Backed up` summary.

That keeps two weeks of nightly backups, readable by you only. Copy the
`backups` folder to another machine as well (for example with `rsync` from
there); a backup on the same disk does not survive the disk.

On a Mac, macOS keeps cron out of the Documents, Desktop and Downloads
folders; keep the `techat` folder elsewhere in your home folder, or give
`/usr/sbin/cron` Full Disk Access (System Settings → Privacy & Security).

### Restore drill

Practise restoring a backup into a second, throwaway install on the same
machine, on another port, so the real one is never touched:

```bash
cd techat
export COMPOSE_PROJECT_NAME=techat-drill PHX_HOST=localhost TECHAT_PORT=4100 TECHAT_SUBNET=10.47.54.0/24 TECHAT_TRUSTED_PROXIES=
latest="$(ls -t backups/techat-*.tar.gz | head -n 1)"
docker compose run --rm -T techat techatctl restore - < "$latest"
docker compose up -d techat
docker compose ps                   # wait for "healthy"
curl http://127.0.0.1:4100/healthz  # ok
```

It prints what it restored, for example `Restored 6 members, 4 rooms, 312
messages and 9 uploads from a backup made by techat 1.0.0 at ...`. Open
`http://localhost:4100` (through `ssh -L 4100:127.0.0.1:4100` from your
computer), sign in with your usual account and check that recent messages
and files are there. Then remove the drill and everything it made:

```bash
docker compose down -v
unset COMPOSE_PROJECT_NAME PHX_HOST TECHAT_PORT TECHAT_SUBNET TECHAT_TRUSTED_PROXIES
```

### Restore for real

To put a backup back on the real install (after a broken disk, on a new
machine, or to undo a mistake):

```bash
cd techat
docker compose stop techat
docker compose run --rm -T techat techatctl restore - --force < backups/techat-2026-12-01.tar.gz &&
  docker compose up -d
```

Stop if the restore fails. Read its output before restarting.
If it says “Nothing was restored”, your data is as it was.
`docker compose up -d` starts techat on it again.

techat checks the archive and prepares the database before moving any
files. If these checks fail, the original data stays in place. Restored
files are readable only by the techat user. A restore
requires a stopped server and `--force` to replace existing data.

Write each backup to a file of its own, with the date in its name, as the
[nightly job](#every-night) does. If backups were added to one file with `>>`,
the restore stops and lists them with their times, in the order they were
added. Say which one you want with `--backup` (from 1.5.4):

```bash
docker compose run --rm -T techat techatctl restore - --force --backup 3 < backups/techat.tar.gz
```

If one of them is cut short or damaged, neither it nor anything after it is
offered, and the restore says after which backup that is. Restore the last one
before the damage. With one dated file for each backup, a damaged one leaves
the others usable. Between two backups, only the lines of text that commands
print may stand.

If the move is interrupted, leave the server stopped and follow the
[recovery steps](#recover-an-interrupted-restore). `restore --undo` can
finish putting back the original files after an interrupted move. It
cannot reverse a completed restore.

When techat replaces existing data, it prints the name of the folder
where it kept the old files under `/data`. Sign in and check recent messages
and attachments. Keep the old files until you have verified the restore.
To remove just that copy, replace the example name below with the exact
folder name from the restore output.

```bash
docker compose exec techat sh -c 'rm -r /data/before-restore-20261210T000000Z-00000000'
```

A restore pauses outbound webhooks and push notifications, so a restored
copy never sends into the apps the original talks to, nor notifies the
phones and computers of the original's members. An owner sees a note on **Connections**
(`/admin`) and resumes them there or with `techatctl outbound resume`. Pass
`--keep-connections` when this copy replaces the original. See [Webhooks
and room alerts](WEBHOOKS.md#a-restore-pauses-outbound-webhooks).

A file deleted in chat while a backup ran may be listed in the backup as
missing (the backup says how many); its message shows the file as gone,
as it would have a moment later anyway. A backup or restore that was killed
leaves a working folder (`/data/.backup-…` or `/data/.restore-…`); the next
backup, restore or start of techat removes it and says so.

Keep the data folder on a local disk. techat relies on file locks to keep a
server, a restore and commands apart, and many network drives do not keep
those locks dependably.

Run `techatctl` as the user the server runs as; the Docker image does. The
lock files `serving.lock` and `restore.lock` in the data folder must belong
to that user. The server makes them when it starts. If techat says that one
is not writable or could not be opened, give it to that user with `chown`;
with Docker:

```bash
docker compose run --rm -T -u 0 techat sh -c 'chown -h techat /data/*.lock'
```

While a restore runs, techat does not start and `techatctl` commands that
open the database are refused; while such a command runs, a restore is. That
includes a `restore -` that still waits for its input: it keeps the server and
backups out until it gets that input or is stopped. So when the container
keeps restarting and its log says "A restore is running", look for one, and
end it with `docker stop` and its name:

```bash
docker ps --no-trunc --format '{{.Names}}: {{.Command}}' | grep techatctl
```

A `techatctl` command that you stop (Ctrl-C, `docker stop`) ends within a few
seconds, with status 143. A restore then says whether the folder is complete
and what to do.

### Recover an interrupted restore

`techatctl restore --undo` is available from 1.5.2. If you rolled back to
1.5.1, that version puts the folder back itself when it starts.

On 1.5.2 and later, a restore stopped while moving files leaves the data folder
incomplete, and techat does not start on it. In Docker the container then
restarts over and over (`docker compose ps` says "Restarting"), and
`docker compose logs techat` repeats:

```
techat: refused: A restore was cut short while it moved files, so the data folder /data is not complete and nothing was started on it. Run `techatctl restore --undo` to put it back as it was before that restore, then try again.
```

Put the folder back as it was before that restore, and start techat. With
Docker:

```bash
docker compose stop techat
docker compose run --rm -T techat techatctl restore --undo &&
  docker compose up -d
```

Without Docker, stop techat. From the release folder, run
`bin/techatctl restore --undo` as the server user with `TECHAT_DATA` set
to the server's data folder. Start techat again once the undo succeeds.

Nothing is deleted: what the restore had
put in place so far moves to `unfinished-restore` in its
`before-restore-<time>-<id>` folder. To go on with the restore instead, run
it again with `--force`; it puts the folder back first.

On a new machine, set up sections 1 and 2 first (without creating the
owner), then restore with `--force`: the empty install's database is
replaced by the backup's, owner and all.

## 6. First test with your team

Start with two people on the same server. Skip steps 4, 5, 7 and 8
if you do not use agents. Steps 7 and 8 also need a connector.

1. **Sign in** as the owner at your team's address.
2. **Invite a teammate** from the account menu under **Members**. Choose
   **Create invite link** and send it to them. They open it and choose
   **Join and sign in** after filling in their details.
3. **Meet in a room**. Choose **New room**, name it and choose **Create room**.
   You are already in it. Open **Members** in the room header. In an open
   room, choose **Copy link** and ask a member to open it and choose
   **Join room**. For a guest, use **Add a guest** and choose **Add**
   instead. In a private room, choose them under **Add people** and
   choose **Add**. [Exchange a greeting and a reply](guide/getting-started.md#post-a-first-message).
4. **Each person's agent.** Each person opens **Agents**, adds an agent
   (for example "Claude"), copies its token, adds it to their project rooms,
   and connects their coding agent to `https://chat.example.com/mcp` with
   that token ([Connect an agent](CONNECT-AN-AGENT.md)). Have the agent post
   to a room: its message shows the agent badge and whose agent it is.
5. **A question.** Have one agent ask its person a question. The person
   sees it waiting under **Questions**, answers in the thread, and the agent
   picks the answer up.
6. **Notifications on both phones.** Each person opens techat on their
   phone, adds it to the home screen (Share → Add to Home Screen on an
   iPhone; Install app on Android), opens it from there, signs in, and on
   **Notifications** chooses **Turn on notifications for this device**
   and **Send a test notification** ([Notifications](NOTIFICATIONS.md)).
   Close the room on the receiving device. Then mention each other: the
   notification arrives with the app closed. No notification? The install
   must be on its `https` address, and the server must reach the push
   services on outbound port 443.
7. **Each person's connector.** Each person installs the connector on the
   computer where their agent works, and makes a connector token on
   **Connectors and tokens** ([The connector](CONNECTOR.md)). `techat-connector check` shows
   the server answering.
8. **Start an agent from chat, on another machine.** One person, on a
   computer that is not the server, runs `techat-connector run` with a room
   mapped to a project folder. In that room, they write a message mentioning
   their agent and choose **Ask to start**. The thread shows the request
   start, the agent posts its progress there, and the request shows it
   finished.
9. **An idle page.** Leave a room open on a computer for ten minutes
   without touching it, then post to it from the other person's phone: the
   message appears without reloading.
10. **A backup and a drill.** Take a backup (section 5) and run the restore
    drill once, so the first real restore is not the first restore.

If an agent or a connector gets a 403 through the tunnel, check the
Cloudflare rule in section 2. If a page keeps reconnecting, check
WebSockets in section 2 or the proxy's timeouts in section 3.
