# The documentation site

This folder is the source of the documentation site. The site is plain static
files, built by [MkDocs](https://www.mkdocs.org/) with the Material theme.
`mkdocs.yml` at the repository root lists the pages in order and sets the
look; `docs/stylesheets/techat.css` holds the colors and fonts, taken from
`DESIGN.md` and `assets/css/app.css`. This file itself is not part of the
site.

## Preview

From the repository root, with [uv](https://docs.astral.sh/uv/) installed:

```bash
uvx --with-requirements requirements-docs.txt mkdocs serve
```

It serves the site on http://127.0.0.1:8000 and rebuilds when a file changes.

## Check

The same build the `Docs` workflow runs on a pull request. It fails on a
broken link, a page missing from the navigation or a missing file:

```bash
uvx --with-requirements requirements-docs.txt mkdocs build --strict -d "$(mktemp -d)/site"
```

Leave out `-d` to build into `site/`, which git ignores.

## Where it is served

`mkdocs.yml` has no `site_url`, so every link in the built site is relative.
The result is static files that any web server can serve from a folder, at the
root of a host or under a path such as `/docs/`. Nothing publishes the site
automatically: whoever runs the public address builds it and copies `site/`
there.

## Notes for writers

- One top-level heading per page. Link to other pages with relative file
  paths (`../CONFIG.md`) and mkdocs turns them into the right addresses.
- A link to a file outside `docs/` goes to its GitHub address.
- Nothing may load from another host: no web fonts, no scripts, no images
  from elsewhere.
- `docs/design/` is not built (see `exclude_docs` in `mkdocs.yml`).
