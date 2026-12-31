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
uploads by drop and paste, focus, the theme, touch, reconnecting, the service
worker) is proved by
`scripts/browser-check.sh` instead. It builds what it needs itself, starts
the app on a free port with a scratch data folder, and drives Chromium
through Playwright for Python, run with `uvx`, so it needs only `uv` and the
pinned toolchain:

```bash
bash scripts/browser-check.sh               # ends: browser-check: ok, N of N checks
bash scripts/browser-check.sh --only typing # stop after the check named "…typing…"
```

It prints one line per check and fails on the first check that does not
pass, or when fewer checks ran than are defined. axe-core then reads every
page for accessibility faults, light and dark, wide and narrow. Every page it opens must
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

## Photos and thumbnails

- The **Attach photos** picker asks for `image/jpeg,image/png,image/gif,image/webp`,
  which should make Safari on an iPhone convert an HEIC photo to JPEG
  (WebKit bugs 239001 and 303803 report both ways). **Not yet checked on a
  real iPhone**: pick an HEIC photo with it on an iPhone and check that the
  message gets a JPEG (its preview appears, no HEIC refusal), then record the
  iOS version here.
- Thumbnails are made by `Techat.Uploads.Thumbnailer`, one at a time; the
  reasons a file has none are listed in `Techat.Uploads.Thumbnails`.
  `techatctl uploads thumbnails` makes what is missing.

## How changes are checked

Four workflows run on a pull request, each only when the pull request
touches the paths that matter to it, and the ones marked so only once the
pull request is out of draft:

| Workflow | What it runs | When |
|---|---|---|
| `CI` | `scripts/accept.sh` on Ubuntu: format, compile and tests with warnings as errors, the connector's tests, then the live checks | Every change (`main` requires it before a merge); not on a draft |
| `Browser` | `scripts/browser-check.sh` in Chromium | Changes under `assets/`, `lib/techat_web/`, `scripts/browser*` or its workflow; not on a draft |
| `Docker` | `scripts/docker-check.sh`: the image, compose, `techatctl`, backup and restore | Changes to the `Dockerfile`, `.dockerignore`, `compose.yml`, `mix.exs`, `mix.lock`, `VERSION`, `config/prod.exs`, `config/runtime.exs`, `rel/`, the release and backup code, the script or its workflow; not on a draft. Also `main` every Monday, without a cache, to notice a download that stopped working; when it fails it opens an issue |
| `Docs` | `mkdocs build --strict` | Changes under `docs/`, to `mkdocs.yml`, `requirements-docs.txt`, `README.md` or its workflow |

macOS is not run on pull requests. A maintainer starts `CI` by hand on a
branch (`gh workflow run CI --ref <branch>`), which adds a macOS run, once
before each release.

GitHub requires only the Ubuntu `CI` job before a merge into `main`. The rest
is up to the reviewer, who reads the whole diff, checks that the other
workflows passed and, for a change none of them covers, runs the scripts by
hand.

## Working on these docs

The site you are reading is built from `docs/` by MkDocs. The guide pages are
written from what the app does, so check a claim against the code or a test
before you write it. To preview the site, `docs/README.md` in the repository
has the one command.
