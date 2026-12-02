/* The progressive dashboard's patcher (#242, #444).
 *
 * `GET /` (and its `/live` alias) paints one card per session from
 * `sessions --json-lines --phases 1`: every slow value is an empty element
 * carrying `data-field="NAME:FIELD"` inside an `<article data-name="NAME">`.
 * This script follows `GET /api/events`, a `text/event-stream` the server
 * feeds from one shared stat tick, and applies each message as it arrives:
 * one changed field (phase 2, 3 and 4 alike), one card that appeared, one
 * whose worktree went away. The message shape is `/api/live`'s patch, so a
 * server without the stream still fills the page from that one-shot read
 * (the fallback below).
 *
 * It keeps no state of its own: a reload starts over from a fresh skeleton,
 * and the CLI stays the only thing that decides a value. There are no
 * dependencies, no inline script and nothing fetched from another origin.
 */
(function () {
    "use strict";

    // A reconnect is cheap for the server (one GET, no reload), so the wait
    // starts short and doubles to a bound; a page left open all night costs
    // one connection, not one per backoff step.
    var BACKOFF_MIN = 1000;
    var BACKOFF_MAX = 30000;

    // The state vocabulary (#496): the server replaces this marker with the
    // rows it read from `spawn-freebuff-agent states --json` at startup, the
    // table in `src/15-model.sh`. The patcher therefore spells no word and no
    // colour of its own, and a state the table does not name is its `unknown`
    // row. `rows` maps a word to {class, source, terminal}.
    var STATES = /*fb-states*/{};

    function stateRow(state) {
        var rows = STATES.rows || {};
        return rows[state] || rows[STATES.unknown] || {class: "other"};
    }

    function stateWord(state) {
        var rows = STATES.rows || {};
        return Object.prototype.hasOwnProperty.call(rows, state)
            ? state : STATES.unknown;
    }

    // The same class the CLI's `state_class` renders, so a patched card is
    // coloured exactly as the full page would colour it.
    function stateClass(state) {
        return stateRow(state).class;
    }

    // A cell is the one element the skeleton left for NAME's FIELD. Names are
    // `^[A-Za-z0-9_-]+$` in the CLI and the field is one of a fixed set, so
    // the attribute selector needs no escaping of its own.
    function cell(name, field) {
        return document.querySelector(
            '[data-field="' + name + ":" + field + '"]');
    }

    function card(name) {
        return document.querySelector('[data-name="' + name + '"]');
    }

    function shown(value) {
        if (value === null || value === undefined || value === "") {
            return "-";
        }
        return String(value);
    }

    function setText(name, field, value) {
        var node = cell(name, field);
        if (node) {
            node.textContent = shown(value);
        }
    }

    // The badge is the headline of the card: the state patch moves its text
    // and the border colour together, off the phase-1 result guess.
    function setState(name, state) {
        var badge = cell(name, "state");
        if (!badge) {
            return;
        }
        badge.textContent = stateWord(state);
        var node = card(name);
        if (!node) {
            return;
        }
        var kept = node.className.split(/\s+/).filter(function (token) {
            return token && token.indexOf("state-") !== 0;
        });
        kept.push("state-" + stateClass(state));
        node.className = kept.join(" ");
    }

    function setModel(name, value) {
        var model = value && typeof value === "object" ? value : {};
        setText(name, "model", model.name);
        setText(name, "model_hours", model.hours);
    }

    function setPr(name, value) {
        var node = cell(name, "pr");
        if (!node) {
            return;
        }
        node.textContent = "";
        if (typeof value === "string" && /^https?:\/\//.test(value)) {
            var link = document.createElement("a");
            link.href = value;
            link.textContent = value;
            node.appendChild(link);
        } else {
            node.textContent = shown(value);
        }
    }

    function apply(patch) {
        var name = patch.name;
        var field = patch.field;
        var value = patch.value;
        if (typeof name !== "string" || typeof field !== "string") {
            return;
        }
        switch (field) {
        case "state":
            setState(name, value);
            break;
        // The patch is `idle_seconds`, from `sessions --json`; the cell the
        // renderer leaves for it is `NAME:idle` (#241).
        case "idle":
        case "idle_seconds":
            setText(name, "idle",
                    value === null || value === undefined ? "-" : value + "s");
            break;
        case "model":
            setModel(name, value);
            break;
        case "pr":
            setPr(name, value);
            break;
        // The merge state beside the PR, so a conflicting PR is not a card
        // that looks like it is waiting for CI (#428). Empty is `-`.
        case "pr_mergeable":
            setText(name, "pr_mergeable", value);
            break;
        case "branch":
        case "phrase":
        case "watcher":
            setText(name, field, value);
            break;
        default:
            // warm, wake_lock, hours and the ledger fields: the card has no
            // cell for them, so there is nothing to fill.
            break;
        }
    }

    // ---- cards that appear and go (#444) ----------------------------------

    function cellNode(name, tag, field) {
        var node = document.createElement(tag);
        node.setAttribute("data-field", name + ":" + field);
        return node;
    }

    function appendRow(list, label, node) {
        var dt = document.createElement("dt");
        dt.textContent = label;
        list.appendChild(dt);
        list.appendChild(node);
    }

    function appendCell(list, name, label, field) {
        appendRow(list, label, cellNode(name, "dd", field));
    }

    function tagNode(text) {
        var tag = document.createElement("span");
        tag.className = "tag";
        tag.textContent = text;
        return tag;
    }

    // A card added after the load is built from the `row` message the same way
    // the renderer builds one, so the patches that follow have the cells they
    // name. It is text only: a row the CLI validated, never markup.
    function buildCard(row) {
        var name = row.name;
        var article = document.createElement("article");
        article.className = "card state-" + stateClass(row.result);
        article.setAttribute("data-name", name);

        var header = document.createElement("header");
        var heading = document.createElement("h2");
        if (row.worktree === "yes") {
            var link = document.createElement("a");
            link.href = "/session/" + encodeURIComponent(name);
            link.textContent = name;
            heading.appendChild(link);
        } else {
            heading.textContent = name;
        }
        header.appendChild(heading);
        if (row.worktree !== "yes") {
            header.appendChild(tagNode("no worktree"));
        }
        var badge = cellNode(name, "span", "state");
        badge.className = "badge";
        header.appendChild(badge);
        article.appendChild(header);

        var list = document.createElement("dl");
        appendCell(list, name, "idle", "idle");
        appendCell(list, name, "state", "phrase");
        appendCell(list, name, "watcher", "watcher");
        var worktree = document.createElement("dd");
        worktree.textContent = shown(row.worktree);
        appendRow(list, "worktree", worktree);
        var result = document.createElement("dd");
        result.textContent = shown(row.result);
        appendRow(list, "result", result);
        var branch = document.createElement("dd");
        var code = document.createElement("code");
        code.setAttribute("data-field", name + ":branch");
        branch.appendChild(code);
        appendRow(list, "branch", branch);
        var model = document.createElement("dd");
        model.appendChild(cellNode(name, "span", "model"));
        var modelHours = cellNode(name, "span", "model_hours");
        modelHours.className = "tag";
        model.appendChild(document.createTextNode(" "));
        model.appendChild(modelHours);
        appendRow(list, "model", model);
        var pr = document.createElement("dd");
        pr.appendChild(cellNode(name, "span", "pr"));
        var merge = cellNode(name, "span", "pr_mergeable");
        merge.className = "tag";
        pr.appendChild(document.createTextNode(" "));
        pr.appendChild(merge);
        appendRow(list, "pr", pr);
        article.appendChild(list);
        // No actions and no terminal link: those belong to the render, which
        // knows the nonce and the ttyd path. A reload has them.
        return article;
    }

    function addCard(row) {
        if (typeof row.name !== "string" || card(row.name)) {
            return;
        }
        var grid = document.querySelector("main.grid");
        if (!grid) {
            return;
        }
        var article = buildCard(row);
        // In order, like a fresh render: before the first card whose name
        // sorts after it. No card already on screen is renumbered or moved.
        var cards = grid.querySelectorAll('article[data-name]');
        for (var i = 0; i < cards.length; i += 1) {
            if (cards[i].getAttribute("data-name") > row.name) {
                grid.insertBefore(article, cards[i]);
                removeEmptyNote(grid);
                return;
            }
        }
        grid.appendChild(article);
        removeEmptyNote(grid);
    }

    function removeCard(name) {
        var node = card(name);
        if (!node || !node.parentNode) {
            return;
        }
        var grid = node.parentNode;
        grid.removeChild(node);
        if (grid.querySelectorAll('article[data-name]').length === 0 &&
                !grid.querySelector(".empty")) {
            var empty = document.createElement("p");
            empty.className = "empty";
            empty.textContent = "no sessions";
            grid.appendChild(empty);
        }
    }

    function removeEmptyNote(grid) {
        var empty = grid.querySelector(".empty");
        if (empty) {
            grid.removeChild(empty);
        }
    }

    // ---- the one note under the header ------------------------------------

    function report(message) {
        var note = document.getElementById("live-note");
        if (!note) {
            note = document.createElement("p");
            note.id = "live-note";
            note.className = "note";
            var header = document.querySelector("header.page");
            (header || document.body).appendChild(note);
        }
        note.textContent = message;
    }

    function clearNote() {
        var note = document.getElementById("live-note");
        if (note && note.parentNode) {
            note.parentNode.removeChild(note);
        }
    }

    // ---- messages --------------------------------------------------------

    function handleMessage(message) {
        if (!message || typeof message !== "object") {
            return;
        }
        if (message.type === "patch") {
            apply(message);
        } else if (message.type === "row") {
            addCard(message);
        } else if (message.type === "remove") {
            removeCard(message.name);
        } else if (message.type === "error") {
            report("the slow read stopped: " + message.error);
        }
    }

    function handleLine(line) {
        if (!line.trim()) {
            return false;
        }
        var message;
        try {
            message = JSON.parse(line);
        } catch (error) {
            return false;
        }
        handleMessage(message);
        return true;
    }

    function readAll(body) {
        var seen = false;
        body.split("\n").forEach(function (line) {
            if (handleLine(line)) {
                seen = true;
            }
        });
        return seen;
    }

    // The event stream: one `data:` line per message, a blank line after it,
    // and `:` comments that only keep the connection alive.
    function readEvents(reader, alive) {
        var decoder = new TextDecoder();
        var pending = "";
        var data = [];
        function dispatch() {
            if (data.length === 0) {
                return;
            }
            var payload = data.join("\n");
            data = [];
            alive();
            handleLine(payload);
        }
        function pump() {
            return reader.read().then(function (chunk) {
                if (chunk.done) {
                    // A half line at the end is not a message; the server
                    // only writes whole ones.
                    return;
                }
                pending += decoder.decode(chunk.value, {stream: true});
                var at = pending.indexOf("\n");
                while (at >= 0) {
                    var line = pending.slice(0, at).replace(/\r$/, "");
                    pending = pending.slice(at + 1);
                    if (line === "") {
                        dispatch();
                    } else if (line.charAt(0) === ":") {
                        alive();
                    } else if (line.indexOf("data:") === 0) {
                        data.push(line.slice(5).replace(/^ /, ""));
                    }
                    at = pending.indexOf("\n");
                }
                return pump();
            });
        }
        return pump();
    }

    // The one-shot fill: /api/live's ndjson, one patch per line. Only used
    // when the server has no event stream, so the page still fills.
    function readNdjson(reader, alive) {
        var decoder = new TextDecoder();
        var pending = "";
        function pump() {
            return reader.read().then(function (chunk) {
                if (chunk.done) {
                    if (pending.trim()) {
                        alive();
                        handleLine(pending);
                    }
                    return;
                }
                pending += decoder.decode(chunk.value, {stream: true});
                var at = pending.indexOf("\n");
                while (at >= 0) {
                    if (handleLine(pending.slice(0, at))) {
                        alive();
                    }
                    pending = pending.slice(at + 1);
                    at = pending.indexOf("\n");
                }
                return pump();
            });
        }
        return pump();
    }

    // ---- the connection --------------------------------------------------

    var backoff = BACKOFF_MIN;
    var timer = null;
    var heard = false;

    function schedule(reason) {
        report("live updates stopped: " + reason + " — retrying in " +
               Math.round(backoff / 100) / 10 + "s");
        if (timer !== null) {
            window.clearTimeout(timer);
        }
        timer = window.setTimeout(function () {
            timer = null;
            connect();
        }, backoff);
        backoff = Math.min(backoff * 2, BACKOFF_MAX);
    }

    function alive() {
        heard = true;
        // Only a stream that delivered something counts as a reset: a
        // connection that opens and dies at once must keep backing off.
        backoff = BACKOFF_MIN;
        clearNote();
    }

    function oneShot() {
        return fetch("/api/live", {
            credentials: "same-origin",
            headers: {"Accept": "application/x-ndjson"}
        }).then(function (response) {
            if (!response.ok) {
                throw new Error("HTTP " + response.status);
            }
            if (!response.body || !response.body.getReader) {
                return response.text().then(function (body) {
                    if (readAll(body)) {
                        alive();
                    }
                });
            }
            return readNdjson(response.body.getReader(), alive);
        });
    }

    function connect() {
        fetch("/api/events", {
            credentials: "same-origin",
            headers: {"Accept": "text/event-stream"}
        }).then(function (response) {
            if (!response.ok) {
                throw new Error("HTTP " + response.status);
            }
            if (!response.body || !response.body.getReader) {
                return response.text().then(function (body) {
                    if (readAll(body)) {
                        alive();
                    }
                    throw new Error("the stream ended");
                });
            }
            return readEvents(response.body.getReader(), alive).then(
                function () {
                    throw new Error("the stream ended");
                });
        }).catch(function (error) {
            if (!heard) {
                // No stream to follow: fill once from the one-shot read, so
                // an older server still paints its slow values, and keep
                // retrying the stream behind that.
                oneShot().then(function () {
                    schedule(error.message);
                }, function () {
                    schedule(error.message);
                });
                return;
            }
            schedule(error.message);
        });
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", connect);
    } else {
        connect();
    }
})();
