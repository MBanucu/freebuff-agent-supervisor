/* The progressive dashboard's patcher (#242).
 *
 * `GET /` (and its `/live` alias) paints one card per session from
 * `sessions --json-lines --phases 1`: every slow value is an empty element
 * carrying
 * `data-field="NAME:FIELD"` inside an `<article data-name="NAME">`. This
 * script reads `GET /api/live` — the phase-2, phase-3 and phase-4 patches, one JSON
 * object per line, streamed as the CLI reads them — and fills each cell the
 * moment its patch arrives, so the slow reads never hold the first paint.
 *
 * It keeps no state of its own: a reload starts over from a fresh skeleton,
 * and the CLI stays the only thing that decides a value. There are no
 * dependencies, no inline script and nothing fetched from another origin.
 */
(function () {
    "use strict";

    // The same mapping as `state_class` in the CLI, so a patched card is
    // coloured exactly as the full page would colour it.
    function stateClass(state) {
        switch (state) {
        case "done":
            return "done";
        case "working":
            return "working";
        case "idle":
        case "stopped":
            return "idle";
        case "refused":
            return "refused";
        case "blocked":
        case "failed":
            return "failed";
        default:
            return "other";
        }
    }

    // A cell is the one element the skeleton left for NAME's FIELD. Names are
    // `^[A-Za-z0-9_-]+$` in the CLI and the field is one of a fixed set, so
    // the attribute selector needs no escaping of its own.
    function cell(name, field) {
        return document.querySelector(
            '[data-field="' + name + ":" + field + '"]');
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
        badge.textContent = state || "unknown";
        var card = document.querySelector('[data-name="' + name + '"]');
        if (!card) {
            return;
        }
        var kept = card.className.split(/\s+/).filter(function (token) {
            return token && token.indexOf("state-") !== 0;
        });
        kept.push("state-" + stateClass(state));
        card.className = kept.join(" ");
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

    // One note under the header, so a stream that stopped says why instead of
    // leaving a page that looks complete but is missing its slow values.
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

    function handleLine(line) {
        if (!line.trim()) {
            return;
        }
        var message;
        try {
            message = JSON.parse(line);
        } catch (error) {
            return;
        }
        if (!message || typeof message !== "object") {
            return;
        }
        if (message.type === "patch") {
            apply(message);
        } else if (message.type === "error") {
            report("the slow read stopped: " + message.error);
        }
    }

    function readAll(body) {
        body.split("\n").forEach(handleLine);
    }

    // A stream, not a response body: each line is applied as it arrives.
    function readLines(reader) {
        var decoder = new TextDecoder();
        var pending = "";
        function pump() {
            return reader.read().then(function (chunk) {
                if (chunk.done) {
                    if (pending.trim()) {
                        handleLine(pending);
                    }
                    return;
                }
                pending += decoder.decode(chunk.value, {stream: true});
                var at = pending.indexOf("\n");
                while (at >= 0) {
                    handleLine(pending.slice(0, at));
                    pending = pending.slice(at + 1);
                    at = pending.indexOf("\n");
                }
                return pump();
            });
        }
        return pump();
    }

    function start() {
        if (!window.fetch) {
            return;
        }
        fetch("/api/live", {
            credentials: "same-origin",
            headers: {"Accept": "application/x-ndjson"}
        }).then(function (response) {
            if (!response.ok) {
                throw new Error("HTTP " + response.status);
            }
            if (!response.body || !response.body.getReader) {
                return response.text().then(readAll);
            }
            return readLines(response.body.getReader());
        }).catch(function (error) {
            report("the slow read stopped: " + error.message);
        });
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", start);
    } else {
        start();
    }
})();
