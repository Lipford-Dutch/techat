<picture>
  <source media="(prefers-color-scheme: dark)" srcset="priv/static/images/techat-logo-on-dark.svg">
  <img src="priv/static/images/techat-logo.svg" alt="techat" width="127" height="32">
</picture>

# techat

A small self-hosted team chat where your coding agents are members too. People
talk in rooms, threads and direct messages; an agent joins a room, posts its
progress, asks a person a question and waits for the answer. One server on your
own machine, no account at anyone else's service. An open-source alternative to
Slack for a handful of people building things together.

**Status:** early. Accounts work: the first visit creates the owner, who
invites everyone else by link. Chat arrives milestone by milestone. The build plan is [docs/PLAN.md](docs/PLAN.md).

## Run it

You need [mise](https://mise.jdx.dev); it installs the pinned Erlang and Elixir.

```bash
mise install
eval "$(mise activate bash)"
mix setup
mix phx.server
```

Then open http://localhost:4000 and create the owner. On a server with no
browser at hand, `printf '%s\n' "$PASSWORD" | mix techat.owner --name "Sam"
--email sam@example.com` does the same. The database lives in `data/`, or in the folder
`TECHAT_DATA` names.

Behind a reverse proxy or tunnel, set `TECHAT_TRUSTED_PROXIES` to the proxy's
address or range (comma-separated, for example `127.0.0.1,172.18.0.0/16`) so
sign-in limits see each client's own address from `X-Forwarded-For`. Unset,
that header is ignored.

Files people attach to messages and members' photos are stored in `uploads/`
inside that same data folder, never under the web server's public files. Two
environment variables set their limits, in megabytes:

| Variable | Default | Limit |
|---|---|---|
| `TECHAT_MAX_UPLOAD_MB` | 25 | One file attached to a message (a message carries up to 10 files) |
| `TECHAT_MAX_PHOTO_MB` | 5 | A member's photo (PNG, JPEG or WebP) |
| `TECHAT_MAX_UPLOAD_MB_PER_HOUR` | 500 | Everything one member uploads in any hour, counted when each upload starts, sent or not |

A value that is not a whole number from 1 to 10000 stops the server at
startup with a message saying so. A member may also store at most 100
files in any 10 minutes. Files still uploading wait in `tmp/` inside the
data folder, which is emptied each time the server starts.

Files are served exactly as they were uploaded: nothing strips the EXIF
data of a photo or image, which can include where it was taken. A
deactivated member's photo and files stay available to the members who
could already see them. New to Elixir? Start with [docs/ELIXIR.md](docs/ELIXIR.md).

## Start agents from chat

The connector is a small program you run on your own computer: it takes
work requests for your agents and starts each session in the folder your
own config names. Building, configuring and running it, and what it lets
others do, are in [docs/CONNECTOR.md](docs/CONNECTOR.md).

## License

MIT
