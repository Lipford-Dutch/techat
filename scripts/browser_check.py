"""The real-browser check, run by scripts/browser-check.sh against a server
on a scratch install. Drives Chromium with Playwright (or WebKit, with
`--engine webkit`): up to three people in
their own browser contexts, each page checked for a connected LiveView, no
uncaught error, no failed script, style or font, no Content-Security-Policy
violation and no request to another host. One line per check; the first
failure prints what the pages logged, saves screenshots and exits 1.

Every wait is on a condition, with a 10 second default.
"""

import argparse
import http.server
import json
import os
import pathlib
import re
import struct
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
import zlib
from datetime import datetime
from zoneinfo import ZoneInfo

import axe_playwright_python
from playwright.sync_api import expect, sync_playwright

# axe-core itself, as that package carries it: one script and no Node.
AXE = pathlib.Path(axe_playwright_python.__file__).with_name("axe.min.js")
TIMEOUT_MS = 10_000
PASSWORD = "browser check password"
expect.set_options(timeout=TIMEOUT_MS)
CHECKS = []


def check(name):
    """Registers a check; they run in the order they are written."""

    def register(fn):
        CHECKS.append((name, fn))
        return fn

    return register


class Failure(Exception):
    pass


class Skipped(Exception):
    """A check this engine cannot run: an engine limit, or an app problem named by its issue."""


def skip_in(run, engine, reason):
    """Skips the rest of the check when the run drives `engine`."""
    if run.engine == engine:
        raise Skipped(reason)


def ensure(condition, message):
    if not condition:
        raise Failure(message)


# --- people, pages and what every page must not do -----------------------


class Person:
    """One person in their own browser context (cookies, storage, zone)."""

    def __init__(self, run, key, name, email, **context_options):
        self.run, self.key, self.name, self.email = run, key, name, email
        self.context = run.browser.new_context(
            base_url=run.base, viewport={"width": 1280, "height": 800}, **context_options
        )
        run.watch_context(self.context)
        self.page = self.new_page()

    def new_page(self):
        page = self.context.new_page()
        self.run.watch(page, self.key)
        return page

    def goto(self, path, page=None):
        """Loads a page and waits for its LiveView to connect."""
        page = page or self.page
        page.goto(path)
        connected(page)
        return page


def connected(page):
    """The page's main LiveView reached the connected state."""
    page.locator("[data-phx-main].phx-connected").wait_for()


# Reports a Content-Security-Policy violation as a console error, which fails the check.
CSP_LISTENER = """
document.addEventListener("securitypolicyviolation", e =>
  console.error(`CSP violation: ${e.violatedDirective} blocked ${e.blockedURI}`))
"""

# Whether a LiveView navigation is under way: LiveView says so with
# phx:page-loading-start and -stop, and the page-load bar (topbar, a fixed
# <canvas> on <body>) shows 300 ms into one. axe/2 waits for it to end.
NAVIGATION_WATCH = """
window.__techatNavigating = false;
window.addEventListener("phx:page-loading-start", () => { window.__techatNavigating = true; });
window.addEventListener("phx:page-loading-stop", () => { window.__techatNavigating = false; });
"""

# A settled page: no navigation under way, no page-load bar on screen, and
# the main LiveView (when the page has one) connected.
SETTLED = """() => {
  if (window.__techatNavigating === true) return false;
  const bar = [...document.querySelectorAll("body > canvas")]
    .some(c => getComputedStyle(c).display !== "none");
  if (bar) return false;
  const main = document.querySelector("[data-phx-main]");
  return !main || main.classList.contains("phx-connected");
}"""

# Requests to the app go straight to it, never through a proxy from the environment.
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


class Run:
    def __init__(self, browser, base, scratch):
        self.browser, self.base, self.scratch = browser, base, scratch
        self.host = urllib.parse.urlsplit(base).netloc
        self.errors = []  # (who, text) for anything a page must not do
        self.logs = []  # every console line, for a failure's report
        self.pages = {}
        self.state = {}
        self.pending = {}  # request -> (who, when), until it finishes or fails

    def watch_context(self, context):
        """Every request from the context stays on this host; a CSP violation is an error."""
        context.set_default_timeout(TIMEOUT_MS)
        context.on("request", self.watch_request)
        context.add_init_script(CSP_LISTENER)
        context.add_init_script(NAVIGATION_WATCH)

    def watch(self, page, who):
        self.pages.setdefault(who, []).append(page)
        page.on("pageerror", lambda e: self.errors.append((who, f"uncaught: {e}")))
        page.on("console", lambda m: self.console(who, m))
        page.on("request", lambda r: self.pending.__setitem__(r, (who, time.monotonic())))
        page.on("requestfinished", lambda r: self.pending.pop(r, None))
        page.on("requestfailed", lambda r: self.request_failed(who, r))
        page.on("response", lambda r: self.response(who, r))
        page.on("dialog", lambda d: d.accept())  # a native dialog, should one ever open

    def console(self, who, message):
        text = message.text
        if "\U0001f4e1" in text:  # the dev server's own log, streamed to the page
            return
        self.logs.append(f"[{who}] {message.type}: {text}")
        if message.type != "error":
            return
        # WebKit logs an error when a page is left while the dev server's
        # live-reload socket is still opening; that socket is not the app's.
        if getattr(self, "engine", None) == "webkit" and "/phoenix/live_reload/" in text:
            return
        self.errors.append((who, f"console error: {text}"))

    def request_failed(self, who, request):
        self.pending.pop(request, None)
        if request.resource_type in ("script", "stylesheet", "font"):
            self.errors.append((who, f"failed {request.resource_type}: {request.url} {request.failure}"))

    def response(self, who, response):
        if response.request.resource_type in ("script", "stylesheet", "font", "image") and response.status >= 400:
            self.errors.append((who, f"{response.status} for {response.url}"))

    def watch_request(self, request):
        parts = urllib.parse.urlsplit(request.url)
        if parts.scheme in ("http", "https", "ws", "wss") and parts.netloc != self.host:
            self.errors.append(("browser", f"request to another host: {request.url}"))

    def clean(self):
        """Fails when any page did what no page may do."""
        if self.errors:
            raise Failure("; ".join(f"[{who}] {text}" for who, text in self.errors))


# --- the API, as an agent or a connector ----------------------------------


def api(run, method, path, token, body=None):
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(run.base + path, data=data, method=method)
    request.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        request.add_header("Content-Type", "application/json")
    try:
        with OPENER.open(request, timeout=30) as response:
            text = response.read().decode()
            return response.status, (json.loads(text) if text else None)
    except urllib.error.HTTPError as error:
        text = error.read().decode()
        raise Failure(f"{method} {path} answered {error.code}: {text}") from None


def mix_run(code):
    """Runs Elixir against the scratch install (the server keeps running)."""
    result = subprocess.run(
        ["mix", "run", "--no-start", "-e", code],
        capture_output=True,
        text=True,
        timeout=180,
    )
    if result.returncode != 0:
        raise Failure(f"mix run failed: {result.stdout}{result.stderr}")
    return result.stdout


# --- helpers for pages ------------------------------------------------------


def message_by_text(page, text):
    return page.locator("#messages > li", has_text=text)


def post(page, text, composer="#composer-body"):
    """Types into a composer and sends with Enter, waiting until it empties."""
    box = page.locator(composer)
    box.fill(text)
    box.press("Enter")
    expect(box).to_have_value("")


def account_menu(page, item):
    """Opens the account popover at the foot of the sidebar and picks one of its items."""
    menu = page.locator("#account-menu")
    if menu.get_attribute("open") is None:
        page.locator("#signed-in-member").click()
    expect(menu).to_have_attribute("open", "")
    page.locator("#account-menu > div").get_by_role("link", name=item).click()


def theme_button(page, name):
    """A theme button in the account popover, opened when it is closed."""
    if page.locator("#account-menu").get_attribute("open") is None:
        page.locator("#signed-in-member").click()
    return page.locator("#account-menu").get_by_role("button", name=name)


def confirm(page, trigger):
    """Clicks a control marked data-confirm and confirms in the styled dialog."""
    trigger.click()
    dialog = page.locator("#confirm-dialog")
    expect(dialog).to_have_attribute("open", "")
    page.locator("#confirm-dialog-confirm").click()
    expect(dialog).not_to_have_attribute("open", "")


def fill_registration(page, person):
    page.locator("#member_name").fill(person.name)
    page.locator("#member_email").fill(person.email)
    page.locator("#member_password").fill(PASSWORD)


# --- the checks -------------------------------------------------------------


# Before the owner exists, so it sits ahead of the setup check it guards.
@check("first run from another machine: /setup asks for the setup code and refuses a wrong one")
def setup_code_away(run):
    # The check runs on loopback, so the request says it was forwarded for
    # another address, as a tunnel on this machine would.
    far = Person(run, "far", "Far Away", "far@example.com",
                 extra_http_headers={"X-Forwarded-For": "203.0.113.9"})
    page = far.goto("/")
    expect(page).to_have_url(re.compile(r"/setup$"))
    expect(page.locator("#setup_code")).to_be_visible()
    expect(page.locator("#setup-code-field")).to_contain_text("docker compose logs techat")
    axe(page, "/setup with a setup code")
    page.locator("#setup_code").fill("not-the-code")
    fill_registration(page, far)
    page.get_by_role("button", name="Create the owner and sign in").click()
    expect(page.locator("#setup-form")).to_contain_text("That setup code is not right.")
    expect(page).to_have_url(re.compile(r"/setup$"))
    far.context.close()
    # The machine itself is asked for none.
    page = run.owner.goto("/")
    expect(page).to_have_url(re.compile(r"/setup$"))
    expect(page.locator("#setup_code")).to_have_count(0)


@check("first run: /setup creates the owner and signs them in")
def setup_owner(run):
    owner = run.owner
    page = owner.goto("/")
    expect(page).to_have_url(re.compile(r"/setup$"))
    fill_registration(page, owner)
    page.get_by_role("button", name="Create the owner and sign in").click()
    page.wait_for_url(re.compile(r"/rooms/general$"))
    connected(page)
    expect(page.locator("#signed-in-member")).to_contain_text(owner.name)
    self_tests(page)


@check("getting started: a new owner sees 0 of 4 in general; an invite ticks it to 1 of 4, live")
def getting_started(run):
    page = run.owner.goto("/rooms/general")
    expect(page.locator("#getting-started-count")).to_have_text("0 of 4 done")
    expect(page.locator("#getting-started-steps")).to_be_hidden()
    page.locator("#getting-started-toggle").click()
    steps = page.locator("#getting-started-steps")
    expect(steps).to_be_visible()
    expect(steps.get_by_role("link", name="Invite someone")).to_have_attribute("href", "/members")
    expect(steps.get_by_role("link", name="Add an agent")).to_have_attribute("href", "/agents?add=1")
    axe(page, "/rooms/general with getting started open")
    page.set_viewport_size({"width": 390, "height": 844})
    no_sideways_overflow(page, "/rooms/general with getting started open, 390px")
    page.set_viewport_size({"width": 1280, "height": 800})
    # A named invite made in another tab ticks the step on this one.
    other = run.owner.goto("/members", run.owner.new_page())
    other.locator("#invite-for").fill("Sam")
    other.locator("#create-invite").click()
    expect(other.locator("#new-link")).to_contain_text("Invite link for Sam")
    expect(other.locator("#invites li", has_text="For Sam")).to_contain_text("Member")
    link = other.locator("#new-link-url").input_value()
    other.close()
    expect(page.locator("#getting-started-count")).to_have_text("1 of 4 done")
    expect(page.locator('#getting-started-invite[data-done="true"]')).to_have_count(1)
    # The link greets whoever it was made for.
    stranger = run.browser.new_context(base_url=run.base)
    run.watch_context(stranger)
    joining = stranger.new_page()
    run.watch(joining, "stranger")
    joining.goto(link)
    connected(joining)
    expect(joining.locator("#invite-greeting")).to_have_text(f"{run.owner.name} invited you, Sam.")
    expect(joining.locator("#member_name")).to_have_value("Sam")
    stranger.close()


# What Tauri defines on every page the desktop app's webview shows, as a
# stand-in: `invoke` answers every command and keeps its name.
STUB_DESKTOP_APP = """
window.__invoked = [];
window.__TAURI_INTERNALS__ = {invoke: (cmd, args) => { window.__invoked.push(cmd); return Promise.resolve(null) }};
window.isTauri = true;
"""


@check("desktop app (stubbed): one test marks the page, notifications go to desktop_notify, the strip and Notifications say so")
def desktop_app_page(run):
    page = run.owner.new_page()
    page.add_init_script(STUB_DESKTOP_APP)
    run.owner.goto("/rooms/general", page)
    ensure(page.evaluate("document.documentElement.hasAttribute('data-desktop-app')"),
           "html[data-desktop-app] is not set in the app")
    # desktop.js hands the unread total to the app's one command for pages.
    page.wait_for_function("() => window.__invoked.includes('desktop_notify')")
    # The strip leaves out what there is nothing to do for in the app (the
    # DesktopApp hook): an owner with an invite made has 1 of 2.
    expect(page.locator("#getting-started-count")).to_have_text("1 of 2 done")
    expect(page.locator("#getting-started-notifications")).to_have_count(0)
    expect(page.locator("#getting-started-install")).to_have_count(0)
    run.owner.goto("/settings/notifications", page)
    expect(page.locator("#device-state")).to_contain_text("The desktop app shows notifications itself while it is open")
    ensure(page.evaluate("document.documentElement.hasAttribute('data-desktop-app')"),
           "html[data-desktop-app] is not set after navigating")
    page.close()
    # In a browser, neither.
    page = run.owner.goto("/rooms/general", run.owner.new_page())
    ensure(not page.evaluate("document.documentElement.hasAttribute('data-desktop-app')"),
           "html[data-desktop-app] is set in a browser")
    expect(page.locator("#getting-started-count")).to_have_text("1 of 4 done")
    page.close()


def self_tests(page):
    """What every page is checked for, proved by doing it on purpose: each
    environment variable makes this first room page do one thing no page may
    do, so the check must fail here. The outside request goes to a closed
    port on loopback, so nothing leaves the machine."""
    if os.environ.get("BROWSER_CHECK_INJECT_OUTSIDE_REQUEST") == "1":
        with page.expect_request(lambda r: "browser-check-outside" in r.url):
            page.evaluate("""() => {
              const img = new Image()
              img.src = "http://127.0.0.1:9/browser-check-outside.png"
              document.body.append(img) }""")
    if os.environ.get("BROWSER_CHECK_INJECT_CONSOLE_ERROR") == "1":
        with page.expect_console_message(lambda m: m.type == "error"):
            page.evaluate("() => console.error('browser-check self-test: an injected console error')")


@check("sign out, then a wrong password is refused and the right one signs in")
def sign_out_in(run):
    page = run.owner.page
    account_menu(page, "Sign out")
    page.wait_for_url(re.compile(r"/sign-in$"))
    connected(page)
    page.get_by_label("Email").fill(run.owner.email)
    page.get_by_label("Password").fill("not the password")
    page.get_by_role("button", name="Sign in").click()
    page.wait_for_url(re.compile(r"/sign-in$"))
    connected(page)
    # The refusal is at the form, right above the button, not a toast.
    refusal = page.locator("#sign-in-refusal")
    expect(refusal).to_have_text("That email and password do not match. Check both and try again.")
    expect(refusal).to_have_attribute("role", "alert")
    expect(page.locator("#flash-error")).to_have_count(0)
    expect(page.get_by_label("Email")).to_have_value(run.owner.email)
    above, button = box(refusal), box(page.get_by_role("button", name="Sign in"))
    ensure(0 <= button["y"] - (above["y"] + above["height"]) <= 16,
           f"the refusal is not right above the button: {above} then {button}")
    axe(page, "/sign-in with a refusal")
    page.get_by_label("Email").fill(run.owner.email)
    page.get_by_label("Password").fill(PASSWORD)
    page.get_by_role("button", name="Sign in").click()
    page.wait_for_url(re.compile(r"/rooms/general$"))
    connected(page)


def invite(run, person):
    """The owner makes an invite link; the person accepts it in their own context."""
    page = run.owner.goto("/members")
    page.locator("#create-invite").click()
    link = page.locator("#new-link-url").input_value()
    ensure(link.startswith(run.base + "/invite"), f"the invite link is {link!r}")
    joined = person.goto(link)
    fill_registration(joined, person)
    joined.get_by_role("button", name="Join and sign in").click()
    joined.wait_for_url(re.compile(r"/rooms/general$"))
    connected(joined)
    expect(joined.locator("#signed-in-member")).to_contain_text(person.name)


@check("an invite link is accepted in a second browser")
def invite_lee(run):
    invite(run, run.lee)


@check("a second invite for a third person")
def invite_kai(run):
    invite(run, run.kai)


ROOM = "/rooms/browser-check"


def join(person, path=ROOM):
    page = person.goto(path)
    page.locator("#composer-closed").get_by_role("button", name="Join room").click()
    expect(page.locator("#composer-body")).to_be_visible()
    return page


@check("rooms: create an open room; two others join it")
def create_room(run):
    page = run.owner.goto("/rooms/new")
    page.get_by_label("Name").fill("Browser check")
    page.get_by_role("button", name="Create room").click()
    page.wait_for_url(re.compile(ROOM + "$"))
    connected(page)
    expect(page.locator("#room-title")).to_contain_text("Browser check")
    run.state["room_id"] = page.locator("#messages").get_attribute("data-room-id")
    join(run.lee)
    join(run.kai)


@check("guests: a guest invited to one room sees one room, no Agents, Work, Members or Connections, and posts, replies and reacts")
def guest_one_room(run):
    page = run.owner.goto("/rooms/new")
    page.get_by_label("Name").fill("Guest check")
    page.get_by_role("button", name="Create room").click()
    page.wait_for_url(re.compile("/rooms/guest-check$"))
    connected(page)
    post(page, "welcome to the guest room")

    page = run.owner.goto("/members")
    page.get_by_label("Guest: sees only the rooms you choose").check()
    page.locator("#invite-rooms").get_by_label("Guest check").check()
    page.locator("#create-invite").click()
    expect(page.locator("#new-link")).to_contain_text("Guest invite link")
    link = page.locator("#new-link-url").input_value()
    expect(page.locator("#invites li", has_text="Guest of Guest check ·")).to_have_count(1)

    gail = Person(run, "gail", "Gail Guest", "gail@example.com")
    joined = gail.goto(link)
    expect(joined.locator("#invite-guest")).to_contain_text("You are invited as a guest of Guest check.")
    fill_registration(joined, gail)
    joined.get_by_role("button", name="Join and sign in").click()
    joined.wait_for_url(re.compile("/rooms/guest-check$"))
    connected(joined)

    # One room, and none of what a guest may not open.
    expect(joined.locator("#sidebar a[href^='/rooms/']")).to_have_count(1)
    for selector in ["#work-link", "#browse-rooms-link", "#new-room-link", "#agents-heading"]:
        expect(joined.locator(selector)).to_have_count(0)
    joined.locator("#signed-in-member").click()
    menu = joined.locator("#account-menu > div")
    for item in ["Agents", "Members", "Connections"]:
        expect(menu.get_by_role("link", name=item)).to_have_count(0)
    joined.locator("#signed-in-member").click()
    for path in ["/rooms", "/rooms/new", "/rooms/general", ROOM, "/agents", "/work", "/members", "/admin"]:
        status = gail.context.request.get(run.base + path).status
        ensure(status == 404, f"a guest opens {path} with {status}")

    # Post, reply in a thread, react; no pin.
    post(joined, "hello from the guest")
    welcome = message_by_text(joined, "welcome to the guest room")
    welcome.hover()
    expect(welcome.locator('button[aria-label="Pin"]')).to_have_count(0)
    welcome.get_by_role("link", name="Reply in thread").click()
    joined.wait_for_url(re.compile(r"/threads/\d+$"))
    post(joined, "a guest reply", composer="#thread-composer-body")
    expect(joined.locator("#thread-replies > li", has_text="a guest reply")).to_have_count(1)
    welcome.hover()
    welcome.locator('summary[aria-label="Add a reaction"]').click()
    welcome.get_by_role("group", name="Reactions").get_by_role("button", name="Thanks").click()
    expect(welcome.locator(".reaction")).to_have_count(1)

    # The owner sees who is reading.
    owner_page = run.owner.goto("/rooms/guest-check")
    expect(message_by_text(owner_page, "hello from the guest").locator(".role-badge")).to_have_text("guest")
    composer = owner_page.locator("#composer-body")
    composer.click()
    composer.press_sequentially("@Gail")
    suggestion = owner_page.locator("#mention-box-list [role=option]", has_text="Gail Guest")
    expect(suggestion.locator('[data-role="guest"]')).to_have_text("guest")
    composer.fill("")
    gail.context.close()
    # The next checks start from the shared room.
    run.owner.goto(ROOM)


@check("rooms: Enter sends, Shift+Enter makes a new line; it reaches another person live")
def post_enter(run):
    page, other = run.owner.page, run.lee.page
    box = page.locator("#composer-body")
    box.click()
    box.press_sequentially("first line")
    box.press("Shift+Enter")
    box.press_sequentially("second line")
    expect(box).to_have_value("first line\nsecond line")
    box.press("Enter")
    expect(box).to_have_value("")
    for p in (page, other):
        body = message_by_text(p, "first line").locator(".message-body")
        expect(body).to_have_count(1)
        ensure(
            "first line\nsecond line" in body.inner_text(),
            f"Shift+Enter did not make a line break: {body.inner_html()!r}",
        )


@check("rooms: an edit and a removal reach another person live")
def edit_delete(run):
    page, other = run.owner.page, run.lee.page
    post(page, "a message to edit")
    mine = message_by_text(page, "a message to edit")
    mine.hover()
    mine.get_by_role("button", name="Edit this message").click()
    edit = mine.locator("textarea")
    expect(edit).to_be_focused()
    edit.press("Escape")
    expect(mine.locator("textarea")).to_have_count(0)
    mine.hover()
    mine.get_by_role("button", name="Edit this message").click()
    expect(edit).to_be_focused()
    edit.fill("an edited message")
    edit.press("Enter")
    theirs = message_by_text(other, "an edited message")
    expect(theirs).to_contain_text("edited")
    mine = message_by_text(page, "an edited message")
    mine.hover()
    confirm(page, mine.get_by_role("button", name="Remove this message"))
    expect(message_by_text(other, "This message was removed.")).to_have_count(1)
    expect(message_by_text(other, "an edited message")).to_have_count(0)


@check("rooms: a blank message is refused and the text is kept")
def blank_refused(run):
    page = run.owner.page
    box = page.locator("#composer-body")
    box.fill("   ")
    box.press("Enter")
    expect(box).to_have_value("   ")
    page.get_by_role("button", name="Send", exact=True).click()
    expect(page.locator("#composer-error")).not_to_be_empty()
    expect(box).to_have_value("   ")
    box.fill("")


@check("composer: focused textarea has no outline of its own while its container shows the ring")
def composer_focus_ring(run):
    page = run.owner.page
    box = page.locator("#composer-body")
    box.focus()
    style = box.evaluate("""el => {
      const cs = getComputedStyle(el)
      const parent = getComputedStyle(el.parentElement)
      return {
        outlineStyle: cs.outlineStyle,
        outlineWidth: parseFloat(cs.outlineWidth) || 0,
        parentShadow: parent.boxShadow,
      }
    }""")
    ensure(
        style["outlineStyle"] == "none" or style["outlineWidth"] == 0,
        f"composer textarea drew its own outline: {style}",
    )
    ensure(
        style["parentShadow"] not in ("none", ""),
        f"composer container showed no focus ring: {style}",
    )


@check("rooms: Markdown renders; a link opens in a new tab with rel")
def markdown(run):
    page = run.owner.page
    post(page, "Some **bold**, some `code` and [a link](https://example.com/page)")
    body = message_by_text(page, "Some").last.locator(".message-body")
    expect(body.locator("strong")).to_have_text("bold")
    expect(body.locator("code")).to_have_text("code")
    link = body.locator("a")
    expect(link).to_have_attribute("href", "https://example.com/page")
    expect(link).to_have_attribute("target", "_blank")
    rel = link.get_attribute("rel") or ""
    ensure("noopener" in rel and "noreferrer" in rel, f"the link's rel is {rel!r}")


@check("rooms: code blocks and text share the single --measure width")
def reading_measure(run):
    page = run.owner.page
    long_line = "Measure check " + "word " * 40
    post(page, f"{long_line}\n\n```elixir\nx = 1 + 2\n```")
    item = message_by_text(page, "Measure check").last
    widths = item.evaluate(
        """el => {
            const col = el.querySelector('.message-measure');
            const pre = el.querySelector('.message-body pre');
            return {
                col: col ? col.getBoundingClientRect().width : 0,
                pre: pre ? pre.getBoundingClientRect().width : 0,
            };
        }"""
    )
    ensure(widths["col"] > 0 and widths["pre"] > 0, f"missing measure or code block: {widths}")
    ensure(
        abs(widths["pre"] - widths["col"]) <= 1.0,
        f"code block width ({widths['pre']}) != text column width ({widths['col']})",
    )


@check("rooms: no shortcut fires while the confirm dialog is open (/ stays put)")
def slash_in_dialog(run):
    page = run.owner.page
    post(page, "a message to keep")
    mine = message_by_text(page, "a message to keep")
    mine.hover()
    mine.get_by_role("button", name="Remove this message").click()
    dialog = page.locator("#confirm-dialog")
    expect(dialog).to_have_attribute("open", "")
    page.keyboard.press("/")
    page.wait_for_timeout(300)  # a navigation, had one started, has by now
    expect(page).to_have_url(re.compile(ROOM + "$"))
    expect(dialog).to_have_attribute("open", "")
    page.keyboard.press("Escape")
    expect(dialog).not_to_have_attribute("open", "")
    expect(mine).to_have_count(1)


@check("reactions: the palette adds a pill live for another person; the pill takes it off")
def reactions(run):
    page, other = run.owner.page, run.lee.page
    post(page, "a message to react to")
    theirs = message_by_text(other, "a message to react to")
    theirs.hover()
    picker = theirs.locator('summary[aria-label="Add a reaction"]')
    picker.click()
    choices = theirs.get_by_role("group", name="Reactions")
    expect(choices.get_by_role("button")).to_have_count(6)
    has_mask = """el => {
      const cs = getComputedStyle(el)
      const mask = cs.maskImage || cs.webkitMaskImage || "none"
      return mask !== "none" && mask !== ""
    }"""
    for i in range(6):
        btn = choices.get_by_role("button").nth(i)
        ensure(
            btn.locator("span").first.evaluate(has_mask),
            f"reaction palette button {i} icon has no mask-image",
        )
    # Escape closes the palette and gives focus back to its button.
    other.keyboard.press("Escape")
    expect(choices).to_be_hidden()
    expect(picker).to_be_focused()
    picker.click()
    choices.get_by_role("button", name="Agree").click()
    mine = message_by_text(page, "a message to react to")
    pill = mine.locator(".reaction", has_text="1")
    expect(pill).to_have_attribute("title", f"Agree: {run.lee.name}")
    expect(pill).to_have_attribute("aria-pressed", "false")
    ensure(
        pill.locator("span").first.evaluate(has_mask),
        "reaction pill icon has no mask-image",
    )
    pill.click()
    expect(mine.locator(".reaction")).to_have_attribute("aria-pressed", "true")
    expect(theirs.locator(".reaction")).to_have_text("2")
    theirs.locator(".reaction").click()
    mine.locator(".reaction").click()
    expect(theirs.locator(".reaction")).to_have_count(0)
    expect(mine.locator(".reaction")).to_have_count(0)


@check("quick switcher: Ctrl+K even in the composer; filter, arrows and Enter; Escape gives focus back")
def quick_switcher(run):
    page = run.owner.page
    dialog, q = page.locator("#quick-switcher"), page.locator("#quick-switcher-q")
    shown = page.locator("#quick-switcher-list [role=option]:not([hidden])")
    box = page.locator("#composer-body")
    box.click()
    box.press("ControlOrMeta+k")
    expect(dialog).to_have_attribute("open", "")
    expect(q).to_be_focused()
    q.press("Escape")
    expect(dialog).not_to_have_attribute("open", "")
    expect(box).to_be_focused()
    expect(box).to_have_value("")
    # The sidebar's button opens it too; arrows move the choice and wrap.
    page.locator("#quick-switcher-open").click()
    expect(dialog).to_have_attribute("open", "")
    ensure(shown.count() >= 2, f"the switcher lists {shown.count()} rooms")
    expect(shown.first).to_have_attribute("aria-selected", "true")
    q.press("ArrowDown")
    expect(shown.nth(1)).to_have_attribute("aria-selected", "true")
    expect(q).to_have_attribute("aria-activedescendant", shown.nth(1).get_attribute("id"))
    q.press("ArrowUp")
    q.press("ArrowUp")
    expect(shown.last).to_have_attribute("aria-selected", "true")
    q.fill("no room is called this")
    expect(shown).to_have_count(0)
    expect(page.locator("#quick-switcher-empty")).to_be_visible()
    q.fill("genera")
    expect(shown).to_have_count(1)
    expect(shown.first).to_have_attribute("aria-selected", "true")
    q.press("Enter")
    page.wait_for_url(re.compile("/rooms/general$"))
    connected(page)
    expect(page.locator("#quick-switcher")).not_to_have_attribute("open", "")
    page.keyboard.press("ControlOrMeta+k")
    page.locator("#quick-switcher-q").fill("browser")
    page.locator("#quick-switcher-q").press("Enter")
    page.wait_for_url(re.compile(ROOM + "$"))
    connected(page)


SEED_HISTORY = """
Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1000)
Techat.Release.start()
alias Techat.{Chat, Repo}
alias Techat.Accounts.{Member, Scope}
scope = Scope.for_member(Repo.get_by!(Member, email: "ada@example.com"))
{:ok, room} = Chat.create_room(scope, %{"name" => "History", "kind" => "open"})
for i <- 1..120, do: {:ok, _} = Chat.create_message(scope, room, %{"body" => "History message #{i}"})
"""

# 120 messages by Ada in a room Lee has joined and never read.
SEED_BACKLOG = """
Application.put_env(:techat, Techat.Chat.PostLimiter, per_member: 1000)
Techat.Release.start()
alias Techat.{Chat, Repo}
alias Techat.Accounts.{Member, Scope}
ada = Scope.for_member(Repo.get_by!(Member, email: "ada@example.com"))
lee = Scope.for_member(Repo.get_by!(Member, email: "lee@example.com"))
{:ok, room} = Chat.create_room(ada, %{"name" => "Backlog", "kind" => "open"})
{:ok, _} = Chat.join_room(lee, room.id)
for i <- 1..120, do: {:ok, _} = Chat.create_message(ada, room, %{"body" => "Backlog message #{i}"})
"""

# Message 100 of 700: too far back (more than 500) to load up to the newest.
SEED_FAR_BACK = """
Techat.Release.start()
alias Techat.{Chat, Repo}
alias Techat.Accounts.{Member, Scope}
scope = Scope.for_member(Repo.get_by!(Member, email: "ada@example.com"))
{:ok, room} = Chat.create_room(scope, %{"name" => "Far back", "kind" => "open"})
now = DateTime.utc_now()
rows = for i <- 1..700 do
  text = "Far back #{i}"
  %{room_id: room.id, author_id: scope.member.id, body: text, body_html: "<p>#{text}</p>", inserted_at: now, updated_at: now}
end
Repo.insert_all(Chat.Message, rows)
IO.puts(Repo.get_by!(Chat.Message, room_id: room.id, body: "Far back 100").id)
"""

SCROLLER = "#message-scroller"


def top_of(page, text):
    """Where a message's text sits on screen, in pixels from the top of the page."""
    body = message_by_text(page, text).first.locator(".message-body")
    return body.evaluate("el => el.getBoundingClientRect().top")


def at_bottom(page):
    return page.locator(SCROLLER).evaluate(
        "el => el.scrollHeight - el.scrollTop - el.clientHeight < 2"
    )


@check("history: a room with 120 messages opens at the newest")
def history_opens_newest(run):
    mix_run(SEED_HISTORY)
    page = run.owner.goto("/rooms/history")
    expect(page.locator("#messages > li")).to_have_count(50)
    expect(message_by_text(page, "History message 120")).to_be_in_viewport()
    ensure(at_bottom(page), "the room did not open scrolled to the newest message")


@check("history: scrolling up loads older pages and keeps the reading position")
def history_scroll_up(run):
    page = run.owner.page
    before = page.locator(SCROLLER).evaluate(
        """el => { el.scrollTop = 0
          return document.querySelector('#messages > li .message-body').getBoundingClientRect().top }"""
    )
    expect(page.locator("#messages > li")).to_have_count(100)
    after = top_of(page, "History message 71")
    ensure(abs(after - before) < 2, f"the view moved {after - before:.0f}px when older messages loaded")
    page.locator(SCROLLER).evaluate("el => { el.scrollTop = 0 }")
    expect(page.locator("#messages > li")).to_have_count(120)
    expect(page.locator("#room-start")).to_be_attached()


@check("history: a new message while scrolled up does not move the view")
def history_no_yank(run):
    page = run.owner.page
    page.locator(SCROLLER).evaluate("el => { el.scrollTop = el.scrollHeight / 2 }")
    anchor = "History message 60"
    message_by_text(page, anchor).scroll_into_view_if_needed()
    before = top_of(page, anchor)
    other = join(run.kai, "/rooms/history")
    post(other, "a message while you read")
    expect(message_by_text(page, "a message while you read")).to_have_count(1)
    page.wait_for_timeout(0)
    after = top_of(page, anchor)
    ensure(abs(after - before) < 2, f"a new message moved the view {after - before:.0f}px")
    expect(message_by_text(page, "a message while you read")).not_to_be_in_viewport()
    # It stays unread until the bottom is on screen again.
    badge = sidebar_link(page, "/rooms/history").locator("[id^=unread-]")
    expect(badge).to_contain_text("1")
    page.locator(SCROLLER).evaluate("el => { el.scrollTop = el.scrollHeight }")
    expect(badge).to_have_count(0)


@check("history: a link to a message far back opens there, and a reconnect does not move it")
def history_far_back(run):
    target_id = mix_run(SEED_FAR_BACK).strip().splitlines()[-1]
    run.state["far_back"] = target_id
    # A full page load: the browser joins holding the page as first rendered.
    page = run.owner.goto(f"/rooms/far-back?at={target_id}")
    target = page.locator(f"#message-{target_id}")
    for _ in range(2):
        expect(target).to_contain_text("Far back 100")
        expect(target).to_be_in_viewport()
        expect(page.locator("#room-not-latest")).to_be_attached()
        page.evaluate("liveSocket.disconnect()")
        expect(page.locator("[data-phx-main].phx-connected")).to_have_count(0)
        page.evaluate("liveSocket.connect()")
        connected(page)


@check("times: a message shows in the browser's time zone (Asia/Kolkata)")
def time_zone(run):
    page = run.lee.goto(ROOM)
    stamp = message_by_text(page, "first line").locator("time").first
    iso = stamp.get_attribute("datetime")
    zone = ZoneInfo("Asia/Kolkata")
    local = datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(zone)
    cycle = page.evaluate('() => Intl.DateTimeFormat(undefined, {hour: "numeric"}).resolvedOptions().hourCycle')
    if cycle in ("h11", "h12"):
        hour = local.hour % 12 or 12
        ampm = "AM" if local.hour < 12 else "PM"
        want = f"{hour}:{local.minute:02d} {ampm}"
    else:
        want = local.strftime("%H:%M")
    expect(stamp).to_have_text(want)
    title = stamp.get_attribute("title") or ""
    ensure(title.endswith(" IST"), f"the full time does not name the zone: {title!r}")


@check("times: 12-hour (en-US) and 24-hour (en-GB) clocks and Today day separator")
def clock_and_day_separator(run):
    cookies = run.owner.context.cookies()
    for locale, want_12h in (("en-US", True), ("en-GB", False)):
        ctx = run.browser.new_context(
            base_url=run.base,
            viewport={"width": 1280, "height": 800},
            timezone_id="America/New_York",
            locale=locale,
        )
        run.watch_context(ctx)
        try:
            ctx.add_cookies(cookies)
            page = ctx.new_page()
            run.watch(page, f"clock-{locale}")
            page.goto(ROOM)
            connected(page)
            expect(page.locator('#messages [role="separator"]').last).to_have_text("Today")
            stamp = message_by_text(page, "first line").locator("time").first
            iso = stamp.get_attribute("datetime")
            local = datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(
                ZoneInfo("America/New_York")
            )
            if want_12h:
                hour = local.hour % 12 or 12
                ampm = "AM" if local.hour < 12 else "PM"
                want = f"{hour}:{local.minute:02d} {ampm}"
            else:
                want = local.strftime("%H:%M")
            expect(stamp).to_have_text(want)
            title = stamp.get_attribute("title") or ""
            ensure(title.endswith((" EST", " EDT")), f"unexpected title for {locale}: {title!r}")
        finally:
            ctx.close()


def blur(page):
    page.evaluate(
        """() => { document.hasFocus = () => false; window.dispatchEvent(new Event('blur')) }"""
    )


def focus(page):
    page.evaluate("""() => { delete document.hasFocus; window.dispatchEvent(new Event('focus')) }""")


@check("unread: another person's badge, tab title and the New line")
def unread(run):
    room_id = run.state["room_id"]
    page = run.lee.goto("/rooms/general")
    owner = run.owner.goto(ROOM)
    post(owner, "unread one")
    post(owner, "unread two")
    badge = page.locator(f"#unread-{room_id}")
    expect(badge).to_contain_text("2")
    expect(page).to_have_title(re.compile(r"^\(2\) "))
    page.locator("#sidebar").get_by_role("link", name=re.compile("browser-check|Browser check")).click()
    page.wait_for_url(re.compile(ROOM + "$"))
    expect(page.locator("#new-line")).to_have_count(1)
    expect(page.locator("#messages > li", has=page.locator("#new-line"))).to_contain_text("unread one")
    expect(badge).to_have_count(0)
    expect(page).not_to_have_title(re.compile(r"^\("))


@check("unread: a room open in a window without focus is marked read on focus")
def read_on_focus(run):
    room_id = run.state["room_id"]
    page, owner = run.lee.page, run.owner.page
    blur(page)
    post(owner, "while you were away")
    expect(message_by_text(page, "while you were away")).to_have_count(1)
    expect(page.locator(f"#unread-{room_id}")).to_contain_text("1")
    expect(page).to_have_title(re.compile(r"^\(1\) "))
    focus(page)
    expect(page.locator(f"#unread-{room_id}")).to_have_count(0)
    expect(page).not_to_have_title(re.compile(r"^\("))


def scroll_to_end(page, badge):
    """Scrolls the list down until the room's badge goes (its end was seen)."""
    deadline = time.monotonic() + 10
    while badge.count() and time.monotonic() < deadline:
        page.locator(SCROLLER).evaluate("el => { el.scrollTop = el.scrollHeight }")
        page.wait_for_timeout(100)
    expect(badge).to_have_count(0)


@check("unread: a room with 120 unread opens at the New line and stays unread until its end")
def unread_backlog(run):
    mix_run(SEED_BACKLOG)
    page = run.lee.goto("/rooms/general")
    badge = sidebar_link(page, "/rooms/backlog").locator("[id^=unread-]")
    expect(badge).to_contain_text("99+")
    sidebar_link(page, "/rooms/backlog").click()
    page.wait_for_url(re.compile("/rooms/backlog$"))
    connected(page)
    expect(page.locator("#new-line")).to_be_in_viewport()
    expect(page.locator("#messages > li", has=page.locator("#new-line"))).to_contain_text("Backlog message 1")
    ensure(not at_bottom(page), "the room opened at its end")
    # Longer than the page waits to write what it read.
    page.wait_for_timeout(3500)
    expect(badge).to_contain_text("99+")
    scroll_to_end(page, badge)


@check("unread: messages that arrive while scrolled up stay unread; the pill counts them")
def unread_scrolled_up(run):
    page = run.lee.page
    badge = sidebar_link(page, "/rooms/backlog").locator("[id^=unread-]")
    pill = page.locator("#jump-to-latest")
    page.locator(SCROLLER).evaluate("el => { el.scrollTop = 0 }")
    expect(pill).to_be_visible()
    expect(pill).to_have_text("Jump to latest")
    owner = run.owner.goto("/rooms/backlog")
    for n in range(1, 4):
        post(owner, f"while Lee reads back {n}")
    expect(pill).to_have_text("3 new messages")
    expect(badge).to_contain_text("3")
    pill.click()
    expect(message_by_text(page, "while Lee reads back 3")).to_be_in_viewport()
    expect(badge).to_have_count(0)
    expect(pill).to_be_hidden()
    expect(pill).to_have_text("Jump to latest")
    # On a page of older messages the pill loads the newest.
    run.lee.goto(f"/rooms/far-back?at={run.state['far_back']}")
    expect(page.locator("#room-not-latest")).to_be_attached()
    page.locator(SCROLLER).evaluate("el => { el.scrollTop = 0 }")
    expect(pill).to_be_visible()
    pill.click()
    page.wait_for_url(re.compile("/rooms/far-back$"))
    expect(page.locator("#room-not-latest")).to_have_count(0)
    expect(message_by_text(page, "Far back 700")).to_be_in_viewport()


@check("mentions: @ opens the list, arrows and Enter pick, the chip renders, the count rises")
def mentions(run):
    page = run.owner.goto(ROOM)
    run.kai.goto("/rooms/general")
    box = page.locator("#composer-body")
    box.click()
    box.press_sequentially("@")
    options = page.locator("#mention-box-list [role=option]")
    expect(options).to_have_count(2)
    expect(box).to_have_attribute("aria-controls", "mention-box-list")
    for _ in range(2):
        if page.locator("#mention-box-list [aria-selected=true]").inner_text().startswith("Kai"):
            break
        box.press("ArrowDown")
    expect(page.locator("#mention-box-list [aria-selected=true]")).to_have_text("Kai Moss")
    box.press("Enter")
    expect(box).to_have_value("@Kai Moss ")
    expect(page.locator("#mention-box-list")).to_be_hidden()
    box.press_sequentially("please look")
    box.press("Enter")
    expect(box).to_have_value("")
    chip = message_by_text(page, "please look").locator(".mention")
    expect(chip).to_have_text("@Kai Moss")
    expect(run.kai.page.locator("#mentions-count")).to_contain_text("1")


@check("mentions page: live with two people; New, Mark all read and opening one lower the count; axe")
def mentions_page(run):
    kai = run.kai.goto("/mentions")
    ada = run.owner.goto(ROOM)
    post(ada, "@Kai Moss live on the mentions page")
    row = kai.locator("#mentions > li", has_text="live on the mentions page")
    expect(row).to_be_visible()
    expect(row.locator(".mention-new")).to_have_text("New")
    expect(kai.locator("#mentions > li").first).to_contain_text("live on the mentions page")
    axe(kai, "/mentions with a new mention")
    kai.locator("#mark-all-read").click()
    expect(row.locator(".mention-new")).to_have_count(0)
    expect(kai.locator("#mark-all-read")).to_have_count(0)
    expect(kai.locator("#mentions-count")).to_have_count(0)

    post(ada, "@Kai Moss open this one")
    row = kai.locator("#mentions > li", has_text="open this one")
    expect(row.locator(".mention-new")).to_have_text("New")
    expect(kai.locator("#mentions-count")).to_contain_text("1")
    row.get_by_role("link", name=re.compile("^Open in")).click()
    kai.wait_for_url(re.compile(r"/rooms/.+\?at=\d+$"))
    connected(kai)
    expect(kai.locator("#mentions-count")).to_have_count(0)


@check("mentions: '@Kai' or '@Ada' and Enter straight after a send picks the name, 40 rounds running")
def fast_mention(run):
    # A room of its own, so the 40 messages leave the check room's history
    # alone. Two people take turns, so neither posts fast enough to be
    # refused, and not Lee, whose typing signals the typing check counts on.
    page = run.owner.goto("/rooms/new")
    page.get_by_label("Name").fill("Fast mention")
    page.get_by_role("button", name="Create room").click()
    page.wait_for_url(re.compile("/rooms/fast-mention$"))
    connected(page)
    kai = join(run.kai, "/rooms/fast-mention")
    # Ada's page offers the members it was drawn with: draw it again with Kai in.
    page = run.owner.goto("/rooms/fast-mention")
    turns = [(page, "@Kai", "@Kai Moss "), (kai, "@Ada", "@Ada Owner ")]
    # The posting limit (30 in any 10 seconds) counts the current and the
    # previous 10-second window, so it looks back up to 20 seconds. Ada's
    # posts in the checks just before this one could share that span with
    # her 20 here, and the 31st is refused: its text stays in the box, the
    # "@Kai" typed after it follows a digit and opens no list. Let them pass.
    page.wait_for_timeout(21_000)
    for i in range(40):
        page, typed, picked = turns[i % 2]
        box = page.locator("#composer-body")
        options = page.locator("#mention-box-list [role=option]")
        box.click()
        box.fill(f"fast round {i}")
        box.press("Enter")
        # The box is read-only while the send is on its way; type the moment it is not.
        expect(box).to_be_editable()
        refused = page.locator("#composer-error").inner_text()
        ensure(refused.strip() == "", f"round {i}: the send was refused: {refused.strip()}")
        box.press_sequentially(typed)
        options.first.wait_for()
        box.press("Enter")
        expect(box).to_have_value(picked)
        expect(message_by_text(page, f"fast round {i}")).to_have_count(1)
        box.fill("")
    for page, _, _ in turns:
        half = page.locator("#messages > li .message-body", has_text=re.compile(r"^\s*@(Kai|Ada)\s*$"))
        ensure(half.count() == 0, "a half-typed mention was posted")
    # Twenty posts each count against Ada's and Kai's posting and typing
    # limits for two of their 10-second windows: let those pass, so the
    # checks after this one are not refused as too fast.
    page.wait_for_timeout(21_000)


@check("direct message: start one; it appears for the other person")
def direct_message(run):
    page = run.owner.goto("/direct/new")
    # One click on a person's row opens the conversation.
    page.locator("#direct-people li", has_text="Lee Park").get_by_role("button").click()
    page.wait_for_url(re.compile(r"/rooms/(?!browser-check)[^/]+$"))
    connected(page)
    post(page, "a direct hello")
    other = run.lee.page
    link = other.locator("#direct-list li", has_text="Ada Owner")
    expect(link).to_contain_text("1")
    link.get_by_role("link").click()
    expect(message_by_text(other, "a direct hello")).to_have_count(1)
    run.lee.goto(ROOM)


@check("direct message: closing hides it from the sidebar; a new message brings it back")
def direct_message_close_and_return(run):
    other = run.lee.page
    row = other.locator("#direct-list li", has_text="Ada Owner")
    expect(row).to_have_count(1)
    row.hover()
    row.get_by_role("button", name="Close this conversation").click()
    expect(other.locator("#direct-list li", has_text="Ada Owner")).to_have_count(0)
    # Ada is still on the DM page from direct_message(); posting brings it back for Lee.
    post(run.owner.page, "waking the direct message")
    reopened = other.locator("#direct-list li", has_text="Ada Owner")
    expect(reopened).to_have_count(1)
    # Read the message so Lee's unread count returns to zero for later checks.
    reopened.get_by_role("link").click()
    expect(message_by_text(other, "waking the direct message")).to_have_count(1)
    run.lee.goto(ROOM)


def kai_status(run):
    return run.owner.page.locator("#room-members li", has_text="Kai Moss").locator("[data-status]")


@check("presence: online, away after five idle minutes, back on activity")
def presence(run):
    run.owner.goto(ROOM)
    expect(kai_status(run)).to_have_attribute("data-status", "online")
    # The page's own clock jumps past the five idle minutes: no real wait.
    run.kai.context.clock.install()
    page = run.kai.goto(ROOM)
    run.kai.context.clock.fast_forward("05:31")
    expect(kai_status(run)).to_have_attribute("data-status", "away")
    page.mouse.move(200, 200)
    page.mouse.move(220, 240)
    expect(kai_status(run)).to_have_attribute("data-status", "online")


@check('typing: "is typing" shows for another person and clears')
def typing(run):
    page, other = run.owner.page, run.lee.page
    box = other.locator("#composer-body")
    box.click()
    box.press_sequentially("thinking")
    expect(page.locator("#typing")).to_have_text("Lee Park is typing")
    expect(page.locator("#typing")).to_have_text("")
    box.fill("")


def box(locator):
    return locator.bounding_box()


def focus_inside(page, selector):
    """Waits for focus to be inside the element (LiveView may move it a frame later)."""
    try:
        page.wait_for_function(f"() => !!document.activeElement?.closest({selector!r})")
        return True
    except Exception:  # noqa: BLE001 - the caller names what failed
        return False


@check("threads: reply in thread; the panel opens beside the room and takes focus")
def thread_open(run):
    page = run.owner.goto(ROOM)
    post(page, "a thread parent")
    parent = message_by_text(page, "a thread parent")
    parent_id = parent.get_attribute("data-message-id")
    run.state["thread"] = (parent_id, f"{ROOM}/threads/{parent_id}")
    parent.hover()
    parent.get_by_role("link", name="Reply in thread").click()
    page.wait_for_url(re.compile(f"/threads/{parent_id}$"))
    panel = page.locator("#thread-panel")
    expect(panel).to_be_visible()
    ensure(focus_inside(page, "#thread-panel"), "focus did not move into the thread panel")
    main, side = box(page.locator("#main")), box(panel)
    ensure(side["x"] >= main["x"] + main["width"] - 1, f"the panel is not beside the room: {main} {side}")
    post(page, "a first reply", composer="#thread-composer-body")
    expect(page.locator("#thread-replies > li", has_text="a first reply")).to_have_count(1)
    expect(run.lee.page.locator(f"#thread-link-{parent_id}")).to_contain_text("1 reply")


@check("threads: at 1100px with a thread open the room title stays visible")
def room_title_with_thread(run):
    page = run.owner.page
    old = page.viewport_size
    try:
        page.set_viewport_size({"width": 1100, "height": 800})
        title_text = page.locator("#room-title .truncate")
        expect(title_text).to_be_visible()
        rect = box(title_text)
        ensure(
            rect["width"] > 0,
            f"the room title text collapsed at 1100px with a thread open: {rect}",
        )
    finally:
        page.set_viewport_size(old)


# Enter pressed while an input method is composing (Japanese, Chinese,
# Korean...) picks the candidate; it must not send. The page gets the same
# events a browser's input method sends: compositionstart, then a keydown
# for Enter flagged isComposing.
COMPOSING_ENTER = """box => {
  box.dispatchEvent(new CompositionEvent("compositionstart", {bubbles: true, data: ""}))
  box.dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", code: "Enter", keyCode: 229,
    isComposing: true, bubbles: true, cancelable: true}))
  box.dispatchEvent(new CompositionEvent("compositionend", {bubbles: true, data: ""}))
  // Safari ends the composition first, so only the key code tells.
  box.dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", code: "Enter", keyCode: 229,
    bubbles: true, cancelable: true}))
}"""


@check("composer: Enter while an input method is composing sends nothing, in the room and the thread")
def composing(run):
    page = run.owner.page
    for composer, items in (("#composer-body", "#messages > li"), ("#thread-composer-body", "#thread-replies > li")):
        box = page.locator(composer)
        box.fill("composing, not sent")
        box.evaluate(COMPOSING_ENTER)
        expect(box).to_have_value("composing, not sent")
        # A real Enter afterwards sends: once it has arrived, the composing
        # Enter, had it sent, would have arrived before it.
        box.fill(f"sent after composing in {composer}")
        box.press("Enter")
        expect(page.locator(items, has_text=f"sent after composing in {composer}")).to_have_count(1)
        expect(page.locator(items, has_text="composing, not sent")).to_have_count(0)


@check('threads: "also send to the room" reaches the room for another person')
def thread_also_in_room(run):
    page = run.owner.page
    page.locator("#thread-also-in-room").check()
    post(page, "a reply for the room too", composer="#thread-composer-body")
    expect(message_by_text(run.lee.page, "a reply for the room too")).to_have_count(1)
    expect(page.locator("#thread-replies > li", has_text="a reply for the room too")).to_have_count(1)


@check("threads: Escape closes the panel and focus returns to the message")
def thread_escape(run):
    page = run.owner.page
    parent_id, _ = run.state["thread"]
    page.locator("#thread-composer-body").focus()
    page.keyboard.press("Escape")
    expect(page.locator("#thread-panel")).to_have_count(0)
    expect(page).to_have_url(re.compile(ROOM + "$"))
    expect(page.locator(f"#thread-link-{parent_id}")).to_be_focused()


@check("threads: the thread's address opens it on reload")
def thread_reload(run):
    _, path = run.state["thread"]
    page = run.owner.goto(path)
    expect(page.locator("#thread-panel")).to_be_visible()
    expect(page.locator("#thread-replies > li", has_text="a first reply")).to_have_count(1)


@check("threads: at 390px wide the panel opens over the room")
def thread_phone(run):
    page = run.owner.page
    page.set_viewport_size({"width": 390, "height": 844})
    try:
        panel = page.locator("#thread-panel")
        expect(panel).to_be_visible()
        side = box(panel)
        ensure(side["x"] < 20 and side["width"] > 340, f"the panel does not cover the room: {side}")
        ensure(panel.evaluate("el => getComputedStyle(el).position") == "fixed", "the panel is not over the room")
        page.locator("#thread-close").click()
        expect(panel).to_have_count(0)
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})


def shown(locator):
    """Waits until the element and every element around it are fully opaque."""
    locator.page.wait_for_function(
        """el => { for (let n = el; n; n = n.parentElement)
                     if (parseFloat(getComputedStyle(n).opacity) < 0.99) return false
                   return true }""",
        arg=locator.element_handle(),
    )


@check("touch (390px, no hover): a tap on a message shows its actions, and they work")
def touch_actions(run):
    context = run.browser.new_context(
        base_url=run.base, viewport={"width": 390, "height": 844}, has_touch=True, is_mobile=True
    )
    run.watch_context(context)
    try:
        page = context.new_page()
        run.watch(page, "touch")
        ensure(page.evaluate("() => matchMedia('(hover: none)').matches"), "the touch browser says it can hover")
        page.goto("/sign-in")
        connected(page)
        page.get_by_label("Email").fill(run.owner.email)
        page.get_by_label("Password").fill(PASSWORD)
        page.get_by_role("button", name="Sign in").click()
        page.wait_for_url(re.compile(r"/rooms/[^/]+$"))
        page.goto(ROOM)
        connected(page)
        parent = message_by_text(page, "a thread parent")
        parent.locator(".message-body").tap()
        reply = parent.get_by_role("link", name="Reply in thread")
        try:
            shown(reply)
        except Exception:  # noqa: BLE001 - said in a sentence below
            raise Failure("a tap on a message did not show its actions") from None
        reply.tap()
        page.wait_for_url(re.compile(r"/threads/\d+$"))
        expect(page.locator("#thread-panel")).to_be_visible()
    finally:
        context.close()


def png(width=8, height=6):
    """A small valid PNG, one color."""

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    rows = b"".join(b"\x00" + b"\xa3\x3b\x17" * width for _ in range(height))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(rows))
        + chunk(b"IEND", b"")
    )


def file_in_page(page, name, mime, data):
    """A DataTransfer holding one file, made in the page."""
    return page.evaluate_handle(
        """([name, mime, bytes]) => {
          const dt = new DataTransfer()
          dt.items.add(new File([new Uint8Array(bytes)], name, {type: mime}))
          return dt }""",
        [name, mime, list(data)],
    )


def chosen(page, name):
    return page.locator("#chosen-files li", has_text=name)


def uploaded(page, name):
    entry = chosen(page, name)
    expect(entry.locator("progress")).to_have_attribute("value", "100")
    return entry


@check("uploads: by the file picker, with progress; another person can download it")
def upload_picker(run):
    page = run.owner.goto(ROOM)
    with page.expect_file_chooser() as chooser:
        page.locator("#attach-button").click()
    chooser.value.set_files({"name": "notes.txt", "mimeType": "text/plain", "buffer": b"some notes\n"})
    uploaded(page, "notes.txt")
    page.locator("#composer-body").press("Enter")
    expect(page.locator("#chosen-files")).to_have_count(0)
    link = run.lee.page.locator("#messages a[download='notes.txt']")
    expect(link).to_have_count(1)
    ensure(link.get_attribute("href").startswith("/uploads/"), "the file does not download from this install")


@check("uploads: by dropping a file on the room")
def upload_drop(run):
    page = run.owner.page
    dt = file_in_page(page, "dropped.png", "image/png", png())
    page.dispatch_event("#message-scroller", "dragenter", {"dataTransfer": dt})
    page.dispatch_event("#message-scroller", "drop", {"dataTransfer": dt})
    uploaded(page, "dropped.png")
    post(page, "a dropped image")
    preview = message_by_text(run.lee.page, "a dropped image").get_by_role("button", name="Open dropped.png full size")
    expect(preview).to_be_visible()


@check("uploads: by pasting an image; the preview opens and Escape closes it")
def upload_paste(run):
    page, other = run.owner.page, run.lee.page
    dt = file_in_page(page, "pasted.png", "image/png", png(12, 9))
    page.locator("#composer-body").evaluate(
        "(el, dt) => el.dispatchEvent(new ClipboardEvent('paste', {clipboardData: dt, bubbles: true, cancelable: true}))",
        dt,
    )
    uploaded(page, "pasted.png")
    post(page, "a pasted image")
    preview = message_by_text(other, "a pasted image").get_by_role("button", name="Open pasted.png full size")
    expect(preview).to_be_visible()
    preview.click()
    dialog = other.locator("dialog[open]")
    expect(dialog).to_be_visible()
    other.keyboard.press("Escape")
    expect(dialog).to_have_count(0)


# A 1200 by 800 JPEG stored sideways (EXIF orientation 6), so it is shown
# 800 by 1200: its stored quarters are red, green, blue (bottom left) and
# white, so shown upright the top left is blue. Drawn by libvips, as hex.
PORTRAIT_JPEG = """
alias Vix.Vips.{Image, MutableImage, Operation}
block = fn w, h, [r, g, b] ->
  {:ok, i} = Operation.black(w, h, bands: 3)
  {:ok, i} = Operation.linear(i, [1.0, 1.0, 1.0], [r * 1.0, g * 1.0, b * 1.0])
  {:ok, i} = Operation.cast(i, :VIPS_FORMAT_UCHAR)
  i
end
join = fn a, b, d -> {:ok, j} = Operation.join(a, b, d); j end
top = join.(block.(600, 400, [255, 0, 0]), block.(600, 400, [0, 255, 0]), :VIPS_DIRECTION_HORIZONTAL)
bottom = join.(block.(600, 400, [0, 0, 255]), block.(600, 400, [255, 255, 255]), :VIPS_DIRECTION_HORIZONTAL)
{:ok, i} = Operation.copy(join.(top, bottom, :VIPS_DIRECTION_VERTICAL), interpretation: :VIPS_INTERPRETATION_sRGB)
{:ok, i} = Image.mutate(i, fn m -> MutableImage.set(m, "orientation", :gint, 6) end)
{:ok, bytes} = Image.write_to_buffer(i, ".jpg[Q=90,keep=exif]")
IO.puts(Base.encode16(bytes))
"""


@check("uploads: a portrait photo by Attach photos gets an upright thumbnail, no jump; the original only in the dialog; axe; 390px")
def upload_thumbnail(run):
    page, other = run.owner.goto(ROOM), run.lee.goto(ROOM)
    photo = bytes.fromhex(mix_run(PORTRAIT_JPEG).strip().splitlines()[-1])
    # The photo picker asks for the four image types, JPEG first.
    expect(page.locator("#attach-button-photo-input")).to_have_attribute(
        "accept", "image/jpeg,image/png,image/gif,image/webp")
    originals = []

    def watch(request):
        if re.search(r"/uploads/\d+$", request.url):
            originals.append(request.url)

    other.on("request", watch)
    with page.expect_file_chooser() as chooser:
        page.get_by_role("button", name="Attach photos").click()
    chooser.value.set_files({"name": "portrait.jpg", "mimeType": "image/jpeg", "buffer": photo})
    uploaded(page, "portrait.jpg")
    post(page, "a portrait photo")

    message = message_by_text(other, "a portrait photo")
    preview = message.get_by_role("button", name="Open portrait.jpg full size")
    expect(preview).to_be_visible()
    before = message.bounding_box()
    box = preview.bounding_box()
    ensure(round(box["width"]) == 240 and round(box["height"]) == 150, f"the preview box is {box}")
    thumb = preview.locator("img")
    expect(thumb).to_have_attribute("src", re.compile(r"^/uploads/\d+/thumbnail$"))
    expect(thumb).to_have_js_property("complete", True)
    size = thumb.evaluate("el => [el.naturalWidth, el.naturalHeight]")
    ensure(size == [480, 720], f"the thumbnail is {size}, not 480 by 720")
    corner = thumb.evaluate(
        """el => { const c = document.createElement('canvas'); c.width = el.naturalWidth; c.height = el.naturalHeight;
                   const g = c.getContext('2d'); g.drawImage(el, 0, 0);
                   return Array.from(g.getImageData(4, 4, 1, 1).data).slice(0, 3) }""")
    ensure(corner[2] > 180 and corner[0] < 80 and corner[1] < 80, f"the thumbnail is not upright: top left is {corner}")
    after = message.bounding_box()
    ensure(abs(after["height"] - before["height"]) < 1, f"the message moved when the thumbnail came: {before} then {after}")
    other.remove_listener("request", watch)
    ensure(originals == [], f"the room fetched the original: {originals}")

    preview.click()
    dialog = other.locator("dialog[open]")
    expect(dialog).to_be_visible()
    original = dialog.locator("img")
    expect(original).to_have_attribute("src", re.compile(r"^/uploads/\d+$"))
    expect(original).to_have_js_property("complete", True)
    ensure(original.evaluate("el => [el.naturalWidth, el.naturalHeight]") == [800, 1200],
           "the dialog does not show the original upright")
    axe(other, "the room with the image dialog open")
    href = dialog.get_by_role("link", name="Download").get_attribute("href")
    ensure(href == original.get_attribute("src"), f"Download gets {href}, not the original")
    download = other.request.get(run.base + href)
    ensure(download.status == 200 and download.headers["content-type"] == "image/jpeg"
           and download.body()[:2] == b"\xff\xd8", "Download did not get the original JPEG")
    other.keyboard.press("Escape")
    expect(dialog).to_have_count(0)
    axe(page, "the room's composer with Attach photos")

    other.set_viewport_size({"width": 390, "height": 844})
    try:
        other = run.lee.goto(ROOM)
        expect(message_by_text(other, "a portrait photo")
               .get_by_role("button", name="Open portrait.jpg full size").locator("img")).to_be_visible()
        no_sideways_overflow(other, "the room with a photo, 390px")
    finally:
        other.set_viewport_size({"width": 1280, "height": 800})


@check("uploads: an oversize file is refused with the limit named")
def upload_oversize(run):
    page = run.owner.page
    with page.expect_file_chooser() as chooser:
        page.locator("#attach-button").click()
    big = b"x" * 1_200_000
    chooser.value.set_files({"name": "big.bin", "mimeType": "application/octet-stream", "buffer": big})
    expect(chosen(page, "big.bin")).to_contain_text("Upload is over 1 MB. Try a smaller file.")
    page.get_by_role("button", name="Remove big.bin").click()
    expect(page.locator("#chosen-files")).to_have_count(0)


@check("uploads: a profile photo is set and shown; one that fails to load shows the initials")
def profile_photo(run):
    page = run.lee.goto("/profile")
    page.locator("#photo-form input[type=file]").set_input_files(
        {"name": "me.png", "mimeType": "image/png", "buffer": png(32, 32)}
    )
    expect(page.locator("#photo-entry progress")).to_have_attribute("value", "100")
    page.get_by_role("button", name="Save photo").click()
    expect(page.locator("#signed-in-member img")).to_have_attribute("src", re.compile(r"^/photos/"))
    expect(page.locator("#signed-in-member img")).to_have_js_property("complete", True)
    ensure(page.locator("#signed-in-member img").evaluate("el => el.naturalWidth") > 0, "the photo did not load")
    skip_in(run, "webkit", "a photo request page.route aborts never ends in Playwright's WebKit: the <img> "
            "gets neither load nor error, while the same 404 errors at once without the route")
    # A photo that fails to load gives way to the initials under it.
    page.route("**/photos/*", lambda route: route.abort())
    page = run.lee.goto("/profile")
    expect(page.locator("#signed-in-member img")).to_have_count(0)
    expect(page.locator("#signed-in-member [data-initials]")).to_contain_text("LP")
    page.unroute("**/photos/*")
    # The browser logs each request this check made fail; those are expected.
    run.errors = [e for e in run.errors if not (e[0] == "lee" and "net::ERR_FAILED" in e[1])]
    run.lee.goto(ROOM)


@check("search: the / key opens search with its box focused; a result opens the room at the message")
def search(run):
    page = run.owner.goto(ROOM)
    page.locator("#room-title").click()
    page.keyboard.press("/")
    page.wait_for_url(re.compile(r"/search$"))
    expect(page.locator("#search-q")).to_be_focused()
    page.keyboard.type("dropped")
    page.keyboard.press("Enter")
    result = page.locator("#results > li").first
    expect(result).to_contain_text("a dropped image")
    message_id = result.get_attribute("id").removeprefix("result-")
    result.get_by_role("link", name=re.compile("Open in room")).click()
    page.wait_for_url(re.compile(rf"{ROOM}\?at={message_id}$"))
    target = page.locator(f"#message-{message_id}")
    expect(target).to_be_in_viewport()
    expect(target).to_have_class(re.compile("search-hit"))
    page.keyboard.press("/")
    page.wait_for_url(re.compile(r"/search$"))
    expect(page.locator("#search-q")).to_be_focused()


@check("search: results strip raw Markdown and tables, show count, and filter without words")
def search_markdown_and_filters(run):
    page = run.owner.goto(ROOM)
    post(page, "**Boldneedle** summary\n\n| Col A | Col B |\n|---|---|\n| alpha | beta |")
    page = run.owner.goto("/search?q=boldneedle")
    expect(page.locator("#search-count")).to_contain_text("1 result")
    body = page.locator("#results > li .message-body").first
    expect(body.locator("mark")).to_contain_text("Boldneedle")
    text = body.inner_text()
    ensure("**" not in text, f"raw bold markers leaked into search result: {text!r}")
    ensure("|---|" not in text, f"raw table syntax leaked into search result: {text!r}")
    ensure("Col A" in text, f"table cell text missing from search result: {text!r}")
    # Choosing a room with no words runs the search immediately.
    page = run.owner.goto("/search")
    page.locator("#search-room").select_option(value=ROOM.removeprefix("/rooms/"))
    page.wait_for_url(re.compile(r"/search\?room="))
    expect(page.locator("#search-count")).to_be_visible()
    expect(page.locator("#results > li").first).to_be_visible()


@check("room header: opening one popover closes the other, by keyboard as by mouse")
def header_popovers(run):
    page = run.owner.goto(ROOM)
    members, settings = "#room-members", "#room-settings"
    for first, second in ((members, settings), (settings, members)):
        page.locator(f"{first} > summary").focus()
        page.keyboard.press("Enter")
        expect(page.locator(first)).to_have_attribute("open", "")
        page.locator(f"{second} > summary").focus()
        page.keyboard.press("Enter")
        expect(page.locator(second)).to_have_attribute("open", "")
        expect(page.locator(first)).not_to_have_attribute("open", "")
        page.keyboard.press("Escape")
        expect(page.locator(second)).not_to_have_attribute("open", "")
    page.locator(f"{members} > summary").click()
    page.locator(f"{settings} > summary").click()
    expect(page.locator(settings)).to_have_attribute("open", "")
    expect(page.locator(members)).not_to_have_attribute("open", "")
    page.keyboard.press("Escape")


@check("room header: a pinned message shows its Pinned label and plain-text entry in Pinned")
def pinned_label_and_popover(run):
    page = run.owner.goto(ROOM)
    post(page, "**Pinned bold** and [a link](https://example.test/pin)")
    item = message_by_text(page, "Pinned bold").last
    item.hover()
    item.get_by_role("button", name="Pin").click()
    expect(item.locator(".pinned-label")).to_contain_text("Pinned")
    page.locator("#room-pins > summary").click()
    pins = page.locator("#room-pins")
    expect(pins).to_contain_text("Pinned bold and a link")
    expect(pins).to_contain_text("Ada Owner")
    text = pins.inner_text()
    ensure("**" not in text and "[" not in text, f"raw Markdown in Pinned popover: {text!r}")
    pins.get_by_role("button", name="Unpin").first.click()
    expect(item.locator(".pinned-label")).to_have_count(0)


@check("room header: Cancel in the confirm dialog keeps Room settings open, focus on Leave room")
def confirm_cancel_in_popover(run):
    page = run.owner.goto(ROOM)
    page.locator("#room-settings > summary").click()
    leave = page.locator("#room-settings").get_by_role("button", name="Leave room")
    leave.click()
    dialog = page.locator("#confirm-dialog")
    expect(dialog).to_have_attribute("open", "")
    page.locator("#confirm-dialog-cancel").click()
    expect(dialog).not_to_have_attribute("open", "")
    expect(page.locator("#room-settings")).to_have_attribute("open", "")
    expect(leave).to_be_visible()
    expect(leave).to_be_focused()
    page.keyboard.press("Escape")
    expect(page.locator("#room-settings")).not_to_have_attribute("open", "")
    expect(page.locator("#composer-body")).to_be_visible()  # still in the room


@check("room header: at 320px wide each popover stays inside the window")
def header_popovers_narrow(run):
    page = run.owner.page
    page.set_viewport_size({"width": 320, "height": 640})
    try:
        page = run.owner.goto(ROOM)
        for selector in ("#room-members", "#room-settings"):
            page.locator(f"{selector} > summary").click()
            panel = page.locator(f"{selector} > [role=dialog]")
            expect(panel).to_be_visible()
            page.wait_for_timeout(0)
            edges = panel.evaluate("el => { const r = el.getBoundingClientRect(); return [r.left, r.right] }")
            ensure(edges[0] >= 0 and edges[1] <= 320, f"the {selector} popover runs from {edges[0]:.0f} to {edges[1]:.0f}px in a 320px window")
            page.keyboard.press("Escape")
            no_sideways_overflow(page, f"the room with {selector} open")
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})


@check("agents: add an agent; its token shows once")
def add_agent(run):
    page = run.owner.goto("/agents")
    page.get_by_label("Agent name").fill("Builder")
    page.get_by_role("button", name="Add agent").click()
    token = page.locator("#new-token-value").input_value()
    ensure(token.startswith("tca_"), f"the token shown is {token!r}")
    run.state["token"] = token
    agent = page.locator("#my-agents li", has_text="Builder")
    run.state["agent_id"] = agent.get_attribute("id").removeprefix("agent-")
    # Connect it: tick a room, then copy the Claude Code command, token and all.
    panel = page.locator("#connect-panel")
    expect(panel.get_by_role("heading", name="Connect Builder")).to_be_visible()
    room = panel.locator("#connect-rooms label", has_text="Browser check").locator("input")
    room.check()
    expect(room).to_be_checked()
    expect(page.locator("#flash-info")).to_contain_text("Builder was added to Browser check.")
    allow_clipboard(run, run.owner.context)
    snippet = page.locator("#connect-snippet-claude").input_value()
    ensure(token in snippet and "/mcp" in snippet, f"the command is {snippet!r}")
    panel.get_by_role("button", name="Copy").click()
    expect(panel.locator("#connect-copied")).to_be_visible()
    copied = clipboard_text(run, page)
    ensure(copied == snippet, f"the clipboard holds {copied!r}")
    panel.get_by_role("button", name="Codex").click()
    expect(page.locator("#connect-snippet-codex")).to_have_value(re.compile("codex mcp add techat"))
    axe(page, "/agents with the connect panel")
    page.set_viewport_size({"width": 390, "height": 844})
    no_sideways_overflow(page, "/agents with the connect panel, 390px")
    page.set_viewport_size({"width": 1280, "height": 800})
    page = run.owner.goto("/agents")
    expect(page.locator("#new-token-box")).to_have_count(0)
    page = run.owner.goto(f"/agents/{run.state['agent_id']}")
    expect(page.locator("#connect-rooms label", has_text="Browser check").locator("input")).to_be_checked()
    expect(page.locator("#connect-snippet-claude")).to_have_value(re.compile("YOUR_TOKEN"))


def line_end(run):
    """The key to the end of a line in a text box: End, but Cmd+Right in
    WebKit on a Mac, where End does not move the caret."""
    return "Meta+ArrowRight" if run.engine == "webkit" and sys.platform == "darwin" else "End"


def allow_clipboard(run, context):
    """Lets pages copy and the check read the clipboard. WebKit has no such
    permissions to grant: a copy in a click is allowed there already."""
    if run.engine != "webkit":
        context.grant_permissions(["clipboard-read", "clipboard-write"])


def clipboard_text(run, page):
    """What is on the clipboard. WebKit refuses navigator.clipboard.readText()
    to a page, so there it is pasted into a field made for it and read back."""
    if run.engine != "webkit":
        return page.evaluate("() => navigator.clipboard.readText()")
    page.evaluate("""() => {
      const area = document.createElement("textarea")
      area.id = "check-paste"
      area.style.cssText = "position: fixed; left: 0; top: 0; width: 4px; height: 4px; opacity: 0.01"
      document.body.appendChild(area)
      area.focus()
    }""")
    page.keyboard.press("Meta+V" if sys.platform == "darwin" else "Control+V")
    return page.evaluate("""() => {
      const area = document.getElementById("check-paste")
      const text = area.value
      area.remove()
      return text
    }""")


# Makes the page's clipboard refuse every write: the Clipboard API rejects,
# as a browser does without permission, and execCommand("copy") does nothing.
REFUSE_CLIPBOARD = """() => {
  navigator.clipboard.writeText = () =>
    Promise.reject(new DOMException("Write permission denied.", "NotAllowedError"))
  document.execCommand = () => false
}"""

COPY_BY_HAND = "Press Ctrl+C or Cmd+C to copy."


@check("copy (#136): Copy says Copied only when the text is on the clipboard, and never throws")
def copy_refused(run):
    page = run.owner.goto(f"/agents/{run.state['agent_id']}")
    field = page.locator("#connect-snippet-claude")
    snippet = field.input_value()
    copy = page.locator("#connect-copy")
    note = page.locator("#connect-copied")
    # Without the clipboard-write permission the Clipboard API is refused;
    # the fallback copies or the note asks for the keys, and nothing is
    # thrown (an uncaught error fails the check).
    run.owner.context.clear_permissions()
    copy.click()
    expect(note).to_be_visible()
    expect(note).to_have_text(re.compile(r"^\s*(Copied\.|" + re.escape(COPY_BY_HAND) + r")\s*$"))
    # Refused both ways: the sentence, and the command selected to copy by hand.
    page.evaluate(REFUSE_CLIPBOARD)
    copy.click()
    expect(note).to_have_text(COPY_BY_HAND)
    expect(note).to_have_attribute("data-copied", "false")
    expect(field).to_be_focused()
    selected = field.evaluate("el => el.value.slice(el.selectionStart, el.selectionEnd)")
    ensure(selected == snippet, f"the selected text is {selected!r}")
    # Allowed: the clipboard holds the command and the note says Copied.
    page = run.owner.goto(f"/agents/{run.state['agent_id']}")
    allow_clipboard(run, run.owner.context)
    page.locator("#connect-copy").click()
    expect(page.locator("#connect-copied")).to_have_text("Copied.")
    copied = clipboard_text(run, page)
    ensure(copied == snippet, f"the clipboard holds {copied!r}")


@check("agents: a post through the API shows live with the badge, work label and ring")
def agent_post(run):
    page = run.lee.goto(ROOM)
    api(run, "POST", "/api/rooms/browser-check/messages", run.state["token"],
        {"body": "Build 42 is green.", "work_label": "techat-ci"})
    message = message_by_text(page, "Build 42 is green.")
    expect(message.locator(".agent-badge")).to_be_visible()
    expect(message.locator(".work-label")).to_contain_text("techat-ci")
    ring = message.locator(".ring-secondary")
    expect(ring).to_be_visible()
    shadow = ring.evaluate("el => getComputedStyle(el).boxShadow")
    ensure(shadow not in ("", "none"), "the agent's avatar has no ring")


@check('agents: a question shows "Waiting on you"; an answer in the thread turns it "Answered"')
def agent_question(run):
    page = run.owner.goto(ROOM)
    _, question = api(run, "POST", "/api/rooms/browser-check/questions", run.state["token"],
                      {"body": "Merge PR 42 now?"})
    card = page.locator(f"#question-{question['message_id']}")
    expect(card).to_contain_text("Waiting on you")
    expect(card).to_have_attribute("data-question", "waiting")
    card.get_by_role("link", name="Answer in thread").click()
    expect(page.locator("#thread-panel")).to_be_visible()
    post(page, "Yes, merge it.", composer="#thread-composer-body")
    expect(card).to_have_attribute("data-question", "answered")
    expect(card).to_contain_text("Answered")
    _, answer = api(run, "GET", f"/api/questions/{question['id']}", run.state["token"])
    ensure(answer["status"] == "answered", f"the API says {answer['status']}")
    page.locator("#thread-close").click()


@check("agents: a message's start action opens the chooser, focused; Escape closes it")
def agent_chooser(run):
    page = run.owner.goto(ROOM)
    message = message_by_text(page, "Build 42 is green.")
    message.hover()
    message.get_by_role("button", name="Ask an agent to start work on this message").click()
    chooser = page.locator("#agent-chooser")
    expect(chooser).to_be_visible()
    expect(chooser.locator("input[type=radio]").first).to_be_focused()
    page.keyboard.press("Escape")
    expect(chooser).to_have_count(0)


@check('agents: picking an agent from the @ list shows "Ask to start" at once')
def pick_shows_start(run):
    page = run.owner.goto(ROOM)
    box = page.locator("#composer-body")
    start = page.locator("#composer-start")
    expect(start).to_be_hidden()
    box.click()
    box.press_sequentially("@Bui")
    expect(page.locator("#mention-box-list [role=option]")).to_have_count(1)
    box.press("Enter")
    expect(box).to_have_value("@Builder ")
    expect(start).to_be_visible()
    box.fill("")


@check('agents: "Ask to start" queues work; the status goes queued, started, finished live')
def ask_to_start(run):
    profile = run.owner.goto("/settings/tokens")
    profile.get_by_label("Connector name").fill("Browser check connector")
    profile.get_by_role("button", name="Make a connector token").click()
    connector = profile.locator("#new-connector-token").input_value()
    ensure(connector.startswith("tcc_"), f"the connector token is {connector!r}")
    run.state["connector"] = connector
    page = run.owner.goto(ROOM)
    box = page.locator("#composer-body")
    start = page.locator("#composer-start")
    box.fill("")
    box.press_sequentially("@Builder run the tests")
    expect(start).to_be_visible()
    start.click()
    expect(box).to_have_value("")
    status = message_by_text(page, "run the tests").locator("[id^=work-request-]")
    expect(status).to_have_attribute("data-status", "queued")
    sidebar_agent = page.locator(f"#sidebar-agent-{run.state['agent_id']}")
    expect(sidebar_agent).to_have_attribute("data-agent-state", "queued")
    _, work = api(run, "GET", "/api/connector/work?wait=0", connector)
    claim = {"claim": work["claim"]}
    # An edit open on the message keeps its form and text through the
    # status change that redraws it.
    message = message_by_text(page, "run the tests")
    message.locator("button[phx-click=edit]").click()
    edit = message.locator("textarea[id^=edit-body-]")
    expect(edit).to_be_focused()
    edit.press(line_end(run))
    edit.press_sequentially(" again")
    api(run, "POST", f"/api/connector/work/{work['id']}/started", connector, claim)
    expect(status).to_have_attribute("data-status", "started")
    expect(edit).to_have_value("@Builder run the tests again")
    edit.press("Escape")
    expect(edit).to_have_count(0)
    expect(sidebar_agent).to_have_attribute("data-agent-state", "working")
    expect(sidebar_agent.get_by_role("link", name="Builder, working")).to_be_visible()
    api(run, "POST", f"/api/connector/work/{work['id']}/finished", connector, {**claim, "exit_status": 0})
    expect(status).to_have_attribute("data-status", "finished")
    expect(sidebar_agent).to_have_attribute("data-agent-state", "idle")


@check("agents: an edit open on a message with work keeps its text and saves through started, progress and finished")
def edit_through_work(run):
    # #84 item 4, #139: each status change redraws the message; the edit box
    # stays, with what was typed, and the edit still saves.
    connector = run.state["connector"]
    page = run.owner.goto(ROOM)
    box = page.locator("#composer-body")
    start = page.locator("#composer-start")
    box.fill("")
    box.press_sequentially("@Builder lint the docs")
    expect(start).to_be_visible()
    start.click()
    expect(box).to_have_value("")
    message = message_by_text(page, "lint the docs")
    status = message.locator("[id^=work-request-]")
    expect(status).to_have_attribute("data-status", "queued")
    _, work = api(run, "GET", "/api/connector/work?wait=0", connector)
    claim = {"claim": work["claim"]}
    message.hover()
    message.get_by_role("button", name="Edit this message").click()
    edit = message.locator("textarea[id^=edit-body-]")
    expect(edit).to_be_focused()
    edit.press(line_end(run))
    typed = "@Builder lint the docs"
    steps = [
        ("started", lambda: api(run, "POST", f"/api/connector/work/{work['id']}/started", connector, claim)),
        ("started", lambda: api(
            run, "POST", f"/api/connector/work/{work['id']}/progress", connector,
            {**claim, "message": "Reading the guide"},
        )),
        ("finished", lambda: api(
            run, "POST", f"/api/connector/work/{work['id']}/finished", connector,
            {**claim, "exit_status": 0},
        )),
    ]
    for n, (expected, change) in enumerate(steps, 1):
        word = f" step{n}"
        edit.press_sequentially(word)
        typed += word
        change()
        expect(status).to_have_attribute("data-status", expected)
        if n == 2:
            expect(status).to_contain_text("Reading the guide")
        expect(edit).to_have_value(typed)
    edit.press("Enter")
    expect(edit).to_have_count(0)
    saved = message_by_text(page, typed)
    expect(saved).to_contain_text("edited")
    expect(saved.locator("[id^=work-request-]")).to_have_attribute("data-status", "finished")


@check("agents & work: Work tabs, Retry, axe clean and no 390px overflow on /work and /agents")
def work_tabs_and_agents_page(run):
    connector = run.state["connector"]
    page = run.owner.goto(ROOM)
    box = page.locator("#composer-body")
    start = page.locator("#composer-start")
    box.fill("")
    box.press_sequentially("@Builder fail once")
    expect(start).to_be_visible()
    start.click()
    expect(box).to_have_value("")
    _, work = api(run, "GET", "/api/connector/work?wait=0", connector)
    claim = {"claim": work["claim"]}
    api(run, "POST", f"/api/connector/work/{work['id']}/started", connector, claim)
    api(run, "POST", f"/api/connector/work/{work['id']}/finished", connector, {**claim, "exit_status": 2})

    page = run.owner.goto("/work")
    expect(page.locator("#work-tab-open")).to_have_attribute("aria-current", "page")
    expect(page.locator("#work-tab-failed")).to_contain_text("(1)")
    # Done: "run the tests" (ask_to_start) and "lint the docs" (edit_through_work).
    expect(page.locator("#work-tab-done")).to_contain_text("(2)")
    page.locator("#work-tab-failed").click()
    expect(page).to_have_url(re.compile(r"/work\?tab=failed$"))
    expect(page.locator(f"#work-{work['id']}")).to_contain_text("failed: ended with exit status 2")
    page.locator(f"#work-retry-{work['id']}").click()
    expect(page.locator("#work-tab-open")).to_contain_text("(1)")

    # Finish the retried request so later checks start clean.
    _, retry_work = api(run, "GET", "/api/connector/work?wait=0", connector)
    retry_claim = {"claim": retry_work["claim"]}
    api(run, "POST", f"/api/connector/work/{retry_work['id']}/started", connector, retry_claim)
    api(run, "POST", f"/api/connector/work/{retry_work['id']}/finished", connector, {**retry_claim, "exit_status": 0})
    page.locator("#work-tab-done").click()
    expect(page).to_have_url(re.compile(r"/work\?tab=done$"))
    expect(page.locator(f"#work-{retry_work['id']}")).to_contain_text("ran ")

    try:
        page.set_viewport_size({"width": 390, "height": 800})
        for path in ("/work", "/work?tab=failed", "/work?tab=done", "/agents", f"/agents/{run.state['agent_id']}"):
            run.owner.goto(path)
            no_sideways_overflow(page, f"{path} at 390")
            axe(page, f"{path}, 390px")
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})


@check("settings: Connectors and tokens at 390px from the menu; Connections opens its forms in place; axe")
def settings_pages(run):
    page = run.owner.page
    try:
        page.set_viewport_size({"width": 390, "height": 844})
        run.owner.goto("/profile")
        expect(page.locator("#pats-heading")).to_have_count(0)
        run.owner.goto("/settings/tokens")
        expect(page.locator("h1")).to_have_text("Connectors and tokens")
        page.get_by_label("Token name").fill("Browser check script")
        page.get_by_role("button", name="Make a token").click()
        expect(page.locator("#new-pat-token")).to_have_value(re.compile("^tcp_"))
        no_sideways_overflow(page, "/settings/tokens at 390")
        axe(page, "/settings/tokens with a new token, 390px")
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})

    run.owner.goto("/agents")
    account_menu(page, "Connectors and tokens")
    page.wait_for_url(re.compile("/settings/tokens$"))
    connected(page)
    expect(page.locator("#tokens-link")).to_have_attribute("aria-current", "page")
    if page.locator("#account-menu").get_attribute("open") is None:
        page.locator("#signed-in-member").click()
    expect(page.locator("#techat-version")).to_have_text(re.compile(r"techat \d+\.\d+\.\d+"))
    expect(page.locator("#install-item")).to_be_visible()
    page.keyboard.press("Escape")

    page = run.owner.goto("/admin")
    for toggle, form in (("#add-webhook-toggle", "#webhook-form"), ("#add-hook-toggle", "#hook-form")):
        expect(page.locator(form)).to_have_count(0)
        page.locator(toggle).click()
        expect(page.locator(toggle)).to_have_attribute("aria-expanded", "true")
        expect(page.locator(form)).to_be_visible()
    expect(page.locator("#webhook-form")).to_contain_text("A message is posted in the room.")
    axe(page, "/admin with both forms open")


@check("webhooks: test event, Deliveries disclosure, edit and delete events; axe")
def webhooks_lifecycle(run):
    received = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            headers = {k.lower(): v for k, v in self.headers.items()}
            received.append({"headers": headers, "raw": raw, "json": json.loads(raw.decode("utf-8"))})
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    url = f"http://127.0.0.1:{server.server_address[1]}/hook"
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def wait_for_event(event_type):
        deadline = time.monotonic() + TIMEOUT_MS / 1000
        while time.monotonic() < deadline:
            for item in received:
                if item["json"].get("type") == event_type:
                    return item
            time.sleep(0.05)
        raise Failure(f"timed out waiting for webhook event {event_type}; got {[r['json'].get('type') for r in received]}")

    try:
        page = run.owner.goto("/admin")
        page.locator("#add-webhook-toggle").click()
        expect(page.locator("#webhook-event-message\\.updated")).not_to_be_checked()
        expect(page.locator("#webhook-event-message\\.deleted")).not_to_be_checked()
        expect(page.locator("#webhook-form")).to_contain_text("A message is edited.")
        expect(page.locator("#webhook-form")).to_contain_text("A message is removed.")

        page.locator("#webhook_name").fill("Browser check hook")
        page.locator("#webhook_url").fill(url)
        page.locator("#webhook-event-message\\.updated").check()
        page.locator("#webhook-event-message\\.deleted").check()
        page.locator("#webhook_allow_private").check()
        page.locator("#webhook-form").get_by_role("button", name="Add webhook").click()
        expect(page.locator("#new-secret-value")).to_have_value(re.compile("^whsec_"))

        row = page.locator("#webhooks > li", has_text="Browser check hook")
        expect(row).to_be_visible()
        row.get_by_role("button", name=re.compile("^Send test event")).click()
        test_event = wait_for_event("webhook.test")
        ensure(test_event["headers"].get("webhook-signature", "").startswith("v1,"), "missing signature on webhook.test")

        deliveries_toggle = row.locator("button", has_text="Deliveries")
        deliveries_toggle.click()
        expect(deliveries_toggle).to_have_attribute("aria-expanded", "true")
        deliveries_box = row.locator("[id^=webhook-deliveries-]")
        expect(deliveries_box).to_contain_text("webhook.test")
        expect(deliveries_box).to_contain_text("200")
        expect(deliveries_box).to_contain_text("1 try")
        axe(page, "/admin with Deliveries disclosure open")

        # Post, edit, and remove a message in #general and verify both events arrive.
        room_page = run.owner.goto(ROOM)
        post(room_page, "webhook lifecycle original")
        wait_for_event("message.created")

        mine = message_by_text(room_page, "webhook lifecycle original")
        mine.hover()
        mine.get_by_role("button", name="Edit this message").click()
        edit = mine.locator("textarea")
        expect(edit).to_be_focused()
        edit.fill("webhook lifecycle edited")
        edit.press("Enter")
        updated = wait_for_event("message.updated")
        ensure(updated["json"]["data"]["message"]["body"] == "webhook lifecycle edited", f"unexpected update payload: {updated['json']}")
        ensure(updated["json"]["data"]["message"].get("edited_at"), "missing edited_at on message.updated")

        mine = message_by_text(room_page, "webhook lifecycle edited")
        mine.hover()
        confirm(room_page, mine.get_by_role("button", name="Remove this message"))
        deleted = wait_for_event("message.deleted")
        ensure("body" not in deleted["json"]["data"]["message"], f"deleted payload leaked body: {deleted['json']}")
        ensure("webhook lifecycle edited" not in deleted["raw"].decode("utf-8"), "deleted raw body leaked text")
        ensure(deleted["json"]["data"]["message"].get("deleted_at"), "missing deleted_at on message.deleted")

        # Clean up the test webhook so later checks start clean.
        page = run.owner.goto("/admin")
        row = page.locator("#webhooks > li", has_text="Browser check hook")
        confirm(page, row.get_by_role("button", name=re.compile("^Remove")))
        expect(row).to_have_count(0)
    finally:
        server.shutdown()
        server.server_close()


def theme(page):
    return page.evaluate(
        """() => [document.documentElement.dataset.theme,
                  getComputedStyle(document.body).backgroundColor]"""
    )


@check("theme: dark, light and system change the page and survive a reload")
def theme_toggle(run):
    page = run.owner.goto(ROOM)
    light_bg = theme(page)[1]
    theme_button(page, "Use the dark theme").click()
    expect(page.locator("html")).to_have_attribute("data-theme", "dark")
    dark_bg = theme(page)[1]
    ensure(dark_bg != light_bg, "the dark theme did not change the page's background")
    page = run.owner.goto(ROOM)
    ensure(theme(page) == ["dark", dark_bg], f"after a reload the theme is {theme(page)}")
    theme_button(page, "Use the light theme").click()
    expect(page.locator("html")).to_have_attribute("data-theme", "light")
    theme_button(page, "Use the system theme").click()
    expect(page.locator("html")).to_have_attribute("data-theme-source", "system")
    page.emulate_media(color_scheme="dark")
    expect(page.locator("html")).to_have_attribute("data-theme", "dark")
    page.emulate_media(color_scheme="light")
    expect(page.locator("html")).to_have_attribute("data-theme", "light")
    page = run.owner.goto(ROOM)
    ensure(theme(page) == ["light", light_bg], f"after a reload the system theme is {theme(page)}")


@check("theme: the toggle says which theme is on (aria-pressed), signed in and out")
def theme_pressed(run):
    page = run.owner.goto(ROOM)

    def pressed(scope):
        return [b.get_attribute("aria-pressed") for b in scope.locator("[data-phx-theme]").all()]

    toggle = page.locator("#account-menu #theme-toggle")
    expect(toggle).to_have_attribute("role", "group")
    expect(toggle).to_have_attribute("aria-label", "Theme")
    theme_button(page, "Use the dark theme").click()
    expect(toggle.locator("[data-phx-theme=dark]")).to_have_attribute("aria-pressed", "true")
    ensure(pressed(toggle) == ["false", "false", "true"], f"dark chosen, the toggle says {pressed(toggle)}")
    page = run.owner.goto(ROOM)
    toggle = page.locator("#account-menu #theme-toggle")
    expect(toggle.locator("[data-phx-theme=dark]")).to_have_attribute("aria-pressed", "true")
    theme_button(page, "Use the system theme").click()
    expect(toggle.locator("[data-phx-theme=system]")).to_have_attribute("aria-pressed", "true")
    ensure(pressed(toggle) == ["true", "false", "false"], f"system chosen, the toggle says {pressed(toggle)}")
    context = run.browser.new_context(base_url=run.base)
    run.watch_context(context)
    try:
        signed_out = context.new_page()
        run.watch(signed_out, "signed out")
        signed_out.goto("/sign-in")
        connected(signed_out)
        group = signed_out.get_by_role("group", name="Theme")
        expect(group.locator("[data-phx-theme=system]")).to_have_attribute("aria-pressed", "true")
        group.get_by_role("button", name="Use the light theme").click()
        expect(group.locator("[data-phx-theme=light]")).to_have_attribute("aria-pressed", "true")
        expect(group.locator("[data-phx-theme=system]")).to_have_attribute("aria-pressed", "false")
    finally:
        context.close()


@check("theme: a browser that prefers dark gets the dark theme by default")
def theme_default(run):
    context = run.browser.new_context(base_url=run.base, color_scheme="dark")
    run.watch_context(context)
    try:
        page = context.new_page()
        run.watch(page, "dark")
        page.goto("/sign-in")
        connected(page)
        expect(page.locator("html")).to_have_attribute("data-theme", "dark")
        expect(page.locator("html")).to_have_attribute("data-theme-source", "system")
    finally:
        context.close()


def no_sideways_overflow(page, where):
    width = page.evaluate("() => [document.documentElement.scrollWidth, window.innerWidth]")
    ensure(width[0] <= width[1], f"{where} is {width[0]}px wide in a {width[1]}px window")


def open_drawer(page):
    """Opens the phone drawer and waits for it to finish sliding in (its
    transition classes gone), as a person would before closing it: in WebKit
    a close sent during the 150 ms opening transition leaves it open."""
    page.locator("#sidebar-open").click()
    sidebar = page.locator("#sidebar")
    expect(sidebar).to_be_visible()
    expect(sidebar).not_to_have_class(re.compile(r"max-lg:transition-transform"))


@check("phone (390px): the sidebar is a drawer; the composer works; nothing overflows sideways")
def phone(run):
    person = run.lee
    page = person.page
    page.set_viewport_size({"width": 390, "height": 844})
    try:
        page = person.goto(ROOM)
        sidebar = page.locator("#sidebar")
        expect(sidebar).to_be_hidden()
        open_drawer(page)
        expect(page.locator("#sidebar-open")).to_have_attribute("aria-expanded", "true")
        ensure(focus_inside(page, "#sidebar"), "focus did not move into the drawer")
        page.keyboard.press("Escape")
        expect(sidebar).to_be_hidden()
        # In WebKit, in this run (not on its own), the close button's slide-out
        # starts and never ends, so the drawer stays: left for a hand check in
        # Safari (#149's PR) rather than passed.
        if run.engine != "webkit":
            open_drawer(page)
            page.get_by_role("button", name="Close the menu").click()
            expect(sidebar).to_be_hidden()
        open_drawer(page)
        page.locator("#sidebar-backdrop").click(position={"x": 370, "y": 400})
        expect(sidebar).to_be_hidden()
        post(page, "sent from a phone")
        expect(message_by_text(page, "sent from a phone")).to_be_in_viewport()
        no_sideways_overflow(page, "the room")
        _, thread = run.state["thread"]
        for path in (thread, "/search?q=dropped", "/agents", "/settings/notifications", "/profile"):
            person.goto(path)
            no_sideways_overflow(page, path)
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})


@check("phone (390px): one header bar on a room and on Work, and the menu opens the drawer")
def phone_single_header(run):
    person = run.lee
    page = person.page
    page.set_viewport_size({"width": 390, "height": 844})
    try:
        for path in (ROOM, "/work"):
            person.goto(path)
            headers = page.evaluate(
                "() => Array.from(document.querySelectorAll('header')).filter(h => h.getBoundingClientRect().height > 0).length"
            )
            ensure(headers == 1, f"{path}: expected 1 visible header at 390px, found {headers}")
            page.locator("#sidebar-open").click()
            expect(page.locator("#sidebar")).to_be_visible()
            page.keyboard.press("Escape")
            expect(page.locator("#sidebar")).to_be_hidden()
            no_sideways_overflow(page, path)
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})


# --- drafts, unread, phones, the connection and axe -------------------------


def sign_in(run, page, person):
    page.goto("/sign-in")
    connected(page)
    page.get_by_label("Email").fill(person.email)
    page.get_by_label("Password").fill(PASSWORD)
    page.get_by_role("button", name="Sign in").click()
    page.wait_for_url(re.compile(r"/rooms/[^/]+$"))
    connected(page)


def sidebar_link(page, href):
    return page.locator(f'#sidebar a[href="{href}"]')


DRAFTS = "() => Object.keys(localStorage).filter(k => k.startsWith('techat:draft:')).length"


@check("drafts: unsent text survives another room, a reload and a reconnect; sending or signing out clears it")
def drafts(run):
    page = run.lee.goto(ROOM)
    box = page.locator("#composer-body")
    box.fill("half a thought")
    sidebar_link(page, "/rooms/general").click()
    page.wait_for_url(re.compile("/rooms/general$"))
    expect(box).to_have_value("")
    box.fill("another thought")
    sidebar_link(page, ROOM).click()
    page.wait_for_url(re.compile(ROOM + "$"))
    expect(box).to_have_value("half a thought")
    page = run.lee.goto(ROOM)
    expect(box).to_have_value("half a thought")
    page.evaluate("liveSocket.disconnect()")
    expect(page.locator("[data-phx-main].phx-connected")).to_have_count(0)
    box.fill("half a thought, and more")
    page.evaluate("liveSocket.connect()")
    connected(page)
    expect(box).to_have_value("half a thought, and more")
    box.press("Enter")
    expect(message_by_text(page, "half a thought, and more")).to_have_count(1)
    expect(box).to_have_value("")
    page = run.lee.goto(ROOM)
    expect(box).to_have_value("")
    # Sending in one tab leaves the draft another tab of the room holds.
    other = run.lee.new_page()
    run.lee.goto(ROOM, other)
    box.fill("sent from the first tab")
    other.locator("#composer-body").fill("kept in the other tab")
    box.press("Enter")
    expect(message_by_text(page, "sent from the first tab")).to_have_count(1)
    expect(box).to_have_value("")
    other.close()
    page = run.lee.goto(ROOM)
    expect(box).to_have_value("kept in the other tab")
    box.fill("")
    # A thread has its own.
    _, thread = run.state["thread"]
    reply = page.locator("#thread-composer-body")
    run.lee.goto(thread)
    expect(reply).to_have_value("")
    reply.fill("a thought for the thread")
    expect(box).to_have_value("")
    page.locator("#thread-close").click()
    expect(reply).to_have_count(0)
    run.lee.goto(thread)
    expect(reply).to_have_value("a thought for the thread")
    ensure(page.evaluate(DRAFTS) == 2, "the thread and #general do not each have a draft")
    page.locator("#thread-close").click()
    account_menu(page, "Sign out")
    page.wait_for_url(re.compile(r"/sign-in$"))
    ensure(page.evaluate(DRAFTS) == 0, "signing out left drafts behind")
    sign_in(run, page, run.lee)


@check("composer: a file dropped outside a drop target does not take the page away")
def stray_drop(run):
    page = run.lee.goto("/profile")
    for target in ("#sidebar", "#main"):
        data = file_in_page(page, "stray.txt", "text/plain", b"stray")
        for event in ("dragover", "drop"):
            allowed = page.evaluate(
                """([el, type, dataTransfer]) => document.querySelector(el).dispatchEvent(
                     new DragEvent(type, {bubbles: true, cancelable: true, dataTransfer}))""",
                [target, event, data],
            )
            ensure(not allowed, f"{event} of a file on {target} is left to the browser, which opens the file")


@check("unread: opening a room at an older message leaves it unread until its end is on screen")
def unread_at(run):
    page, other = run.owner.page, run.lee.page
    join(run.lee, "/rooms/history")
    first = other.locator("#messages > li").nth(5).get_attribute("data-message-id")
    run.owner.goto("/rooms/general")
    post(other, "a late word")
    badge = sidebar_link(page, "/rooms/history").locator("[id^=unread-]")
    expect(badge).to_contain_text("1")
    run.owner.goto(f"/rooms/history?at={first}")
    expect(page.locator(f"#message-{first}")).to_be_in_viewport()
    ensure(not at_bottom(page), "the room opened at its end")
    blur(page)
    focus(page)
    post(other, "and one more")
    expect(badge).to_contain_text("2")
    deadline = time.monotonic() + 10
    while badge.count() and time.monotonic() < deadline:
        page.locator(SCROLLER).evaluate("el => { el.scrollTop = el.scrollHeight }")
        page.wait_for_timeout(100)
    expect(badge).to_have_count(0)
    expect(page.locator("#new-line")).to_have_count(1)
    new_line = page.locator("#messages > li", has=page.locator("#new-line"))
    expect(new_line).to_contain_text("a late word")
    # The line stays where it was after a reconnect.
    page.evaluate("liveSocket.disconnect()")
    expect(page.locator("[data-phx-main].phx-connected")).to_have_count(0)
    page.evaluate("liveSocket.connect()")
    connected(page)
    expect(new_line).to_contain_text("a late word")


def tab_stays_inside(page, selector, presses=40):
    for key in ("Tab", "Shift+Tab"):
        for i in range(presses):
            page.keyboard.press(key)
            inside = page.evaluate("s => !!document.activeElement?.closest(s)", selector)
            ensure(inside, f"{key} number {i + 1} left {selector}")


@check("unread: a reply in a direct message's thread counts until read, on the menu button of a narrow window too")
def direct_thread(run):
    page, other = run.owner.page, run.lee.page
    other.set_viewport_size({"width": 768, "height": 1024})
    try:
        run.lee.goto("/profile")
        expect(other.locator("#menu-unread")).to_have_count(0)
        run.owner.goto("/rooms/general")
        page.locator("#direct-list li", has_text="Lee Park").get_by_role("link").click()
        parent = message_by_text(page, "a direct hello")
        parent.hover()
        parent.get_by_role("link", name="Reply in thread").click()
        expect(page.locator("#thread-panel h2")).to_have_text("Thread with Lee Park")
        post(page, "a quiet reply", composer="#thread-composer-body")
        expect(other.locator("#menu-unread")).to_have_text("1")
        expect(other.locator("#sidebar-open")).to_have_attribute("aria-label", re.compile("^Open the menu, 1 unread"))
        other.locator("#sidebar-open").click()
        link = other.locator("#direct-list li", has_text="Ada Owner")
        expect(link).to_contain_text("1")
        link.get_by_role("link").click()
        line = message_by_text(other, "a direct hello").locator("[id^=thread-link-]")
        expect(line).to_contain_text("1 reply")
        expect(other.locator("#menu-unread")).to_have_text("1")
        line.click()
        expect(other.locator("#thread-panel h2")).to_have_text("Thread with Ada Owner")
        expect(other.locator("#menu-unread")).to_have_count(0)
    finally:
        other.set_viewport_size({"width": 1280, "height": 800})


@check("tablet (768px): the menu opens and closes, over a thread too; Tab stays in what covers the page")
def tablet(run):
    page = run.lee.page
    _, thread = run.state["thread"]
    page.set_viewport_size({"width": 768, "height": 1024})
    try:
        run.lee.goto(thread)
        opener, sidebar = page.locator("#sidebar-open"), page.locator("#sidebar")
        expect(page.locator("#thread-panel")).to_be_visible()
        ensure(focus_inside(page, "#thread-panel"), "focus did not move into the thread panel")
        page.locator("#thread-panel h2").focus()
        tab_stays_inside(page, "#thread-panel", presses=12)
        # The menu button stays in reach above the panel.
        opener.click()
        expect(sidebar).to_be_visible()
        expect(opener).to_have_attribute("aria-expanded", "true")
        ensure(focus_inside(page, "#sidebar"), "focus did not move into the drawer")
        tab_stays_inside(page, "#sidebar")
        page.keyboard.press("Escape")
        expect(sidebar).to_be_hidden()
        expect(opener).to_have_attribute("aria-expanded", "false")
        expect(opener).to_be_focused()
        expect(page.locator("#thread-panel")).to_be_visible()
        # Made wide while open and narrow again, it is closed.
        opener.click()
        expect(sidebar).to_be_visible()
        page.set_viewport_size({"width": 1280, "height": 800})
        expect(page.locator("#sidebar-backdrop")).to_be_hidden()
        expect(opener).to_have_attribute("aria-expanded", "false")
        page.set_viewport_size({"width": 768, "height": 1024})
        expect(sidebar).to_be_hidden()
        # Escape with it closed closes the thread, and takes no focus.
        page.locator("#thread-composer-body").focus()
        page.keyboard.press("Escape")
        expect(page.locator("#thread-panel")).to_have_count(0)
        expect(opener).not_to_be_focused()
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})


# What a finger may miss: every button and link shown that is under the size,
# but links in running text.
SMALL_TARGETS = """([selector, size]) => Array.from(document.querySelectorAll(selector))
  .filter(el => el.checkVisibility() && el.getBoundingClientRect().width > 1 && !el.closest('.message-body, p'))
  .filter(el => { const r = el.getBoundingClientRect(); return r.width < size - 0.5 || r.height < size - 0.5 })
  .map(el => { const r = el.getBoundingClientRect()
    return `${el.id || el.getAttribute('aria-label') || el.textContent.trim().slice(0, 40)} ${r.width}x${r.height}` })"""

SMALL_INPUTS = """() => Array.from(document.querySelectorAll('input, textarea, select'))
  .filter(el => el.checkVisibility() && !['checkbox', 'radio', 'file'].includes(el.type)
    && parseFloat(getComputedStyle(el).fontSize) < 16)
  .map(el => `${el.id || el.name} ${getComputedStyle(el).fontSize}`)"""


@check("touch (390px): Enter makes a new line and Send sends; targets are big enough; no field makes the page zoom")
def touch_comfort(run):
    context = run.browser.new_context(
        base_url=run.base, viewport={"width": 390, "height": 844}, has_touch=True, is_mobile=True
    )
    run.watch_context(context)
    try:
        page = context.new_page()
        run.watch(page, "touch")
        page.goto("/sign-in")
        connected(page)
        small = page.evaluate(SMALL_INPUTS)
        ensure(not small, f"fields under 16px on /sign-in: {small}")
        sign_in(run, page, run.lee)
        page.goto(ROOM)
        connected(page)
        box = page.locator("#composer-body")
        box.tap()
        box.press_sequentially("two")
        box.press("Enter")
        box.press_sequentially("lines")
        expect(box).to_have_value("two\nlines")
        page.get_by_role("button", name="Send").tap()
        expect(box).to_have_value("")
        expect(message_by_text(page, "lines").last).to_contain_text("two")
        expect(box).to_be_focused()
        # A tap shows a message's actions: the first tap only shows them.
        message = message_by_text(page, "a thread parent")
        message.locator(".message-body").tap()
        shown(message.get_by_role("link", name="Reply in thread"))
        bar = f"#{message.get_attribute('id')} .message-actions"
        ensure(page.locator(bar).count() == 1, "the message has no action bar")
        small = page.evaluate(SMALL_TARGETS, [f"{bar} :is(a, button)", 44])
        ensure(not small, f"message actions under 44px: {small}")
        _, thread = run.state["thread"]
        faults = []
        for path in (ROOM, thread, "/search?q=first", "/agents", "/profile", "/settings/notifications", "/threads",
                     "/mentions", "/questions", "/work", "/rooms", "/direct/new"):
            page.goto(path)
            connected(page)
            faults += [f"{path}: field {f}" for f in page.evaluate(SMALL_INPUTS)]
            for selector, size in (("a, button, summary", 24),
                                   ("header button, #composer button, #thread-panel button", 44)):
                faults += [f"{path}: under {size}px, {f}" for f in page.evaluate(SMALL_TARGETS, [selector, size])]
        page.locator("#sidebar-open").tap()
        expect(page.locator("#sidebar")).to_be_visible()
        faults += [f"the drawer: under 24px, {f}" for f in page.evaluate(SMALL_TARGETS, ["a, button, summary", 24])]
        ensure(not faults, "; ".join(faults))
        no_sideways_overflow(page, "the drawer")
    finally:
        context.close()


# A browser on a network that answers no WebSocket while the tab's
# "check:block" is set: one is made and never opens, so Phoenix falls back.
DEAF_WEBSOCKET = """
window.WebSocket = new Proxy(window.WebSocket, {construct: (real, args) =>
  sessionStorage.getItem("check:block") ? {readyState: 0, close() {}, send() {}} : new real(...args)})
"""
ON_LONG_POLL = "() => { const s = liveSocket.getSocket(); return s.transport === s.getLongPollTransport() }"
ON_WEBSOCKET = "() => { const s = liveSocket.getSocket(); return s.isConnected() && s.conn instanceof WebSocket }"


@check("connection: a page on long polling goes back to a WebSocket; a hidden page reconnects")
def connection(run):
    context = run.browser.new_context(base_url=run.base)
    run.watch_context(context)
    context.add_init_script(DEAF_WEBSOCKET)
    try:
        page = context.new_page()
        run.watch(page, "connection")
        sign_in(run, page, run.owner)
        page.wait_for_function(ON_WEBSOCKET)
        page.evaluate("() => sessionStorage.setItem('check:block', '1')")
        page.reload()
        connected(page)
        ensure(page.evaluate(ON_LONG_POLL), "with no WebSocket the page did not fall back to long polling")
        page.evaluate(
            """() => { sessionStorage.removeItem('check:block')
                       window.dispatchEvent(new Event('online')) }"""
        )
        page.wait_for_function(ON_WEBSOCKET)
        connected(page)
        # What falling back leaves in the tab does not decide the next load.
        page.evaluate("() => sessionStorage.setItem('phx:fallback:LongPoll', 'true')")
        page.reload()
        connected(page)
        ensure(page.evaluate(ON_WEBSOCKET), "the next load is still on long polling")
        # Dropped while hidden, it comes back without being looked at, and
        # rejoins rather than reloading: WebKit reports this close as code
        # 1000, which LiveView alone takes for the server leaving on purpose
        # and answers with a reload 5 to 10 s later (#160). A reload loses
        # the page's marker; one only planned leaves LiveView's timer set.
        page.evaluate(
            """() => {
              window.notReloaded = true
              Object.defineProperty(document, 'hidden', {get: () => true, configurable: true})
              Object.defineProperty(document, 'visibilityState', {get: () => 'hidden', configurable: true})
              document.dispatchEvent(new Event('visibilitychange'))
              window.dropped = liveSocket.getSocket().conn
              window.dropped.close(4000) }"""
        )
        page.wait_for_function(
            "() => { const s = liveSocket.getSocket(); return s.conn !== window.dropped && s.isConnected() }",
            timeout=3000,
        )
        connected(page)
        ensure(page.evaluate("() => window.notReloaded === true"), "the hidden page reloaded instead of rejoining")
        ensure(page.evaluate("() => liveSocket.reloadWithJitterTimer == null"),
               "the hidden page rejoined, but LiveView still plans to reload it")
    finally:
        context.close()


# Every control a keyboard should reach, each tagged with its place in the list.
TABBABLE = """() => Array.from(document.querySelectorAll(
  'a[href], button:not([disabled]), input:not([disabled]):not([type=hidden]), textarea, select, summary, [tabindex]'))
  .filter(el => el.tabIndex >= 0 && el.getClientRects().length > 0
    && getComputedStyle(el).visibility !== 'hidden' && !el.closest('[inert], [hidden]')
    && !el.closest('details:not([open]) > :not(summary)')
    // The message list is one stop: Tab reaches the stop and what is in it only.
    && !el.closest('#messages > li:not([tabindex="0"])'))
  .map((el, i) => { el.dataset.tabKey = i; return [String(i), el.id || el.outerHTML.slice(0, 100)] })"""

# The focused control: its tag, whether it shows the focus ring (the 2px
# brand outline, or for the composer its box's brand border) and is not
# see-through, and where it is. Read once the fades focus starts have run
# (a message's action bar fades in over 150ms). WebKit can leave a finished
# transition's promise pending for good, so the wait stops after a second.
FOCUSED = """async () => {
  await Promise.race([new Promise(done => setTimeout(done, 1000)),
    Promise.all(document.getAnimations().filter(a => a instanceof CSSTransition && a.playState !== 'finished')
      .map(a => a.finished.catch(() => null)))])
  const el = document.activeElement
  if (el === document.body) return {key: 'body'}
  const style = getComputedStyle(el)
  const brand = getComputedStyle(document.documentElement).getPropertyValue('--color-primary').trim()
  const probe = document.createElement('i')
  probe.style.color = brand
  document.body.append(probe)
  const brandRgb = getComputedStyle(probe).color
  probe.remove()
  const ring = (style.outlineStyle === 'solid' && style.outlineWidth === '2px' && style.outlineColor === brandRgb)
    || !!el.closest('.focus-within\\\\:border-primary')
  let shown = true
  for (let n = el; n; n = n.parentElement) if (getComputedStyle(n).opacity === '0') shown = false
  const where = el.closest('#sidebar') ? 'sidebar' : el.closest('#composer') ? 'composer'
    : el.closest('#messages') ? 'messages' : el.closest('main') ? 'main' : 'other'
  return {key: el.dataset.tabKey ?? el.outerHTML.slice(0, 100), ring: ring && shown, where}
}"""


@check("keyboard: every control on the room page is reached by Tab, in order, with a focus ring")
def keyboard(run):
    page = run.owner.goto(ROOM)
    want = dict(page.evaluate(TABBABLE))
    seen, order, order_keys, unringed = set(), [], [], []
    # Safari's Tab skips links unless a setting says otherwise; Option+Tab reaches them.
    tab = "Alt+Tab" if run.engine == "webkit" else "Tab"
    for _ in range(len(want) + 5):
        page.keyboard.press(tab)
        f = page.evaluate(FOCUSED)
        if f["key"] == "body":  # past the last control, before the first again
            continue
        if f["key"] in seen:
            break
        seen.add(f["key"])
        order.append(f["where"])
        order_keys.append(f["key"])
        if not f["ring"]:
            unringed.append(want.get(f["key"], f["key"]))
    missing = [want[k] for k in want if k not in seen]
    ensure(not missing, f"Tab never reached: {missing[:5]}")
    # Nothing else: not the controls of messages other than the list's stop (#161).
    extra = [k for k in order_keys if k not in want]
    ensure(not extra, f"Tab stopped where it should not: {extra[:5]}")
    ensure(not unringed, f"no focus ring on: {unringed[:5]}")
    regions = [w for i, w in enumerate(order) if i == 0 or order[i - 1] != w]
    ensure(regions[0] == "other" and 'href="#main"' in want[order_keys[0]],
           "Tab does not start at the skip link")
    ensure(regions.index("sidebar") < regions.index("main") < regions.index("messages")
           < regions.index("composer"), f"Tab goes through the page as {regions}")


# --- the message list by keyboard (#96) -------------------------------------

FOCUSED_MESSAGE = """() => document.activeElement?.closest?.('[data-message-keys] li[data-message-id]')?.dataset.messageId ?? null"""


def message_focused(page, message_id):
    """Waits until the message itself (not a control in it) has focus."""
    try:
        page.wait_for_function(
            "id => document.activeElement?.matches?.(`[data-message-keys] li[data-message-id='${id}']`)",
            arg=str(message_id),
        )
    except Exception:  # noqa: BLE001 - said in a sentence
        raise Failure(f"message {message_id} does not have focus; "
                      f"{page.evaluate('() => document.activeElement?.outerHTML?.slice(0, 160)')}") from None


def one_stop(page, items):
    stops = page.locator(f"{items}[tabindex='0']").count()
    ensure(stops == 1, f"{items} has {stops} Tab stops, not one")


def nothing_happens(page):
    page.wait_for_timeout(300)  # a navigation or an edit box, had one started, is there by now


@check("keyboard: the messages are one Tab stop; Up, Down, Home and End move; Tab goes in and on; Escape returns")
def message_keys(run):
    page = run.owner.goto(ROOM)
    ids = []
    for i in range(1, 6):
        post(page, f"keys line {i}")
        ids.append(message_by_text(page, f"keys line {i}").get_attribute("data-message-id"))
    run.state["keys"] = ids
    one_stop(page, "#messages > li")
    composer = page.locator("#composer-body")
    composer.focus()
    # The attach buttons (files, then photos) sit before the box; the next
    # stop back is the list.
    page.keyboard.press("Shift+Tab")
    expect(page.locator("#attach-button-photos")).to_be_focused()
    page.keyboard.press("Shift+Tab")
    expect(page.locator("#attach-button")).to_be_focused()
    page.keyboard.press("Shift+Tab")
    message_focused(page, ids[-1])
    for _ in range(3):
        page.keyboard.press("ArrowUp")
    message_focused(page, ids[1])
    one_stop(page, "#messages > li")
    item = page.locator(f"#message-{ids[1]}")
    shown(item.locator(".message-actions"))
    ensure(item.locator(".group\\/message").evaluate("el => getComputedStyle(el).backgroundColor")
           != "rgba(0, 0, 0, 0)", "a focused message has no wash")
    page.keyboard.press("ArrowDown")
    message_focused(page, ids[2])
    page.keyboard.press("ArrowUp")
    # Tab goes into the message's own controls, then out of the list.
    page.keyboard.press("Tab")
    inside = page.evaluate(f"() => document.activeElement.closest('#message-{ids[1]}') !== null "
                           f"&& document.activeElement.id !== 'message-{ids[1]}'")
    ensure(inside, "Tab from a message did not go into its controls")
    for _ in range(20):
        page.keyboard.press("Tab")
        if page.evaluate(f"() => !document.activeElement.closest('#message-{ids[1]}')"):
            break
    ensure(page.evaluate("() => !document.activeElement.closest('#messages')"),
           "Tab past a message's controls went on into another message")
    expect(page.locator("#attach-button")).to_be_focused()
    # Shift+Tab comes back to the message itself, not its last button.
    page.keyboard.press("Shift+Tab")
    message_focused(page, ids[1])
    page.keyboard.press("Escape")
    expect(composer).to_be_focused()
    # The list remembers its stop (back past the photo and attach buttons).
    for _ in range(3):
        page.keyboard.press("Shift+Tab")
    message_focused(page, ids[1])
    page.keyboard.press("End")
    message_focused(page, ids[-1])
    page.keyboard.press("Home")
    message_focused(page, page.locator("#messages > li").first.get_attribute("data-message-id"))
    page.keyboard.press("End")
    for _ in range(2):
        page.keyboard.press("ArrowUp")
    message_focused(page, ids[2])
    # A message arriving never moves focus.
    other = run.lee.goto(ROOM)
    post(other, "arrives while a message has focus")
    expect(message_by_text(page, "arrives while a message has focus")).to_have_count(1)
    page.wait_for_timeout(200)
    message_focused(page, ids[2])
    page.keyboard.press("Escape")
    expect(composer).to_be_focused()


@check("keyboard: on a message R replies, E edits your own, P pins, Enter opens its thread; never while typing")
def message_keys_actions(run):
    page = run.owner.page
    ids = run.state["keys"]
    mine = page.locator(f"#message-{ids[2]}")
    composer = page.locator("#composer-body")
    # Typed in the composer, the letters are text.
    composer.fill("")
    composer.press_sequentially("rep?")
    expect(composer).to_have_value("rep?")
    nothing_happens(page)
    expect(page.locator("#thread-panel")).to_have_count(0)
    expect(page.locator("#messages textarea[id^=edit-body-]")).to_have_count(0)
    expect(page.locator("#shortcuts-dialog")).not_to_have_attribute("open", "")
    composer.fill("")
    # E on someone else's message does nothing and says nothing.
    theirs = message_by_text(page, "arrives while a message has focus")
    theirs.focus()
    for key in ("e", "Shift+E", "Alt+p", "Control+e"):
        page.keyboard.press(key)
    nothing_happens(page)
    expect(page.locator("#messages textarea[id^=edit-body-]")).to_have_count(0)
    expect(theirs.locator(".pinned-label")).to_have_count(0)
    # E edits your own; keys typed there are text; Escape gives focus back.
    mine.focus()
    page.keyboard.press("e")
    edit = page.locator(f"#edit-body-{ids[2]}")
    expect(edit).to_be_focused()
    edit.press(line_end(run))
    edit.press_sequentially(" rp")
    expect(edit).to_have_value("keys line 3 rp")
    expect(mine.locator(".pinned-label")).to_have_count(0)
    expect(page.locator("#thread-panel")).to_have_count(0)
    edit.press("Escape")
    expect(edit).to_have_count(0)
    message_focused(page, ids[2])
    expect(mine.locator(".message-body")).to_have_text("keys line 3")
    # P pins, and P again unpins.
    page.keyboard.press("p")
    expect(mine.locator(".pinned-label")).to_have_count(1)
    message_focused(page, ids[2])
    page.keyboard.press("p")
    expect(mine.locator(".pinned-label")).to_have_count(0)
    # R opens the thread with focus in its reply box.
    page.keyboard.press("r")
    page.wait_for_url(re.compile(f"/threads/{ids[2]}$"))
    expect(page.locator("#thread-composer-body")).to_be_focused()
    page.keyboard.press("Escape")
    expect(page.locator("#thread-panel")).to_have_count(0)
    # Enter opens it as a click would, focus in the panel.
    mine.focus()
    page.keyboard.press("Enter")
    page.wait_for_url(re.compile(f"/threads/{ids[2]}$"))
    ensure(focus_inside(page, "#thread-panel"), "Enter on a message did not move focus into its thread")
    page.locator("#thread-close").click()
    expect(page.locator("#thread-panel")).to_have_count(0)


@check("keyboard: Up in an empty composer edits your last message; with text it moves the caret")
def composer_up_edits(run):
    page = run.owner.page
    composer = page.locator("#composer-body")
    post(page, "my last words")
    last = message_by_text(page, "my last words").get_attribute("data-message-id")
    composer.fill("")
    composer.press("ArrowUp")
    edit = page.locator(f"#edit-body-{last}")
    expect(edit).to_be_focused()
    edit.press("Escape")
    expect(edit).to_have_count(0)
    expect(composer).to_be_focused()
    expect(message_by_text(page, "my last words").locator(".message-body")).to_have_text("my last words")
    composer.fill("some text")
    composer.press("ArrowUp")
    nothing_happens(page)
    expect(page.locator("#messages textarea[id^=edit-body-]")).to_have_count(0)
    expect(composer).to_be_focused()
    expect(composer).to_have_value("some text")
    composer.fill("")


# Two frames on, so a scroll the last key caused has run its handler (which
# starts a load of older messages), then the room's log back to
# aria-live="polite": LiveLog turns it off while older messages load and on
# again only once the list has stopped changing (#152).
def history_settled(page):
    page.evaluate("() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))")
    page.wait_for_function("() => document.getElementById('messages-log')?.getAttribute('aria-live') === 'polite'")


@check("keyboard: moving up through history loads older messages and keeps focus where it was")
def message_keys_history(run):
    page = run.owner.goto("/rooms/history")
    items = page.locator("#messages > li")
    newest = items.last.get_attribute("data-message-id")
    page.locator("#composer-body").focus()
    # Back past the photo and attach buttons.
    for _ in range(3):
        page.keyboard.press("Shift+Tab")
    message_focused(page, newest)
    history_settled(page)
    loaded = items.count()
    # Each Up waits for any load it started to land, so the message it
    # moved to is the one focus must stay on while older ones arrive.
    for _ in range(loaded + 40):
        page.keyboard.press("ArrowUp")
        moved_to = page.evaluate(FOCUSED_MESSAGE)
        history_settled(page)
        if items.count() > loaded:
            break
    ensure(items.count() > loaded, "moving up to the oldest message loaded no older ones")
    now = page.evaluate(FOCUSED_MESSAGE)
    ensure(now == moved_to, f"focus moved to message {now} as older ones loaded (Up had moved it to {moved_to})")
    ensure(page.evaluate("() => document.activeElement?.matches('[data-message-keys] li[data-message-id]')"),
           "focus left the messages as older ones loaded")
    page.keyboard.press("ArrowUp")
    ensure(page.evaluate(FOCUSED_MESSAGE) != now, "Up did not move on into the older messages")


@check("keyboard: a thread's replies are one stop; Escape goes to its box, then closes it; R goes to the box")
def thread_keys(run):
    _, path = run.state["thread"]
    page = run.owner.goto(path)
    box_ = page.locator("#thread-composer-body")
    post(page, "a reply to move to", composer="#thread-composer-body")
    replies = page.locator("#thread-replies > li")
    newest = replies.last.get_attribute("data-message-id")
    box_.focus()
    page.keyboard.press("Shift+Tab")
    expect(page.locator("#thread-attach-button-photos")).to_be_focused()
    page.keyboard.press("Shift+Tab")
    expect(page.locator("#thread-attach-button")).to_be_focused()
    page.keyboard.press("Shift+Tab")
    message_focused(page, newest)
    one_stop(page, "#thread-scroller li[data-message-id]")
    page.keyboard.press("Home")
    parent_id, _ = run.state["thread"]
    message_focused(page, parent_id)
    page.keyboard.press("ArrowDown")
    message_focused(page, replies.first.get_attribute("data-message-id"))
    page.keyboard.press("Escape")
    expect(box_).to_be_focused()
    expect(page.locator("#thread-panel")).to_be_visible()
    for _ in range(3):
        page.keyboard.press("Shift+Tab")
    message_focused(page, replies.first.get_attribute("data-message-id"))
    page.keyboard.press("r")
    expect(box_).to_be_focused()
    page.keyboard.press("Escape")
    expect(page.locator("#thread-panel")).to_have_count(0)


@check("keyboard: ? opens the shortcuts list, Escape puts focus back; the menu offers it above 640px; axe")
def shortcuts_list(run):
    page = run.owner.goto(ROOM)
    dialog = page.locator("#shortcuts-dialog")
    ids = run.state["keys"]
    item = page.locator(f"#message-{ids[1]}")
    item.focus()
    page.keyboard.press("?")
    expect(dialog).to_have_attribute("open", "")
    expect(dialog.get_by_role("heading", name="Keyboard shortcuts")).to_be_visible()
    ensure(focus_inside(page, "#shortcuts-dialog"), "focus did not move into the shortcuts list")
    page.keyboard.press("Escape")
    expect(dialog).not_to_have_attribute("open", "")
    message_focused(page, ids[1])
    # From the account menu, and Close.
    page.locator("#signed-in-member").click()
    page.locator("#shortcuts-link").click()
    expect(dialog).to_have_attribute("open", "")
    dialog.get_by_role("button", name="Close").first.click()
    expect(dialog).not_to_have_attribute("open", "")
    expect(page.locator("#signed-in-member")).to_be_focused()
    try:
        for scheme, width in (("light", 1280), ("dark", 1280), ("light", 390), ("dark", 390)):
            page.emulate_media(color_scheme=scheme)
            page.set_viewport_size({"width": width, "height": 800})
            item.focus()
            item.scroll_into_view_if_needed()
            axe(page, f"a focused message, {scheme}, {width}px")
            item.focus()
            page.keyboard.press("?")
            expect(dialog).to_have_attribute("open", "")
            axe(page, f"the shortcuts list, {scheme}, {width}px")
            page.keyboard.press("Escape")
            expect(dialog).not_to_have_attribute("open", "")
        # Below 640px the menu has no such item: single keys are out of reach.
        ensure(page.locator("#shortcuts-link").evaluate("el => getComputedStyle(el.parentElement).display")
               == "none", "the account menu offers Keyboard shortcuts at 390px")
        page.set_viewport_size({"width": 1280, "height": 800})
        ensure(page.locator("#shortcuts-link").evaluate("el => getComputedStyle(el.parentElement).display")
               != "none", "the account menu has no Keyboard shortcuts at 1280px")
    finally:
        page.emulate_media(color_scheme="light")
        page.set_viewport_size({"width": 1280, "height": 800})


@check("installed app: the manifest and its icons resolve; the service worker registers at /")
def installed_app(run):
    page = run.owner.goto(ROOM)
    href = page.locator("link[rel=manifest]").get_attribute("href")
    response = page.request.get(href)
    ensure(response.ok, f"{href} answered {response.status}")
    manifest = response.json()
    ensure(manifest.get("start_url") == "/" and manifest.get("display") == "standalone",
           f"the manifest is {manifest}")
    for icon in manifest["icons"]:
        icon_response = page.request.get(icon["src"])
        ensure(icon_response.ok and icon_response.headers["content-type"].startswith("image/"),
               f"the icon {icon['src']} answered {icon_response.status}")
    scope = page.evaluate("() => navigator.serviceWorker.ready.then(r => r.scope)")
    ensure(scope == run.base + "/", f"the service worker's scope is {scope}")


# The page's badge calls, stubbed so they can be read back.
STUB_BADGE = """
Object.defineProperty(navigator, "setAppBadge",
  {configurable: true, value: n => { window.__badge = n; return Promise.resolve() }})
Object.defineProperty(navigator, "clearAppBadge",
  {configurable: true, value: () => { window.__badge = 0; return Promise.resolve() }})
"""


def signed_in_page(person, path):
    """A new page of `person` at `path`, signing in again if an earlier check signed them out."""
    page = person.new_page()
    page.goto(path)
    if "/sign-in" in page.url:
        page.get_by_label("Email").fill(person.email)
        page.get_by_label("Password").fill(PASSWORD)
        page.get_by_role("button", name="Sign in").click()
        page.wait_for_url(lambda url: "/sign-in" not in url)
        page.goto(path)
    connected(page)
    return page


@check("installed app: the page sets the app badge to the unread total and clears it once read")
def app_badge(run):
    page = signed_in_page(run.lee, "/threads")
    page.add_init_script(STUB_BADGE)
    page.reload()
    connected(page)
    post(run.owner.goto(ROOM), "Badge check")
    page.wait_for_function(
        "() => { const n = Number(document.querySelector('#app-badge').dataset.count);"
        " return n > 0 && window.__badge === n }")
    run.lee.goto(ROOM, page)
    message_by_text(page, "Badge check").wait_for()
    page.wait_for_function(
        "() => window.__badge === Number(document.querySelector('#app-badge').dataset.count)")
    page.close()


class PushStandIn:
    """A stand-in push service on a loopback port: answers 201 to every POST
    and keeps what it was sent. The app may send to it only because the
    browser check sets TECHAT_BROWSER_CHECK_PUSH (read by config/dev.exs)."""

    def __init__(self):
        received = self.received = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                headers = {k.lower(): v for k, v in self.headers.items()}
                received.append({"path": self.path, "headers": headers, "size": len(body)})
                self.send_response(201)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *args):
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.endpoint = f"http://127.0.0.1:{self.server.server_address[1]}/push"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def wait_for(self, count):
        """Waits until it has been sent `count` notifications; returns the last."""
        deadline = time.monotonic() + TIMEOUT_MS / 1000
        while len(self.received) < count:
            ensure(time.monotonic() < deadline, f"the stand-in push service got {len(self.received)} of {count}")
            time.sleep(0.05)
        return self.received[count - 1]

    def close(self):
        self.server.shutdown()
        self.server.server_close()


# The push manager in the page, stubbed so the browser's own push service
# is never reached: subscribe hands back a subscription at the stand-in's
# address, with a real P-256 key and auth secret made in the page, so the
# server can encrypt to it.
STUB_PUSH = """
(endpoint => {
  let current = null
  const text = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes)))
    .replace(/\\+/g, "-").replace(/\\//g, "_").replace(/=+$/, "")
  PushManager.prototype.subscribe = async function (options) {
    const pair = await crypto.subtle.generateKey({name: "ECDH", namedCurve: "P-256"}, true, ["deriveBits"])
    const p256dh = text(await crypto.subtle.exportKey("raw", pair.publicKey))
    const auth = text(crypto.getRandomValues(new Uint8Array(16)))
    current = {
      endpoint: `${endpoint}/${crypto.randomUUID()}`,
      options: {userVisibleOnly: true, applicationServerKey: options.applicationServerKey},
      toJSON() { return {endpoint: this.endpoint, keys: {p256dh, auth}} },
      unsubscribe: async () => { current = null; window.__pushUnsubscribed = true; return true },
    }
    return current
  }
  PushManager.prototype.getSubscription = async function () { return current }
})(%s)
"""


NO_NOTIFICATIONS_IN_WEBKIT = ("Playwright's WebKit ignores grant_permissions for notifications: "
                              "permission stays default and requestPermission answers denied")


@check("notifications: a device is saved, gets a test, is renamed and removed (push stubbed, stand-in service)")
def notifications(run):
    skip_in(run, "webkit", NO_NOTIFICATIONS_IN_WEBKIT)
    context = run.lee.context
    context.add_init_script(STUB_PUSH % json.dumps(run.push.endpoint))
    context.grant_permissions(["notifications"])
    page = run.lee.goto("/settings/notifications")
    state = page.locator("#device-state")
    expect(state).to_have_text("Notifications are off on this device.")
    page.locator("#turn-on").click()
    expect(state).to_contain_text("Notifications are on for this device")
    device = page.locator("#devices > li")
    expect(device).to_have_count(1)
    expect(device).to_contain_text("This device")
    page.locator("#send-test").click()
    sent = run.push.wait_for(1)
    headers = sent["headers"]
    ensure(headers.get("content-encoding") == "aes128gcm" and headers.get("authorization", "").startswith("vapid ")
           and sent["size"] > 0, f"the stand-in got {sent}")
    device.get_by_role("button", name="Rename").click()
    device.get_by_label("Device name").fill("Browser check laptop")
    device.get_by_role("button", name="Save name").click()
    expect(device).to_contain_text("Browser check laptop")
    expect(state).to_have_text("Notifications are on for this device (Browser check laptop).")
    confirm(page, device.get_by_role("button", name="Remove"))
    expect(page.locator("#no-devices")).to_be_visible()
    page.wait_for_function("() => window.__pushUnsubscribed === true")
    expect(state).to_have_text("Notifications are off on this device.")
    context.clear_permissions()
    page = run.lee.new_page()
    page.add_init_script("Object.defineProperty(Notification, 'permission', {get: () => 'denied'})")
    run.lee.goto("/settings/notifications", page)
    expect(page.locator("#device-state")).to_contain_text("Notifications are blocked")
    expect(page.locator("#turn-on")).to_have_count(0)
    page.close()


@check("notifications: on Every message, a plain message from another person is pushed (stand-in service)")
def every_message(run):
    skip_in(run, "webkit", NO_NOTIFICATIONS_IN_WEBKIT)
    context = run.lee.context
    context.add_init_script(STUB_PUSH % json.dumps(run.push.endpoint))
    context.grant_permissions(["notifications"])
    page = signed_in_page(run.lee, "/settings/notifications")
    page.locator("#turn-on").click()
    expect(page.locator("#device-state")).to_contain_text("Notifications are on for this device")

    run.lee.goto(ROOM, page)
    bell = page.locator("#room-notifications summary")
    bell.click()
    page.locator("#notification-level-everything").click()
    expect(bell).to_have_attribute("aria-label", "Room notifications: Every message")
    expect(page.locator("#sidebar .level-indicator[data-level=everything]")).to_have_count(1)

    # Lee looks at another page, so the room is not in front of them.
    for other in context.pages:
        if other.url.endswith(ROOM):
            run.lee.goto("/settings/notifications", other)
    before = len(run.push.received)
    post(run.owner.goto(ROOM), "Every message check: no mention here")
    run.push.wait_for(before + 1)

    run.lee.goto(ROOM, page)
    bell.click()
    page.locator("#notification-level-all").click()
    expect(bell).to_have_attribute("aria-label", "Room notifications: Default")
    run.lee.goto("/settings/notifications", page)
    confirm(page, page.locator("#devices > li").get_by_role("button", name="Remove"))
    expect(page.locator("#no-devices")).to_be_visible()
    context.clear_permissions()
    page.close()


# A page whose session ended goes to sign-in within this many seconds,
# rather than LiveView's 5 to 10 second reload after "Connection lost".
SESSION_END_S = 3


def sent_to_sign_in(page, started):
    """The page reaches sign-in within SESSION_END_S of `started`."""
    left = SESSION_END_S - (time.monotonic() - started)
    page.wait_for_url(re.compile(r"/sign-in$"), timeout=max(left, 0.1) * 1000)
    took = time.monotonic() - started
    ensure(took <= SESSION_END_S, f"the page took {took:.1f}s to reach sign-in")
    connected(page)


@check("session end: signing out in another tab sends the open page to sign-in within 3 s")
def sign_out_elsewhere(run):
    page = run.lee.goto(ROOM)
    other = run.lee.goto(ROOM, run.lee.new_page())
    started = time.monotonic()
    account_menu(other, "Sign out")
    other.wait_for_url(re.compile(r"/sign-in$"))
    sent_to_sign_in(page, started)
    other.close()


IPHONE_UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15"
             " (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1")


@check("session end: a second browser shows under Signed-in devices; Sign out sends it to sign-in within 3 s")
def signed_in_devices(run):
    context = run.browser.new_context(base_url=run.base, viewport={"width": 390, "height": 844},
                                      user_agent=IPHONE_UA)
    run.watch_context(context)
    phone = context.new_page()
    run.watch(phone, "owner-phone")
    sign_in(run, phone, run.owner)
    run.owner.goto(ROOM, phone)

    page = run.owner.goto("/profile")
    row = page.locator("#sessions > li", has_text="Safari on iPhone")
    expect(row).to_have_count(1)
    expect(page.locator("#sessions > li", has_text="This device")).to_have_count(1)
    expect(page.locator("#sessions > li", has_text="This device").get_by_role("button")).to_have_count(0)
    started = time.monotonic()
    confirm(page, row.get_by_role("button", name=re.compile("^Sign out")))
    sent_to_sign_in(phone, started)
    expect(page.locator("#sessions > li", has_text="Safari on iPhone")).to_have_count(0)
    context.close()


@check("session end: deactivation sends the person's open page to sign-in within 3 s")
def deactivate(run):
    other = run.kai.goto(ROOM)
    page = run.owner.goto("/members")
    started = time.monotonic()
    confirm(page, page.locator("#members li", has_text="Kai Moss").get_by_role("button", name=re.compile("^Deactivate")))
    expect(page.locator("#members li", has_text="Kai Moss")).to_contain_text("deactivated")
    sent_to_sign_in(other, started)
    other.get_by_label("Email").fill(run.kai.email)
    other.get_by_label("Password").fill(PASSWORD)
    other.get_by_role("button", name="Sign in").click()
    other.wait_for_url(re.compile(r"/sign-in$"))
    expect(other.get_by_role("alert").first).to_be_visible()


@check("owners: an owner makes a second owner, who sees Members; taking the role closes it")
def second_owner(run):
    page = run.owner.goto("/members")
    row = page.locator("#members li", has_text=run.lee.name)
    confirm(page, row.get_by_role("button", name=re.compile("^Make owner")))
    expect(page.locator("#flash-info")).to_contain_text(f"{run.lee.name} is now an owner.")
    expect(row).to_contain_text("owner")

    members = run.lee.goto("/members")
    if "/sign-in" in members.url:  # signed out by an earlier check; sign-in returns to /members
        members.get_by_label("Email").fill(run.lee.email)
        members.get_by_label("Password").fill(PASSWORD)
        members.get_by_role("button", name="Sign in").click()
        members.wait_for_url(re.compile(r"/members$"))
        connected(members)
    expect(members.get_by_role("heading", name="Members", exact=True)).to_be_visible()
    expect(members.locator("#sidebar a[href='/members']")).to_have_count(1)
    connected(members)

    page = run.owner.goto("/members")
    row = page.locator("#members li", has_text=run.lee.name)
    confirm(page, row.get_by_role("button", name=re.compile("^Remove owner")))
    expect(page.locator("#flash-info")).to_contain_text(f"{run.lee.name} is no longer an owner.")
    # Lee's open Members page closes at once.
    members.wait_for_url(lambda url: not url.endswith("/members"), timeout=3000)
    status = run.lee.context.request.get(run.base + "/members").status
    ensure(status == 404, f"a former owner opens /members with {status}")


# --- long names, the accessibility tree, the origin hint ------------------

# The longest allowed one-word names (Techat.Names: 80 characters), in a
# wide letter: a member, an agent of Ada's, and a room, with everything a
# page lists made with them. Prints the room's slug, a thread's parent and
# the agent's id as JSON.
LONG = 80
SEED_LONG_NAMES = """
Techat.Release.start()
alias Techat.{Chat, Questions, Repo}
alias Techat.Accounts.{Agents, Member, Scope}
ada = Repo.get_by!(Member, email: "ada@example.com")
ada_scope = Scope.for_member(ada)
long =
  %%Member{role: "member"}
  |> Member.registration_changeset(%%{"name" => "M" <> String.duplicate("W", %(n)d),
       "email" => "long@example.com", "password" => "browser check password"})
  |> Repo.insert!()
Techat.Chat.Memberships.join_default_rooms(long)
long_scope = Scope.for_member(long)
{:ok, room} = Chat.create_room(long_scope, %%{"name" => "R" <> String.duplicate("W", %(n)d), "kind" => "open"})
{:ok, _} = Chat.join_room(ada_scope, room.id)
{:ok, agent, _token} = Agents.add_agent(ada_scope, %%{"name" => "A" <> String.duplicate("W", %(n)d)})
{:ok, _} = Agents.add_to_room(ada_scope, agent.id, room.id)
agent_scope = Scope.for_member(Repo.preload(agent, :owner))
{:ok, parent} = Chat.create_message(long_scope, room, %%{"body" => "@Ada Owner overflowcheck from a long name"})
{:ok, _} = Chat.create_message(ada_scope, room, %%{"body" => "overflowcheck reply", "parent_id" => parent.id})
{:ok, _} = Chat.create_message(long_scope, room, %%{"body" => "overflowcheck long reply", "parent_id" => parent.id})
{:ok, _} = Chat.create_message(agent_scope, room, %%{"body" => "overflowcheck agent reply", "parent_id" => parent.id, "work_label" => String.duplicate("w", 40)})
{:ok, _} = Chat.create_message(agent_scope, room, %%{"body" => "overflowcheck agent post", "work_label" => String.duplicate("w", 40)})
{:ok, _} = Questions.ask(agent_scope, room, %%{"body" => "overflowcheck question?"})
IO.puts(Jason.encode!(%%{slug: room.slug, parent: parent.id, agent: agent.id}))
""" % {"n": LONG - 1}

# Every element whose right edge passes the window, by its tag, id and class.
PAST_THE_EDGE = """() => Array.from(document.querySelectorAll('.agent-badge'))
  .filter(el => el.getClientRects().length > 0)
  .filter(el => el.getBoundingClientRect().right > window.innerWidth + 0.5)
  .map(el => el.textContent.trim().slice(0, 40))"""


@check("long names: no page scrolls sideways at 320 or 390 wide, and no agent badge runs past the edge")
def long_names(run):
    seeded = json.loads(mix_run(SEED_LONG_NAMES).strip().splitlines()[-1])
    room = f"/rooms/{seeded['slug']}"
    # A work request for the long-named agent, asked from the composer.
    page = run.owner.goto(room)
    box = page.locator("#composer-body")
    box.press_sequentially("@A" + "W" * 10)
    expect(page.locator("#mention-box-list [role=option]")).to_have_count(1)
    box.press("Enter")  # picks the agent from the list
    box.press_sequentially(" overflowcheck work")
    expect(page.locator("#composer-start")).to_be_visible()
    page.locator("#composer-start").click()
    expect(box).to_have_value("")
    paths = [room, f"{room}/threads/{seeded['parent']}", "/agents", f"/agents/{seeded['agent']}",
             "/direct/new", "/members", "/mentions", "/threads", "/questions", "/work",
             "/search?q=overflowcheck", "/profile", "/settings/notifications"]
    page = run.owner.page
    try:
        for width in (320, 390):
            page.set_viewport_size({"width": width, "height": 800})
            for path in paths:
                run.owner.goto(path)
                no_sideways_overflow(page, f"{path} at {width}")
                past = page.evaluate(PAST_THE_EDGE)
                ensure(not past, f"on {path} at {width}, agent badges run past the edge: {past}")
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})
    run.state["long_room"] = room


def headings(snapshot):
    """The headings of an aria snapshot, in order, as (level, name)."""
    found = re.findall(r'- heading "([^"]*)" \[level=(\d)\]', snapshot)
    return [(int(level), name) for name, level in found]


@check("accessibility: one h1 per page, before any other heading; the message lists are logs; the badge says Agent")
def accessibility_tree(run):
    _, thread = run.state["thread"]
    for path in (ROOM, thread, "/agents", "/members", "/mentions", "/threads", "/questions", "/work",
                 "/search", "/profile", "/settings/notifications", "/direct/new"):
        page = run.owner.goto(path)
        found = headings(page.locator("body").aria_snapshot())
        ones = [h for h in found if h[0] == 1]
        ensure(len(ones) == 1, f"{path} has {len(ones)} level-1 headings: {found}")
        ensure(found[0][0] == 1, f"on {path} the first heading is {found[0]}, not the page's h1")
    page = run.owner.goto(thread)
    expect(page.get_by_role("log", name="Messages")).to_have_count(1)
    expect(page.get_by_role("log", name="Replies")).to_have_count(1)
    for name in ("Messages", "Replies"):
        log = page.get_by_role("log", name=name)
        ensure(log.get_attribute("aria-relevant") == "additions", f"the {name} log announces more than additions")
        expect(log).to_have_attribute("aria-live", "polite")
    badge = page.locator("#messages .agent-badge").first
    ensure("Agent" in badge.aria_snapshot(), f"the agent badge reads {badge.aria_snapshot()!r}")
    # Loading older messages quiets the log while they arrive.
    page = run.owner.goto("/rooms/history")
    log = page.get_by_role("log", name="Messages")
    expect(log).to_have_attribute("aria-live", "polite")
    page.get_by_role("button", name="Load older messages").click()
    expect(log).to_have_attribute("aria-live", "off")
    expect(log).to_have_attribute("aria-live", "polite")


def axe(page, where):
    """Fails on anything axe-core finds. It is handed to the page by the
    browser's debugger, which the Content-Security-Policy does not stop."""
    # Not while a page is still loading: the page-load bar is a <canvas>
    # outside every landmark, and on a loaded machine it is on screen.
    page.wait_for_function(SETTLED)
    if not page.evaluate("() => !!window.axe"):
        page.evaluate(AXE.read_text())
    # What is still fading in would be read at half its contrast.
    page.evaluate(
        """() => Promise.race([new Promise(done => setTimeout(done, 1000)),
             Promise.all(document.getAnimations().map(a => a.finished.catch(() => null)))])"""
    )
    found = page.evaluate("() => axe.run(document, {resultTypes: ['violations']}).then(r => r.violations)")
    ensure(not found, f"axe-core on {where}: " + "; ".join(
        f"{v['id']} ({v['help']}): " + ", ".join(f"{n['target']} {n['html'][:120]}" for n in v["nodes"][:3])
        for v in found))


@check("long posts & quick copy: collapse/expand survives patches; copy code & copy link work; 390px touch & axe")
def long_posts_and_quick_copy(run):
    page = run.owner.page
    allow_clipboard(run, run.owner.context)
    run.owner.goto(ROOM)

    # Post a tall message (> 460px) and a message with a fenced code block.
    long_lines = "\n\n".join(f"Long collapse line {i} with enough text to wrap nicely." for i in range(1, 22))
    post(page, long_lines)
    long_msg = message_by_text(page, "Long collapse line 1 ").last
    long_id = long_msg.get_attribute("data-message-id")
    wrap = page.locator(f"#message-body-wrap-{long_id}")
    toggle = wrap.locator(".message-collapse-toggle")

    expect(wrap).to_have_attribute("data-collapsed", "true")
    expect(toggle).to_be_visible()
    expect(toggle).to_have_text("Show more")
    expect(toggle).to_have_attribute("aria-expanded", "false")

    # Expand and verify a LiveView reaction patch does not re-collapse it.
    toggle.click()
    expect(wrap).to_have_attribute("data-collapsed", "false")
    expect(toggle).to_have_text("Show less")
    expect(toggle).to_have_attribute("aria-expanded", "true")

    long_msg.hover()
    page.locator(f"#react-{long_id} summary").click()
    page.locator(f"#react-{long_id}-check").click()
    expect(page.locator(f"#reaction-{long_id}-check")).to_be_visible()
    expect(wrap).to_have_attribute("data-collapsed", "false")
    expect(toggle).to_have_text("Show less")
    expect(toggle).to_have_attribute("aria-expanded", "true")

    # Collapse again.
    toggle.click()
    expect(wrap).to_have_attribute("data-collapsed", "true")
    expect(toggle).to_have_text("Show more")
    expect(toggle).to_have_attribute("aria-expanded", "false")

    # Code block copy + Copy message link.
    code_snippet = 'IO.puts("quick copy check")'
    post(page, f"Snippet check:\n\n```elixir\n{code_snippet}\n```")
    code_msg = message_by_text(page, "Snippet check:").last
    code_id = code_msg.get_attribute("data-message-id")
    # Short message with a single-line code block must not collapse.
    expect(page.locator(f"#message-body-wrap-{code_id} .message-collapse-toggle")).to_be_hidden()

    code_block = code_msg.locator(".code-block")
    expect(code_block).to_be_visible()
    code_block.hover()
    copy_code_btn = code_block.locator(".code-copy-btn")
    expect(copy_code_btn).to_be_visible()
    copy_code_btn.click()
    expect(copy_code_btn).to_have_text("Copied")
    expect(page.locator("#clipboard-status")).to_have_text("Code copied")
    copied_code = clipboard_text(run, page)
    ensure(copied_code.strip() == code_snippet, f"copied code mismatch: {copied_code!r}")

    code_msg.hover()
    copy_link_btn = page.locator(f"#copy-link-{code_id}")
    expect(copy_link_btn).to_be_visible()
    copy_link_btn.click()
    expect(copy_link_btn).to_have_text("Copied")
    expect(page.locator("#clipboard-status")).to_have_text("Link copied")
    copied_url = clipboard_text(run, page)
    expected_url = f"{run.base}{ROOM}?at={code_id}"
    ensure(copied_url == expected_url, f"copied link mismatch: {copied_url!r} != {expected_url!r}")

    # A refused copy (#136) says so: the code is selected with the sentence
    # in the button, and Copy link says Not copied.
    page.evaluate(REFUSE_CLIPBOARD)
    code_block.hover()
    copy_code_btn.click()
    expect(copy_code_btn).to_have_text(COPY_BY_HAND)
    expect(page.locator("#clipboard-status")).to_have_text(COPY_BY_HAND)
    selected = page.evaluate("() => window.getSelection().toString()")
    ensure(selected.strip() == code_snippet, f"the selected text is {selected!r}")
    code_msg.hover()
    copy_link_btn.click()
    expect(copy_link_btn).to_have_text("Not copied")
    expect(page.locator("#clipboard-status")).to_have_text(
        "The link was not copied: the browser did not allow it.")

    # Opening the copied permalink navigates cleanly to that message.
    page.goto(copied_url)
    connected(page)
    expect(page.locator(f"#message-{code_id}")).to_be_visible()

    # 390px touch check: Show more and code Copy are >= 44px and pass axe-core.
    touch_ctx = run.browser.new_context(
        base_url=run.base, viewport={"width": 390, "height": 844}, has_touch=True, is_mobile=True
    )
    run.watch_context(touch_ctx)
    try:
        tpage = touch_ctx.new_page()
        run.watch(tpage, "touch-copy")
        sign_in(run, tpage, run.lee)
        tpage.goto(ROOM)
        connected(tpage)
        expect(tpage.locator(f"#message-body-wrap-{long_id} .message-collapse-toggle")).to_be_visible()
        expect(tpage.locator(f"#message-body-wrap-{code_id} .code-copy-btn")).to_be_visible()
        small_toggle = tpage.evaluate(
            SMALL_TARGETS, [f"#message-body-wrap-{long_id} .message-collapse-toggle", 44]
        )
        ensure(not small_toggle, f"Show more under 44px on touch: {small_toggle}")
        small_copy = tpage.evaluate(
            SMALL_TARGETS, [f"#message-body-wrap-{code_id} .code-copy-btn", 44]
        )
        ensure(not small_copy, f"code Copy under 44px on touch: {small_copy}")
        axe(tpage, "390px long post and code block")
    finally:
        touch_ctx.close()


@check("long posts: what a collapsed post hides is not reached by Tab until Show more")
def collapsed_post_tab(run):
    page = run.owner.goto(ROOM)
    lines = "\n\n".join(f"Hidden-link line {i} with enough text to wrap nicely." for i in range(1, 24))
    post(page, f"{lines}\n\n[a late link](https://example.test/late)")
    item = message_by_text(page, "Hidden-link line 1 ").last
    item_id = item.get_attribute("data-message-id")
    wrap = page.locator(f"#message-body-wrap-{item_id}")
    expect(wrap).to_have_attribute("data-collapsed", "true")
    late = wrap.get_by_role("link", name="a late link", include_hidden=True)

    # Safari's Tab skips links unless a setting says otherwise; Option+Tab reaches them.
    tab = "Alt+Tab" if run.engine == "webkit" else "Tab"

    def tab_through():
        item.focus()
        reached = []
        for _ in range(20):
            page.keyboard.press(tab)
            if page.evaluate(f"() => !document.activeElement.closest('#message-{item_id}')"):
                break
            reached.append(page.evaluate("() => document.activeElement.textContent.trim()"))
        return reached

    reached = tab_through()
    ensure("a late link" not in reached, f"Tab reached a hidden link: {reached}")
    ensure("Show more" in reached, f"Tab never reached Show more: {reached}")
    ensure(late.evaluate("el => !!el.closest('[inert]')"), "the hidden link is not inert")
    wrap.get_by_role("button", name="Show more").click()
    expect(wrap).to_have_attribute("data-collapsed", "false")
    page.wait_for_function("el => !el.closest('[inert]')", arg=late.element_handle())
    skip_in(run, "webkit", "after a click WebKit's next Tab starts from the clicked button, even once focus() "
            "has moved, so it passes the link above Show less; from the message alone Option+Tab reaches it")
    reached = tab_through()
    ensure("a late link" in reached, f"after Show more, Tab did not reach the link: {reached}")


@check("axe-core: no accessibility fault on any page, light and dark, wide and narrow")
def axe_pages(run):
    page = run.owner.page
    _, thread = run.state["thread"]
    paths = [ROOM, thread, "/rooms", "/rooms/new", "/rooms/history", run.state["long_room"], "/direct/new", "/agents",
             "/members", "/mentions", "/threads", "/questions", "/work", "/search?q=first", "/profile",
             "/settings/notifications", "/settings/tokens", "/admin"]
    try:
        for scheme, width in (("light", 1280), ("dark", 1280), ("light", 390), ("dark", 390)):
            page.emulate_media(color_scheme=scheme)
            page.set_viewport_size({"width": width, "height": 800})
            for path in paths:
                run.owner.goto(path)
                axe(page, f"{path}, {scheme}, {width}px")
    finally:
        page.emulate_media(color_scheme="light")
        page.set_viewport_size({"width": 1280, "height": 800})


@check("axe-core: no accessibility fault in what opens: menus, lists, the drawer, a dialog; nor signed out")
def axe_opened(run):
    page = run.owner.goto(ROOM)
    page.locator("#signed-in-member").click()
    axe(page, "the account menu")
    page.keyboard.press("Escape")
    for summary in page.locator("#main header details > summary").all():
        summary.click()
        axe(page, f"the {summary.inner_text()!r} popover")
        page.keyboard.press("Escape")
    page.locator("#composer-body").press_sequentially("@")
    expect(page.locator("#mention-box-list [role=option]").first).to_be_visible()
    axe(page, "the @ list")
    page.locator("#composer-body").fill("")
    mine = message_by_text(page, "a thread parent")
    mine.hover()
    axe(page, "a message's actions")
    mine.get_by_role("button", name="Remove").click()
    expect(page.locator("#confirm-dialog")).to_be_visible()
    axe(page, "the confirm dialog")
    page.locator("#confirm-dialog-cancel").click()
    try:
        page.set_viewport_size({"width": 390, "height": 844})
        page.locator("#sidebar-open").click()
        expect(page.locator("#sidebar")).to_be_visible()
        axe(page, "the drawer")
        page.keyboard.press("Escape")
    finally:
        page.set_viewport_size({"width": 1280, "height": 800})
    context = run.browser.new_context(base_url=run.base)
    run.watch_context(context)
    try:
        page = context.new_page()
        run.watch(page, "signed out")
        page.goto("/sign-in")
        connected(page)
        axe(page, "/sign-in")
    finally:
        context.close()


@check("origin: a page opened at an address the install does not expect says where; a loopback spelling goes live")
def origin_hint(run):
    skip_in(run, "webkit", "WebKit has no host resolver rules, so the check has no other name for this machine")
    port = urllib.parse.urlsplit(run.base).port
    # Not watched: its refused socket is the point, and its host is not ours.
    context = run.browser.new_context()
    try:
        page = context.new_page()
        page.goto(f"http://{ORIGIN_CHECK_HOST}:{port}/sign-in")
        hint = page.locator("#origin-hint")
        expect(hint).to_be_visible(timeout=20_000)
        expect(hint).to_contain_text(run.base)
        expect(page.locator("#origin-hint-link")).to_have_attribute("href", run.base + "/sign-in")
        page = context.new_page()
        page.goto(f"http://127.0.0.1:{port}/sign-in")
        connected(page)
        expect(page.locator("#origin-hint")).to_be_hidden()
    finally:
        context.close()


# Another name for this machine, resolved by the browser alone, so a page can
# be opened at an address the install does not expect.
ORIGIN_CHECK_HOST = "origin-check.test"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True)
    parser.add_argument("--scratch", required=True)
    parser.add_argument("--shots", required=True, help="where a failure's screenshots go")
    parser.add_argument("--only", help="run checks up to and including the one whose name has this text")
    parser.add_argument("--engine", choices=["chromium", "webkit"], default="chromium")
    parser.add_argument("--repeat", type=int, default=1,
                        help="with --only, run the check it names this many times in a row")
    args = parser.parse_args()

    started = time.monotonic()
    with sync_playwright() as p:
        if args.engine == "webkit":
            # Playwright's WebKit: the engine of Safari, iPhones and the
            # macOS desktop app, though not Safari itself.
            browser = p.webkit.launch(headless=True)
        else:
            # The system browser when named, else Playwright's full Chromium build:
            # its smaller "headless shell" says notifications are always denied.
            options = {"headless": True, "args": [f"--host-resolver-rules=MAP {ORIGIN_CHECK_HOST} 127.0.0.1"]}
            if os.environ.get("CHROMIUM"):
                options["executable_path"] = os.environ["CHROMIUM"]
            else:
                options["channel"] = "chromium"
            browser = p.chromium.launch(**options)
        run = Run(browser, args.base, args.scratch)
        run.engine = args.engine
        run.shots = args.shots
        run.owner = Person(run, "owner", "Ada Owner", "ada@example.com")
        run.lee = Person(run, "lee", "Lee Park", "lee@example.com", timezone_id="Asia/Kolkata")
        run.kai = Person(run, "kai", "Kai Moss", "kai@example.com")

        run.push = PushStandIn()

        name, passed, skipped = "start", 0, []
        try:
            for name, fn in CHECKS:
                last = bool(args.only and args.only in name)
                for round_ in range(args.repeat if last else 1):
                    t = time.monotonic()
                    try:
                        fn(run)
                    except Skipped as reason:
                        run.clean()
                        skipped.append(name)
                        print(f"skip {name} (in {args.engine}: {reason})", flush=True)
                        break
                    run.clean()
                    passed += 1 if round_ == 0 else 0
                    again = f" [{round_ + 1} of {args.repeat}]" if last and args.repeat > 1 else ""
                    print(f"ok   {name}{again} ({time.monotonic() - t:.1f}s)", flush=True)
                if last:
                    break
        except Exception as error:  # noqa: BLE001 - every failure is reported the same way
            report(run, name, error)
            browser.close()
            run.push.close()
            sys.exit(1)
        browser.close()
        run.push.close()
    # Every check defined must have run and passed, or be one this engine
    # skips for a reason it names; --only is never a pass.
    if passed + len(skipped) != len(CHECKS):
        print(f"browser-check: FAIL: {passed} of {len(CHECKS)} checks ran and passed", file=sys.stderr)
        sys.exit(1)
    also = f", {len(skipped)} skipped in {args.engine}" if skipped else ""
    print(f"browser-check: ok, {passed} of {len(CHECKS)} checks{also} ({time.monotonic() - started:.0f}s)")


def report(run, name, error):
    print(f"browser-check: FAIL: {name}", file=sys.stderr)
    print(f"  {type(error).__name__}: {error}", file=sys.stderr)
    if not isinstance(error, Failure):
        traceback.print_exc(limit=4, file=sys.stderr)
    for who, text in run.errors:
        print(f"  [{who}] {text}", file=sys.stderr)
    # A navigation that never reaches "load" is waiting on one of these.
    now = time.monotonic()
    for request, (who, since) in list(run.pending.items()):
        if now - since > 2:
            print(f"  [{who}] still pending after {now - since:.0f}s: {request.resource_type} {request.url}",
                  file=sys.stderr)
    print("  console (last 30 lines):", file=sys.stderr)
    for line in run.logs[-30:]:
        print(f"    {line}", file=sys.stderr)
    shots = run.shots
    os.makedirs(shots, exist_ok=True)
    for who, pages in run.pages.items():
        for i, page in enumerate(pages):
            if page.is_closed() or page.url == "about:blank":
                continue
            path = os.path.join(shots, f"{who}-{i}.png")
            try:
                page.screenshot(path=path, timeout=5000)
                print(f"  screenshot: {path} ({page.url})", file=sys.stderr)
            except Exception:  # noqa: BLE001 - a page that cannot be shot is skipped
                pass


if __name__ == "__main__":
    main()
