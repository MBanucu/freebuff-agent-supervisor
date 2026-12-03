#!/usr/bin/env python3
"""Read-only HTTP server for the session inventory.

This is a thin layer over `spawn-freebuff-agent`: it reimplements no state,
it shells out to `sessions --json` and `status NAME --json` and returns what
those print. `--source pane|log|concord|auto` is forwarded to both, so the page
and the JSON API read the same source as the CLI. Standard library only
(`http.server`), no third-party packages.

Routes:
  GET  /                       the progressive page: the cards painted
                               from this server's own index of the
                               worktrees, the file-only half of a row
                               read natively (#445, #458), with a
                               `data-field` cell per slow value for
                               /live.js to fill (#242, #442), and one of
                               the two routes with a script and a
                               `script-src 'self'` policy
  GET  /full                   the frozen page `gui --snapshot` writes: one
                               full `sessions` read, the action forms and
                               the gc report, with no script
  GET  /live                   the progressive page, kept as an alias
  GET  /live.js                the patcher both progressive routes carry,
                               from gui/live.js
  GET  /api/live               the phase-2/3/4 patches as a stream of ndjson
                               lines, one per field as the CLI reads it
  GET  /api/events             the same patch shape as SSE: the rows and
                               fields that changed since the page was
                               painted (#444)
  GET  /api/sessions           `sessions --json`, verbatim
  GET  /tty/N                  302 to a ttyd viewing `tmux attach -t fb-N`
  GET  /session/N              a read-only pane view from one capture-pane
  GET  /api/session/N/pane     `status N --json`, verbatim
  POST /api/session/N/stop     `stop N`, plus `--graceful` with ?graceful=1
  POST /api/session/N/send     `send N TEXT`: a JSON body {"text": ...}, or
                               the page's form (text, nonce, confirm)
  POST /api/gc                 `gc`, plus `--dry-run` with ?dry=1

Every mutating route is one CLI call: 202 with the CLI's own `key=value`
output, or 409/500 with its exit status and message. Nothing here
reimplements a decision the CLI makes, so the two cannot drift.

The served page also carries Stop / Stop (graceful) / gc forms. A form POST
is cookie-authenticated, so it must carry the per-server `form_nonce` and
must not present a foreign `Origin`, and a successful action answers 303
back to `/` (gc: to a one-shot report URL) instead of a replayable body.
Stop renders a confirmation page from the first POST and runs on the
second, so a stray click cannot end a live session. A bearer-token POST
needs no nonce, which is why curl and the CLI keep working, and
`--read-only` serves no forms and still answers every POST 403.

The page is a snapshot: its header carries the UTC time its data was
captured and how old that data was at render, and a Refresh link that
reloads the page it is on through the cookie. `--refresh N` (default 0, off,
at least 5 s) also emits a meta refresh on `/full`, the frozen page, for a
kiosk view; `/` patches itself and carries no reload tag, which `gui
--serve` says at startup. The same tag is emitted in read-only mode, where
no form can lose text to the reload. `--refresh` is the no-script fallback
(#444): a page with `/live.js` follows `/api/events` instead, one connection
per page, so a stop or a merged PR arrives without a reload.

The live view (`GET /session/N`) is one `tmux capture-pane`: 64-131 ms
measured on the phone, against 140 s for `sessions` with four agents live,
so the view never calls the inventory. Its header's state and idle come from
one `status N --json`, bounded by its own small SESSION_STATUS_TIMEOUT; when
that read is slow it drops out of the header rather than holding the page. `--session-refresh N`
(default 2, 0 off) reloads the view with a meta tag, and the page carries
the same Stop / Stop (graceful) / Send forms a card does, none of them under
`--read-only`. A session that has ended is a page with the last frame the
view rendered, or its result file's evidence, and a `session ended` banner:
no refresh tag and no forms, because there is nothing left to reload or act
on (#249).

`GET /` is the progressive page (#242, #442). The dashboard was one
`sessions` read over every worktree, and on a phone that measured minutes, so
the route a reader lands on paints from `sessions --json-lines --phases 1`
(files only, no git, gh or tmux) through `gui --snapshot --progressive`,
which leaves every slow value as an empty cell carrying
`data-field="NAME:FIELD"`. The page carries one
`<script src="/live.js"></script>`, and `GET /api/live` runs `--phases 2,3,4`
and writes each line to the response as it arrives, so the cells fill in
place and nothing is collected first, one row at a time (#443). Both reads
are bounded by
RENDER_TIMEOUT: they are inventory reads, not actions. A stream that overruns
its bound is killed and ends with one `{"type": "error"}` line the script
can show, because the headers are already sent. `GET /live` is the same page
under its old name, so a link or a doc written before #442 still opens the
patched dashboard.

The frozen page is `GET /full` (#442): one full `sessions` read, the action
forms, `?gc=<key>` and `--refresh`. It is what `/` used to serve, what
`gui --snapshot` writes as a file, and what a reader asks for when the whole
picture in one body is worth the wait. The two pages name each other in the
header — `frozen copy` from `/`, `live` from `/full` — and only `/full`
reloads itself: `/` patches in place, so a meta reload would restart its
stream. No state lives here: both are GETs, so `--read-only` and the nonce
rules on the forms are unchanged, and `/full` keeps the strict policy below
without `script-src` and serves no script.

Auth: every request needs the token, compared in constant time. It is
accepted as `Authorization: Bearer ...`, as the `fb_token` cookie, or as
`?token=...` on GET so a browser can bootstrap the cookie. Without --token
the server generates one and prints it once to stderr; it is never written
to a log file.

Binding: 127.0.0.1 by default. A non-loopback address is refused unless
--token was given explicitly; binding off-loopback is for a LAN or Tailscale
and this server terminates no TLS, so put a reverse proxy in front of it.

Headers and Host: every response, errors and redirects included, carries
the CSP, nosniff, frame and referrer headers a `<meta>` tag cannot express
for framing, because `gui --snapshot` writes a file while this serves a
running, interactive page. A request whose `Host` is not a loopback name,
the configured `--host`, or an explicit `--allow-host` is answered 421 and
reaches no route, so a name that DNS-rebinds to 127.0.0.1 gets nothing.
"""

import argparse
import hmac
import html
import http.cookies
import ipaddress
import json
import os
import queue
import re
import secrets
import select
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

COOKIE = "fb_token"
NAME_RE = re.compile(r"[A-Za-z0-9_-]+")
# A call that changes something, or reads one session, is bounded by this: a
# hung CLI must not hold a request thread forever.
CLI_TIMEOUT = 30
# One inventory read is not one session: `/full` shells out to `gui
# --snapshot`, which runs `sessions` over every worktree, and on a phone with
# 86 worktrees that measured 95 s. The 30 s cap above would kill that page on
# every load (#237), so the two inventory routes get their own bound. `/`
# paints from the index and pays none of it (#458).
DEFAULT_RENDER_TIMEOUT = 300.0
# `send` text is a short follow-up, not a payload; the cap keeps a wrong or
# hostile Content-Length from turning a request thread into a sink.
MAX_BODY = 64 * 1024
# `send` is the one action that types into a live agent's composer, so it has
# two guards of its own: a cap on the text (a paste of a whole log is never
# intended) and a per-session cooldown (a double-click or a reload must not
# type the same follow-up twice). The cap is the `--send-max` default.
DEFAULT_SEND_MAX = 2000
DEFAULT_SEND_INTERVAL = 5.0
# The live session view (#247) is one `capture-pane`, so it must stay cheap:
# the default tail is 55 lines, a URL can ask for more but not the whole
# scrollback, and one status read feeds the header without delaying it past
# a status bound of its own. The view reloads itself every DEFAULT_SESSION_REFRESH
# seconds unless --session-refresh turns that off.
SESSION_LINES = 55
SESSION_LINES_MAX = 300
DEFAULT_SESSION_REFRESH = 2
# The view keeps the last frame it rendered (#249): a session can end between
# two reloads, capture-pane on a dead session fails, and that frame is the
# last evidence a reader can still get. The cache is per server process and
# bounded oldest-first, so a long-lived server over many worktrees stays small.
SESSION_FRAMES_MAX = 64
# The result file a run writes about itself; the view reads it when a dead
# session left no frame to keep (#249).
RESULT_FILE = ".agent-result"
# The view's own bound, separate from the inventory render bound above: the
# page is one `capture-pane` plus one header `status`, so a hung CLI must cost
# a header row, not a two-minute wait. It shares nothing with
# RENDER_TIMEOUT, which bounds the slow `sessions` read behind `/` (#237).
SESSION_STATUS_TIMEOUT = 1.5
# What a capture may carry that is not text: CSI and OSC sequences, two-byte
# escapes, and the C0 controls other than tab and newline. The view is text,
# so none of these belongs in the page.
ANSI_RE = re.compile(
    r"\x1b\[[0-?]*[ -/]*[@-~]"
    r"|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"
    r"|\x1b[@-Z\\-_]"
    r"|[\x00-\x08\x0b-\x1f\x7f]")
# The states a card draws no Stop button for are the table's `terminal`
# column (`STATE_TERMINAL`, filled at startup): a run that is over, whatever
# the row's name (#496).


def _send_interval():
    """The per-session cooldown window, in seconds.

    The window is wall clock, so a check that asserts the refusal races it on
    a loaded machine: the first send's timestamp can already be 5 s old by the
    time the second request arrives (#188). The suite pins the window through
    FB_GUI_SEND_INTERVAL instead of sleeping; 0 turns the guard off. An
    unreadable or negative value keeps the default, because a typo must not
    widen a guard by accident.
    """
    raw = os.environ.get("FB_GUI_SEND_INTERVAL", "")
    try:
        value = float(raw)
    except ValueError:
        return DEFAULT_SEND_INTERVAL
    if not 0.0 <= value < 86400.0:  # nan, negatives and absurd values
        return DEFAULT_SEND_INTERVAL
    return value


def _render_timeout():
    """The bound on one inventory read, in seconds.

    The dashboard's render is the slow call: it is one `sessions` read over
    every worktree, 95 s measured on this phone (#237), so it cannot share the
    30 s cap that bounds an action. A check that asserts the gateway time-out
    must not wait five minutes, so the value is pinnable through
    FB_GUI_RENDER_TIMEOUT; an unreadable, zero, negative or absurd value keeps
    the default, because a typo must not widen the bound by accident.
    """
    raw = os.environ.get("FB_GUI_RENDER_TIMEOUT", "")
    try:
        value = float(raw)
    except ValueError:
        return DEFAULT_RENDER_TIMEOUT
    if not 0.0 < value < 86400.0:  # nan, zero, negatives and absurd values
        return DEFAULT_RENDER_TIMEOUT
    return value


def _pinned_seconds(name, default):
    """A seconds value a check can pin through NAME.

    The event stream's two clocks are not user flags — the gh interval is the
    one a reader sets, because it costs a network read — but a check cannot
    wait fifteen seconds to see a heartbeat, so both are pinnable. An
    unreadable, zero, negative or absurd value keeps the default, like the
    render bound above.
    """
    raw = os.environ.get(name, "")
    try:
        value = float(raw)
    except ValueError:
        return default
    if not 0.0 < value < 86400.0:  # nan, zero, negatives and absurd values
        return default
    return value


SEND_INTERVAL = _send_interval()
RENDER_TIMEOUT = _render_timeout()
# The dashboard's change stream (#444): a page that is already open should see
# a stop, a finished agent or a merged PR arrive, and `--refresh` — which
# re-runs the whole read and throws away form text — is only the no-script
# fallback. The shared watcher stats the signals a run writes about itself
# once per tick and runs a read only when one moved, so an idle page costs a
# readdir and a handful of stats per worktree and no `git`, `gh` or `sessions`
# process. The gh interval is the one signal with no file to stat.
DEFAULT_EVENTS_GH = 60
DEFAULT_EVENTS_TICK = 1.0
DEFAULT_EVENTS_HEARTBEAT = 15.0
# A heartbeat is an SSE comment, not a message: the page ignores it, and its
# only job is to make a dead connection raise on write instead of looking idle.
EVENTS_SSE = "text/event-stream"
EVENTS_TICK = _pinned_seconds("FB_GUI_EVENTS_TICK", DEFAULT_EVENTS_TICK)
EVENTS_HEARTBEAT = _pinned_seconds("FB_GUI_EVENTS_HEARTBEAT",
                                   DEFAULT_EVENTS_HEARTBEAT)
TRUTHY = ("1", "true", "yes", "on")
# Constant strings, set on every response: the page has inline CSS and, on
# every route but `/` and `/live`, no script, so it needs no allowance beyond
# style-src.
# `frame-ancestors` and `form-action` are ignored in a `<meta>` CSP, which is
# why the server sends the policy as a header and `gui --snapshot` keeps its
# narrower meta for a file:// snapshot. connect-src 'self' stays for Chrome
# DevTools' own `/.well-known` probe, which the meta has carried since the
# dashboard had no server; without it default-src 'none' fills the console
# with violations.
CSP_BASE = (
    "default-src 'none'; style-src 'unsafe-inline'; img-src data:; "
    "connect-src 'self'; form-action 'self'; frame-ancestors 'none'; "
    "base-uri 'none'")
# The progressive page is the one that carries a script (#242): the patcher
# next to this file, from this server's own origin and nowhere else, and both
# of its routes get the allowance (#442). `'self'` is the same origin the
# cookie is scoped to, so a foreign page cannot load it and the page still has
# no inline script and no eval.
CSP_LIVE = CSP_BASE + "; script-src 'self'"
# The dashboard's two routes (#442): `/` is the progressive page a reader
# lands on and `/live` is its old name, kept so a link written before the
# rename still opens the patched page. Only these carry the script and its
# allowance; `/full`, the frozen page, carries neither.
PROGRESSIVE_PATHS = ("/", "/live")
FULL_PATH = "/full"
SECURITY_HEADERS = (
    ("Content-Security-Policy", CSP_BASE),
    ("X-Content-Type-Options", "nosniff"),
    ("X-Frame-Options", "DENY"),
    ("Referrer-Policy", "no-referrer"),
)
# The names a request may be addressed to. A public name can resolve to
# 127.0.0.1 (DNS rebinding), and every loopback port is same-site for the
# cookie, so anything else is a 421 before auth runs.
LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1")
# An action that redirects carries its report in memory, under a one-shot key
# in the Location, so a refresh cannot replay the POST and the report cannot
# pile up: it is taken on the next GET, expires, or is evicted oldest first.
FLASH_MAX = 20
FLASH_SECONDS = 300
TOOL = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "spawn-freebuff-agent",
)

# ---- the state vocabulary (#496) ----
# One CLI call at startup fills these from `spawn-freebuff-agent states
# --json`, whose rows are the table in `src/15-model.sh`: a badge's word, a
# card's colour and the set that ends a run are the table's, so a state is one
# row there and this file spells none of them. A state the table does not name
# renders as its `unknown` row, never as a default picked here.
STATE_ROWS = {}
STATE_UNKNOWN = "unknown"
STATE_TERMINAL = frozenset()
STATE_RESULT_WORDS = frozenset()


def load_states(root, timeout=10):
    """Fill the state vocabulary from the tool's table; return an error or "".

    A GUI that cannot read the table cannot colour a card without inventing a
    word, which is the drift #496 closed, so the caller refuses to serve
    instead of falling back to a list compiled in here.
    """
    global STATE_ROWS, STATE_UNKNOWN, STATE_TERMINAL, STATE_RESULT_WORDS
    argv = ["bash", TOOL, "--root", root, "states", "--json"]
    try:
        result = subprocess.run(argv, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return "cannot read the state table: %s" % exc
    if result.returncode != 0:
        message = result.stderr.decode("utf-8", "replace").strip()
        return ("cannot read the state table: %s" % message if message
                else "cannot read the state table: states exited %d"
                % result.returncode)
    try:
        payload = json.loads(result.stdout.decode("utf-8", "replace"))
        rows = payload["states"]
    except (ValueError, KeyError, TypeError) as exc:
        return "states --json is not the object the GUI reads: %s" % exc
    table = {}
    for row in rows:
        try:
            table[row["state"]] = {
                "class": row["class"],
                "source": row.get("source", ""),
                "terminal": bool(row.get("terminal")),
            }
        except (KeyError, TypeError):
            return "states --json has a row without a state and a class"
    if "unknown" not in table:
        return "the state table has no `unknown` row for a word it does not name"
    STATE_ROWS = table
    STATE_UNKNOWN = "unknown"
    STATE_TERMINAL = frozenset(
        w for w, row in table.items() if row["terminal"])
    # The rows whose `source` says a result file: the words `.agent-result` may
    # name, so a new result-file state is accepted without a second list.
    STATE_RESULT_WORDS = frozenset(
        w for w, row in table.items() if row["source"] == "result file")
    return ""


def states_payload():
    """The map `/live.js` carries: the rows and the unknown row's word."""
    return {"unknown": STATE_UNKNOWN, "rows": STATE_ROWS}


# The one stylesheet: `gui --snapshot` inlines it, and the action pages below
# inline the same file, so a colour or a spacing value is changed in one place.
# Only the styles are shared: each page keeps its own CSP, because a file://
# snapshot carries a narrow <meta> and this server sends headers.
STYLE_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                          "page.css")
# The progressive page's patcher (#242), served at /live.js. A missing file is
# answered 500 with this path in it, never as an empty 200: a page whose
# script silently did not load would stay a skeleton with a clean console.
LIVE_JS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "live.js")
# The one tag the progressive page adds to the rendered page; the renderer
# stays script-free, so a `gui --snapshot` file keeps the bytes it always had.
LIVE_TAG = b'<script src="/live.js"></script>\n'
# The marker `gui/live.js` leaves for the state map, replaced per response from
# the table read at startup (#496). The token is the assignment a browser never
# sees: it names the two rows the script colours a card from.
LIVE_STATES_TOKEN = b'/*fb-states*/{}'
# `/` and `/full` are one renderer (#442) — the renderer also writes a file
# beside no server, so it knows no route. The server inserts the way to the
# other copy after the page's `<h1>` and, on the frozen page, points the
# Refresh link at itself instead of at `/`. Both literals come from
# `snapshot_html`; a missing anchor is a 500 rather than a page that silently
# has no way back.
HEAD_ANCHOR = b"<h1>freebuff agents</h1>\n"
REFRESH_LINK = b'<a href="/">Refresh</a>'
LIVE_NAV = b'<p class="nav"><a href="/full">frozen copy</a></p>\n'
FROZEN_NAV = b'<p class="nav"><a href="/">live</a></p>\n'
# One JSON object per line, flushed as it arrives: the page fills a cell
# without waiting for the last slow field.
NDJSON = "application/x-ndjson"
# ttyd is read-only by default: `-W` is the flag that lets a client type, so a
# viewer is read-only exactly when `-W` is absent. ttyd 1.7.x has no `-R`.
TTYD_USER = "fb"
TTYD_READY_SECONDS = 5.0
TTYD_MISSING = ("terminal links disabled: ttyd not found; "
                "install ttyd or set FREEBUFF_TTYD")
TTYD_OFF = "terminal links: off (started without --ttyd)"


def ttyd_note(binary, wanted):
    """The one status line a served page carries about terminal links (#254).

    Three states, one sentence each: on and where the binary is, because that
    path is what a reader has to check; off because `--ttyd` was not given;
    and off because no binary was found, which is the same `TTYD_MISSING`
    text the `/tty/<name>` 503 body carries, so the page and the route agree.
    """
    if binary:
        return "terminal links: on (%s)" % binary
    if wanted:
        return TTYD_MISSING
    return TTYD_OFF


def valid_name(name):
    """The one name validator, shared by every route that takes a name.

    It mirrors `valid_name` in the bash tool and is applied before a name can
    reach a filesystem path or a subprocess argument.
    """
    return bool(name) and NAME_RE.fullmatch(name) is not None


def flag(query, key):
    """A query flag: ?key=1, ?key=true, ?key=yes or ?key=on."""
    value = (query.get(key) or [""])[0].strip().lower()
    return value in TRUTHY


def is_loopback(host):
    if host == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def host_name(raw):
    """HOST from a `Host` header, without its port, or None if malformed.

    Accepts `name[:port]` and `[v6][:port]`; a bare IPv6 literal without
    brackets is not what a browser sends and is rejected rather than guessed
    at, and a non-numeric or empty port is malformed rather than a name.
    """
    host = (raw or "").strip().lower()
    if not host:
        return None
    if host.startswith("["):
        end = host.find("]")
        if end < 0:
            return None
        name, rest = host[1:end], host[end + 1:]
        if rest and (not rest.startswith(":") or not rest[1:].isdigit()):
            return None
        return name or None
    if host.count(":") > 1:
        return None
    name, sep, port = host.partition(":")
    if sep and not port.isdigit():
        return None
    return name or None


def allowed_host_names(configured, extra=()):
    """The Host names this server answers for.

    `--host` is the address the server binds, and a proxy in front that keeps
    its own Host name is added with `--allow-host`; everything else is 421.
    """
    names = set(LOOPBACK_HOSTS)
    for value in tuple(configured) + tuple(extra):
        value = (value or "").strip().lower()
        if value.startswith("[") and value.endswith("]"):
            value = value[1:-1]
        if value:
            names.add(value)
    return frozenset(names)


def host_allowed(raw, names):
    """Whether a `Host` header is one this server answers for.

    An absent Host is allowed: HTTP/1.0 and some local clients omit it, and a
    missing name is not one a rebinding attack can supply. Everything present
    has to be a loopback literal, the bind address, or an allowed proxy name.
    """
    if not (raw or "").strip():
        return True
    return host_name(raw) in names


def ttyd_bin():
    """The ttyd executable, or None.

    `FREEBUFF_TTYD` wins over PATH, and a value that is not executable means
    "no ttyd" without falling back: that is how a test or an operator says
    the feature is unavailable on a machine that happens to have it installed.
    """
    configured = os.environ.get("FREEBUFF_TTYD")
    if configured:
        return configured if os.access(configured, os.X_OK) else None
    return shutil.which("ttyd")


def tmux_bin():
    """Like `tmux_bin` in the bash tool: FREEBUFF_TMUX, then PATH."""
    return os.environ.get("FREEBUFF_TMUX") or shutil.which("tmux")


def pane_lines(query):
    """The line count for the view: 55, or ?lines=N capped (#247).

    A non-number or a zero is None, which the route answers 400: a capture
    from line 0 is the scrollback, not a tail. A huge value is capped so a
    URL cannot ask for the whole scrollback.
    """
    raw = (query.get("lines") or [""])[0].strip()
    if not raw:
        return SESSION_LINES
    if not (raw.isascii() and raw.isdigit()):
        return None
    value = int(raw)
    if value < 1:
        return None
    return min(value, SESSION_LINES_MAX)


def pane_text(raw):
    """A capture as display text: escape sequences and controls stripped."""
    return ANSI_RE.sub("", raw)


def result_evidence(worktree, limit):
    """(state, written, text) from WORKTREE/.agent-result, or three Nones.

    A dead session has no pane to capture, so its result file is the last text
    the view can produce. `written` is the file's mtime as a UTC stamp, so the
    banner can say when the result landed; a missing or unreadable file is no
    evidence at all. `state` is a word the table gives a result file, or the
    table's unknown row, matching `result_state` in the CLI (#496).
    """
    path = os.path.join(worktree, RESULT_FILE)
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
        mtime = os.stat(path).st_mtime
    except OSError:
        return None, None, None
    state = STATE_UNKNOWN
    for line in lines:
        if line.startswith("state="):
            value = line[len("state="):].strip()
            if value in STATE_RESULT_WORDS:
                state = value
            break
    written = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(mtime))
    return state, written, pane_text("\n".join(lines[-limit:]))


def worktree_branch(worktree):
    """The branch a worktree has checked out, from its gitdir's HEAD.

    One file read, no `git` subprocess: the view's budget is one capture and
    `.git/worktrees/<dir>/HEAD` is what git itself wrote. A detached HEAD
    answers with its short commit instead of nothing, so the header still
    names where the worktree is.
    """
    git_path = os.path.join(worktree, ".git")
    try:
        if os.path.isdir(git_path):
            gitdir = git_path
        else:
            with open(git_path, encoding="utf-8") as handle:
                line = handle.readline().strip()
            if not line.startswith("gitdir:"):
                return ""
            gitdir = line[len("gitdir:"):].strip()
            if not os.path.isabs(gitdir):
                gitdir = os.path.join(worktree, gitdir)
        with open(os.path.join(gitdir, "HEAD"), encoding="utf-8") as handle:
            head = handle.readline().strip()
    except OSError:
        return ""
    prefix = "ref: refs/heads/"
    if head.startswith(prefix):
        return head[len(prefix):]
    return head[:12]


# ---- the index (#458) ----
# The file-only half of a row, read here rather than by
# `sessions --json-lines --phases 1`: one readdir per worktree, one open
# per input that exists, and the shared hours ledger once. The dashboard's
# index decision (docs/adr/0002-dashboard-index.md, #445) measured the
# CLI's read at 9.9 s for 222 rows against a 1.5 s floor for the same 389
# opens and 450 KB: the 38 ms per row between them is the shell, not the
# files, and no cache removes it from a cold read.
#
# The ten keys and their precedence are `sessions_table`'s, written down in
# docs/machine-readable-output.md: the `.task.md` scan, first-wins between the
# slot, gh and the brief, the `\r` strip on a result line, and the generation
# bump. That is the one table the CLI, the snapshot and this page render, so
# the drift check in gui-test.sh compares a row here with a row from
# `sessions --json-lines --phases 1` field by field: a second reader of one
# meaning is what #409 fixed in help, and it would return here otherwise.
SLOT_PREFIX = "slot-"
SLOT_RECORD = ".supervisor-slot"
GH_STATE_FILE = ".supervisor-gh"
TASK_FILE = ".task.md"
HOURS_LEDGER = ".supervisor-hours"
INDEX_KEYS = ("name", "source", "worktree", "result", "checks",
              "checks_job", "slot", "task", "generation", "active",
              "hours", "strikes", "reset_at")
BRANCH_MARK = "Branch: `"
BASE_MARK = "(based on `"
ISSUE_MARK = "# Task: issue #"
HOURS_LINE = re.compile(r"^ts=([0-9]+) hours=([^ ]*) source=([^ ]*)")


def is_num(text):
    """Whether TEXT is a whole number of ASCII digits, like `is_num`.

    `str.isdigit` alone accepts other digits (`\u0661`), which the CLI's
    `[0-9]` does not, and a number the two read differently is a row that
    disagrees for no reason.
    """
    return bool(text) and text.isascii() and text.isdigit()


def state_class(state):
    """The card's CSS class, from the table's `css-class` column (#496).

    A word the table does not name gets the `unknown` row's class, so a new
    state reaches the markup with one row and no change here.
    """
    row = STATE_ROWS.get(state) or STATE_ROWS.get(STATE_UNKNOWN) or {}
    return row.get("class", "other")


def stat_key(path):
    """(mtime, size) of PATH, or None when it is not there.

    The cache's own key is a stat, not a read: the stat pass over every
    worktree measured 1.0 s cold and 0.29 s warm at 222 rows over sshfs, and
    found 0 of 222 rows changed in a 10 s window with three live sessions.
    """
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_mtime, st.st_size)


def file_lines(path):
    """PATH's lines without their newlines, or [] when it cannot be read.

    Split on "\n" rather than by `str.splitlines`: a bare CR inside a line is
    a byte the CLI keeps, and only a result line loses its trailing one.
    """
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
    except OSError:
        return []
    lines = text.split("\n")
    if lines and not lines[-1]:
        lines.pop()
    return lines


def field(lines, key, last=False, strip_cr=False):
    """One `KEY=value` field from LINES: the first or the last line wins."""
    value = ""
    for line in lines:
        if not line.startswith(key + "="):
            continue
        value = line[len(key) + 1:]
        if strip_cr and value.endswith("\r"):
            value = value[:-1]
        if not last:
            break
    return value


def result_fields(worktree):
    """(result, checks, checks_job, commit, tests) from `.agent-result`.

    The pass `sessions_table` makes: the last `state=`, `checks=` and
    `checks_job=` win and lose their trailing CR, the first `commit=` wins,
    and a word the tool does not know reads as no line. RESULT is None when
    the file is missing, which is `null` in the row: absent is not `unknown`,
    which is a file that says nothing usable.
    """
    lines = file_lines(os.path.join(worktree, RESULT_FILE))
    state = field(lines, "state", last=True, strip_cr=True)
    if state not in STATE_RESULT_WORDS:
        state = STATE_UNKNOWN
    checks = field(lines, "checks", last=True, strip_cr=True)
    if checks not in ("pass", "fail", "pending"):
        checks = ""
    job = field(lines, "checks_job", last=True, strip_cr=True)
    if checks != "fail":
        job = ""
    return (state, checks or None, job or None, field(lines, "commit"),
            field(lines, "tests"))


def brief_fields(worktree):
    """(issue, generation) from the `.task.md` scan, first line wins.

    The brief's own read in `sessions_table`: `# Task: issue #N` on the
    header line, and the last `generation=` that is at least one. The branch
    and its base are phase 2, so the index does not carry them.
    """
    issue = generation = ""
    for line in file_lines(os.path.join(worktree, TASK_FILE)):
        if not issue and line.startswith(ISSUE_MARK):
            digits = ""
            for char in line[len(ISSUE_MARK):]:
                if not char.isascii() or not char.isdigit():
                    break
                digits += char
            issue = digits
        elif line.startswith("generation="):
            value = line[len("generation="):]
            if is_num(value) and int(value) >= 1:
                generation = value
    return issue, generation


def row_fields(worktree, key):
    """One row's file fields, from one open per input that exists.

    This is `sessions_table`'s pass over the same files: first-wins between
    the slot record, the gh state and the brief, the generation bump, and a
    result that names no task falling back to `issue-<n>`. A worktree's
    branch is the gitdir's `HEAD`, a phase-2 read of git's files, so no git
    runs here.
    """
    result = None
    checks = job = None
    commit = tests = ""
    if key[0] is not None:
        result, checks, job, commit, tests = result_fields(worktree)
    slot_task = generation = ""
    if key[1] is not None:
        slot_lines = file_lines(os.path.join(worktree, SLOT_RECORD))
        slot_task = field(slot_lines, "task")
        generation = field(slot_lines, "generation")
    gh_issue = ""
    if key[2] is not None:
        gh_issue = field(file_lines(os.path.join(worktree, GH_STATE_FILE)),
                         "issue")
    brief_issue = ""
    brief_generation = ""
    if key[3] is not None:
        brief_issue, brief_generation = brief_fields(worktree)
    task = slot_task
    if not task:
        issue = gh_issue or brief_issue
        if issue:
            task = "issue-" + issue
    if not generation:
        generation = brief_generation or "1"
    return {"worktree": "yes", "result": result, "checks": checks,
            "checks_job": job, "commit": commit, "tests": tests,
            "task": task, "generation": generation}


def hours_reading(root, now):
    """(value, age, source) from the shared hours ledger, or three Nones.

    One read for the whole table: the last line naming a stamp, a budget and
    a source is the reading, aged against the clock this read took. A reading
    the ledger has but no pane does is still shown, with its age, so a stale
    number is never passed off as current (#384).
    """
    stamp = None
    value = source = None
    for line in file_lines(os.path.join(root, HOURS_LEDGER)):
        match = HOURS_LINE.match(line)
        if match is None:
            continue
        stamp = int(match.group(1))
        value = match.group(2)
        source = match.group(3)
    if stamp is None or not value:
        return None, None, None
    return value, max(0, int(now) - stamp), source


def strike_reading(root):
    """The account's strike, read from `.supervisor-strike`, or (0, None).

    Mirrors `strike_read` in src/50-refusal.sh: a missing or expired record
    reads as no strike, so the page never invents one.
    """
    path = os.path.join(root, ".supervisor-strike")
    count = 0
    reset = None
    try:
        values = {}
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                if "=" in line:
                    key, _, val = line.strip().partition("=")
                    values[key] = val
        raw = values.get("count", "")
        if raw.isdigit() and int(raw) > 0:
            count = int(raw)
            reset_raw = values.get("reset", "-")
            if reset_raw and reset_raw != "-":
                reset = reset_raw
    except OSError:
        pass
    return count, reset


def index_row(name, source, fields, ledger, strike):
    """One phase-1 row: the keys `sessions --json-lines` prints.

    In their order: name, source, worktree, result, checks, checks_job, slot,
    task, generation, active, hours, strikes, reset_at. A field the index cannot
    read is `null`, as it is in the CLI's row, and never a guess.
    """
    value, age, origin = ledger
    generation = fields["generation"]
    strikes, reset = strike
    return {
        "name": name,
        "source": source,
        "worktree": fields["worktree"],
        "result": fields["result"],
        "checks": fields["checks"],
        "checks_job": fields["checks_job"],
        "slot": name.startswith(SLOT_PREFIX),
        "task": fields["task"] or None,
        "generation": int(generation) if is_num(generation) else None,
        # The file-only index never asks tmux, so the live count is null, as
        # it is in the CLI's phase-1 row (#559).
        "active": None,
        "hours": {"value": value, "age_seconds": age, "source": origin},
        "strikes": strikes if strikes > 0 else None,
        "reset_at": reset,
    }


class Index:
    """The dashboard's index (#458): every worktree's file-only row.

    One `readdir` per worktree, at most three opens that matter (the result
    file, the slot/gh/brief trio, and the shared hours ledger once), folded
    into a dict keyed by worktree with `(mtime, size)` per input as the
    cache key. The tick is the stat pass: 0.29 s warm at 222 rows, and a
    miss re-reads one row rather than the table.
    """

    def __init__(self, root):
        self.root = root
        self.lock = threading.Lock()
        self.cached = {}    # name -> (key, fields)
        self.opened = 0     # inputs opened by the last read, for the suite

    def names(self):
        """Every worktree's name, in the `.worktrees` order, once."""
        try:
            with os.scandir(os.path.join(self.root, ".worktrees")) as entries:
                return sorted(entry.name for entry in entries
                              if entry.is_dir())
        except OSError:
            return []

    def read(self, source="pane", now=None):
        """({name: row}, {name: extras}): the index, with the rows aged now.

        The lock is held for the whole pass: two requests would otherwise
        read and cache the same rows twice, and the later one would answer
        with the rows the earlier one read. EXTRAS holds the commit and
        tests line from the same `.agent-result` open, which a card writes
        and the ten-key row does not carry.
        """
        if now is None:
            now = time.time()
        ledger = hours_reading(self.root, now)
        strike = strike_reading(self.root)
        with self.lock:
            rows = {}
            extras = {}
            cache = {}
            opened = 0
            for name in self.names():
                worktree = os.path.join(self.root, ".worktrees", name)
                key = tuple(stat_key(os.path.join(worktree, part)) for part in
                            (RESULT_FILE, SLOT_RECORD, GH_STATE_FILE,
                             TASK_FILE))
                cached = self.cached.get(name)
                if cached is not None and cached[0] == key:
                    fields = cached[1]
                else:
                    fields = row_fields(worktree, key)
                    opened += sum(1 for part in key if part is not None)
                cache[name] = (key, fields)
                rows[name] = index_row(name, source, fields, ledger, strike)
                extras[name] = {"commit": fields["commit"],
                                "tests": fields["tests"]}
            self.cached = cache
            self.opened = opened
            return rows, extras


def field_attr(name, field):
    """The `data-field` attribute a progressive card leaves for its patch.

    `NAME:FIELD`, escaped like every value so the attribute cannot end early
    (#241). This is `field_attr` in the tool, so a patch from /api/live
    lands on the cell the page painted.
    """
    return 'data-field="%s"' % html.escape("%s:%s" % (name, field))


def live_card(name, row, session_prefix="", link_prefix="", extras=None):
    """One progressive card, from one index row (#241).

    Every slow field is one empty cell, so a patch fills a card the page
    already painted instead of inserting one. The phase-1 values the row has
    (its worktree and its result) are written, the class colours from the
    result, and a worktree's heading links to its live view (#248). EXTRAS
    is the commit and tests line the index read from `.agent-result` for
    free; the git fallback for a commit no result names stays on `/full`,
    which owns the only git read.
    """
    escaped = html.escape(name)
    heading = escaped
    linked = row["worktree"] == "yes" and valid_name(name)
    if session_prefix and linked:
        heading = '<a href="%s">%s</a>' % (
            html.escape(session_prefix + name), escaped)
    card = ['<article class="card state-%s" data-name="%s">\n'
            % (state_class(row["result"] or ""), escaped),
            '<header><h2>%s</h2>' % heading]
    if row["worktree"] != "yes":
        card.append('<span class="tag">no worktree</span>')
    card.append('<span class="badge" %s></span></header>\n'
                % field_attr(name, "state"))
    card.append('<dl>\n'
                '<dt>idle</dt><dd %s></dd>\n'
                '<dt>state</dt><dd %s></dd>\n'
                '<dt>watcher</dt><dd %s></dd>\n'
                '<dt>worktree</dt><dd>%s</dd>\n'
                '<dt>result</dt><dd>%s</dd>\n'
                '<dt>branch</dt><dd><code %s></code></dd>\n'
                '<dt>model</dt><dd><span %s></span> '
                '<span class="tag" %s></span></dd>\n'
                % (field_attr(name, "idle"), field_attr(name, "phrase"),
                   field_attr(name, "watcher"),
                   html.escape(row["worktree"]),
                   html.escape(row["result"] or "-"),
                   field_attr(name, "branch"), field_attr(name, "model"),
                   field_attr(name, "model_hours")))
    if link_prefix and linked:
        card.append('<dt>terminal</dt><dd><a href="%s">open in ttyd</a>'
                    '</dd>\n' % html.escape(link_prefix + name))
    card.append('<dt>pr</dt><dd><span %s></span> '
                '<span class="tag" %s></span></dd>\n'
                % (field_attr(name, "pr"), field_attr(name, "pr_mergeable")))
    extras = extras or {}
    if extras.get("commit"):
        card.append('<dt>commit</dt><dd><code>%s</code></dd>\n'
                    % html.escape(extras["commit"]))
    if extras.get("tests"):
        card.append('<dt>tests</dt><dd>%s</dd>\n'
                    % html.escape(extras["tests"]))
    card.append('</dl>\n</article>\n')
    return "".join(card)


def form_html(nonce, action, label):
    """One server-rendered POST form, the markup action_form emits (#247)."""
    return (
        '<form method="post" action="%s">'
        '<input type="hidden" name="nonce" value="%s">'
        '<button type="submit">%s</button></form>'
    ) % (html.escape(action), html.escape(nonce), html.escape(label))


def send_form_html(nonce, name, max_chars):
    """The collapsed Send form of a card, for the live view (#247).

    Same nonce, same route, same confirmation checkbox: the view is not a
    second way to type into an agent.
    """
    return (
        '<details class="send"><summary>Send a message</summary>'
        '<form method="post" action="%s">'
        '<input type="hidden" name="nonce" value="%s">'
        '<textarea name="text" rows="3" maxlength="%s" '
        'placeholder="A follow-up for fb-%s"></textarea>'
        '<label><input type="checkbox" name="confirm" value="yes">'
        ' I understand this types into the agent</label>'
        '<button type="submit">Send</button></form></details>'
    ) % (html.escape("/api/session/%s/send" % name), html.escape(nonce),
         html.escape(str(max_chars)), html.escape(name))


def free_port():
    """A loopback port the kernel says is free right now.

    ttyd takes `-p 0` but never reports which port it bound, so pick one and
    let the readiness probe catch the unlikely race.
    """
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.2):
            return True
    except OSError:
        return False


def _stamp(path):
    """(mtime, size) for PATH, or None when it is not there.

    The whole point of the tick: one `os.stat`, so a worktree that has not
    changed costs no process. Nanoseconds, because two writes inside the same
    second are the common case for a result file.
    """
    try:
        info = os.stat(path)
    except OSError:
        return None
    return (info.st_mtime_ns, info.st_size)


class Events:
    """The open dashboard's change stream (#444): one stat tick, one read.

    Every tick stats the cheap signals a run writes about itself — the
    worktree's `.agent-result`, its `.supervisor-record`, its paid-hour record
    and its gitdir's `HEAD` — and only because one moved, or because the gh
    interval came round, runs one bounded `sessions --json-lines` read. The
    read's patches are diffed against the values the last read published, so
    the page gets the rows and fields that changed and nothing else. The
    thread is the server's, shared by every open page: two pages cost one
    tick, and no page costs none at all.
    """

    # The keys a `row` line carries into the page. They are the phase-1 shape
    # the skeleton was painted from, so a card added after the load is built
    # from the same fields a rendered one has.
    ROW_FIELDS = ("name", "source", "worktree", "result", "checks",
                  "checks_job", "slot", "task", "generation", "hours")
    # A read without gh says nothing about the PR, so it must not blank the
    # value the last read with gh put on the page.
    GH_FIELDS = ("pr", "pr_mergeable")
    # What a worktree writes about itself: the result file a run ends with, the
    # launch record it starts with, and the paid-hour window it proves. The
    # gitdir's HEAD is joined from the `.git` file, read once per worktree.
    SIGNALS = (RESULT_FILE, ".supervisor-record", ".supervisor-hour")

    def __init__(self, server):
        self.server = server
        self.tick = EVENTS_TICK
        self.lock = threading.Lock()
        # One queue per open page, so a slow page cannot hold the others.
        self.clients = []
        self.rows = {}        # name -> the row line's fields
        self.fields = {}      # name -> field -> the last value published
        self.signature = None
        self.gitdirs = {}     # worktree name -> its gitdir, read once
        self.last_read = None
        self.last_gh = 0.0
        self.wake = threading.Event()
        self.thread = threading.Thread(target=self._run, daemon=True,
                                       name="gui-events")
        self.thread.start()

    # ---- connections ------------------------------------------------------

    def subscribe(self):
        """A page's queue, primed with what the page should already show.

        A page opened while another is live gets the current rows and fields
        first, so its first paint is the dashboard and not a skeleton until
        something moves. The snapshot and the registration take the same
        lock, so a change cannot fall between them.
        """
        pending = queue.Queue()
        with self.lock:
            for message in self._snapshot():
                pending.put(message)
            self.clients.append(pending)
        self.wake.set()
        return pending

    def unsubscribe(self, pending):
        with self.lock:
            try:
                self.clients.remove(pending)
            except ValueError:
                pass

    def _snapshot(self):
        """The current rows and field values, in the order they were read."""
        messages = [{"type": "row", **self.rows[name]} for name in self.rows]
        for name, fields in self.fields.items():
            for field, value in fields.items():
                messages.append({"type": "patch", "name": name,
                                 "field": field, "value": value})
        return messages

    def _publish(self, messages):
        if not messages:
            return
        with self.lock:
            clients = list(self.clients)
        for pending in clients:
            for message in messages:
                pending.put(message)

    # ---- the tick ---------------------------------------------------------

    def _run(self):
        while not self.server.stopping.is_set():
            self.wake.wait(self.tick)
            self.wake.clear()
            if self.server.stopping.is_set():
                return
            with self.lock:
                idle = not self.clients
            if idle:
                # No page open: no stat and no read. A returning page reads
                # from scratch, because the tree may have moved meanwhile.
                self.signature = None
                continue
            try:
                self._tick()
            except Exception:
                traceback.print_exc()

    def _tick(self):
        """Stats first, one read only when a signal moved or gh is due."""
        now = time.monotonic()
        signature = self._signature()
        with self.lock:
            changed = signature != self.signature
            self.signature = signature
            first = self.last_read is None
            gh = first or (bool(self.server.events_gh) and
                           now - self.last_gh >= self.server.events_gh)
        if not (changed or gh):
            return
        messages = self._refresh(with_gh=gh)
        if messages is None:
            # The read failed or overran: nothing changed for the page, and
            # the next tick tries again rather than waiting a gh interval.
            return
        with self.lock:
            self.last_read = now
            if gh:
                self.last_gh = now
        self._publish(messages)

    def _signature(self):
        """The one stat pass over every worktree's cheap signals.

        A worktree that appeared or went is part of the tuple too, which is
        what an added row and a removed one are. The gitdir is read from the
        worktree's `.git` file the first time that worktree is seen and then
        remembered: it does not change, and reading two hundred of them per
        second is not a stat tick.
        """
        root = os.path.join(self.server.root, ".worktrees")
        try:
            names = sorted(os.listdir(root))
        except OSError:
            names = []
        signature = []
        for name in names:
            worktree = os.path.join(root, name)
            if not os.path.isdir(worktree):
                continue
            stamps = [_stamp(os.path.join(worktree, signal))
                      for signal in self.SIGNALS]
            gitdir = self._gitdir(name, worktree)
            stamps.append(_stamp(os.path.join(gitdir, "HEAD"))
                          if gitdir else None)
            stamps.append(_stamp(worktree))
            signature.append((name, tuple(stamps)))
        with self.lock:
            for stale in [name for name in self.gitdirs if name not in names]:
                del self.gitdirs[stale]
        return tuple(signature)

    def _gitdir(self, name, worktree):
        """The worktree's gitdir from its `.git` file, read once.

        `git worktree add` writes `gitdir: PATH` there, and the worktree's
        branch lives in that dir's `HEAD`, which is the signal. One small file
        per worktree, once — never a `git` call, and never a read per tick.
        """
        with self.lock:
            if name in self.gitdirs:
                return self.gitdirs[name]
        path = None
        try:
            with open(os.path.join(worktree, ".git"),
                      encoding="utf-8") as handle:
                line = handle.readline().strip()
        except OSError:
            line = ""
        if line.startswith("gitdir: "):
            path = line[len("gitdir: "):].strip()
            if not os.path.isabs(path):
                path = os.path.join(worktree, path)
        with self.lock:
            self.gitdirs[name] = path
        return path

    # ---- one read, diffed -------------------------------------------------

    def _refresh(self, with_gh):
        """One bounded read, reduced to the rows and patches that changed.

        The bound is RENDER_TIMEOUT, the inventory bound from #237: this read
        is `sessions` over every worktree. A read that fails or overruns
        returns None, so the page keeps what it has instead of emptying
        itself and the next tick tries again.
        """
        argv = ["bash", TOOL, "--root", self.server.root,
                "sessions", "--json-lines", "--source", self.server.source]
        if not with_gh:
            argv.append("--no-gh")
        try:
            result = subprocess.run(argv, capture_output=True,
                                    timeout=RENDER_TIMEOUT)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if result.returncode != 0:
            return None
        messages = []
        for line in result.stdout.decode("utf-8", "replace").splitlines():
            line = line.strip()
            if not line:
                continue
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if isinstance(message, dict):
                messages.append(message)
        return self._diff(messages, with_gh)

    def _diff(self, messages, with_gh):
        """The patches to send: a whole new row, a changed field, a gone row.

        A row that is new to the watcher is sent whole, so the page can build
        its card and fill it in one pass; an existing row sends only the
        fields whose value changed. Order is rows, patches, removals, so a
        patch never names a card the page does not have yet.
        """
        rows, fields = {}, {}
        for message in messages:
            name = message.get("name")
            if not isinstance(name, str) or not valid_name(name):
                continue
            kind = message.get("type")
            if kind == "row":
                rows[name] = {key: message.get(key) for key in self.ROW_FIELDS}
            elif kind == "patch":
                field = message.get("field")
                if not isinstance(field, str):
                    continue
                if not with_gh and field in self.GH_FIELDS:
                    continue
                fields.setdefault(name, {})[field] = message.get("value")
        messages = []
        with self.lock:
            for name, row in rows.items():
                if name not in self.rows:
                    messages.append({"type": "row", **row})
            for name, values in fields.items():
                fresh = name not in self.rows
                current = self.fields.setdefault(name, {})
                for field, value in values.items():
                    if fresh or current.get(field) != value:
                        messages.append({"type": "patch", "name": name,
                                         "field": field, "value": value})
                    current[field] = value
            for name in list(self.rows):
                if name not in rows:
                    messages.append({"type": "remove", "name": name})
                    del self.rows[name]
                    self.fields.pop(name, None)
            self.rows.update(rows)
        return messages


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, handler, root, token, read_only, style,
                 ttyd=None, ttyd_wanted=False, interactive=False,
                 allowed_hosts=frozenset(LOOPBACK_HOSTS), source="pane",
                 send_max=DEFAULT_SEND_MAX, refresh=0,
                 session_refresh=DEFAULT_SESSION_REFRESH,
                 events_gh=DEFAULT_EVENTS_GH):
        super().__init__(address, handler)
        self.root = root
        # The dashboard's index (#458): the file-only rows `/` paints from,
        # one stat-keyed read for the whole page. `/full` and /api/live still
        # shell out to the CLI, which stays the one owner of git, gh and tmux.
        self.index = Index(root)
        self.token = token
        self.style = style
        self.allowed_hosts = allowed_hosts
        self.read_only = read_only
        self.source = source
        self.refresh = refresh
        self.session_refresh = session_refresh
        # The startup probe, kept for `ttyd=`/`note=` on stdout and as the
        # fallback for a viewer; `ttyd_now` is what a render and the /tty
        # route ask, because ttyd can be installed or removed while serving.
        self.ttyd = ttyd
        self.ttyd_wanted = ttyd_wanted
        self.interactive = interactive
        # The CSRF secret, one per server process: SameSite=Strict does not
        # separate two services on 127.0.0.1 (the port is not part of the
        # site), so a form has to prove it came from this page. It dies with
        # the process, like the token, and no static snapshot ever sees it.
        self.form_nonce = secrets.token_urlsafe(24)
        # one-shot action reports: key -> (monotonic stamp, text)
        self.flashes = {}
        self.flashes_lock = threading.Lock()
        # name -> (port, process); one viewer per session, started on demand.
        self.viewers = {}
        self.viewers_lock = threading.Lock()
        # name -> the last frame the view rendered (#249). A session that ends
        # keeps the frame a reader was already looking at.
        self.frames = {}
        self.frames_lock = threading.Lock()
        # The send cap and the last accepted send per session (#54): state
        # that lives only as long as this process, like the nonce.
        self.send_max = send_max
        self.send_last = {}
        self.send_lock = threading.Lock()
        # The change stream's gh interval (#444): a signal with no file to
        # stat, so it is read on its own slow tick. 0 keeps the PR column as
        # the stream opened it.
        self.events_gh = events_gh
        # Set when the process is unwinding, so the watcher and every open
        # stream end instead of waiting for the next tick.
        self.stopping = threading.Event()
        # Started last: the thread reads the fields above from its first tick.
        self.events = Events(self)

    def stop_events(self):
        """End the watcher and every open stream (#444)."""
        self.stopping.set()
        self.events.wake.set()

    def ttyd_now(self):
        """The ttyd path for this render, or None when `--ttyd` was not given.

        Probed per render instead of only at startup, so a ttyd installed
        while the server runs turns the links on at the next reload rather
        than leaving the page with no hint that a restart is needed. A
        `shutil.which` is a few milliseconds against a page that shells out
        to `sessions`.
        """
        return ttyd_bin() if self.ttyd_wanted else None

    def viewer(self, name, ttyd=None):
        """(port, proc, error): the running viewer for NAME or a new one.

        One ttyd per session while its tab is open, so a second click reuses
        it instead of starting a second fleet member. `-o` makes ttyd exit
        when its single client disconnects, so a closed tab leaves nothing
        behind. TTYD is the path this request resolved; the startup probe is
        the fallback.
        """
        with self.viewers_lock:
            current = self.viewers.get(name)
            if current is not None and current[1].poll() is None:
                return current[0], current[1], None
            self.viewers.pop(name, None)
            tmux = tmux_bin()
            if not tmux:
                return None, None, "tmux not found; set FREEBUFF_TMUX"
            port = free_port()
            argv = [
                ttyd or self.ttyd, "-p", str(port),
                # Loopback only: ttyd is never exposed beyond this host.
                "-i", "127.0.0.1",
                "-c", "%s:%s" % (TTYD_USER, self.token),
                "-o",
            ]
            if self.interactive:
                argv.append("-W")
            argv += [tmux, "attach", "-t", "fb-" + name]
            try:
                proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.DEVNULL,
                                        stderr=subprocess.PIPE)
            except OSError as exc:
                return None, None, "cannot start ttyd: %s" % exc
            error = self._wait_listening(proc, port)
            if error:
                return None, None, error
            self.viewers[name] = (port, proc)
            return port, proc, None

    @staticmethod
    def _wait_listening(proc, port):
        deadline = time.monotonic() + TTYD_READY_SECONDS
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                try:
                    message = proc.stderr.read().decode("utf-8", "replace")
                except (OSError, ValueError):
                    message = ""
                proc.stderr.close()
                message = message.strip() or "status %d" % proc.returncode
                return "ttyd exited: %s" % message
            if port_open(port):
                return None
            time.sleep(0.05)
        proc.terminate()
        return "ttyd did not listen on 127.0.0.1:%d" % port

    def remember_flash(self, text):
        """Store an action's output and return the key that redirects to it."""
        key = secrets.token_urlsafe(16)
        now = time.monotonic()
        with self.flashes_lock:
            for stale, (stamp, _) in list(self.flashes.items()):
                if now - stamp > FLASH_SECONDS:
                    del self.flashes[stale]
            while len(self.flashes) >= FLASH_MAX:
                del self.flashes[next(iter(self.flashes))]
            self.flashes[key] = (now, text)
        return key

    def take_flash(self, key):
        """The stored report for KEY, consumed once; empty when unknown."""
        with self.flashes_lock:
            item = self.flashes.pop(key, None)
        return item[1] if item else ""

    def remember_frame(self, name, text):
        """Keep NAME's last rendered capture, evicting the oldest frame."""
        with self.frames_lock:
            self.frames.pop(name, None)
            while len(self.frames) >= SESSION_FRAMES_MAX:
                del self.frames[next(iter(self.frames))]
            self.frames[name] = text

    def last_frame(self, name):
        """NAME's last rendered capture, or None if this server saw none."""
        with self.frames_lock:
            return self.frames.get(name)

    def send_wait(self, name):
        """Seconds until NAME may be sent to again, or 0 when it may now."""
        with self.send_lock:
            last = self.send_last.get(name)
        if last is None:
            return 0.0
        return max(0.0, SEND_INTERVAL - (time.monotonic() - last))

    def remember_send(self, name):
        """Start NAME's cooldown: only a send the CLI accepted arrives here."""
        with self.send_lock:
            self.send_last[name] = time.monotonic()

    def shutdown_viewers(self):
        with self.viewers_lock:
            viewers, self.viewers = self.viewers, {}
        for _, proc in viewers.values():
            if proc.poll() is None:
                proc.terminate()
        for _, proc in viewers.values():
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


class Server6(Server):
    address_family = socket.AF_INET6


class Handler(BaseHTTPRequestHandler):
    server_version = "freebuff-gui/1"
    sys_version = ""

    # The body is read at most once: a form POST and a JSON body both go
    # through it, and the stream cannot be rewound.
    _body_cache = None
    # The CSP this request answered with: None is the strict policy every
    # page but the progressive one gets, and only `/` and `/live` set the one
    # with `script-src 'self'` (#242, #442).
    _csp = None

    # ---- transport helpers ------------------------------------------------

    def end_headers(self):
        """Attach the security headers to every response.

        Placed here rather than in `_send` so the error paths this handler
        does not build (a malformed request line answered by the base class)
        carry them too, and so a new `_send` caller cannot forget one. The
        policy is per request: only the progressive page swaps in the script
        allowance.
        """
        for key, value in SECURITY_HEADERS:
            if key == "Content-Security-Policy" and self._csp is not None:
                value = self._csp
            self.send_header(key, value)
        super().end_headers()

    def _send(self, code, body, content_type, extra=()):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for key, value in extra:
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def _json(self, code, payload, extra=()):
        body = (json.dumps(payload) + "\n").encode("utf-8")
        self._send(code, body, "application/json", extra)

    def _redirect(self, location, extra=()):
        """303 after a form action: the browser follows with a GET.

        A POST that renders its result is replayable by a refresh; a redirect
        is not, and the action has already happened exactly once.
        """
        self._send(303, b"", "text/plain; charset=utf-8",
                   extra + [("Location", location)])

    def _page(self, code, title, body, extra=(), refresh=0):
        """A small server-rendered page, for a form's answer.

        This is the second markup, not a second stylesheet: the CSS is
        gui/page.css, the same file `gui --snapshot` inlines into the
        dashboard, so both pages share one palette and dark mode. Only the
        layout differs (a heading, a sentence, one form); no script, no
        external assets, and the page keeps its own narrow CSP because the
        dashboard's policy arrives as an HTTP header.
        """
        reload_tag = ""
        if refresh > 0:
            reload_tag = ('<meta http-equiv="refresh" content="%d">\n'
                          % refresh)
        page = (
            "<!DOCTYPE html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">\n"
            "<meta name=\"viewport\" content=\"width=device-width, "
            "initial-scale=1\">\n"
            "<meta http-equiv=\"Content-Security-Policy\" "
            "content=\"default-src 'none'; style-src 'unsafe-inline'\">\n"
            "<meta name=\"referrer\" content=\"no-referrer\">\n"
            "%s"
            "<title>%s</title>\n<style>\n%s</style>\n</head>\n<body>\n"
            "<main class=\"action-page\">\n%s\n</main>\n"
            "</body></html>\n"
        ) % (reload_tag, html.escape(title), self.server.style, body)
        self._send(code, page.encode("utf-8"), "text/html; charset=utf-8",
                   extra)

    def log_message(self, fmt, *args):
        # The request line may carry ?token=; log only the path.
        if self.requestline:
            try:
                path = urlsplit(self.path).path
            except ValueError:
                path = ""
            sys.stderr.write("%s %s %s\n" % (
                self.address_string(), self.command, path))
        else:
            sys.stderr.write((fmt % args) + "\n")

    # ---- auth -------------------------------------------------------------

    def _form_token(self):
        header = self.headers.get("Authorization", "")
        if header.startswith("Bearer "):
            return header[len("Bearer "):].strip(), "header"
        raw = self.headers.get("Cookie")
        if raw:
            jar = http.cookies.SimpleCookie()
            try:
                jar.load(raw)
            except http.cookies.CookieError:
                jar = {}
            morsel = jar.get(COOKIE) if jar else None
            if morsel is not None:
                return morsel.value, "cookie"
        return "", ""

    def _cookie_header(self):
        jar = http.cookies.SimpleCookie()
        jar[COOKIE] = self.server.token
        jar[COOKIE]["path"] = "/"
        jar[COOKIE]["httponly"] = True
        jar[COOKIE]["samesite"] = "Strict"
        return "Set-Cookie", jar.output(header="").strip()

    # ---- dispatch ---------------------------------------------------------

    def do_GET(self):
        self._handle("GET")

    def do_HEAD(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def _handle(self, method):
        # The script allowance belongs to the routes that serve a script, so
        # it is decided from the path before any route runs, and reset on
        # every request because one handler instance can answer more than one.
        try:
            path = urlsplit(self.path).path
        except ValueError:
            path = ""
        self._csp = CSP_LIVE if path in PROGRESSIVE_PATHS else None
        try:
            self._route(method)
        except subprocess.TimeoutExpired as exc:
            # A read that outran its bound is a gateway time-out, not a broken
            # server: name the cap, so a blank page reads as "the inventory is
            # slower than this server allows" instead of a crash (#237).
            self._json(504, {"error": "timed out after %ss" % (exc.timeout,)})
        except Exception:
            traceback.print_exc()
            self._json(500, {"error": "internal error"})

    def _route(self, method):
        self._body_cache = None
        parsed = urlsplit(self.path)
        segments = [unquote(part) for part in parsed.path.split("/") if part]
        query = parse_qs(parsed.query, keep_blank_values=True)

        # Host first, before auth and before any route: a name that resolves
        # to loopback by DNS rebinding would otherwise reach the dashboard
        # with the browser's cookie. 421 Misdirected Request is the answer
        # for an authority this server does not serve, and it carries the
        # same headers as every other response.
        if not host_allowed(self.headers.get("Host", ""),
                            self.server.allowed_hosts):
            return self._json(421, {"error": "misdirected request"})

        # Chrome DevTools fetches this from the page's origin for its
        # workspace feature. Answering 204 keeps the console free of errors;
        # the real payload is a file list, which this server never exposes, so
        # the endpoint stays empty and needs no token.
        if segments == [".well-known", "appspecific", "com.chrome.devtools.json"]:
            return self._send(204, "", "application/json", [])

        provided, source = self._form_token()
        # `?token=` is the browser's one-time bootstrap, and it has to beat a
        # token this server did not issue: a cookie outlives the process that
        # set it, so after a restart with a generated token the page would
        # stay 401 with no way back but clearing cookies by hand. A header or
        # cookie that does match keeps its precedence, so a valid credential
        # is never displaced by a wrong query string.
        if method == "GET":
            query_token = (query.get("token") or [""])[0]
            if query_token and not hmac.compare_digest(
                    provided.encode("utf-8"),
                    self.server.token.encode("utf-8")):
                provided, source = query_token, "query"

        if not hmac.compare_digest(provided.encode("utf-8"),
                                   self.server.token.encode("utf-8")):
            self._json(
                401,
                {"error": "unauthorized"},
                extra=[("WWW-Authenticate", 'Bearer realm="freebuff"')],
            )
            return

        extra = []
        if source == "query":
            # Lets a browser exchange ?token= for the cookie once, so pane
            # links and later requests need no token in the URL.
            extra.append(self._cookie_header())

        if method == "POST" and self.server.read_only:
            self._json(403, {"error": "read-only: mutating routes are disabled"},
                       extra=extra)
            return

        # A form POST is cookie-authenticated, so the cookie alone is not
        # proof the request came from a page this server rendered: another
        # service on 127.0.0.1 is same-site and could send it. The nonce
        # says the form came from here, and Origin says the browser did too.
        # A bearer-token caller already had to read the secret and keeps the
        # nonce-free path curl and the CLI tests rely on.
        fields, form = {}, False
        if method == "POST":
            if not self._same_origin():
                self._json(403, {"error": "cross-origin POST refused"},
                           extra=extra)
                return
            parsed_fields = self._form_fields()
            if parsed_fields is None:
                return
            fields = parsed_fields
            nonce = fields.get("nonce", "")
            form = bool(nonce) and hmac.compare_digest(
                nonce.encode("utf-8"), self.server.form_nonce.encode("utf-8"))
            if source == "cookie" and not form:
                self._json(
                    403,
                    {"error": "missing or invalid form nonce; reload the page"},
                    extra=extra)
                return

        if method == "GET":
            if not segments:
                # `/` is the progressive page (#442): first paint from the
                # index, then one patch per slow field. It is the URL `gui
                # --serve` prints, so the native read is the one a reader
                # waits for (#458).
                return self._live(extra)
            # The frozen page (#442): one full `sessions` read, the forms and
            # the gc report, which is what `/` used to serve. The report from
            # a redirect is taken once, so a refresh shows the plain page
            # instead of replaying it.
            if segments == ["full"]:
                key = (query.get("gc") or [""])[0]
                return self._dashboard(
                    extra, self.server.take_flash(key) if key else "")
            # The progressive page under its old name (#242), so a link and
            # the docs written before #442 keep working.
            if segments == ["live"]:
                return self._live(extra)
            if segments == ["live.js"]:
                return self._live_script(extra)
            if segments == ["api", "live"]:
                return self._live_stream(extra)
            # The change stream an open page listens on (#444): a GET, so
            # --read-only keeps its meaning and the CSP stays the page's own.
            if segments == ["api", "events"]:
                return self._events(extra)
            if segments == ["api", "sessions"]:
                return self._proxy(
                    ["sessions", "--json", "--source", self.server.source],
                    500, extra, timeout=RENDER_TIMEOUT)
            # /tty/<name>: the dashboard's terminal link. The name is
            # unquoted already, so valid_name runs before anything else.
            if len(segments) == 2 and segments[0] == "tty":
                return self._terminal(segments[1], extra)
            # /session/<name>: the live view a tile click opens. Everything
            # after the prefix is the name, so a crafted `../etc` is a 400
            # from valid_name instead of a 404 that never looked at it.
            if parsed.path.startswith("/session/"):
                name = unquote(parsed.path[len("/session/"):])
                if not valid_name(name):
                    return self._json(
                        400, {"error": "invalid name"}, extra=extra)
                return self._session_view(name, query, extra)
            # Validate the name before it can reach a path or a subprocess.
            # Take everything between the prefix and /pane so that a crafted
            # `../etc` is a 400, not a 404 that never looked at the name.
            name = self._name_from(parsed.path, "/pane")
            if name is not None:
                if not valid_name(name):
                    return self._json(400, {"error": "invalid name"}, extra=extra)
                return self._proxy(
                    ["status", name, "--json", "--no-gh",
                     "--source", self.server.source], 404, extra)
            return self._json(404, {"error": "no such route"}, extra=extra)

        return self._post(parsed, query, extra, form, fields)

    def _post(self, parsed, query, extra, form=False, fields=None):
        """The mutating routes, each one a single CLI call.

        `stop`, `send` and `gc` stay the only place that knows what those
        actions do, so an action answers with their `key=value` lines and
        their exit status instead of a second result vocabulary.
        """
        if parsed.path == "/api/gc":
            argv = ["gc"]
            if flag(query, "dry"):
                argv.append("--dry-run")
            # The report is the point of the dry run, and a redirect cannot
            # carry a body, so it travels under a one-shot key.
            return self._action(argv, extra, form, flash=form)

        for suffix, action in (("/stop", "stop"), ("/send", "send")):
            name = self._name_from(parsed.path, suffix)
            if name is None:
                continue
            if not valid_name(name):
                return self._json(400, {"error": "invalid name"}, extra=extra)
            if not self._known(name):
                return self._json(404, {"error": "unknown session"}, extra=extra)
            if action == "stop":
                argv = ["stop", name]
                graceful = flag(query, "graceful")
                if graceful:
                    argv.append("--graceful")
                # One click prepares the stop, the second performs it: a
                # stray click on a card cannot end a live session.
                if form and not flag(query, "confirm"):
                    return self._confirm_stop(name, graceful, extra)
                return self._action(argv, extra, form)
            # `send` takes its text from the body only: a URL is logged, and a
            # pane command belongs in a request that has to be sent on purpose.
            return self._send_action(name, fields or {}, extra, form)

        return self._json(404, {"error": "no such route"}, extra=extra)

    def _confirm_stop(self, name, graceful, extra):
        """The second click before a stop: render it, run nothing.

        Nothing has happened when this page is drawn, so a click on a card's
        Stop costs nothing. The confirm form is the only POST that reaches
        `stop`, and it carries the same nonce.
        """
        action = "/api/session/%s/stop?confirm=1" % name
        effect = "This ends the tmux session immediately."
        if graceful:
            action = "/api/session/%s/stop?graceful=1&confirm=1" % name
            effect = ("This ends the turn first and stops the session once "
                      "the pane is no longer working.")
        page = (
            "<h1>Stop fb-%s?</h1>\n"
            "<p>%s The worktree and branch stay.</p>\n"
            "<form method=\"post\" action=\"%s\">"
            "<input type=\"hidden\" name=\"nonce\" value=\"%s\">"
            "<button type=\"submit\">Yes, stop fb-%s</button></form>\n"
            "<p><a href=\"/\">cancel</a></p>\n"
        ) % (html.escape(name), effect, html.escape(action),
             html.escape(self.server.form_nonce), html.escape(name))
        self._page(200, "confirm stop", page, extra)

    def _name_from(self, path, suffix):
        """NAME from /api/session/NAME/SUFFIX, or None for another route.

        Everything between the fixed prefix and the suffix is the name, so a
        crafted `../etc` is rejected by valid_name instead of matching no
        route at all.
        """
        prefix = "/api/session/"
        if (path.startswith(prefix) and path.endswith(suffix)
                and len(path) > len(prefix) + len(suffix)):
            return unquote(path[len(prefix):-len(suffix)])
        return None

    def _terminal(self, name, extra):
        """Answer the terminal link by starting (or reusing) a ttyd viewer.

        The browser is redirected to the viewer's own loopback URL; the ttyd
        port carries basic auth derived from this server's token, so the
        redirect never exposes an unauthenticated terminal.
        """
        if not valid_name(name):
            return self._json(400, {"error": "invalid name"}, extra=extra)
        ttyd = self.server.ttyd_now()
        if not ttyd:
            return self._json(503, {"error": TTYD_MISSING}, extra=extra)
        if not self._known(name):
            return self._json(404, {"error": "unknown session"}, extra=extra)
        if not self._running(name):
            return self._json(
                409, {"error": "fb-%s is not running" % name}, extra=extra)
        port, _, error = self.server.viewer(name, ttyd)
        if error:
            return self._json(500, {"error": error}, extra=extra)
        self._send(302, b"", "text/plain; charset=utf-8",
                   extra=extra + [("Location", "http://127.0.0.1:%d/" % port)])

    def _running(self, name, timeout=CLI_TIMEOUT):
        tmux = tmux_bin()
        if not tmux:
            return False
        try:
            result = subprocess.run([tmux, "has-session", "-t", "fb-" + name],
                                    capture_output=True, timeout=timeout)
        except (OSError, subprocess.TimeoutExpired):
            return False
        return result.returncode == 0

    def _session_view(self, name, query, extra):
        """GET /session/NAME: the pane tail, from one capture-pane (#247).

        One capture and at most one `status` read: `sessions` is the call the
        dashboard owns and it can take two minutes with four agents running,
        so a tile click never reaches it. The name has already passed
        valid_name in `_route`.
        """
        if not self._known(name):
            return self._json(404, {"error": "unknown session"}, extra=extra)
        lines = pane_lines(query)
        if lines is None:
            return self._json(
                400,
                {"error": "lines must be a whole number from 1 to %d"
                          % SESSION_LINES_MAX},
                extra=extra)
        tmux = tmux_bin()
        if not tmux or not os.access(tmux, os.X_OK):
            # A page that says why beats a JSON error: this is the page a
            # reader opened, and the rest of the server still works. A
            # configured path that is not executable means "no tmux", the
            # way FREEBUFF_TTYD does, instead of a misleading 409.
            return self._session_page(
                503, name, extra, pane=None,
                note="tmux not found; set FREEBUFF_TMUX", state=None, idle=None)
        if not self._running(name, SESSION_STATUS_TIMEOUT):
            return self._ended_view(name, extra)
        pane, note = self._capture(tmux, name, lines)
        if pane is not None:
            # Keep the frame this render read: if the session ends before the
            # next reload, that frame is the last evidence there is (#249).
            self.server.remember_frame(name, pane)
        state, idle = self._view_status(name)
        return self._session_page(200, name, extra, pane=pane, note=note,
                                  state=state, idle=idle)

    def _ended_view(self, name, extra):
        """The page for a name that exists but is no longer running (#249).

        The interesting moment is where the pane stops changing, so this is
        not a 409 and not an empty view: the last frame this server rendered
        for NAME if it has one, otherwise the result file's evidence. The
        banner names the state and when the result was written, the refresh
        tag is dropped (a dead session never changes again), and Stop is not
        offered for a run that is already over.
        """
        worktree = os.path.join(self.server.root, ".worktrees", name)
        pane = self.server.last_frame(name)
        state, written, evidence = result_evidence(worktree, SESSION_LINES)
        if state is None:
            state = "stopped"
            banner = "session ended: state=stopped; no result file"
        else:
            banner = ("session ended: state=%s; result written %s"
                      % (state, written))
        if pane is None:
            pane = evidence or None
        note = ("" if pane is not None
                else "nothing was left to show: no last frame and no result")
        return self._session_page(200, name, extra, pane=pane, note=note,
                                  state=state, idle=None, ended=True,
                                  banner=banner)

    def _capture(self, tmux, name, lines):
        """One `capture-pane` of the last LINES lines: (text, note).

        A pane that vanished between the running check and this read answers
        (None, note), so the view says so instead of raising a traceback.
        """
        argv = [tmux, "capture-pane", "-p", "-t", "fb-" + name,
                "-S", "-%d" % lines]
        try:
            result = subprocess.run(argv, capture_output=True,
                                    timeout=SESSION_STATUS_TIMEOUT)
        except (OSError, subprocess.TimeoutExpired) as exc:
            return None, "the pane could not be read: %s" % exc
        if result.returncode != 0:
            message = result.stderr.decode("utf-8", "replace").strip()
            return None, ("fb-%s stopped while this page was read%s"
                          % (name, (": " + message) if message else ""))
        return pane_text(result.stdout.decode("utf-8", "replace")), ""

    def _view_status(self, name):
        """(state, idle) from one `status NAME --json`, or (None, None).

        The read is bounded by SESSION_STATUS_TIMEOUT: a slow status drops out
        of the header instead of delaying the capture that is the page.
        """
        try:
            result = self._run(
                ["status", name, "--json", "--no-gh",
                 "--source", self.server.source], SESSION_STATUS_TIMEOUT)
        except (OSError, subprocess.TimeoutExpired):
            return None, None
        if result.returncode != 0:
            return None, None
        try:
            payload = json.loads(result.stdout.decode("utf-8", "replace"))
        except ValueError:
            return None, None
        if not isinstance(payload, dict):
            return None, None
        state = payload.get("session_state") or payload.get("state")
        idle = payload.get("idle_seconds")
        return (state if isinstance(state, str) and state else None,
                idle if isinstance(idle, int) else None)

    def _session_page(self, code, name, extra, pane, note, state, idle,
                      ended=False, banner=""):
        """The live view's markup: header, the card's forms, one <pre>.

        A capture that failed still gets a page: a note in place of the pane
        and no refresh tag, never a 500 with a traceback. An ended session
        passes its banner in place of the reload sentence and renders no
        form at all: there is no running agent left to stop or send to.
        """
        worktree = os.path.join(self.server.root, ".worktrees", name)
        branch = worktree_branch(worktree)
        rows = ["<dt>worktree</dt><dd><code>%s</code></dd>"
                % html.escape(worktree)]
        if branch:
            rows.append("<dt>branch</dt><dd><code>%s</code></dd>"
                        % html.escape(branch))
        if state:
            rows.append("<dt>state</dt><dd>%s</dd>" % html.escape(state))
        if idle is not None:
            rows.append("<dt>idle</dt><dd>%ds</dd>" % idle)
        actions = ""
        if (not ended and not self.server.read_only and pane is not None
                and state not in STATE_TERMINAL):
            actions = (
                '<div class="actions">%s%s%s</div>\n'
                % (form_html(self.server.form_nonce,
                             "/api/session/%s/stop" % name, "Stop"),
                   form_html(self.server.form_nonce,
                             "/api/session/%s/stop?graceful=1" % name,
                             "Stop (graceful)"),
                   send_form_html(self.server.form_nonce, name,
                                  self.server.send_max)))
        links = ['<a href="/">back to the dashboard</a>']
        if self.server.ttyd:
            links.append('<a href="/tty/%s">open in ttyd</a>'
                         % html.escape(name))
        if ended:
            pane_html = (('<pre class="pane">%s</pre>\n' % html.escape(pane))
                         if pane is not None
                         else '<p class="note">%s</p>\n'
                              % html.escape(note))
            reload_after = 0
            interval = banner
        elif pane is None:
            pane_html = '<p class="note">%s</p>\n' % html.escape(note)
            reload_after = 0
            interval = "This view does not reload."
        else:
            pane_html = '<pre class="pane">%s</pre>\n' % html.escape(pane)
            reload_after = self.server.session_refresh
            interval = ("This view reloads every %d s." % reload_after
                        if reload_after else "This view does not reload.")
        body = (
            "<h1>fb-%s</h1>\n"
            "<dl>\n%s\n</dl>\n"
            "%s"
            "<p class=\"note\">%s</p>\n"
            "<p class=\"meta\">%s</p>\n"
            "%s"
        ) % (html.escape(name), "\n".join(rows), actions, interval,
             " · ".join(links), pane_html)
        self._page(code, "fb-" + name, body, extra, refresh=reload_after)

    def _known(self, name):
        """Whether the inventory knows this name: its worktree exists.

        `stop` on a name with no session prints `stopped=no` and exits 0, so
        an unknown name has to be answered here or the browser would read a
        no-op as success. This is the pane route's 404 rule, applied to the
        actions.
        """
        return os.path.isdir(os.path.join(self.server.root, ".worktrees", name))

    def _read_body(self):
        """The request body, read once, or None after answering an error."""
        if self._body_cache is not None:
            return self._body_cache
        raw_length = self.headers.get("Content-Length")
        try:
            length = int(raw_length) if raw_length else 0
        except ValueError:
            length = -1
        if length < 0:
            self._json(400, {"error": "invalid Content-Length"})
            return None
        if length > MAX_BODY:
            self._json(413, {"error": "body too large"})
            return None
        self._body_cache = self.rfile.read(length) if length else b""
        return self._body_cache

    def _form_fields(self):
        """The fields of a URL-encoded form POST, or None after an error.

        That is the only encoding a browser produces without JavaScript, so
        the JSON body `send` takes never comes through here.
        """
        ctype = (self.headers.get("Content-Type") or "").split(";")[0]
        if ctype.strip().lower() != "application/x-www-form-urlencoded":
            return {}
        raw = self._read_body()
        if raw is None:
            return None
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            return {}
        return {key: value[0] for key, value in
                parse_qs(text, keep_blank_values=True).items()}

    def _same_origin(self):
        """Whether a POST's Origin, when sent, is this server's own origin.

        No Origin means a non-browser caller (curl, the CLI) and is allowed;
        a browser sends it, so a page on another port of 127.0.0.1 — the
        same site for cookies — cannot post here as the logged-in user. The
        scheme is ignored because a TLS proxy terminates https in front and
        this server still sees its own Host.
        """
        origin = self.headers.get("Origin")
        if not origin:
            return True
        try:
            parsed = urlsplit(origin)
        except ValueError:
            return False
        host = (self.headers.get("Host") or "").strip()
        if not parsed.netloc or not host:
            return False
        return parsed.netloc.lower() == host.lower()

    def _send_action(self, name, fields, extra, form):
        """POST /api/session/NAME/send: the one route that types into an agent.

        Two callers, one CLI call. The page's form carries the textarea, the
        nonce and a confirmation checkbox that the server checks as well, so
        a mis-click cannot fire it; the bearer API takes a JSON body and
        needs no checkbox, because reading the token already had to be
        deliberate. Both are then held to the same text cap, the same rule
        that the session has to be live, and the same per-session cooldown.
        The text is one argv element for `send` and is never logged: only its
        length is, so a follow-up cannot end up in a server log.
        """
        if form and (fields.get("confirm") or "").strip().lower() not in TRUTHY:
            return self._refuse(
                400, "tick the confirmation box: this text is typed into "
                "fb-%s" % name, extra, form)
        if form:
            text = fields.get("text", "")
        else:
            text = self._send_text()
            if text is None:
                return  # _send_text already answered the request
        if not text.strip():
            return self._refuse(400, "the text is empty; nothing was sent",
                                extra, form)
        if len(text) > self.server.send_max:
            return self._refuse(
                413, "the text is %d characters; the limit is %d"
                % (len(text), self.server.send_max), extra, form)
        if not self._running(name):
            return self._refuse(
                409, "fb-%s is not running (state=%s); nothing was sent"
                % (name, self._state(name)), extra, form)
        wait = self.server.send_wait(name)
        if wait > 0:
            return self._refuse(
                429, "one send per %gs per session; retry in %.1fs"
                % (SEND_INTERVAL, wait), extra, form,
                headers=[("Retry-After", str(max(1, int(wait + 0.999))))])
        # Length only: the text belongs to the agent, not to a log line.
        sys.stderr.write("send name=%s length=%d\n" % (name, len(text)))
        result = self._run(["send", name, text])
        if result.returncode == 0:
            self.server.remember_send(name)
        return self._report(result, extra, form)

    def _state(self, name):
        """`session_state` for NAME, so a 409 can name the state it saw.

        Read from `status NAME --json` instead of guessed here: the CLI owns
        what missing, stopped and refused mean, and this only fills a refusal
        with the table's unknown row (#496).
        """
        result = self._run(["status", name, "--json", "--no-gh",
                            "--source", self.server.source])
        try:
            return (json.loads(result.stdout.decode("utf-8", "replace"))
                    .get("session_state") or STATE_UNKNOWN)
        except (ValueError, AttributeError):
            return STATE_UNKNOWN

    def _refuse(self, code, message, extra, form, headers=()):
        """Answer a request that never reached the CLI.

        A form caller gets the page shape a failed action gets, so a browser
        reads the reason instead of JSON; an API caller gets the JSON error
        it already knows. Nothing has run, so both say why.
        """
        if form:
            page = ("<h1>send refused</h1>\n<p>%s</p>\n"
                    "<p><a href=\"/\">back to the dashboard</a></p>\n"
                    % html.escape(message))
            self._page(code, "send refused", page, extra + list(headers))
            return
        self._json(code, {"error": message}, extra + list(headers))

    def _send_text(self):
        """The JSON body's text for `send`, or None after answering."""
        raw = self._read_body()
        if raw is None:
            return None
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            self._json(400, {"error": "body must be JSON"})
            return None
        text = payload.get("text") if isinstance(payload, dict) else None
        if not isinstance(text, str) or not text.strip():
            self._json(400, {"error": "body needs a non-empty text string"})
            return None
        return text

    def _action(self, argv, extra, form=False, flash=False):
        """Run one mutating CLI command and return what it printed.

        For a non-form caller: 202 with the CLI's `key=value` lines when it
        succeeded. For a form submission: 303 back to the dashboard, with the
        output stashed under a one-shot key when FLASH is set (gc's report),
        so a refresh cannot replay the POST. On failure the CLI's own message,
        with its exit status as the HTTP status: 1 means the session was in
        the wrong state (a graceful stop that is still working, a send to a
        session that is gone), anything else is a server fault. The browser
        can then tell "stopped" from "still busy" without a second result
        vocabulary.
        """
        return self._report(self._run(argv), extra, form, flash)

    def _report(self, result, extra, form=False, flash=False):
        """Answer with a finished CLI result: 202, a redirect, or a failure."""
        if result.returncode == 0:
            if flash:
                key = self.server.remember_flash(
                    result.stdout.decode("utf-8", "replace"))
                # The report belongs to the page that carries the gc form
                # (#442): `/full`, not the patched `/`.
                self._redirect(FULL_PATH + "?gc=" + key, extra)
                return
            if form:
                self._redirect("/", extra)
                return
            self._send(202, result.stdout, "text/plain; charset=utf-8", extra)
            return
        body = result.stdout + result.stderr
        if not body.strip():
            body = ("command failed with status %d\n"
                    % result.returncode).encode("utf-8")
        status = 409 if result.returncode == 1 else 500
        if form or flash:
            page = ("<h1>action failed</h1>\n<pre>%s</pre>\n"
                    "<p><a href=\"/\">back to the dashboard</a></p>\n"
                    % html.escape(body.decode("utf-8", "replace")))
            self._page(status, "action failed", page, extra)
            return
        self._send(status, body, "text/plain; charset=utf-8", extra)

    # ---- routes -----------------------------------------------------------

    def _run(self, argv, timeout=CLI_TIMEOUT):
        cmd = ["bash", TOOL, "--root", self.server.root] + argv
        return subprocess.run(cmd, capture_output=True, timeout=timeout)

    def _proxy(self, argv, failure_status, extra, timeout=CLI_TIMEOUT):
        result = self._run(argv, timeout=timeout)
        if result.returncode != 0:
            message = (result.stderr or result.stdout).decode(
                "utf-8", "replace").strip() or "command failed"
            self._json(failure_status, {"error": message}, extra=extra)
            return
        self._send(200, result.stdout, "application/json", extra)

    def _live_stream(self, extra):
        """GET /api/live: the phase-2/3/4 patches, one JSON line at a time.

        `/live` paints the rows from the file-only read, so this is the
        fill-in: every patch names the row it belongs to, and a patch for a
        row always arrives after that row exists in the page because the
        page was already served when this call started. The bound is
        RENDER_TIMEOUT, the one on an inventory read (#237), not the action
        cap: this read is `sessions` over every worktree too.
        """
        self._stream(["sessions", "--json-lines", "--phases", "2,3,4",
                      "--source", self.server.source], extra)

    def _stream(self, argv, extra, timeout=None):
        """Stream one CLI call's stdout as `application/x-ndjson` (#242).

        Headers first, then every complete line as the child prints it, each
        one flushed: a reader sees the first patch while the slow reads are
        still running. There is no Content-Length, so the response ends by
        closing the connection (this server speaks HTTP/1.0). A failure after
        the headers cannot become a status code, so it is one final
        `{"type": "error", "error": ...}` line the page can show.
        """
        limit = RENDER_TIMEOUT if timeout is None else timeout
        self.send_response(200)
        self.send_header("Content-Type", NDJSON)
        self.send_header("Cache-Control", "no-store")
        # A proxy in front must not buffer a stream, or the page waits for the
        # last line and the streaming is only on paper.
        self.send_header("X-Accel-Buffering", "no")
        for key, value in extra:
            self.send_header(key, value)
        self.close_connection = True
        self.end_headers()
        if self.command == "HEAD":
            return
        cmd = ["bash", TOOL, "--root", self.server.root] + argv
        # stderr goes to a file, not a pipe: an error text nobody reads must
        # not fill a pipe and stall the child before its last patch.
        try:
            errors = tempfile.TemporaryFile()
        except OSError as exc:
            self._stream_error("cannot buffer the read's errors: %s" % exc)
            return
        with errors:
            try:
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                        stderr=errors, bufsize=0)
            except OSError as exc:
                self._stream_error("cannot start the read: %s" % exc)
                return
            try:
                timed_out = self._pump(proc, limit)
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.wait()
            if timed_out:
                self._stream_error("timed out after %ss" % (limit,))
            elif proc.returncode:
                message = self._stream_message(errors)
                self._stream_error(message or "the read exited %d"
                                   % proc.returncode)

    def _pump(self, proc, limit):
        """Copy PROC's stdout to the response line by line; True on the bound.

        A line is written as soon as its newline arrives, so one slow field
        never holds back the ones read before it. A client that disconnected
        ends the copy, and the caller kills the child.
        """
        deadline = time.monotonic() + limit
        pending = b""
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return True
            try:
                ready, _, _ = select.select([proc.stdout], [], [], remaining)
            except (OSError, ValueError):
                return False
            if not ready:
                return True
            chunk = proc.stdout.read(65536)
            if not chunk:
                break
            pending += chunk
            while b"\n" in pending:
                line, pending = pending.split(b"\n", 1)
                if not self._write_line(line):
                    return False
        if pending.strip():
            self._write_line(pending)
        return False

    def _write_bytes(self, data):
        """Write and flush raw bytes; False when the client is gone."""
        try:
            self.wfile.write(data)
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            return False
        return True

    def _write_line(self, line):
        """Write one ndjson line and flush it; False if the client is gone."""
        return self._write_bytes(line + b"\n")

    def _events(self, extra):
        """GET /api/events: the open page's change stream (#444).

        One SSE connection per page, fed by the server's shared watcher. Every
        message is the `/api/live` patch shape, so `live.js` reads one format
        from both, plus `row` for one that appeared and `remove` for one whose
        worktree is gone. A `: keep-alive` comment every heartbeat window is
        what notices a connection whose browser went away: the write raises
        instead of the stream looking merely quiet. A GET, like the fill it
        follows, so `--read-only` keeps its meaning.
        """
        pending = self.server.events.subscribe()
        self.send_response(200)
        self.send_header("Content-Type", EVENTS_SSE)
        self.send_header("Cache-Control", "no-store")
        # A proxy in front must not buffer a stream, or the page waits for a
        # change that has already happened.
        self.send_header("X-Accel-Buffering", "no")
        for key, value in extra:
            self.send_header(key, value)
        self.close_connection = True
        self.end_headers()
        try:
            if self.command == "HEAD":
                return
            # Open before the first change: a page shows that it is listening
            # instead of looking like a stream that never started.
            if not self._write_bytes(b": open\n\n"):
                return
            while not self.server.stopping.is_set():
                try:
                    message = pending.get(timeout=EVENTS_HEARTBEAT)
                except queue.Empty:
                    if not self._write_bytes(b": keep-alive\n\n"):
                        return
                    continue
                body = json.dumps(message).encode("utf-8")
                if not self._write_bytes(b"data: " + body + b"\n\n"):
                    return
        finally:
            self.server.events.unsubscribe(pending)

    def _stream_error(self, message):
        """End a stream that already sent its headers with one error line."""
        self._write_line(json.dumps(
            {"type": "error", "error": message}).encode("utf-8"))

    @staticmethod
    def _stream_message(errors):
        """The last line the streamed child wrote to stderr, or ""."""
        try:
            errors.seek(0)
            text = errors.read().decode("utf-8", "replace").strip()
        except (OSError, ValueError):
            return ""
        return text.splitlines()[-1].strip() if text else ""

    def _live_script(self, extra):
        """GET /live.js: the progressive page's patcher (#242).

        One file read from next to this server, so the page and the script
        ship together. A missing file names its path in a 500 instead of
        answering an empty 200: the page would be a skeleton forever, and the
        browser console would be the only place that said so.
        """
        try:
            with open(LIVE_JS, "rb") as handle:
                body = handle.read()
        except OSError as exc:
            self._json(
                500,
                {"error": "live.js: cannot read %s: %s" % (LIVE_JS, exc)},
                extra=extra)
            return
        # The state map is the table's (#496): the patcher cannot invent a
        # word or a colour, and the page carries the rows this server read at
        # startup. One `json.dumps` keeps the payload on one line, so a reader
        # (and the GUI suite) finds it by its marker.
        body = body.replace(
            LIVE_STATES_TOKEN,
            LIVE_STATES_TOKEN[:-2] +
            json.dumps(states_payload(), sort_keys=True).encode("utf-8"))
        self._send(200, body, "text/javascript; charset=utf-8", extra)

    def _dashboard(self, extra, flash_text=""):
        """GET /full: the frozen page `gui --snapshot` writes (#442).

        One full `sessions` read, with the action forms and the gc report: the
        page `/` served before it became the progressive one, kept because
        `--snapshot` writes the same markup, the curl checks read it and a
        reader may want the whole picture in one body. It carries the link
        back to the progressive page and its own Refresh link, so a reload
        stays frozen. Reuse the snapshot renderer instead of keeping a second
        markup: the page the browser gets is the markup `gui --snapshot`
        writes, plus the per-tile live-view links a file has nowhere to point
        at (#248).
        """
        return self._render(extra, flash_text=flash_text,
                            nav=FROZEN_NAV, refresh_href=FULL_PATH)

    def _live(self, extra):
        """The progressive page, at `/` and its `/live` alias (#242, #442).

        The phase-1 rows come from this server's own index (#458), every slow
        value is an empty cell carrying `data-field="NAME:FIELD"` and the one
        script tag fills them from /api/live. The frozen copy's link and the
        header are the renderer's own literals, so the two routes share one
        markup and one stylesheet.
        """
        now = time.time()
        rows, extras = self.server.index.read(self.server.source, now)
        generated = time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(now))
        trees = sum(1 for row in rows.values() if row["worktree"] == "yes")
        # A terminal link exists only for a server started with --ttyd.
        link_prefix = "/tty/" if self.server.ttyd_now() else ""
        cards = "".join(live_card(name, row, "/session/", link_prefix,
                                  extras.get(name))
                        for name, row in rows.items())
        if cards:
            main = '<main class="grid">\n%s</main>\n' % cards
        else:
            main = '<main class="grid">\n<p class="empty">no sessions</p>\n</main>\n'
        # No forms: this page paints the file-only rows and offers no button a
        # POST could act on, so --read-only and the nonce rules are the same
        # here as on every other page. The footer says what fills the cells.
        # One status line per render, the same the frozen page carries: a page
        # with no links cannot tell "not installed" from "not requested"
        # (#254).
        note = ttyd_note(self.server.ttyd_now(), self.server.ttyd_wanted)
        page = (
            "<!DOCTYPE html>\n"
            "<html lang=\"en\">\n<head>\n"
            "<meta charset=\"utf-8\">\n"
            "<meta name=\"viewport\" content=\"width=device-width, "
            "initial-scale=1\">\n"
            "<meta name=\"referrer\" content=\"no-referrer\">\n"
            "<title>freebuff agents</title>\n<style>\n%s</style>\n</head>\n"
            "<body>\n"
            "<header class=\"page\">\n"
            "<h1>freebuff agents</h1>\n"
            "%s"
            "<p class=\"meta\">repo %s · generated %s · 0 s ago at render · "
            "sessions %d · running 0 · worktrees %d · orphans %d · "
            "%s · <a href=\"/\">Refresh</a></p>\n"
            "</header>\n%s"
            "<footer>The slow fields fill in from /api/live; no other "
            "script.</footer>\n"
        ) % (self.server.style, LIVE_NAV.decode("utf-8"),
             html.escape(self.server.root), html.escape(generated),
             len(rows), trees, len(rows) - trees, html.escape(note), main)
        self._send(200, (page + LIVE_TAG.decode("utf-8") + "</body>\n"
                         "</html>\n").encode("utf-8"),
                   "text/html; charset=utf-8", extra)

    def _render(self, extra, flash_text="", nav=b"", refresh_href=None):
        """Render the frozen page through `gui --snapshot` and send it.

        NAV is the link to the other dashboard page (#442; empty when nobody
        serves this markup) and REFRESH_HREF makes the Refresh link reload
        that page instead of `/`. The progressive page is painted from the
        index instead (#458): its one script tag never reaches this renderer,
        because a file `gui --snapshot` writes carries none.
        """
        with tempfile.TemporaryDirectory(prefix="freebuff-gui-") as tmp:
            path = os.path.join(tmp, "dashboard.html")
            argv = ["gui", "--snapshot", path,
                    "--source", self.server.source,
                    "--send-max", str(self.server.send_max)]
            ttyd = self.server.ttyd_now()
            if ttyd:
                # The renderer owns the markup; it only has to know that a
                # terminal link exists and where it points.
                argv.append("--terminal-links")
            # Always one status line, not only on the error branch: a page
            # with no links cannot tell "not installed" from "not requested"
            # from "this build has no such feature" (#254).
            argv += ["--terminal-note", ttyd_note(ttyd,
                                                  self.server.ttyd_wanted)]
            # Read-only serves no forms at all, so a reader never gets a
            # button whose only outcome is a 403.
            if not self.server.read_only:
                argv += ["--form-nonce", self.server.form_nonce]
            # The served page always offers the Refresh link: `/` through the
            # cookie is one `sessions` read and needs neither a form nor the
            # token in the URL. `--refresh` adds the kiosk meta reload.
            argv.append("--refresh-link")
            # Every tile's heading opens its live view here; a `--snapshot`
            # file has no /session route, so it keeps the plain heading (#248).
            argv.append("--session-links")
            if self.server.refresh:
                argv += ["--meta-refresh", str(self.server.refresh)]
            if flash_text:
                flash_path = os.path.join(tmp, "flash.txt")
                with open(flash_path, "w", encoding="utf-8") as handle:
                    handle.write(flash_text)
                argv += ["--flash-file", flash_path]
            result = self._run(argv, timeout=RENDER_TIMEOUT)
            if result.returncode != 0:
                message = (result.stderr or result.stdout).decode(
                    "utf-8", "replace").strip() or "snapshot failed"
                self._json(500, {"error": message}, extra=extra)
                return
            try:
                with open(path, "rb") as handle:
                    page = handle.read()
            except OSError as exc:
                self._json(500, {"error": "dashboard: %s" % exc}, extra=extra)
                return
            if nav:
                # The two routes share one markup (#442), so the way to the
                # other copy is inserted here rather than in the renderer,
                # which also writes a file beside no server.
                if HEAD_ANCHOR not in page:
                    self._json(
                        500,
                        {"error": "dashboard: the page has no header"},
                        extra=extra)
                    return
                page = page.replace(HEAD_ANCHOR, HEAD_ANCHOR + nav, 1)
                if refresh_href:
                    page = page.replace(
                        REFRESH_LINK,
                        ('<a href="%s">Refresh</a>'
                         % refresh_href).encode("utf-8"), 1)
        self._send(200, page, "text/html; charset=utf-8", extra)


def parse_args(argv):
    parser = argparse.ArgumentParser(
        prog="spawn-freebuff-agent gui --serve",
        description="Read-only HTTP dashboard over the session inventory.",
    )
    parser.add_argument("--root", default=os.getcwd(),
                        help="repository root (default: current directory)")
    parser.add_argument("--host", default="127.0.0.1",
                        help="bind address (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=7788,
                        help="bind port, 0 for an ephemeral one (default: 7788)")
    parser.add_argument("--token", default=None,
                        help="bearer token; generated and printed once if omitted")
    parser.add_argument("--allow-host", action="append", default=[],
                        metavar="NAME",
                        help="extra Host name to answer, repeatable; for a "
                             "reverse proxy that keeps its own name")
    parser.add_argument("--read-only", action="store_true",
                        help="refuse every POST with 403")
    parser.add_argument("--refresh", type=int, default=0, metavar="N",
                        help="reload /full, the frozen page, every N "
                             "seconds; 0 (default) is off and N must be at "
                             "least 5 (/ patches itself and never reloads). "
                             "The no-script fallback")
    parser.add_argument("--events-gh", type=int, default=DEFAULT_EVENTS_GH,
                        metavar="N",
                        help="refresh the open page's PR column every N "
                             "seconds; 0 keeps the reading the stream "
                             "opened with (default: %d)" % DEFAULT_EVENTS_GH)
    parser.add_argument("--session-refresh", type=int,
                        default=DEFAULT_SESSION_REFRESH, metavar="N",
                        help="reload the live session view every N seconds; "
                             "0 is off and N must be at least 1 "
                             "(default: %d)" % DEFAULT_SESSION_REFRESH)
    parser.add_argument("--ttyd", action="store_true",
                        help="add a terminal link per session, served by ttyd")
    parser.add_argument("--interactive", action="store_true",
                        help="let the ttyd viewer type (needs --ttyd)")
    parser.add_argument("--source", choices=("pane", "log", "concord", "auto"),
                        default="pane",
                        help="where session_state comes from (default: pane)")
    parser.add_argument("--send-max", type=int, default=DEFAULT_SEND_MAX,
                        help="longest text the page's Send form accepts, in "
                             "characters (default: %d)" % DEFAULT_SEND_MAX)
    return parser.parse_args(argv)


def _exit_when_pid_dies(pid, interval=0.5):
    # Watch the pid the launcher named, because a SIGKILLed tree leaves no
    # other trace: nobody runs an EXIT trap then, so a test run cut short used
    # to leave its server listening for the life of the phone (#279). The pid
    # is named rather than read from getppid() because the launcher can be
    # gone before this process starts, and then getppid() already answers the
    # subreaper. `os._exit` rather than `sys.exit`: this runs on a daemon
    # thread, where SystemExit would end the thread and leave the server up.
    while True:
        time.sleep(interval)
        try:
            os.kill(pid, 0)
        except OSError:
            os._exit(0)


def main(argv=None):
    args = parse_args(argv)
    if not 0 <= args.port <= 65535:
        print("gui: --port must be between 0 and 65535", file=sys.stderr)
        return 2
    # Every reload shells out to `sessions`; on a phone a shorter interval is
    # self-inflicted load, so the floor is 5 s and anything under it is a
    # startup refusal rather than a silently clamped value.
    if args.refresh < 0 or 0 < args.refresh < 5:
        print("gui: --refresh must be 0 (off) or at least 5 seconds: every "
              "reload shells out to sessions", file=sys.stderr)
        return 2
    # One capture is cheap, so a 1 s view reload is allowed; 0 turns it off.
    if args.session_refresh < 0 or 0 < args.session_refresh < 1:
        print("gui: --session-refresh must be 0 (off) or at least 1 second",
              file=sys.stderr)
        return 2
    if args.send_max < 1:
        print("gui: --send-max must be a positive number of characters",
              file=sys.stderr)
        return 2
    # 0 is the documented "first reading only", so only a negative is a typo.
    if args.events_gh < 0:
        print("gui: --events-gh must be 0 (first reading only) or a number "
              "of seconds", file=sys.stderr)
        return 2
    if not is_loopback(args.host) and not args.token:
        print("gui: refusing to bind %s without --token; use --token or the "
              "default --host 127.0.0.1" % args.host, file=sys.stderr)
        return 2
    if not os.path.isfile(TOOL):
        print("gui: missing %s" % TOOL, file=sys.stderr)
        return 2
    # The state vocabulary comes from the table before anything is served: a
    # server that could not read it would have to invent a badge's word, so it
    # refuses instead (#496).
    error = load_states(os.path.abspath(args.root))
    if error:
        print("gui: %s" % error, file=sys.stderr)
        return 2
    try:
        with open(STYLE_FILE, encoding="utf-8") as handle:
            style = handle.read()
    except OSError as exc:
        print("gui: cannot read the shared stylesheet %s: %s"
              % (STYLE_FILE, exc), file=sys.stderr)
        return 2
    if args.interactive and not args.ttyd:
        print("gui: --interactive needs --ttyd", file=sys.stderr)
        return 2
    if args.interactive and args.read_only:
        print("gui: --interactive cannot be combined with --read-only: a "
              "read-only server must not offer a writable terminal",
              file=sys.stderr)
        return 2
    # Missing ttyd is not fatal: the dashboard renders without terminal
    # links and says why, instead of failing the whole server.
    ttyd = ttyd_bin() if args.ttyd else None

    generated = not args.token
    token = args.token or secrets.token_urlsafe(24)
    server_class = Server6 if ":" in args.host else Server
    allowed = allowed_host_names([args.host], args.allow_host)
    try:
        httpd = server_class(
            (args.host, args.port), Handler,
            root=os.path.abspath(args.root), token=token,
            read_only=args.read_only, style=style, ttyd=ttyd,
            ttyd_wanted=args.ttyd, interactive=args.interactive,
            allowed_hosts=allowed, source=args.source,
            send_max=args.send_max, refresh=args.refresh,
            session_refresh=args.session_refresh,
            events_gh=args.events_gh)
    except OSError as exc:
        print("gui: cannot listen on %s:%s: %s" % (args.host, args.port, exc),
              file=sys.stderr)
        return 2

    shown = "[%s]" % args.host if ":" in args.host else args.host
    # Flush: a caller redirecting stdout to a file must see these before the
    # server starts serving.
    print("listening=http://%s:%d" % (shown, httpd.server_address[1]),
          flush=True)
    print("root=%s" % os.path.abspath(args.root), flush=True)
    print("read_only=%s" % ("yes" if args.read_only else "no"), flush=True)
    print("source=%s" % args.source, flush=True)
    print("refresh=%d" % args.refresh, flush=True)
    if args.refresh:
        # Which page the reload belongs to (#442): `/` patches itself in
        # place, so a flag that changed nothing there says so here instead of
        # being quietly ignored.
        print("refresh_page=%s" % FULL_PATH, flush=True)
    print("session_refresh=%d" % args.session_refresh, flush=True)
    print("events_gh=%d" % args.events_gh, flush=True)
    if args.ttyd:
        print("ttyd=%s" % ("yes" if ttyd else "missing"), flush=True)
        if ttyd:
            print("ttyd_path=%s" % ttyd, flush=True)
            print("interactive=%s" % ("yes" if args.interactive else "no"),
                  flush=True)
        else:
            print("note=%s" % TTYD_MISSING, flush=True)
    if generated:
        print("token=%s" % token, file=sys.stderr)
        print("generated token: shown once, pass it with --token next time",
              file=sys.stderr)

    # A viewer is a child process, so a SIGTERM (a supervisor stopping the
    # server) has to unwind through the cleanup below instead of exiting
    # outright and leaving ttyd behind.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))

    # Opt-in, because a deliberately backgrounded server must outlive the
    # shell that started it: the test harness asks for the watch so a killed
    # run cannot leave a listener behind (#279). FB_GUI_PARENT_PID names the
    # process that must stay alive; without it the parent at startup is used.
    if os.environ.get("FB_GUI_EXIT_WITH_PARENT") == "1":
        watch = os.environ.get("FB_GUI_PARENT_PID", "")
        watch = int(watch) if watch.isdigit() else os.getppid()
        threading.Thread(target=_exit_when_pid_dies, args=(watch,),
                         daemon=True).start()

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.stop_events()
        httpd.shutdown_viewers()
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
