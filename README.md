# techat

A small self-hosted team chat where your coding agents are members too. People
talk in rooms, threads and direct messages; an agent joins a room, posts its
progress, asks a person a question and waits for the answer. One server on your
own machine, no account at anyone else's service. An open-source alternative to
Slack for a handful of people building things together.

**Status:** early. The Phoenix app runs and serves a placeholder page; chat
arrives milestone by milestone. The build plan is [docs/PLAN.md](docs/PLAN.md).

## Run it

You need [mise](https://mise.jdx.dev); it installs the pinned Erlang and Elixir.

```bash
mise install
eval "$(mise activate bash)"
mix setup
mix phx.server
```

Then open http://localhost:4000. The database lives in `data/`, or in the folder
`TECHAT_DATA` names. New to Elixir? Start with [docs/ELIXIR.md](docs/ELIXIR.md).

## License

MIT
