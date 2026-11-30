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
that header is ignored. New to Elixir? Start with [docs/ELIXIR.md](docs/ELIXIR.md).

## License

MIT
