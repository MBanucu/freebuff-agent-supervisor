#!/usr/bin/env bash
# Area: the vendor fixture corpus (#483) — one committed capture per state the
# model's table names, each classified through the tool and compared with the
# verdict on its own first line. Nothing here needs a Freebuff account, a real
# tmux, the network or a token: the fake tmux serves the pane captures, a
# temporary worktree stands in for a session's, and the account answer is fed
# to the fake curl. The corpus lives in testdata/vendor/, whose README says how
# a capture is named and fed.

# shellcheck shell=bash
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# The launch that records a refusal's strike needs the fake tools on PATH and a
# pane that is ready before the send; the account answer needs the fake curl.
# Both are opt-in fixtures, and nothing here reaches the real ones.
PATH="$TMP/bin:$TMP/account-bin:$PATH"
export PATH
export FREEBUFF_BIN="$TMP/bin/freebuff"
: >"$FAKE_DIR/ready"

VENDOR_DIR="$ROOT/testdata/vendor"

# Every capture is fed into one settled worktree: status classifies it, and
# sessions reads it as a row.
[ -d "$WT" ] || "$TOOL" --root "$REPO" start --issue 999 --name test-999 \
    --branch test/999 --title 'Test issue' \
    --url 'https://example.test/issues/999' --no-start >/dev/null

vendor_header() {
    # vendor_header FILE -> the `# expect: ...` line without its comment mark.
    sed -n '1s/^#[[:space:]]*expect:[[:space:]]*//p' "$1"
}

vendor_field() {
    # vendor_field FILE KEY -> the header's value for KEY, empty when absent.
    local file=$1 key=${2-} word
    for word in $(vendor_header "$file"); do
        case $word in
            "$key"=*) printf '%s' "${word#*=}"; return 0 ;;
        esac
    done
    return 0
}

vendor_body() {
    # vendor_body FILE -> the capture, its `#` header lines removed.
    awk 'body || !/^#/ { body = 1; print }' "$1"
}

vendor_json_str() {
    # vendor_json_str TEXT KEY -> the string value of KEY in a printed object.
    sed -n "s/^ *\"$2\": \"\([^\"]*\)\".*/\1/p" <<<"$1" | head -n 1
}

vendor_json_num() {
    # vendor_json_num TEXT KEY -> the number value of KEY in a printed object.
    sed -n "s/^ *\"$2\": \([0-9][0-9]*\).*/\1/p" <<<"$1" | head -n 1
}

vendor_json_field() {
    # vendor_json_field TEXT START KEY -> the string value of KEY inside the
    # region a printed object opens with START. The queue and the evidence
    # block are where these live, and a `reason` inside `reuse` must never be
    # read as the evidence's.
    local text=$1 start=$2 key=$3
    { printf '%s\n' "$text" |
        sed -n "/$start/,/}/p" |
        grep -o "\"$key\": \"[^\"]*\"" |
        head -n 1 |
        sed 's/^[^:]*: "//; s/"$//' ; } || true
}

# What the last capture measured, beside its state: the fields a header may
# carry are read from the model's own answer, never recomputed here.
VENDOR_STATE=''
VENDOR_REASON=''
VENDOR_POSITION=''
VENDOR_CHECKS=''
VENDOR_HOURS=''
VENDOR_MODELS=''
VENDOR_FREE=''
VENDOR_DAILY=''

vendor_clear() {
    # A capture is fed into a settled worktree: no session, no result, no
    # recorded refusal, no log and no uncommitted work unless it asks for one.
    fake_clear
    rm -f "$WT/.agent-result" "$WT/.refusal" "$WT/.supervisor.log" \
        "$WT/dirty.txt"
}

vendor_classify() {
    # vendor_classify FILE -> feed one capture the way its extension says and
    # set VENDOR_STATE from the model's own answer, plus the fields the
    # capture can carry beside it. The extension is the feed:
    #   .pane    a fake session's pane      -> status's session_state
    #   .result  the worktree's .agent-result -> status's state
    #   .log     the worktree's .supervisor.log -> sessions' state
    #   .json    the account's answer        -> models --source account, hours
    local file=$1 ext body out
    body=$(vendor_body "$file")
    ext=${file##*.}
    VENDOR_STATE=''
    VENDOR_REASON=''
    VENDOR_POSITION=''
    VENDOR_CHECKS=''
    VENDOR_HOURS=''
    VENDOR_MODELS=''
    VENDOR_FREE=''
    VENDOR_DAILY=''
    vendor_clear
    case $ext in
        pane)
            # A capture with no body is `missing`: there is no pane to read.
            [ -z "$body" ] || fake_session test-999 "$body"
            out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
            VENDOR_STATE=$(vendor_json_str "$out" session_state)
            VENDOR_REASON=$(vendor_json_field "$out" '"evidence": {' reason)
            VENDOR_POSITION=$(vendor_json_field "$out" '"queue": {' position)
            ;;
        result)
            printf '%s\n' "$body" >"$WT/.agent-result"
            out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
            VENDOR_STATE=$(vendor_json_str "$out" state)
            VENDOR_CHECKS=$(vendor_json_str "$out" checks)
            ;;
        log)
            printf '%s\n' "$body" >"$WT/.supervisor.log"
            # `dirty=yes` is a feed hint, not a verdict: the stalled row is
            # recognised by the work the stopped tree still holds.
            if [ "$(vendor_field "$file" dirty)" = yes ]; then
                printf 'work in progress\n' >"$WT/dirty.txt"
            fi
            out=$("$TOOL" --root "$REPO" sessions --no-gh)
            VENDOR_STATE=$(printf '%s\n' "$out" |
                awk '$1 == "test-999" { print $2; exit }')
            ;;
        json)
            printf '{"default": {"authToken": "test-token"}}\n' \
                >"$FREEBUFF_CONFIG_DIR/credentials.json"
            printf '%s\n' "$body" >"$FAKE_DIR/curl_body"
            printf '200\n' >"$FAKE_DIR/curl_http"
            printf '0\n' >"$FAKE_DIR/curl_status"
            out=$("$TOOL" --root "$REPO" models --source account --json)
            VENDOR_MODELS=$(vendor_json_num "$out" count)
            VENDOR_FREE=$(vendor_json_num "$out" free)
            VENDOR_DAILY=$(printf '%s\n' "$out" |
                grep -c '"hours": "daily"' || true)
            out=$("$TOOL" --root "$REPO" hours --source account --json)
            VENDOR_HOURS=$(printf '%s\n' "$out" |
                sed -n 's/.*"hours":"\([^"]*\)".*/\1/p' | head -n 1)
            rm -f "$FREEBUFF_CONFIG_DIR/credentials.json" \
                "$FAKE_DIR/curl_body" "$FAKE_DIR/curl_http" \
                "$FAKE_DIR/curl_status"
            ;;
        *)
            return 1
            ;;
    esac
}

vendor_expects() {
    # vendor_expects FILE -> 0 when every field the classifier measures agrees
    # with the capture's header, 1 with the disagreement named on stderr.
    # `dirty` is the feed hint, and `strike`/`kind` are measured by the launch
    # path below, so both are skipped here.
    local file=$1 pair key want got bad=0
    for pair in $(vendor_header "$file"); do
        key=${pair%%=*}
        want=${pair#*=}
        case $key in
            state) got=$VENDOR_STATE ;;
            reason) got=$VENDOR_REASON ;;
            position) got=$VENDOR_POSITION ;;
            checks) got=$VENDOR_CHECKS ;;
            hours) got=$VENDOR_HOURS ;;
            models) got=$VENDOR_MODELS ;;
            free) got=$VENDOR_FREE ;;
            daily) got=$VENDOR_DAILY ;;
            dirty | strike | kind) continue ;;
            *)
                printf 'vendor: %s: no rule measures %s\n' \
                    "$(basename -- "$file")" "$key" >&2
                bad=1
                continue
                ;;
        esac
        if [ "$got" != "$want" ]; then
            printf 'vendor: %s: want %s=%s, got %s=%s\n' \
                "$(basename -- "$file")" "$key" "$want" "$key" \
                "${got:--}" >&2
            bad=1
        fi
    done
    return "$bad"
}

vendor_check_one() {
    # vendor_check_one FILE -> classify one capture and compare its header.
    local file=$1
    if [ -z "$(vendor_header "$file")" ]; then
        printf 'vendor: %s: first line is not `# expect: ...`\n' \
            "$(basename -- "$file")" >&2
        return 1
    fi
    if ! vendor_classify "$file"; then
        printf 'vendor: %s: cannot be fed to the model\n' \
            "$(basename -- "$file")" >&2
        return 1
    fi
    vendor_expects "$file"
}

# ---- one capture per state, classified as its own header says ----
# The loop reads the directory, so a new capture is measured without touching
# this file; a fixture the header disagrees with fails with both sides named.
for fixture in "$VENDOR_DIR"/*; do
    [ "$fixture" = "$VENDOR_DIR/README.md" ] && continue
    check vendor_check_one "$fixture"
done

# ---- every state the table names has a capture ----
# The table is read, not repeated: a row added to src/15-model.sh fails here
# until it has a fixture. src/ is read rather than the artifact so a port
# running the suite with FB_TOOL still finds the table.
model_states=$(sed -n "/^MODEL_STATES='/,/^'\$/p" "$ROOT/src/15-model.sh" |
    sed '1d;$d' | cut -d'~' -f1)
check test -n "$model_states"
corpus_states=''
for fixture in "$VENDOR_DIR"/*; do
    [ "$fixture" = "$VENDOR_DIR/README.md" ] && continue
    state=$(vendor_field "$fixture" state)
    [ -z "$state" ] || corpus_states+="$state"$'\n'
done
for state in $model_states; do
    check grep -qxF -- "$state" <<<"$corpus_states"
done

# ---- one reader: `states` is the table (#496) ----
# The command is the reader every renderer outside src/15-model.sh gets: the
# GUI builds its badge word, its colour and its terminal set from one call at
# startup, and the `--json` enum the docs name is this object. The rows are
# measured against the table and against the fixture the GUI's own suite
# reads, so a state stays one row plus one capture and nothing else.
states_plain=$("$TOOL" --root "$REPO" states)
states_json=$("$TOOL" --root "$REPO" states --json)
check json_ok "$states_json"
want_plain=''
while IFS='~' read -r s_state s_source s_class s_terminal s_evidence s_leaves; do
    [ -n "$s_state" ] || continue
    want_plain+="state=$s_state class=$s_class source=$s_source terminal=$s_terminal"$'\n'
done < <(sed -n "/^MODEL_STATES='/,/^'\$/p" "$ROOT/src/15-model.sh" |
    sed '1d;$d')
check test "$states_plain" = "${want_plain%$'\n'}"
check test "$states_json" = "$(cat "$ROOT/test/fixtures/gui-states.json")"

# ---- a renderer cannot spell the table (#496) ----
# The files that turn a state into what a reader sees may not keep a
# vocabulary of their own: no line may quote two or more of the table's words
# (the shape of a mapping or a list) and nothing may `return` one. The GUI used
# to do both -- a word->class dict in server.py and a switch in live.js -- and
# both are gone, because it reads the table at startup. A classifier's
# single-word decision (`state=stalled`) is a rule, not a vocabulary, and the
# render boundary normalises it through `model_state_word`; the allowlist is
# empty on purpose.
drift=''
for file in gui/server.py gui/live.js src/60-json.sh src/89b-probe.sh \
    src/92-gui.sh; do
    while IFS= read -r line; do
        words=0
        for word in $model_states; do
            case $line in
                *\"$word\"*|*\'$word\'*) words=$((words + 1)) ;;
            esac
        done
        [ "$words" -lt 2 ] || drift+="$file: $line"$'\n'
    done < <(grep -vE '^[[:space:]]*#' "$ROOT/$file")
done
for word in $model_states; do
    hit=$(grep -nE "return[[:space:]]+[\"']$word[\"']" \
        "$ROOT/gui/server.py" "$ROOT/gui/live.js" 2>/dev/null || true)
    [ -z "$hit" ] || drift+="$hit"$'\n'
done
if [ -n "$drift" ]; then
    printf 'drift: a renderer spells a state of its own:\n%s' "$drift" >&2
fi
check test -z "$drift"

# The terminal's word is the table's too: status and the sessions table hand
# what they decided to model_state_word before printing it, so a word no row
# names reads `unknown` instead of reaching a reader.
check contains "$(cat "$ROOT/src/85-status.sh")" \
    'state=$(model_state_word "$state")'
check contains "$(cat "$ROOT/src/87-sessions-output.sh")" \
    'state=$(model_state_word "$state")'

# ---- a completed result is done whatever CI answered (#320) ----
# The done capture proves the three verdicts the result can carry; its own
# header is the `pass` case, already measured above.
vendor_clear
for verdict in pass fail pending; do
    vendor_body "$VENDOR_DIR/done.result" |
        sed "s/^checks=.*/checks=$verdict/" >"$WT/.agent-result"
    [ "$verdict" != fail ] ||
        printf 'checks_job=deviceless\n' >>"$WT/.agent-result"
    out=$("$TOOL" --root "$REPO" status --json --no-gh test-999)
    check test "$(vendor_json_str "$out" state)" = done
    check test "$(vendor_json_str "$out" checks)" = "$verdict"
done

# ---- the refusal rows' strike cost, through the launch that records it ----
# A refusal the vendor sends after the brief is recorded by start: the
# worktree keeps `.refusal` and the row's kind, and only a row whose strike
# column says yes writes the account's strike ledger (#388). The capture is
# fed as the pane the send produced, so `strike=` and `kind=` are the tool's
# own answers rather than a second reading of the sentence.
issue=2400
for fixture in "$VENDOR_DIR"/*; do
    strike=$(vendor_field "$fixture" strike)
    [ -n "$strike" ] || continue
    name="vendor-$(basename -- "$fixture" .pane)"
    issue=$((issue + 1))
    rm -f "$REPO/.supervisor-strike"
    printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    vendor_body "$fixture" >"$FAKE_DIR/pane_after_send"
    : >"$FAKE_DIR/sent"
    if launch_brief "$name" "$issue" >"$TMP/vendor-launch.out" 2>&1; then
        rc=0
    else
        rc=$?
    fi
    check test "$rc" -ne 0
    check contains "$(cat "$TMP/vendor-launch.out")" 'refused=yes'
    check contains \
        "$(cat "$REPO/.worktrees/$name/.supervisor.log" 2>/dev/null || true)" \
        "kind=$(vendor_field "$fixture" kind)"
    if [ "$strike" = 1 ]; then
        check contains \
            "$(cat "$REPO/.supervisor-strike" 2>/dev/null || true)" 'count=1'
    else
        check test ! -e "$REPO/.supervisor-strike"
    fi
done

# ---- the corpus is load-bearing, not decorative ----
# Two captures carry a sentence the refusal table does not know, so the
# sentence is `unknown` with `reason=refusal-unmodelled` in both shapes: the
# mid-turn composer and the resting prompt above which it sits (#491). Each
# mutation is a mutation of a committed capture rather than a shape written
# for the test, and this area's own comparison rejects the header that
# capture carried before it: the expectation is what makes a run red.
# The mid-turn capture's busy line is the one replaced; the resting one's
# envelope line is, so its frame falls back to the resting prompt and `idle`.
mutated="$(vendor_body "$VENDOR_DIR/working.pane" | sed '1c\
Freebuff did not send this message. It breaks the usage policy (Concurrent devices): one account may run one session at a time.')"
printf '%s\n' "$mutated" >"$TMP/mutated.pane"
vendor_classify "$TMP/mutated.pane"
check test "$VENDOR_STATE" = unknown
check test "$VENDOR_REASON" = refusal-unmodelled
red=0
vendor_expects "$VENDOR_DIR/working.pane" >/dev/null 2>&1 || red=1
check test "$red" = 1

mutated="$(vendor_body "$VENDOR_DIR/refused-unmodelled-resting.pane" | sed '1c\
The turn finished, and nothing else is on screen.')"
printf '%s\n' "$mutated" >"$TMP/mutated-resting.pane"
vendor_classify "$TMP/mutated-resting.pane"
check test "$VENDOR_STATE" = idle
red=0
vendor_expects "$VENDOR_DIR/refused-unmodelled-resting.pane" >/dev/null 2>&1 ||
    red=1
check test "$red" = 1

# ---- the reader is load-bearing: a mutated row moves both sides (#496) ----
# A copy of the artifact with one row's class edited is what a hand-typed
# renderer would look like: `states` stops matching the table and the
# committed GUI fixture. Both comparisons are asserted red here, so neither
# check above can pass by reading the same stale list twice, and the GUI
# suite's own fixture check moves with the row.
mutant="$TMP/mutant-tool"
sed 's/^done~result file~done~yes~/done~result file~done-old~yes~/' \
    "$ROOT/spawn-freebuff-agent" >"$mutant"
chmod +x "$mutant"
red=0
[ "$("$mutant" --root "$REPO" states --json)" = "$states_json" ] || red=1
check test "$red" = 1
red=0
[ "$("$mutant" --root "$REPO" states)" = "$states_plain" ] || red=1
check test "$red" = 1

fake_clear
