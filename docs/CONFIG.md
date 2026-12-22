# Configuration

techat is configured by environment variables only; there is no settings
file to edit. In Docker you set them in a `.env` file beside `compose.yml`
(the [deployment guide](DEPLOY.md) shows how). Every variable is optional
except `TECHAT_DATA` outside Docker, and a value that is not valid stops
techat at start with a message that names the variable, rather than letting
it run half-configured.

The defaults below are those of the production release, which is what the
Docker image runs. A development checkout (`mix phx.server`) uses
`http://localhost:4000` and keeps its data in `data/` inside the checkout.

## The address

| Variable | Default | What it does |
|---|---|---|
| `PHX_HOST` | `localhost` | The bare host name people type to reach techat, for example `chat.example.com`: no `https://`, no port and no path (any of those stops the start). Every link techat writes (invites, reset links, the links in the API and for connectors) is built from it, never from the request, and the live connection and `/mcp` accept pages from this address only: the same scheme, host and port. When it is this machine (`localhost`, `127.0.0.1` or `::1`), the other two spellings on the same port are accepted too, so `http://127.0.0.1:4000` works on an install at `http://localhost:4000`. |
| `PHX_SCHEME` | `https`, or `http` when `PHX_HOST` is `localhost`, `127.0.0.1` or `::1` | Whether the public address is `https` or `http`. Leave it unset unless you serve plain `http` on a name other than this machine's own, which is not recommended. |
| `PORT` | `4000` | The port techat listens on, from 1 to 65535. In Docker it is also the port published on the host's loopback (`TECHAT_PORT` in `.env` sets both). |
| `TECHAT_LOCAL_SETUP` | unset (off) | `true` lets **Set up techat** opened in a browser on this machine create the owner with no setup code; `false`, empty or unset, everyone gives the code the server prints to its log. Any other value stops the start. Whoever starts the server opts in: the desktop app sets it for its local workspace, and development (`mix phx.server`) and the tests act as if it were set. Leave it unset on a server: a forwarder on the host that adds no header (`ssh -R`, `socat`, `kubectl port-forward`, a proxy without `X-Forwarded-For`) connects from loopback too, and would otherwise hand first run to whoever arrives first. |
| `TECHAT_BIND` | `::` (every interface, IPv6 and IPv4) | The IP address techat listens on, with no port: `127.0.0.1` or `::1` for this machine only, `0.0.0.0` for every IPv4 interface. The default suits Docker, where the port is published on the host's loopback only. The desktop app sets `127.0.0.1` for its local workspace. Anything that is not an IP address stops the start. |
| `TECHAT_ALLOWED_ORIGINS` | empty | More origins whose pages may open the live connection and use `/mcp`, comma-separated, each written in full: `https://chat2.example.com`. Only needed when the same install answers on a second name. |

When the public address is `https`:

- the session cookie is `Secure`, so the browser sends it over HTTPS only.
  It is always `HttpOnly` (scripts cannot read it) and `SameSite=Lax`
  (other sites' pages do not send it);
- every response carries `Strict-Transport-Security: max-age=31536000`, so
  browsers that have seen it use HTTPS only;
- techat does **not** redirect `http` to `https` itself. The tunnel or
  reverse proxy in front of it does that. A redirect in techat would loop
  forever behind a tunnel that speaks plain HTTP to it.

## Behind a proxy or tunnel

| Variable | Default | What it does |
|---|---|---|
| `TECHAT_TRUSTED_PROXIES` | empty | The addresses or ranges (CIDR) of the proxies or tunnel in front of techat, comma-separated, for example `10.47.53.0/24` or `127.0.0.1,10.0.0.0/8`. |

From a trusted proxy, and only from one, techat reads two headers:

- `X-Forwarded-For`: the right-most address in it that is not itself a
  trusted proxy is the client's. Sign-in limits and logs use it.
- `X-Forwarded-Proto: https`: the request is treated as HTTPS.

From any other address both headers are ignored, since anyone could send
them. First run (**Set up techat**) asks everyone for the setup code. Only
with `TECHAT_LOCAL_SETUP=true` does it ask none of a request from this
machine itself: one whose address, after these headers, is loopback, and
that carries no `X-Forwarded-For`, `Forwarded`, `X-Real-IP`,
`CF-Connecting-IP` or `True-Client-IP` header. So a tunnel or proxy on the
same machine, trusted or not, never makes the internet look local (see
[Deploying](DEPLOY.md#create-the-owner)). Left empty, every client appears to come from the proxy's address,
and the sign-in limits then count everyone together. An entry that is not an
address or a range stops techat at start.

In `compose.yml` the containers share a network whose range is
`10.47.53.0/24` (`TECHAT_SUBNET` changes it), so a tunnel or proxy
container on that network is trusted with
`TECHAT_TRUSTED_PROXIES=10.47.53.0/24`.

## Data and secrets

| Variable | Default | What it does |
|---|---|---|
| `TECHAT_DATA` | `/data` in the Docker image; required elsewhere | The folder that holds everything techat stores: the database `techat.db`, uploaded files in `uploads/`, files still uploading in `tmp/` (emptied at each start), the generated `secret_key_base` and the push keys `push_keys.json`. Back this folder up with `techatctl backup`, never by copying it while techat runs. |
| `SECRET_KEY_BASE` | made on first start | The key that signs session cookies, at least 64 characters (`openssl rand -base64 48` makes one). Unset, techat makes one on its first start and keeps it in `secret_key_base` in the data folder, readable by its owner only, so a Docker install needs no secret pasted anywhere. Set, it is used as it is and nothing is written. Changing it signs everyone out. |
| `POOL_SIZE` | `5` | Database connections, from 1 to 100. SQLite takes one writer at a time, so more rarely helps. |

Webhook delivery logs and Link tables are pruned automatically on an hourly
schedule using fixed retention windows (7 days for delivered webhook rows
beyond each webhook's newest five and for delivered Link outbox rows, 30
days for failed webhook rows, and 90 days for Link activities beyond each
room's newest 20; Link receipts are kept permanently so pull recovery never
re-applies old events; see [Webhooks and room
alerts](WEBHOOKS.md#retention)).

## Limits

| Variable | Default | Limit |
|---|---|---|
| `TECHAT_MAX_UPLOAD_MB` | `25` | One file attached to a message, in megabytes (a message carries up to 10 files). An image over 64 MB is stored with its metadata, as stripping reads a file whole. |
| `TECHAT_MAX_PHOTO_MB` | `5` | A member's photo (PNG, JPEG or WebP). |
| `TECHAT_MAX_UPLOAD_MB_PER_HOUR` | `500` | Everything one member uploads in any hour, counted when each upload starts. |
| `TECHAT_THUMBNAIL_MAX_MEGAPIXELS` | `50` | The most pixels an image may have and get a thumbnail, in megapixels, a whole number from 1 to 1000. A bigger image is stored and posted as usual and shows "No preview" in the room; the image library never opens it. |
| `TECHAT_THUMBNAIL_MAX_DECODE_MB` | `48` | The most memory reading one image for its thumbnail may take, in MB, a whole number from 8 to 4096, for the kinds read whole: a progressive JPEG, an interlaced PNG, a GIF or a WebP. techat works it out from the file's header before the image library opens it; a baseline JPEG and a plain PNG are read a strip at a time and need only the pixel limit. At 48 a progressive JPEG photo of up to about 16 megapixels gets a thumbnail; while it is made the server grows by about 64 MB at most, and gives it back when it is done. An image over it shows "No preview", as above. |
| `TECHAT_MAX_RESTORE_GB` | `100` | The most a restore may unpack, in gigabytes, a whole number from 1 to 100000. |
| `TECHAT_WORK_QUEUE_TIMEOUT_HOURS` | `24` | How many hours a queued work request waits for a connector to take it before failing, a whole number from 1 to 720. |

## Agent discovery

| Variable | Default | What it does |
|---|---|---|
| `TECHAT_AGENT_DISCOVERY` | `true` | Serves the public, zero-PII discovery endpoints `GET /llms.txt` and `GET /.well-known/techat.json`. Neither endpoint queries the database or exposes members, rooms, or messages. Set to `false` (or `0`) to have both return 404. The authenticated `GET /api/openapi.json` and `GET /api/skill.md` endpoints remain available to valid bearer tokens either way. |
| `TECHAT_HELP_URL` | the `site_url` in `mkdocs.yml` (none today) | Where the account menu's **Help** goes: the documentation, opened in a new tab. A full `http` or `https` address, for example `https://docs.example.com/techat/`; anything else stops the start with a message. With neither this nor a `site_url`, the menu has no Help. |

The upload limits must each be a whole number from 1 to 10000. A member
may also store at most 100 files in any 10 minutes.

A restore adds up the sizes the backup's files declare before it unpacks
anything, and refuses one larger than `TECHAT_MAX_RESTORE_GB` or than the
free space on the data folder's disk less 256 MB. While it unpacks, it
stops if more arrives than the backup declared.

Uploaded files and members' photos are kept in `uploads/` in the data
folder, never among the web server's public files, and served only to
members who may read them. Uploaded JPEG, PNG and WebP images have EXIF, XMP,
IPTC, comment and text metadata stripped automatically before they are stored
(so location and camera metadata are removed without re-encoding pixels; a
JPEG or WebP keeps only its orientation); other files are stored as uploaded. HEIC and
HEIF photos are refused. Stripping reads a file into memory whole, so with
`TECHAT_MAX_UPLOAD_MB` raised above 64, an image over 64 MB is stored as
uploaded, metadata included. Files stored before stripping existed (or before
it covered WebP) are stripped by `techatctl uploads strip`, which says how many
it changed and also corrects the stored width and height of a photo turned a
quarter by its orientation. A deactivated member's photo and files stay
available to the members who could already see them.

Each JPEG, PNG, GIF or WebP attachment also gets a thumbnail, made by the
server after the message is posted and kept in `uploads/` beside the
original (a backup carries both): a small WebP with the orientation applied
and no metadata at all. The room shows the thumbnail; the original loads
only when someone opens the image or downloads it. One thumbnail is made at
a time, by libvips inside the server, which uses about 10 MB for a 12 or 48
megapixel photo (a baseline JPEG, as cameras and phones save them) and at
most about 64 MB for any image it accepts, and gives it back when the
thumbnail is done. Measured in the Docker image (amd64): the idle server
was at 245 MB; thirty 16-megapixel progressive JPEGs posted one after
another took it no higher than 309 MB and left it at 255 MB a minute
later, and thirty posted at once left it at 261 MB. `scripts/docker-check.sh`
fails if twelve of them leave the server more than 40 MB bigger after a
minute, or take it more than 128 MB above where it started (64 MB for the
thumbnail, the rest for the upload beside it). Posting many large
files at once takes memory for the uploads themselves, thumbnails or not:
thirty 5 MB images at once took the server to about 640 MB for a moment.
The release's start script sets the system allocator to return freed
memory at once: on Linux (`MALLOC_MMAP_THRESHOLD_=131072` and
`MALLOC_ARENA_MAX=2`) that keeps the idle server about 35 MB smaller and
what thumbnails leave behind about 10 MB smaller; on macOS
(`MallocLargeCache=0`) a 92 MB decode left 186 MB behind without it, and
the server sat about 90 MB higher. In the macOS release (macOS 26.6,
arm64) thirty such JPEGs through the worker took the server from 104 MB
to 117 MB after the first and no higher than 127 MB after that, back to
105 MB a few seconds later; the desktop workflow's release check fails if
ten of them grow it more than 32 MB after the first. Set any of them
yourself to override it.
Images stored before thumbnails existed show their
original until `techatctl uploads thumbnails` (or `mix
techat.uploads.thumbnails`) makes theirs; it can run while the chat runs,
and again, and says how many it made and, of the rest, how many were too
large, not an image it makes a thumbnail of, missing their file, or
failed.

## Started by another program

| Variable | Default | What it does |
|---|---|---|
| `TECHAT_STOP_ON_STDIN_CLOSE` | `false` | Set to `true` (or `1`) and techat stops, cleanly, when its standard input closes. The desktop app sets it and holds the server's standard input open, so its local workspace stops when the app ends, however it ends. Leave it unset for Docker and a server you start yourself: their standard input is not read. |

## Docker only

These are read by `compose.yml`, not by techat itself, so Docker Compose,
not techat, reports a bad value: a `TECHAT_PORT` that is not a port or a
`TECHAT_SUBNET` that is not a range stops `docker compose up` with its own
message, and a `TECHAT_IMAGE` that does not exist fails the pull.

| Variable | Default | What it does |
|---|---|---|
| `TECHAT_PORT` | `4000` | The port techat listens on, published on the host's loopback (`127.0.0.1`) only. |
| `TECHAT_IMAGE` | `ghcr.io/lipford-dutch/techat:latest` | The image to run. Pin a version (`ghcr.io/lipford-dutch/techat:v1.0.0`) to update deliberately. |
| `TECHAT_SUBNET` | `10.47.53.0/24` | The range of the compose network. Change it only if it clashes with a network the host already uses, and change `TECHAT_TRUSTED_PROXIES` with it. |
| `TUNNEL_TOKEN` | none | The Cloudflare Tunnel's token, for the `cloudflared` service. |

## Set by the image

The image sets these and you should not need to: `TECHAT_DATA=/data`,
`PORT=4000`, `LANG=C.UTF-8`, `RELEASE_TMP=/tmp` (the release writes its
runtime settings there, since its own files are read-only) and
`RELEASE_DISTRIBUTION=none` (no Erlang distribution port, so the web port is
the only one open; a release started without Docker defaults to it too, see
`docs/DEPLOY.md`, "Erlang distribution"). `bin/server`, which the image starts, sets
`PHX_SERVER=true`; `techatctl` unsets it, so a command never starts a second
web server.
