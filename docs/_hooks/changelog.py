"""Publish versioned releases from the repository changelog."""

import logging
import re
from pathlib import Path

log = logging.getLogger("mkdocs.techat")


def on_page_markdown(markdown, *, page, config, **kwargs):
    if page.file.src_uri != "changelog.md":
        return

    source = Path(config.docs_dir).parent / "CHANGELOG.md"
    try:
        sections = re.split(r"(?m)(?=^## )", source.read_text(encoding="utf-8"))
    except FileNotFoundError:
        # A partial site export can still link to releases. Strict builds fail.
        log.warning("CHANGELOG.md was not staged. Linking to GitHub releases.")
        return markdown

    releases = [
        section for section in sections
        if re.match(r"^## \d+\.\d+\.\d+$", section, re.MULTILINE)
    ]
    if not releases:
        log.warning("No versioned releases found in CHANGELOG.md.")
        return markdown
    return markdown + "\n" + "".join(releases)
