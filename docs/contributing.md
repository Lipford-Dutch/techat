# Contributing

techat is a small Phoenix LiveView app on SQLite, plus a connector written in
Go. It is a project for a small team, and the code favours what Phoenix
generates over anything clever.

## Where to start

- [Elixir for contributors](ELIXIR.md) is the guide for someone new to
  Elixir: the toolchain, the commands, where things live and the Phoenix
  habits the code uses.
- [`AGENTS.md`](https://github.com/Lipford-Dutch/techat/blob/main/AGENTS.md)
  in the repository holds the commands and the rules the project follows,
  for people and for coding agents alike.
- [The plan](PLAN.md) holds the feature matrix, the architecture and every
  decision made so far. Read it before adding a dependency: a new one needs
  its reason written there first.
- [Design](DESIGN.md) says how techat looks and talks. Anything a person sees
  follows it, and `assets/css/app.css` holds the values.

## The commands you use most

```bash
mise install             # the pinned Erlang, Elixir and Go
mix setup                # deps, database, Tailwind and esbuild
mix phx.server           # http://localhost:4000
mix test
mix format
(cd connector && go test ./...)   # the connector's tests
bash scripts/accept.sh   # the acceptance: gate plus live checks; CI runs this
```

Elixir and Erlang are not expected to be installed system-wide; `mise.toml`
pins the versions.

## The browser check

LiveView tests run no JavaScript, so anything a browser does (keys, scrolling,
uploads by drop and paste, focus, the theme, the service worker) is proved by
`scripts/browser-check.sh` instead. It builds what it needs itself, starts
the app on a free port with a scratch data folder, and drives Chromium
through Playwright for Python, run with `uvx`, so it needs only `uv` and the
pinned toolchain:

```bash
bash scripts/browser-check.sh               # ends: browser-check: ok, N of N checks
bash scripts/browser-check.sh --only typing # stop after the check named "…typing…"
```

It prints one line per check and fails on the first check that does not
pass, or when fewer checks ran than are defined. Every page it opens must
connect its LiveView, throw no error, log no console error, break no
Content-Security-Policy rule and request nothing from another host. Two
settings prove those last rules work, by breaking them on purpose on the
first page: `BROWSER_CHECK_INJECT_OUTSIDE_REQUEST=1` and
`BROWSER_CHECK_INJECT_CONSOLE_ERROR=1`. Each must make the check fail.

Notifications are sent to a stand-in push service the check runs on
loopback; the browser's own push service is never reached. On a failure the
screenshots stay in the scratch folder it prints. The `Browser` workflow
runs the same script on pull requests that change what the browser runs.
Anything new a browser does needs a check here.

## Working on these docs

The site you are reading is built from `docs/` by MkDocs. The guide pages are
written from what the app does, so check a claim against the code or a test
before you write it. To preview the site, `docs/README.md` in the repository
has the one command.
