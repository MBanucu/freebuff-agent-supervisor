#!/usr/bin/env bash
# The fake tools: gh, curl, concord, tmux, stty, freebuff and the clock, all
# opt-in through PATH, plus the fake_* helpers an area drives them with
# (#141). Sourced by test/lib.sh.
#
# shellcheck shell=bash
# ---- fake gh: records what the state sync asked for, fails closed ----
# The stub sits in its own directory on PATH and GH_BIN names it, so a test
# cannot reach a developer's authenticated gh: `command -v gh` is asserted to
# be this file (#45). An unexpected subcommand exits non-zero instead of
# succeeding silently, which turns a wrong call into a test failure.

: >"$TMP/gh.log"
export GH_LOG="$TMP/gh.log"
: >"$TMP/gh-labels"
export FAKE_GH_LABELS="$TMP/gh-labels"
mkdir -p "$TMP/gh-bin"
cat >"$TMP/gh-bin/gh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_LOG:?}"
# $FAKE_GH_FAIL makes every call fail, which is how an unauthenticated gh
# answers; the suite must file nothing rather than guess what is open.
if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
    printf 'gh: To get started with GitHub CLI, please run: gh auth login\n' >&2
    exit 1
fi
case " ${1:-} ${2:-} " in
    ' issue view ')
        # The label query answers what the fake issue currently shows, so a
        # test can prove the old status label is removed rather than assumed.
        case " $* " in
            *labels*) cat "${FAKE_GH_LABELS:-/dev/null}" 2>/dev/null || true ;;
            *) printf '[]' ;;
        esac
        ;;
    ' issue list ')
        # $FAKE_GH_LIST holds the bodies the state-unknown label query answers,
        # marker and all; empty by default, which is the empty label set.
        cat "${FAKE_GH_LIST:-/dev/null}" 2>/dev/null || true
        ;;
    ' issue create ')
        printf 'https://example.test/issues/1\n'
        ;;
    ' api -X '*)
        # The issue status update is an `api -X PATCH` call (#334); like the
        # mutations above it answers nothing and is asserted through GH_LOG.
        ;;
    ' issue edit '|' issue comment '|' label create '|' issue close '|' pr ready '|' pr merge ')
        # Mutations answer nothing. A test asserts the argv it logged, not the
        # output it invented.
        ;;
    ' run list ')
        # The newest run of a workflow (#544): the probe schedule's health read
        # asks for the `--jq` shape, one `createdAt<TAB>conclusion` line.
        # $FAKE_GH_RUN holds it; empty is a workflow that has never run.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        cat "${FAKE_GH_RUN:-/dev/null}" 2>/dev/null || true
        ;;
    ' pr view ')
        # What `land` reads before a merge (#341): the draft flag, the merge
        # state and the title, in the `--jq` shape land asks for. $FAKE_GH_PR_VIEW
        # holds that one line; the default is a green, non-draft PR whose title
        # is the branch's own.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        case " $* " in
            *headRefName*)
                # `land --pr` names a PR and checks it is the worktree's
                # branch before anything is pushed (#542): number, url and
                # head, one line, opt-in through $FAKE_GH_PR_REF.
                cat "${FAKE_GH_PR_REF:-/dev/null}" 2>/dev/null || true
                exit 0
                ;;
        esac
        if [ -s "${FAKE_GH_PR_VIEW:-/nonexistent}" ]; then
            cat "$FAKE_GH_PR_VIEW"
        else
            printf 'false\tCLEAN\tfeat: branch work (#178)\n'
        fi
        ;;
    ' pr checks ')
        # The bucket counts land asks `--jq` to compose: pending, failed,
        # passed and total, tab-separated. A test writes $FAKE_GH_CHECKS to
        # stage pending checks; the default is three passing checks.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        if [ -s "${FAKE_GH_CHECKS:-/nonexistent}" ]; then
            cat "$FAKE_GH_CHECKS"
        else
            printf '0\t0\t3\t3\n'
        fi
        ;;
    ' pr list ')
        # The open PR a branch already has, opt-in through $FAKE_GH_PR_LIST, so
        # `finish` can be tested against a worktree that was finished already.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            printf 'gh: To get started with GitHub CLI, please run: gh auth login\n' >&2
            exit 1
        fi
        cat "${FAKE_GH_PR_LIST:-/dev/null}" 2>/dev/null || true
        ;;
    ' pr create ')
        # The URL a real gh prints on success; $FAKE_GH_PR_URL names the number
        # the assertions and .agent-result then read back.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        printf '%s\n' "${FAKE_GH_PR_URL:-https://example.test/pr/1}"
        ;;
    ' api graphql '*)
        # The merge-queue question (#478): the flattened line `state`,
        # `in-queue`, `position`, the entry's own state and whether the base
        # requires the queue. $FAKE_GH_QUEUE holds the PR's four columns; the
        # last one is $FAKE_GH_RULES' merge_queue, because `land` reads both
        # from this one call (#488). The default is an open PR with no entry on
        # a repository without a queue.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        requires=false
        if grep -qx 'merge_queue' "${FAKE_GH_RULES:-/dev/null}" 2>/dev/null; then
            requires=true
        fi
        if [ -s "${FAKE_GH_QUEUE:-/nonexistent}" ]; then
            printf '%s\t%s\n' "$(head -n 1 "$FAKE_GH_QUEUE")" "$requires"
        else
            printf 'OPEN\tfalse\t0\t-\t%s\n' "$requires"
        fi
        ;;
    ' api repos/'*)
        # The base branch's rules (#478): one rule type per line, the way
        # `--jq '.[].type'` composes them. $FAKE_GH_RULES names them; empty is
        # a base with no rules, and so no merge queue.
        if [ -f "${FAKE_GH_FAIL:-/nonexistent}" ]; then
            exit 1
        fi
        cat "${FAKE_GH_RULES:-/dev/null}" 2>/dev/null || true
        ;;
    *)
        printf 'fake gh: unexpected command: %s\n' "$*" >&2
        exit 64
        ;;
esac
exit 0
FAKE
chmod +x "$TMP/gh-bin/gh"
export GH_BIN="$TMP/gh-bin/gh"
export PATH="$TMP/gh-bin:$PATH"
# The state-unknown label query and a gh that cannot answer (#44): both opt-in
# files, empty by default, so an area that never touches them is no worse off.
: >"$TMP/gh-list"
export FAKE_GH_LIST="$TMP/gh-list"
export FAKE_GH_FAIL="$TMP/gh-fail"
# The newest run `gh run list` answers (#544), and the open PR answer for
# `pr list`.
: >"$TMP/gh-run"
export FAKE_GH_RUN="$TMP/gh-run"
# The open PR answer for `pr list`, and the URL `pr create` prints.
: >"$TMP/gh-pr-list"
export FAKE_GH_PR_LIST="$TMP/gh-pr-list"
export FAKE_GH_PR_URL="https://example.test/pr/1"
# The `land` reads (#341): the PR's view line and its check buckets, both
# opt-in files so an area that never lands is no worse off.
: >"$TMP/gh-pr-view"
export FAKE_GH_PR_VIEW="$TMP/gh-pr-view"
# The `number<TAB>url<TAB>head` line `land --pr` reads before it pushes
# (#542); empty by default, because an unreadable head is a refusal, not a
# guess.
: >"$TMP/gh-pr-ref"
export FAKE_GH_PR_REF="$TMP/gh-pr-ref"
: >"$TMP/gh-checks"
export FAKE_GH_CHECKS="$TMP/gh-checks"
# The merge-queue answers (#478): the PR's queue line for `api graphql` (its
# last column is the base's answer, so one call carries both, #488) and the
# base branch's rule types for `api repos/.../rules/branches/...`, which is the
# read `land` falls back to when the first carries no queue flag. Both opt-in,
# so an area that never lands behind a queue is no worse off.
: >"$TMP/gh-queue"
export FAKE_GH_QUEUE="$TMP/gh-queue"
: >"$TMP/gh-rules"
export FAKE_GH_RULES="$TMP/gh-rules"

# ---- fake curl: the account API, opt-in through PATH (#124) ----
# The account source reads one authenticated GET. This fake answers with the
# body and http code a test writes, and records the arguments so a check can
# prove the bearer token and the URL. The defaults (empty body, 200, exit 0)
# are a successful answer without figures, so an area that never sets them is
# no worse off than a machine without a token. It sits in a directory of its
# own on PATH: the areas that add $TMP/bin keep the real curl their GUI
# checks drive, and only the account tests reach this one.
mkdir -p "$TMP/account-bin"
: >"$FAKE_DIR/curl_args"
cat >"$TMP/account-bin/curl" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
printf '%s\n' "$*" >>"$d/curl_args"
[ -f "$d/curl_body" ] && cat "$d/curl_body"
printf '\n%s' "$(cat "$d/curl_http" 2>/dev/null || printf '200')"
exit "$(cat "$d/curl_status" 2>/dev/null || printf '0')"
FAKE
chmod +x "$TMP/account-bin/curl"

# ---- fake concord: the overlap check start and claims run (#69) ----
# Opt-in through FREEBUFF_CONCORD rather than PATH, so a developer's real
# Concord is never reached and an area that does not ask sees no Concord at
# all (the flag's accepted case: no behaviour change). The shim answers
# `check` the way Concord does, reading the active claims from
# $FAKE_DIR/concord_claims (`task<TAB>agent<TAB>file`): exit 1 with the
# claimant named when one of the requested files is claimed, 0 otherwise, and
# `--task ID` excludes that task's own claims.
mkdir -p "$TMP/concord-bin"
: >"$FAKE_DIR/concord_claims"
: >"$FAKE_DIR/concord_calls"
cat >"$TMP/concord-bin/concord" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
printf '%s\n' "$*" >>"$d/concord_calls"
case "${1:-}" in
    check) ;;
    *)
        printf 'fake concord: unexpected command: %s\n' "$*" >&2
        exit 64
        ;;
esac
shift
task=''
files=()
while [ $# -gt 0 ]; do
    case "$1" in
        --task) task=${2:-}; shift 2 ;;
        *) files+=("$1"); shift ;;
    esac
done
[ "${#files[@]}" -gt 0 ] || exit 0
hits=$(
    awk -F'\t' -v skip="$task" -v want="$(printf '%s\n' "${files[@]}")" '
        BEGIN {
            n = split(want, a, "\n")
            for (i = 1; i <= n; i++) w[a[i]] = 1
        }
        $1 != "" && $1 != skip && w[$3] {
            printf "%s\t%s\t%s\n", $1, $2, $3
        }
    ' "${FAKE_CONCORD_CLAIMS:-$d/concord_claims}"
)
[ -n "$hits" ] || exit 0
count=$(printf '%s\n' "$hits" | grep -c .)
printf '%s\n' "$hits" | while IFS=$'\t' read -r t a f; do
    printf 'collide with %s active task(s): %s (%s): same file(s): %s\n' \
        "$count" "$t" "$a" "$f"
done
exit 1
FAKE
chmod +x "$TMP/concord-bin/concord"

# ---- fake tmux for lifecycle checks (#3, #4) ----

: >"$FAKE_DIR/tty"
: >"$FAKE_DIR/killed"
: >"$FAKE_DIR/escaped"
: >"$FAKE_DIR/sent"
: >"$FAKE_DIR/pipe"
: >"$FAKE_DIR/attached"
: >"$FAKE_DIR/detached"
rm -f "$FAKE_DIR/pipe_cmd"
rm -f "$FAKE_DIR/attached_client"
: >"$FAKE_DIR/wakeups"
cat >"$TMP/bin/tmux" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
# Every subcommand is recorded, so a check can prove a read did not touch
# tmux at all: the phased `sessions --phases 1` contract (#240).
printf '%s\n' "${1:-}" >>"$d/tmux.log"
case "${1:-}" in
    has-session)
        # Opt-in: $d/result_after N writes a done result to the file named in
        # $d/result_path on the Nth poll, so a watcher that ends when the run
        # does (#29) can be driven by poll count instead of a sleep race.
        # $d/has_polls is the counter and the test clears it before the run.
        if [ -f "$d/result_after" ] && [ -f "$d/result_path" ]; then
            polls=0
            [ -f "$d/has_polls" ] && polls=$(cat "$d/has_polls" 2>/dev/null || printf 0)
            polls=$((polls + 1))
            printf '%s\n' "$polls" >"$d/has_polls"
            if [ "$polls" -ge "$(cat "$d/result_after")" ]; then
                printf 'state=done\npr=none\n' >"$(cat "$d/result_path")"
            fi
        fi
        grep -qxF -- "${3:-}" "$d/session" 2>/dev/null
        ;;
    attach)
        # The client `attach` runs (#29): the argv is kept in $d/attached, and
        # $d/attach_hold N keeps it attached for N tenths of a second, or
        # until a detach-client arrives, the way a real client blocks until it
        # is detached or the user leaves. Without the file it returns at once.
        printf '%s\n' "$*" >>"$d/attached"
        : >"$d/attached_client"
        hold=0
        if [ -f "$d/attach_hold" ]; then
            hold=$(cat "$d/attach_hold" 2>/dev/null || printf 0)
            case "$hold" in ''|*[!0-9]*) hold=0 ;; esac
        fi
        i=0
        while [ "$i" -lt "$hold" ] && [ -f "$d/attached_client" ]; do
            sleep 0.1
            i=$((i + 1))
        done
        rm -f "$d/attached_client"
        ;;
    detach-client)
        printf '%s\n' "$*" >>"$d/detached"
        rm -f "$d/attached_client"
        ;;
    capture-pane)
        # Opt-in: $d/capture_clock_bumps N advances the fake clock by N steps on
        # every capture, so the time a pane read took is simulated without a
        # sleep (#520). With the stub clock on PATH each `+%sN` read moves it
        # one step; without one this loop is N real reads and changes nothing,
        # which is why it is only touched when the file exists.
        if [ -f "$d/capture_clock_bumps" ]; then
            left=$(cat "$d/capture_clock_bumps" 2>/dev/null || printf 0)
            case "$left" in ''|*[!0-9]*) left=0 ;; esac
            while [ "$left" -gt 0 ]; do
                date +%s%N >/dev/null 2>&1 || break
                left=$((left - 1))
            done
        fi
        # A probe session (#396): the launch's staleness check reads the cwd
        # its new-session recorded, so the answer is that session's own shell
        # output and never the pane fixture.
        prev=''
        probe_tgt=''
        for arg in "${@:2}"; do
            [ "$prev" = -t ] && probe_tgt=$arg
            prev=$arg
        done
        case "${probe_tgt:-}" in
            probe-fb-*)
                cat "$d/probe_pane" 2>/dev/null || true
                exit 0
                ;;
        esac
        # The tails captures ask for, in order, so a test can prove the
        # view's own bound reached tmux: `-S -55` by default, `-S -300` at the
        # top of the ?lines= range (#251). Appended rather than overwritten
        # because the header's `status` read captures too; a test clears the
        # file before one request and reads its first line. The pane is served
        # whole, so this is the request, not the client's own tailing.
        prev=''
        for arg in "${@:2}"; do
            if [ "$prev" = -S ]; then
                printf '%s\n' "$arg" >>"$d/capture_s"
            fi
            prev=$arg
        done
        # Opt-in frame sequence: $d/pane_frames/N is the Nth capture and the
        # last frame repeats once the sequence runs out, so a follow loop can
        # be driven frame by frame without a sleep race (#30). Without the
        # directory the pane is one fixed file, as everywhere else.
        if [ -d "$d/pane_frames" ]; then
            n=$(cat "$d/pane_frame" 2>/dev/null || printf 0)
            n=$((n + 1))
            printf '%s\n' "$n" >"$d/pane_frame"
            last=$n
            while [ "$last" -gt 1 ] && [ ! -f "$d/pane_frames/$last" ]; do
                last=$((last - 1))
            done
            cat "$d/pane_frames/$last" 2>/dev/null || true
        else
            cat "$d/pane" 2>/dev/null || true
        fi
        ;;
    display-message)
        fmt="${!#}"
        case "$fmt" in
            *pane_tty*)
                # Opt-in: ready_after N makes the pane report no tty for N
                # checks, so a tmux that cannot name its pane tty is
                # simulated as a poll count instead of a real wait.
                if [ -f "$d/ready_after" ]; then
                    left=$(cat "$d/ready_after" 2>/dev/null || printf '0')
                    if [ "$left" -gt 0 ]; then
                        printf '%s\n' "$((left - 1))" >"$d/ready_after"
                        exit 0
                    fi
                    rm -f "$d/ready_after"
                fi
                printf '%s\n' "$d/tty"
                ;;
            *session_activity*) cat "$d/activity" 2>/dev/null || printf '0\n' ;;
            *) printf '0\n' ;;
        esac
        ;;
    send-keys)
        last="${!#}"
        if [ "$last" = Escape ]; then
            printf '%s\n' "${3:-}" >>"$d/escaped"
            rm -f "$d/picker_open"
            if [ -f "$d/pane_after_escape" ]; then
                mv "$d/pane_after_escape" "$d/pane"
            fi
        else
            # One tab-separated line per call, so a test can prove that a
            # literal text arrived as a single argument instead of being
            # split by a shell.
            line=''
            for arg in "$@"; do line+="$arg"$'\t'; done
            printf '%s\n' "$line" >>"$d/sent"
            # What was typed, so the /model picker below can tell that the
            # slash command opened it and the brief did not.
            case "$last" in
                C-m|Up|Down|Tab|BSpace) ;;
                *) printf '%s' "$last" >"$d/last_text" ;;
            esac
            # The /model picker (#125), opt-in through $d/picker_pane: typing
            # /model and Enter draws the frame, an arrow key moves the `›`
            # marker (it does not wrap, like the real list at its ends), and
            # Enter on the frame shows $d/pane_after_model with @MODEL@
            # replaced by the selected name, which is the footer start reads
            # back. Without those files this stays the plain send path.
            case "$last" in
                Up|Down)
                    if [ -f "$d/picker_open" ] && [ -f "$d/picker_next_pane" ]; then
                        # A scroll: the list itself moved and revealed the page
                        # below the fold, which the marker logic cannot model.
                        mv "$d/picker_next_pane" "$d/pane"
                    elif [ -f "$d/picker_open" ]; then
                        # Opt-in overshoot: $d/picker_skip N moves N entries
                        # per arrow key, so a picker that jumps over the wanted
                        # entry can be tested without a real client.
                        skip=1
                        if [ -f "$d/picker_skip" ]; then
                            skip=$(cat "$d/picker_skip" 2>/dev/null || printf 1)
                            case "$skip" in ''|*[!0-9]*) skip=1 ;; esac
                        fi
                        awk -v dir="$last" -v skip="$skip" '
                            # An entry is a `│` row with a `•`, or the first row
                            # of a promotional box, which draws `·` and no
                            # bullet (#271).
                            function isentry(i) {
                                if (rows[i] !~ /│/) return 0
                                if (rows[i] ~ /•/) return 1
                                if (rows[i] ~ /·/ && rows[i - 1] ~ /┌/) return 1
                                return 0
                            }
                            { rows[NR] = $0 }
                            {
                                if (isentry(NR)) {
                                    n++
                                    at[n] = NR
                                    if ($0 ~ /│ › /) cur = n
                                }
                            }
                            END {
                                if (n == 0) exit 1
                                if (cur == 0) cur = 1
                                tgt = cur + (dir == "Down" ? skip : -skip)
                                if (tgt < 1) tgt = 1
                                if (tgt > n) tgt = n
                                for (i = 1; i <= n; i++) sub(/│ › /, "│   ", rows[at[i]])
                                sub(/│   /, "│ › ", rows[at[tgt]])
                                for (i = 1; i <= NR; i++) print rows[i]
                            }' "$d/pane" >"$d/pane.tmp" && mv "$d/pane.tmp" "$d/pane"
                    fi
                    ;;
                C-m)
                    if [ -f "$d/picker_open" ] && [ -f "$d/pane_after_model" ]; then
                        sel=$(awk '
                            # The selected row names the model: up to its first
                            # `•`, or up to its first `·` in a promotional box
                            # that draws no bullet (#271).
                            function isentry(i) {
                                if (rows[i] !~ /│/) return 0
                                if (rows[i] ~ /•/) return 1
                                if (rows[i] ~ /·/ && rows[i - 1] ~ /┌/) return 1
                                return 0
                            }
                            { rows[NR] = $0 }
                            {
                                if (isentry(NR)) {
                                    n++
                                    at[n] = NR
                                    if ($0 ~ /│ › /) cur = n
                                }
                            }
                            END {
                                if (cur == 0) exit 1
                                s = rows[at[cur]]
                                sub(/^.*│ › /, "", s)
                                sub(/ *[•·].*$/, "", s)
                                gsub(/^ +| +$/, "", s)
                                print s
                            }' "$d/pane")
                        rm -f "$d/picker_open"
                        # Enter on the picker also writes the client's one
                        # global model key (#134), which is what start has to
                        # put back. A config with no key gets one as the last
                        # member, the shape a restore has to undo.
                        if [ -n "${FREEBUFF_CONFIG_DIR:-}" ] &&
                            [ -d "${FREEBUFF_CONFIG_DIR:-}" ]; then
                            key="m-test-$(printf '%s' "$sel" |
                                tr -c 'A-Za-z0-9' '-' | tr 'A-Z' 'a-z')"
                            f="$FREEBUFF_CONFIG_DIR/settings.json"
                            if grep -q '"freebuffModelKey"' "$f" 2>/dev/null; then
                                sed -E "s|^([[:space:]]*\"freebuffModelKey\"[[:space:]]*:[[:space:]]*)\"[^\"]*\"|\1\"$key\"|" \
                                    "$f" >"$f.fake" && mv "$f.fake" "$f"
                            else
                                printf '{\n  "mode": "DEFAULT",\n  "freebuffModelKey": "%s"\n}\n' \
                                    "$key" >"$f"
                            fi
                        fi
                        sed "s/@MODEL@/$sel/" "$d/pane_after_model" >"$d/pane"
                    elif [ -f "$d/picker_pane" ] &&
                        [ "$(cat "$d/last_text" 2>/dev/null)" = /model ]; then
                        cp "$d/picker_pane" "$d/pane"
                        : >"$d/picker_open"
                    elif [ -f "$d/pane_after_send" ]; then
                        # After Enter the pane shows what the TUI did with the
                        # brief. A fixture file overrides it (a refusal, a
                        # swallowed Enter); by default the send was accepted,
                        # so the pane becomes a turn in flight, which is what
                        # start now requires before started=yes.
                        mv "$d/pane_after_send" "$d/pane"
                    elif [ -f "$d/turn_pane" ]; then
                        # Opt-in: $d/send_hold N holds the accepted send for N
                        # seconds, so a second launch can be started inside the
                        # first one's model-switch window (#134) without the
                        # test racing that window on a loaded machine.
                        if [ -f "$d/send_hold" ]; then
                            sleep "$(cat "$d/send_hold")"
                        fi
                        cp "$d/turn_pane" "$d/pane"
                    fi
                    ;;
            esac
        fi
        ;;
    pipe-pane)
        # pipe-pane [-o] -t SESSION [COMMAND]: the pane recorder (#180). The
        # command is kept so a test can feed it bytes the way tmux would
        # through fake_pipe_write; a call with no COMMAND is the close.
        session=''
        cmd=''
        prev=''
        for arg in "${@:2}"; do
            if [ "$prev" = -t ]; then
                session=$arg
                prev=''
                continue
            fi
            case "$arg" in
                -o|-t) prev=$arg ;;
                *) cmd=$arg ;;
            esac
        done
        if [ -n "$cmd" ]; then
            printf '%s\n' "$cmd" >"$d/pipe_cmd"
            printf 'open %s\n' "$session" >>"$d/pipe"
        else
            rm -f "$d/pipe_cmd"
            printf 'close %s\n' "$session" >>"$d/pipe"
        fi
        ;;
    wait-for)
        # wait-for [-S] CHANNEL: the server-wide wakeup a `wait` blocks on
        # (#31). -S records the channel; without it the call blocks until the
        # channel is there, which is what the real tmux does. The record is a
        # latch rather than a queue: an unconsumed signal makes a later wait
        # poll early, which is harmless, and never makes one poll late.
        if [ "${2:-}" = -S ]; then
            printf '%s\n' "${3:-}" >>"$d/wakeups"
            exit 0
        fi
        chan=${2:-}
        tries=0
        while [ "$tries" -lt 600 ]; do
            grep -qxF -- "$chan" "$d/wakeups" 2>/dev/null && exit 0
            sleep 0.05
            tries=$((tries + 1))
        done
        exit 124
        ;;
    kill-session)
        # A probe session (#396) is not a run: its kill is recorded apart, so
        # the killed ledger still means "a session this tool stopped".
        case "${3:-}" in
            probe-fb-*)
                printf '%s\n' "${3:-}" >>"$d/probe_ended"
                exit 0
                ;;
        esac
        printf '%s\n' "${3:-}" >>"$d/killed"
        if [ -f "$d/session" ]; then
            grep -vxF -- "${3:-}" "$d/session" >"$d/session.tmp" 2>/dev/null || true
            mv "$d/session.tmp" "$d/session"
        fi
        ;;
    new-session)
        # A probe session (#396) is the launch's staleness check, not a launch:
        # the server is asked to start one shell in the worktree and print its
        # own cwd. $d/probe_stale makes it answer the dropped-mount sentence
        # instead, which is what a server that outlived the mount prints.
        prev=''
        probe_name=''
        probe_cwd=''
        probe_width=80
        for arg in "$@"; do
            case "$prev" in
                -s) probe_name=$arg ;;
                -c) probe_cwd=$arg ;;
                -x) probe_width=$arg ;;
            esac
            prev=$arg
        done
        case "$probe_name" in
            probe-fb-*)
                printf '%s\n' "$probe_name" >>"$d/probe_session"
                if [ -f "$d/probe_stale" ]; then
                    printf '%s\n' 'shell-init: error retrieving current directory: getcwd: cannot access parent directories: Transport endpoint is not connected' >"$d/probe_pane"
                else
                    # A real pane wraps its line at its width (#530): this
                    # repository's worktree paths are longer than the 80-column
                    # default, so a probe that does not ask for a wide session
                    # loses the path to the wrap and reads a healthy server as
                    # stale. `fold` is how the fake wraps, so the check that
                    # catches it is the launch the wrap would have refused.
                    printf '%s\n' "$probe_cwd" | fold -w "$probe_width" >"$d/probe_pane"
                fi
                exit 0
                ;;
        esac
        # The command line is the last argument; keep it so a test can prove
        # which flags start actually passed to Freebuff.
        printf '%s\n' "${!#}" >>"$d/launch"
        # Opt-in: run the command once, the way tmux would, so a stub client
        # can die at once and leave the stderr the launch redirected (#349).
        if [ -f "$d/exec_cmd" ]; then
            bash -c "${!#}" >/dev/null 2>&1 || true
        fi
        # Opt-in: only a test that reaches the send path creates the ready
        # file, so a launch in a pane that cannot take input still fails fast
        # (wait_ready would otherwise poll for the whole window).
        if [ -f "$d/ready" ]; then
            prev=''
            for arg in "$@"; do
                if [ "$prev" = -s ]; then printf '%s\n' "$arg" >>"$d/session"; fi
                prev=$arg
            done
        fi
        ;;
    kill-server)
        # The stale-server restart (#396): the fake records it and drops the
        # sessions, so a check proves the launch replaced the server instead of
        # inferring that from the outcome.
        printf 'kill-server\n' >>"$d/killed_server"
        : >"$d/session"
        ;;
    show-options)
        # The pane history-limit `export --scrollback` reads (#37). tmux
        # answers its own default until a test writes $d/history_limit, which
        # is how the warning for a request larger than the pane can be driven.
        case "${2:-}" in
            -gv) cat "$d/history_limit" 2>/dev/null || printf '2000\n' ;;
            *) exit 0 ;;
        esac
        ;;
    list-sessions)
        cat "$d/session" 2>/dev/null || true
        ;;
    *)
        exit 0
        ;;
esac
FAKE
chmod +x "$TMP/bin/tmux"
export FREEBUFF_TMUX="$TMP/bin/tmux"
export FAKE_TMUX_DIR="$FAKE_DIR"

# A fake stty reports raw mode, and a stub freebuff keeps the launch path
# honest on a runner without the real CLI. Areas that send put $TMP/bin on
# PATH. Opt-in: raw_after N reports canonical mode for N checks, so a cold
# launch that has a tty but has not reached raw input yet is simulated as a
# poll count instead of a real wait; the happy path stays raw.
cat >"$TMP/bin/stty" <<'FAKE'
#!/usr/bin/env bash
d=${FAKE_TMUX_DIR:?}
# `stty -F tty size` answers the pane geometry a cast header records (#180),
# as the 180x55 pane tmux was asked for. The raw-mode readings below are the
# mode checks; nothing here needs a real tty.
for arg in "$@"; do
    if [ "$arg" = size ]; then
        printf '55 180\n'
        exit 0
    fi
done
if [ -f "$d/raw_after" ]; then
    left=$(cat "$d/raw_after" 2>/dev/null || printf '0')
    if [ "$left" -gt 0 ]; then
        printf '%s\n' "$((left - 1))" >"$d/raw_after"
        printf '%s\n' 'speed 38400 baud; line = 0; icanon echo'
        exit 0
    fi
    rm -f "$d/raw_after"
fi
printf '%s\n' 'speed 38400 baud; line = 0; -icanon -echo'
FAKE
cat >"$TMP/bin/freebuff" <<'FAKE'
#!/usr/bin/env bash
exit 0
FAKE
chmod +x "$TMP/bin/stty" "$TMP/bin/freebuff"
# Freebuff is named the way FREEBUFF_TMUX names tmux: the preflight of every
# start probes it, so an area must not depend on the real client being
# installed, or on it being absent. An area that wants a broken client points
# FREEBUFF_BIN at its own stub.
export FREEBUFF_BIN="$TMP/bin/freebuff"
# The send-path areas opt in to PATH too; until then the real tools answer, so
# status input mode matches a launch that has not reached a pane.

# ---- fake clock for the session cast (#180) ----
# A cast times its events with `date +%s%N`. A test that wants the same bytes
# twice, or an exact duration, puts this stub first on PATH: `+%s%N` answers
# the stored clock and steps it, `+%s` answers that clock in whole seconds, and
# every other date call is the real date.
REAL_DATE=$(command -v date)
FAKE_CLOCK_BIN="$TMP/clock-bin"
fake_clock() {
    # fake_clock NS [STEP_NS] -> start the stub clock at NS and advance it by
    # STEP_NS on every `+%s%N` read (default 1 second).
    local now=${1:-0} step=${2:-1000000000}
    mkdir -p "$FAKE_CLOCK_BIN"
    printf '%s\n' "$now" >"$FAKE_CLOCK_BIN/now"
    cat >"$FAKE_CLOCK_BIN/date" <<FAKE
#!/usr/bin/env bash
now=\$(cat "$FAKE_CLOCK_BIN/now" 2>/dev/null || printf '%s' "$now")
case "\${1:-}" in
    '+%s%N')
        printf '%s\\n' "\$now"
        printf '%s\\n' "\$((now + $step))" >"$FAKE_CLOCK_BIN/now"
        ;;
    '+%s') printf '%s\\n' "\$((now / 1000000000))" ;;
    *) exec "$REAL_DATE" "\$@" ;;
esac
FAKE
    chmod +x "$FAKE_CLOCK_BIN/date"
}

fake_session() {
    printf '%s\n' "$2" >"$FAKE_DIR/pane"
    printf 'fb-%s\n' "$1" >"$FAKE_DIR/session"
    rm -rf "$FAKE_DIR/pane_frames"
    rm -f "$FAKE_DIR/pane_frame"
    printf '%s\n' "${3:-$(date +%s)}" >"$FAKE_DIR/activity"
    : >"$FAKE_DIR/killed"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/launch"
    : >"$FAKE_DIR/pipe"
    : >"$FAKE_DIR/concord_calls"
    rm -f "$FAKE_DIR/pipe_cmd"
    rm -f "$FAKE_DIR/capture_s"
    rm -f "$FAKE_DIR/exec_cmd"
}

fake_clear() {
    rm -f "$FAKE_DIR/session"
    rm -rf "$FAKE_DIR/pane_frames"
    rm -f "$FAKE_DIR/pane_frame"
    : >"$FAKE_DIR/killed"
    : >"$FAKE_DIR/sent"
    : >"$FAKE_DIR/launch"
    : >"$FAKE_DIR/pipe"
    : >"$FAKE_DIR/concord_calls"
    rm -f "$FAKE_DIR/pipe_cmd"
    rm -f "$FAKE_DIR/capture_s"
    rm -f "$FAKE_DIR/exec_cmd"
}

fake_pipe_write() {
    # fake_pipe_write TEXT -> what tmux would feed the open pane pipe: TEXT is
    # handed to the recorder command's stdin unchanged. Returns 1 when no pipe
    # is open, so a test can tell a closed pipe from an empty cast.
    local cmd
    [ -f "$FAKE_DIR/pipe_cmd" ] || return 1
    cmd=$(cat "$FAKE_DIR/pipe_cmd")
    [ -n "$cmd" ] || return 1
    printf '%s' "$1" | eval "$cmd"
}

fake_add_session() {
    # fake_add_session NAME: add a live fb-* session next to the fixture one
    printf 'fb-%s\n' "$1" >>"$FAKE_DIR/session"
}

launch_brief() {
    # launch_brief NAME ISSUE [extra...]: one start that reaches the send. The
    # caller puts $TMP/bin on PATH and opts in with : >"$FAKE_DIR/ready".
    # An accepted launch leaves the fake pane on a turn in flight, so a next
    # launch would never become ready. Reset only that leftover turn: a pane
    # a caller set on purpose (the concurrent-session overlay) is kept.
    if [ "$(cat "$FAKE_DIR/pane" 2>/dev/null)" = "$TURN_PANE" ]; then
        printf '%s\n' "$IDLE_PANE" >"$FAKE_DIR/pane"
    fi
    "$TOOL" --root "$REPO" start --issue "$2" --name "$1" \
        --branch "test/$1" --title T --url U ${3+"${@:3}"}
}

# Real captures that are too large for a here-doc live under testdata/panes/,
# one file per frame with its provenance in that directory's README.
