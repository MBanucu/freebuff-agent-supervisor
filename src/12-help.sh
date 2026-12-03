# ---- help ----
# The manual is one section per command (#407): `start --help` prints start's
# text alone, bare `--help` prints the index, and `help all` prints the whole
# manual that used to be the only answer. The blocks below are that manual's
# text verbatim, and usage_all() composes them in order, so a command's own
# text and `help all` cannot drift apart.
#
# The two @SOURCE@ tokens are replaced from SOURCE_VALUES, so the help names
# the same values source_arg accepts instead of a second list.
#
# The text pages through ${PAGER:-less -R} only when stdout is a terminal
# (#410): a pipe is never paged, so `--help | head`, a redirect and the suite
# read plain bytes, and --no-pager (or PAGER=cat) turns the pager off.
# `help --search TERM` names the sections that mention TERM, and
# `help --markdown` renders docs/cli.md, which ./build.sh writes from the flag
# spec and --check refuses when it drifts.

# The commands in the order the manual prints them, one entry per command
# group: `gui` is its snapshot and serve forms, `pool` its three verbs.
HELP_ORDER=(start resume status claims list sessions hours models states probe
    export recordings launch-gap replay gui attach tail send reuse watch wait
    autostop notify monitor stop finish rebase land pool gc completion)
# Every command word help_section() answers for, which is also what a typo is
# matched against. Space separated so `case " $HELP_NAMES "` tests a word.
HELP_NAMES='start resume status claims list sessions hours models states probe export recordings launch-gap replay gui attach tail send reuse watch wait autostop notify monitor stop finish rebase land pool gc completion'
# Whether the manual pages; --no-pager clears it. A pipe is never paged, which
# help_page() decides from stdout alone, so the flag only matters on a pty.
HELP_PAGER=on

usage() {
    # What bare `--help` prints: the index, one line per command group (#407,
    # #408). A reader arrives knowing a task, not a command name, so the groups
    # are the tasks and every command sits in exactly one of them: the tests
    # read the dispatch case and fail a missing or repeated name, and a line
    # wider than 79 columns, because this is read on a phone and in a pipe.
    # The flags every command shares are named once here rather than repeated
    # in each section, and the whole text is still `help all`.
    cat <<'HELP' | help_page
Spawn parallel Freebuff agents in isolated git worktrees.

  spawn-freebuff-agent COMMAND [ARGS]

  launch   start resume reuse send pool
           create a worktree and run an agent in it
  observe  status sessions list hours models monitor watch wait tail attach gui
           read a run, its pane, its hours, or the dashboard
  review   finish rebase land stop autostop
           get the work into the base branch, then end the session
  data     export recordings launch-gap replay
           the conversation, the session casts, the launch history and a
           replay of one
  setup    claims gc notify probe states completion
           the account check, the model's vocabulary, cleanup, and the
           shell's tab script

Shared flags:
  --root DIR  accepted before the command: act on that checkout
  --json      on the read commands: the same fields as one object
  --no-gh     where gh is asked: answer from local files instead
  --force     start and resume past a recorded vendor strike
  --help      a command's own text, the same as `help COMMAND`

First steps:
  spawn-freebuff-agent start --issue 42 --name i42
  spawn-freebuff-agent sessions
  spawn-freebuff-agent land i42

More:
  help all             the whole manual
  help COMMAND         one command's text, the same as COMMAND help
  help --search TERM   the sections that mention TERM
  help json            the shapes in docs/machine-readable-output.md
  help env             the environment variables
  help notes           the behaviour notes
  docs/cli.md          every flag and its default, generated from the spec

On a terminal these pages go through ${PAGER:-less -R}; a pipe never pages,
and --no-pager or PAGER=cat turns it off.
HELP
}

usage_for() {
    # usage_for NAME -> one command's manual text, for `COMMAND --help` and
    # `COMMAND help`. A name with no section is a caller's bug, so the index
    # is the fallback rather than an empty screen.
    help_section "${1:-}" || usage
}

usage_all() {
    # The whole manual, composed from the same blocks a single command prints,
    # so `help all` is the old `--help` byte for byte and a section cannot
    # describe a flag in one place and not the other.
    #
    # The composition is one group piped into the pager once (#410): the
    # sections inside it see a pipe, so their own help_page() calls pass the
    # bytes through instead of opening a pager per section.
    {
        help_header
        local name
        # The manual prints `recordings` directly under `export` with no blank
        # line between them; every other section starts after one. Keeping that
        # is what makes `help all` the old --help byte for byte.
        for name in "${HELP_ORDER[@]}"; do
            case "$name" in
                recordings) ;;
                *) printf '\n' ;;
            esac
            help_section "$name"
        done
        printf '\n'
        help_topic env
        printf '\n'
        help_topic notes
    } | help_page
}

help_entry() {
    # help_entry [--no-pager] [--search TERM|--markdown] [NAME [VERB]] -> what
    # `help` and `--help` print: the index with no name, the whole manual for
    # `all`, the two closures for `env` and `notes`, and one command's text for
    # a command or a two-word verb (`pool assign`). `--search TERM` names the
    # sections that mention TERM, and `--markdown` is docs/cli.md (#410).
    # An unknown name exits 2 naming the nearest command, because a typo is
    # the only way to get here.
    local name='' verb=''
    while [ $# -gt 0 ]; do
        case ${1:-} in
            --no-pager) HELP_PAGER=off; shift ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                elif [ -z "$verb" ]; then
                    verb=$1
                fi
                shift
                ;;
        esac
    done
    case "$name" in
        ''|-h|--help) usage; exit 0 ;;
        all)
            [ -z "$verb" ] || help_unknown "$name $verb"
            usage_all
            exit 0
            ;;
        --json)
            [ -z "$verb" ] || help_unknown "$name $verb"
            help_json
            exit 0
            ;;
        --markdown)
            [ -z "$verb" ] || help_unknown "$name $verb"
            help_markdown
            exit 0
            ;;
        --search)
            if [ -z "$verb" ]; then
                printf 'help: --search needs a term (try help --search base)\n' >&2
                exit 2
            fi
            if help_search "$verb"; then
                exit 0
            fi
            exit 1
            ;;
        env|notes|json)
            [ -z "$verb" ] || help_unknown "$name $verb"
            help_topic "$name" | help_render | help_page
            exit 0
            ;;
    esac
    [ -z "$verb" ] || name="$name $verb"
    if help_section "$name"; then
        exit 0
    fi
    help_unknown "$name"
}

help_header() {
    printf 'Spawn parallel Freebuff agents in isolated git worktrees.\n'
}

help_render() {
    # @SOURCE_LIST@ is "pane, log, concord or auto" and @SOURCE@ is
    # "pane|log|concord|auto", both derived in src/10-argv.sh.
    sed -e "s/@SOURCE_LIST@/$SOURCE_LIST/g" -e "s/@SOURCE@/$SOURCE_CHOICES/g"
}

help_page() {
    # help_page -> stdin through ${PAGER:-less -R}, but only when stdout is a
    # terminal (#410): `--help | head`, a redirect and the suite must read
    # plain bytes. --no-pager clears HELP_PAGER and PAGER=cat is a pager that
    # copies, so either turns it off; so does a pager this machine lacks,
    # which is the one case where falling back to `cat` beats an error.
    local pager=${PAGER:-less -R}
    if [ "$HELP_PAGER" = off ] || [ ! -t 1 ]; then
        cat
        return 0
    fi
    case ${pager%% *} in
        '') cat; return 0 ;;
    esac
    if command -v -- "${pager%% *}" >/dev/null 2>&1; then
        $pager
    else
        cat
    fi
}

help_search() {
    # help_search TERM -> every section that mentions TERM, with the lines it
    # matched: the cheap answer to "which command takes --base" (#410). The
    # match is literal and case-insensitive, so a reader need not escape a
    # pattern, and nothing found exits 1 for a caller that asks.
    local term=${1:-} name text hits found=1
    for name in "${HELP_ORDER[@]}"; do
        text=$(usage_for "$name" 2>/dev/null) || continue
        hits=$(printf '%s\n' "$text" | grep -F -i -- "$term" || true)
        [ -n "$hits" ] || continue
        found=0
        printf '%s\n' "$name"
        printf '%s\n' "$hits"
    done
    return "$found"
}

MARKDOWN_CELL=''

markdown_cell() {
    # markdown_cell TEXT -> MARKDOWN_CELL, TEXT with the one character a
    # markdown table cell cannot hold. It fills a variable instead of printing,
    # because a command substitution per cell is a fork per cell and the whole
    # table is one build (#229). A paragraph is joined with spaces already, so
    # there is no newline to fold.
    MARKDOWN_CELL=${1:-}
    MARKDOWN_CELL=${MARKDOWN_CELL//|/\\|}
}

help_markdown_row() {
    # help_markdown_row SECTION ROW PARAGRAPH -> one table row for a spec row:
    # the usage the manual prints, the default and the paragraph.
    local section=${1:-} doc=${3:-}
    flag_row_split "${2:-}"
    local lead=$FLAG_LEAD usage default desc
    flag_usage_set "$section" "$FLAG_SPELL"
    if [ -n "$doc" ]; then
        doc=" $doc"
    fi
    markdown_cell "$FLAG_USAGE"
    usage=$MARKDOWN_CELL
    markdown_cell "$FLAG_DEFAULT"
    default=$MARKDOWN_CELL
    markdown_cell "$lead$doc"
    desc=$MARKDOWN_CELL
    printf '| `%s` | %s | %s |\n' "$usage" "$default" "$desc"
}

help_markdown() {
    # help_markdown -> docs/cli.md: one section per command, the spec's rows as
    # a table (#410). ./build.sh runs this against the artifact it just built
    # and --check fails when the committed file drifts, so the reference is
    # the spec and never a second copy of it. Nothing here reads a path or the
    # clock, so the build is the same bytes on every machine.
    local name section rows text synopsis line row doc
    printf '# spawn-freebuff-agent CLI reference\n\n'
    printf 'Generated from the flag spec in `src/13-flags.sh` by `./build.sh`.\n'
    printf 'Do not edit it by hand: `./build.sh --check` fails when this file\n'
    printf 'drifts from the spec. `help COMMAND` prints the same rows as prose.\n'
    for name in "${HELP_ORDER[@]}"; do
        while IFS= read -r section; do
            text=$(help_section "$section") || continue
            rows=$(flag_spec_rows "$section")
            printf '\n## %s\n\n' "$section"
            # The synopsis is the section's opening lines, up to the first
            # paragraph: the same shape the manual prints under the heading.
            # A continuation line is indented deeper than the six columns a
            # paragraph starts at, so the first paragraph ends the synopsis.
            # The text goes in on a here-string rather than a pipe: awk stops
            # at that line, and under `set -o pipefail` a printf still writing
            # into the closed pipe fails the whole render (#443).
            synopsis=$(awk '/^ {6}[^ ]/ { exit } { print }' <<<"$text")
            if [ -n "$synopsis" ]; then
                printf '```\n%s\n```\n\n' "$synopsis"
            fi
            if [ -z "$rows" ]; then
                printf 'No flags.\n'
                continue
            fi
            printf '| Flag | Default | Description |\n'
            printf '| --- | --- | --- |\n'
            row=''
            doc=''
            while IFS= read -r line; do
                case $line in
                    'flag|'*)
                        [ -z "$row" ] || help_markdown_row "$section" "$row" "$doc"
                        row=$line
                        doc=''
                        ;;
                    ' '*)
                        [ -n "$row" ] || continue
                        doc="${doc:+$doc }${line#  }"
                        ;;
                esac
            done <<<"$rows"
            [ -z "$row" ] || help_markdown_row "$section" "$row" "$doc"
        done <<<"$(help_json_sections "$name")"
    done
}

help_section() {
    # help_section NAME -> one command group's text, with the @SOURCE@ tokens
    # replaced. Returns 1 for a name no block answers. The spec is filled in
    # the caller first, because this runs in a command substitution: a subshell
    # inherits a cache but cannot fill it, and `help all` would rebuild the
    # table once per section (#409).
    local text
    flag_spec_fill
    text=$(help_block "${1:-}") || return 1
    printf '%s\n' "$text" | help_render | help_page
}

help_topic() {
    # help_topic env|notes|json -> the manual's closures. They are not command
    # sections: `help env` is the Environment block, `help notes` the behaviour
    # notes, and `help json` points at the shapes instead of copying them. Only
    # env and notes are part of `help all` (#407), so the manual's bytes do not
    # change as a topic is added (#408).
    case "${1:-}" in
        env) cat <<'HELP'
Environment:
  FREEBUFF_CONFIG_DIR the Freebuff config root (default:
                      ${XDG_CONFIG_HOME:-$HOME/.config}/manicode); export and
                      the turn log read the chat store below it
  FREEBUFF_BIN        freebuff executable (default: freebuff on PATH)
  FREEBUFF_TMUX       tmux executable (default: tmux on PATH, then nix-shell)
  FREEBUFF_STTY       stty executable for the raw-mode check (default: stty on
                      PATH); point it at GNU stty if the PATH one has no -F
  FREEBUFF_START_JITTER  upper bound in seconds for the random delay before a
                         send when --max-sessions allows several, and before
                         a launch that races another client's boot (default:
                         2N; 0 disables both waits)
  FREEBUFF_TTYD       ttyd executable for gui --ttyd (default: ttyd on PATH)
  FREEBUFF_CONCORD    Concord CLI for --claims and the claims command
                      (default: concord on PATH; absent means skip)
  FREEBUFF_WAKE_LOCK  1 acquires the Termux wake lock for every start, like
                      --wake-lock
  FREEBUFF_SUPERVISOR_ROOT  repository root override (tests)
  FREEBUFF_DEBUG      1 prints `sessions: phase=N ms=... cpu=... rows=...` for
                      each phase that ran and a total line, on stderr, so a
                      slow read on a loaded host names its phase and says
                      whether it worked (cpu) or waited (ms); stdout, --json
                      and the table are unchanged
  GH_BIN              gh executable (default: gh on PATH)
HELP
            ;;
        notes) cat <<'HELP'
Notes:
  - The TUI needs a 180x55 pane. Smaller panes stay in canonical mode and
    silently ignore the prompt; this tool waits for -icanon before sending,
    re-checking every --ready-poll seconds for up to --ready-timeout.
  - A worktree that carries .agents/ (or an mcp.json) makes Freebuff print
    `Load and run these? [y/N]` before the TUI mounts. start stops at once,
    types nothing and names the directory: answer `y` once in an interactive
    launch there to record the trust, or rerun start with --trust-agents.
  - A wait that gives up names the timeout it used, prints the last pane
    lines and records the elapsed seconds, those pane lines and the last
    stty -a reading in .supervisor.log, so a slow cold launch is
    distinguishable from a hung TUI. A resting prompt on a tty that stayed
    canonical is ready=timeout reason=canonical-drawn, printed with
    retry=safe: the pane is drawn, so a larger --ready-timeout cannot help.
  - --model drives the client's own /model picker. There is no client flag,
    environment override or per-worktree setting for the model, so start
    types /model, moves the `›` marker with the arrow keys the frame prints,
    and presses Enter only once that marker sits on the chosen name. The
    footer must then name the model, or the launch fails with no brief sent
    and the session stopped. The switch writes freebuffModelKey in the one
    settings.json every launch shares, so start snapshots the key it found,
    switches under a lock in that config dir, and writes the snapshot back
    once the brief is submitted — and on every later failure, so a launch
    that never sent leaves the key as it found it. A config whose key cannot
    be read is not switched at all, and a restore that fails is recorded as
    model_key=restore-failed in .supervisor.log instead of passing silently.
    The choice and its cost class are recorded in .supervisor.log, and status,
    sessions and the GUI card report them.
  - A ready pane can still swallow the Enter. After typing, start waits for
    the input line to clear and for the turn to begin (or the chat title to
    change) and prints sent=yes with the signal that proved it. A send that
    never proves submission prints sent=no with the pane, stops the session
    and exits non-zero; the brief is not retyped.
  - A follow-up is gated the same way. send types the text as one message,
    presses Enter once and prints `send=fb-NAME sent=yes proof=... elapsed=...s`;
    a swallowed Enter is sent=no reason=no-turn with the pane, never retyped
    and never stopped. A pane that is already mid-turn queues the text and
    says queued=yes instead of failing, because that turn is the agent's own.
  - A running agent runs shell commands with its normal approvals. Do not
    attach and type while it is working.
  - Every hours=N/M observation is appended to .supervisor-hours, one line
    per read, so status and sessions can still show the last account usage
    after the session that showed it is gone. A ledger reading is always
    labelled with its age; a number without an age came from this run.
  - The paid hour behind reuse starts at the session's first message, not at
    start. Once the brief is proven submitted, start records the window in
    .worktrees/<name>/.supervisor-hour (started_at, ends_at). status and
    sessions prefer the account API's admittedAt/expiresAt for a live
    session; when the two disagree by more than a minute both are reported
    (hour_disagree=yes in the human view, the local object and disagree in
    JSON) rather than one being corrected. A session the tool did not start,
    or one whose first send was not proven, is unknown; the account balance
    and the process start are never used to guess the boundary.
  - --keep-warm marks the worktree in .supervisor-warm and leaves the
    finished session alive; the hour window is the boundary, not a timer in
    the tool. `start --evict-warm` frees a slot at the --max-sessions limit
    only from warm sessions, expired first and then the one with the least
    remaining time; it never evicts a working session. `gc --keep-warm` is
    the other reaper. Stopping a session (gc, stop, autostop) removes the
    marker, because the slot it held is gone.
  - A brief is hashed into .supervisor-briefs.jsonl (last 20 kept) before it
    is typed; a repeat inside that window is a hard error and sends nothing,
    because Freebuff treats a repeated message as scripted use and counts a
    strike against the account. A brief the vendor refused is marked in the
    same ledger, kept past the window and never sent again.
  - A capacity queue (the `is busy — you're #N in the queue` line) is not a
    turn, so start, send, reuse and watch apply one bounded policy: wait
    --queue-wait seconds without pressing a key, then leave the model for a
    clean zero-hour entry and re-send the held text (watch has none, so the
    switch is the action). The queue's own ETA short-circuits the first
    wait. At most 2 switches per session, counted in
    .supervisor-transitions.jsonl; after that the actor prints
    `queue=exhausted model=<name> position=<N> waited=<Ns> switches=2`,
    types nothing more, and start/send keep the parked message rather than
    losing it. Models seen queueing are remembered for the day in
    .supervisor-models (one file with the observed-cost set), which makes
    `models --free` mark `queue=queued` and a launch without --model prefer
    a clean zero-hour entry.
  - Before a launch creates anything, start asks the account API for the
    remaining hours (the reader behind hours --source account) and refuses an
    empty budget as refused=hours with the reset time, without spending a
    worktree or a session slot. Only a definitive zero refuses, --model skips
    the check because a free model spends no hours, and an absent token, an
    absent curl or a server that does not answer never blocks a launch.
  - A refusal (the concurrent-session or hours overlay, or the vendor's
    anti-automation answer in the turn text) is recorded in
    .worktrees/<name>/.refusal and .supervisor.log. start prints refused=yes,
    or refused=hours with hours=N/M when the panel shows the account's usage,
    plus a hint naming the next step, and exits non-zero; an overlay gets no
    keys at all, and status keeps refused until stop clears it.
  - --wake-lock runs termux-wake-lock once, after the preflight and before
    tmux new-session, and records wake_lock=acquired|unavailable|failed in
    .supervisor.log. It is never fatal: without the binary the run starts
    unprotected and says so. The tool never releases the lock, because it is
    service-scoped: stop on one session would unlock every session and the
    GUI. It dies with the Termux app, keeps the CPU awake while held and costs
    battery; release it yourself with termux-wake-unlock. status and sessions
    report the value recorded at start, not a claim that it is still held.
  - Completion is either the agent's .agent-result file (stock brief) or an
    idle pane after the window; the pane heuristic is tied to the TUI. The
    stock brief's result also records the PR's check verdict
    (checks=pass|fail|pending, plus checks_job when one failed), so a done
    with a red check is a row that needs a look, not a finished run (#320). An
    idle stop that leaves uncommitted work and no result file is `stalled`,
    and resume is what finishes it in place.
  - `finish` merges the base ref it finds (origin/main, else main) and never
    fetches, so run git fetch first when the branch should include newer
    commits. A rebuild that changes the artifact is committed as
    `chore: rebuild the artifact (#N)`, and a merge conflict is left in the
    tree for a reviewer rather than resolved by picking a side.
  - The tool never deletes a worktree or branch. Use git worktree remove and
    git branch -D explicitly when the PR is done.
HELP
            ;;
        json) cat <<'HELP'
JSON:
  Many commands take --json and emit the same fields as their human output
  in one object: status, sessions, hours, models, export (--format json),
  recordings, replay, wait, monitor, finish, rebase, land and gui. It is
  additive, so no table and no key=value line changes.

  `help --json` is this tool's own spec: every section, its flags with the
  completion kind, the label and usage the manual prints, the default and the
  text. It is the same table help, completion and docs/cli.md render, so a GUI
  reads it instead of parsing the manual.

  The shapes, the string escaper and the null rules are in
  docs/machine-readable-output.md. `sessions --json-lines` streams the same
  rows as one object per line instead of one array.
HELP
            ;;
        *) return 1 ;;
    esac
}

help_block() {
    # help_block NAME -> one section's text: its synopsis and prose, then its
    # options from the flag spec (#409), then any prose that follows them.
    # help_section is the renderer, so a section and usage_all() substitute
    # the @SOURCE@ tokens the same way.
    case "${1:-}" in
        'start') cat <<'HELP'
  spawn-freebuff-agent start --issue N [options]
      Create .worktrees/<name> on a new branch, write .task.md, and launch
      Freebuff in tmux session fb-<name> at 180x55.

      The issue may be given positionally: `start 42` and `start issue-42` are
      `start --issue 42`.
HELP
            printf '\n'
            help_flags 'start'
            ;;
        'resume') cat <<'HELP'
  spawn-freebuff-agent resume NAME [--prompt TEXT] [--new-hour]
                                 [--assume-hour] [--max-sessions N]
                                 [--launch-gap N] [--resend]
      Relaunch Freebuff in the worktree that is already there, on the branch
      it is already on: no new worktree, no new branch, no new base, and
      .supervisor.log is kept and appended to. It is the way back into a run
      the vendor let go idle with uncommitted work and no .agent-result;
      `start` cannot do it, because it refuses an existing worktree and
      branch.
      The default prompt is the missing finish, not the issue again: read
      .task.md and the uncommitted diff, finish what is left, run the areas
      the change touches, commit, push, open the PR against main, read the
      PR's checks and write .agent-result. Readiness and submission are proven exactly as start
      does, and a failed resume is named the same way (ready=no reason=...,
      sent=no). The previous .agent-result is archived as
      .agent-result.<generation> and .task.md gets generation=N, so the new
      run cannot be read as the old one. On success it prints
      resumed=yes name=... branch=... worktree=... generation=N
      A live session is refused (use send), and so is a worktree with no
      commit of its own and a clean tree (nothing to resume).
      The hour is guarded like reuse: an expired window needs --new-hour (a
      new admission and a new charge), and an unknown one needs
      --assume-hour.
      A steer that was queued behind a turn and never consumed is still the
      reason it was written (#537): the worktree's .supervisor-queued record
      is named first words and all, and --resend types that text as this
      resume's first message instead of the brief, then clears the record.
HELP
            printf '\n'
            help_flags 'resume'
            ;;
        'status') cat <<'HELP'
  spawn-freebuff-agent status NAME [--lines N] [--no-gh] [--json] [--explain]
                              [--source @SOURCE@] [--window N]
      Show the session, input mode, result state, pane tail, branch, last
      commit and PR. model=<name> hours=<free|Nx|paid|daily> is the model
      the run was launched with, absent when it chose none. hours=N/M is
      this run's reading of the account usage;
      when the pane carries none, the last ledger line is shown with its age
      and the source it came from (hours=N/M age=47m source=footer), and no
      history at all is hours=-.
      hour=active|expired|unknown is the paid hour the session bought at its
      first message, and reuse=yes|no|unknown is that window as a verdict for
      /new: yes while it is open (remaining=1234s), no with reason=expired
      after the boundary, unknown with reason=no-record when neither the
      account API nor the start record has one.
HELP
            printf '\n'
            help_flags 'status'
            printf '\n'
            cat <<'HELP'
      The result file can also carry the PR's check verdict, written after
      `gh pr checks NAME`: checks=pass, checks=fail with
      checks_job=<the failing job>, checks=pending while a job is still
      queued or running, or checks=none when GitHub created no run for the
      head at all. status prints them, and --json adds `checks` and
      `checks_job`; a result with no checks= line prints neither and behaves
      exactly as it did before.
      A PR that already merged ends the run (#398): state reads done the way
      `sessions` reads it, and pr_state=merged names the evidence beside the
      PR line. A closed, unmerged PR prints pr_state=closed and changes
      nothing else. A PR whose merge state GitHub answers CONFLICTING or
      DIRTY prints pr_mergeable=conflicting beside the PR line and carries
      `pr_mergeable` in --json: no pull_request run is created for it, so
      waiting on its checks waits forever. An UNKNOWN merge state prints
      nothing, and --no-gh leaves the field null. The newest PR is read with
      `--state all`, so a merged one
      no longer reads as `pr=none`; --no-gh still answers pr_state=merged from
      the local ancestry, a branch tip already in origin/<base> that moved
      past the point its worktree was created at.
HELP
            ;;
        'claims') cat <<'HELP'
  spawn-freebuff-agent claims [--base REF] [--task ID] [FILES...]
      Check changed files (or FILES) for an overlap with the active claims in
      a Concord workspace. This is the CI or pre-push path: the files default
      to the diff against --base plus the index, worktree and untracked
      files. Prints claims=ok files=N, or claims=overlap with
      claimant=<task> (agent) and exits 1. Without the concord binary it
      prints claims=skipped reason=no-concord and exits 0, so the hook stays
      optional; a concord that cannot check is claims=skipped
      reason=check-error and also exits 0.
HELP
            printf '\n'
            help_flags 'claims'
            ;;
        'list') cat <<'HELP'
  spawn-freebuff-agent list
      List worktrees with session state, running flag and idle time.
HELP
            printf '\n'
            help_flags 'list'
            ;;
        'sessions') cat <<'HELP'
  spawn-freebuff-agent sessions [--no-gh] [--json | --json-lines]
                                [--phases 1,2,3,4] [--source S]
      One table over every fb-* session and every worktree: live state, idle
      time, attached autostop watcher, whether a worktree exists,       the result state, what that result claims (CHECK: `ok`, `no-commit`,
      `commit-not-on-branch`, `commit-is-base`, `no-own-commits` or
      `commit-already-merged` for a `done`, `conflict` for an open PR whose
      merge state GitHub answers CONFLICTING or DIRTY, `-` otherwise),
      the branch, the branch's newest PR (open, merged or closed), the model
      the run was launched with
      (`Name (free)`, `Name (2x)` or -), the wake lock recorded at start, the
      warm hold (`yes until=<hour.ends_at>` or `no`) and the last account
      hours reading (N/M for a live read, N/M age=47m source=footer for the
      .supervisor-hours ledger, - when there is neither).
      A worktree the watcher stopped on its idle window, with no result file
      and uncommitted work, reads `stalled` rather than `done` or `stopped`:
      the run did not finish, it went quiet, and `resume` is the way back in.
      Sessions with no worktree are listed here instead of only being
      reapable by gc --all. --json emits the same rows as an array of
      objects, with the model as its own object ({name, hours}) and `warm` as
      a boolean. --source selects the live STATE column the same way status
      does (@SOURCE_LIST@). A `done` row is checked against its own branch
      (#310): the commit the result names must exist, be an ancestor of the
      branch tip and not be the branch point it left its base, and the verdict
      is the CHECK column, `result_check` in --json and a phase-3 patch in
      --json-lines, with `result_check_reason` when it is not `ok`. `state`
      stays the result file's word. A PR that already merged ends the run
      (#398): the row stops reading `working`, its RESULT column says `done`
      when the agent wrote no .agent-result, and CHECK names `merged`; a
      closed, unmerged PR is named `closed` and the row is left alone. The
      state comes back with the `gh pr list` the row already paid for, and
      --no-gh falls back to the local answer: a branch tip already in
      origin/<base> that has moved past the point its worktree was created
      at, so a branch merely behind main is not called merged. A PR GitHub
      cannot build a merge commit for never gets a pull_request run, so its
      checks never start; the merge state rides in the same `gh pr list`,
      CHECK names `conflict`, and --json carries `pr_mergeable`. An UNKNOWN
      merge state is GitHub still computing and prints nothing, and --no-gh
      leaves `pr_mergeable` null instead of guessing. --json also
      carries each row's `hour`
      object, the paid-hour window with its state and source; the table keeps
      its width and does not gain an HOUR column. The last line counts `finished=`
      beside `warm=`: a warm session is still finished, but only the second
      count says its slot was deliberately kept.
      --json-lines streams the same read as one JSON object per line instead:
      a `row` per session with the fields a file read answers (name, source,
      worktree, result, checks, checks_job, slot, task, generation, ledger
      hours), then a `patch`
      per slow field as it is read with its `phase` (2, 3 or 4), then a `done`
      summary with the row count and the seconds. Each line is flushed as it
      is written, so a reader paints the rows before the slow reads finish,
      and one row is read at a time: its files, git, gh and pane are patched
      before the next row starts, with git before gh. The table-wide git and
      gh reads are asked at the first row that needs them, so no phase read
      stands in front of the first patch (#443).
      --phases selects the phases: `1` is files only and calls no git, gh or
      tmux, `2` is the tmux inventory and the local fields, `3` is git and gh
      plus the one git status for `stalled` (asked once for a row whose stop
      line has not moved since the last listing, which is what
      `.supervisor-stalled` keeps), and `4` is the per-row pane read
      that answers a live row's state, idle time, hours and ledger view; all
      four by default. A phase can be selected alone (`--phases 1` for a
      first paint, `--phases 2,3` for the fill-in), and `--phases` needs
      --json-lines. A list that does not name 4 leaves a live row's `state`,
      `idle_seconds`, `finished` and pane `hours` to phase 4, since one
      capture per live row is the expensive read; `--phases 4` alone reads
      the panes and changes nothing.
      --live keeps only the live set and --limit caps the rows after the
      live-first sort. --count prints the one number instead of a table:
      `active=N`, the same table-wide count every row's `active` carries, so
      a filter that matches nothing still answers the count (#570).
      A result whose check verdict is not pass is named beside the table
      (`checks=fail name=<name> job=<job>`, `checks=pending` with `job=-`, or
      `checks=none` when GitHub created no run), counts as not finished and
      is left out of `finished=`; --json adds `checks` and `checks_job` per
      row. A result with no checks= line is unchanged.
HELP
            printf '\n'
            help_flags 'sessions'
            ;;
        'hours') cat <<'HELP'
  spawn-freebuff-agent hours [NAME] [--source pane|account] [--json]
      Read the remaining Freebuff hour budget. The default source is a live
      pane: the welcome panel's `N/M hours remaining` first, then the fraction
      in the footer next to the model (`DeepSeek V4.1 Flash 10/17 • high`).
      NAME defaults to any live fb-* session, and the value is an observation
      with an age (the seconds since the pane last changed), never an estimate.
HELP
            printf '\n'
            help_flags 'hours'
            printf '\n'
            cat <<'HELP'
      Prints hours=unknown and exits 2 when no live pane can be read.
HELP
            ;;
        'models') cat <<'HELP'
  spawn-freebuff-agent models [NAME] [--free] [--json] [--source pane|account]
      List the models the client offers, read from a live session's /model
      picker: one `model=<name> hours=<free|2x|paid|daily>` line each, where
      `free` means the entry carries no hour multiplier, so a session on it
      spends none of the daily budget. The client has no catalog command, so
      the picker is the catalog: it is opened with /model, walked to the end
      of the list (the frame draws one page and the arrow keys scroll it) and
      closed with Escape, leaving the session as it was. Nothing is
      submitted, so listing spends no hours. NAME defaults to any live fb-*
      session. Prints model=none and exits 1 when there is no live session,
      and refuses to type into a working or refused one.
HELP
            printf '\n'
            help_flags 'models'
            ;;
        'states') cat <<'HELP'
  spawn-freebuff-agent states [--json]
      Print the state model's own vocabulary: one
      `state=<word> class=<css> source=<column> terminal=<yes|no>` line per
      row of the table in `src/15-model.sh`, or the same rows as one JSON
      object with a `count`. It is the reader every renderer outside that
      table gets (#496): the GUI builds its badge text, its colours and its
      terminal set from this call at startup, so adding a state is one row
      and nothing else, and an unrecognised word renders as the table's
      `unknown` row. The `--json` object is also the enum `session_state`
      and `sessions --json` report.
HELP
            printf '\n'
            help_flags 'states'
            ;;
        'probe') cat <<'HELP'
  spawn-freebuff-agent probe [--json] [--file-issues]
                                [--max-issues N] [--dry-run]
      Compare what the vendor's account actually answers with what the model
      says it will (#484, phase 2 of #481). Read-only: it makes the one
      authenticated GET `models --source account` makes, sends no brief, takes
      no session slot and spends no hours, so a schedule can run it against a
      real account. Two probes -- a configured token reads a catalog, and a
      catalog carries a daily pool for at least one model -- each print
      `probe=<name> expected=<word> observed=<word> match=yes|no`. The words
      are the model's own account states, so a drift names what the account
      answered instead of inventing a word. Prints `probe=ok probes=N drift=0`
      and exits 0, `probe=drift` with `drift=N` and exits 2, or
      `probe=skipped reason=no-token|nocurl` and exits 0: a fork without the
      secret must not go red. `--json` emits the same fields as one object,
      with the model's table sizes, so a report is tied to the table it
      compared against.

      `--file-issues` turns each drift into the artifact a maintainer works
      from: one issue per fingerprint -- the probe, the modelled word and the
      observed word, hashed -- with the account's answer verbatim, the model
      row it contradicts and a link to docs/vendor-model.md. It reuses `monitor
      --file-issues`'s ledger and marker machine, so a divergence that stays
      is one issue and a changed answer is a new one; `--max-issues N` (default
      1) caps a run and `--dry-run` prints the exact title and body without
      calling gh.
HELP
            printf '\n'
            help_flags 'probe'
            ;;
        'export') cat <<'HELP'
  spawn-freebuff-agent export [NAME] [--doctor] [--chat TIMESTAMP]
                                [--latest] [--all] [--format md|json|txt]
                                [--out FILE] [--raw] [--tool-output-lines N]
                                [--from-record [--strip]]
                                [--scrollback [--lines N] [--strip]]
      Read a session's conversation from the client's local chat store, which
      is <config>/projects/<name>/chats/<timestamp>/chat-messages.json. No
      TUI, no network and no gh. NAME is the worktree/session name, and the
      default chat is the newest by chat-meta.json's messagesMtimeMs,
      falling back to the ISO8601 directory name.
      md (default) renders user and assistant turns with their timestamps,
      tool calls as fenced JSON, and tool output truncated to
      --tool-output-lines; an unknown block or message variant is kept as
      fenced JSON. json emits the normalised message array (with --all, one
      {chat, messages} object per chat); txt is the same without markdown.
HELP
            printf '\n'
            help_flags 'export'
            printf '\n'
            cat <<'HELP'
      Without --out the document is stdout and the summary is stderr, so
      `export NAME --format json | ...` stays valid JSON. Prints
      path=... messages=... bytes=... chat=...; with --all one line per chat
      and a final chats=N line. Exit 3 when the session has no chat (or has
      no recording with --from-record, or is not running with --scrollback),
      4 when
      NAME is not one of this repository's worktrees, 5 when the store or
      its layout is missing (the message names the expected path), and 6 as
      state=partial when chat-messages.json cannot be parsed after a brief
      retry — no half-written document is emitted. --doctor exits 0 when the
      store matches, 5 when the store or chat layout is missing and 7 when
      the layout changed; the expectation is printed either way.
HELP
            ;;
        'recordings') cat <<'HELP'
  spawn-freebuff-agent recordings [NAME] [--json] [--stale] [--older-than N]
                    [--prune [--older-than N|--max-bytes N]]
      List the session casts under .worktrees/, newest first, as the index
      row name=... branch=... issue=... start=... duration=... bytes=...
      events=N result=..., then casts=<n> total_bytes=<n>: the disk the
      casts alone occupy, so a phone filling up is visible. start is the
      cast header's UTC timestamp; duration and bytes are the values status
      reads from the #180 sidecar, and events counts the cast's event lines.
      NAME limits the list to one worktree. --json emits the same rows plus
      cast, record, age_seconds, live and a short excerpt per cast; the
      excerpt is always redacted. --stale keeps only casts started more than
      --older-than days ago (default 14).
HELP
            printf '\n'
            help_flags 'recordings'
            ;;
        'launch-gap') cat <<'HELP'
  spawn-freebuff-agent launch-gap [--json]
      Read the launch history the machine already records (#577): one row
      per proven launch, oldest first, as
      launch at=<UTC> interval=<seconds> name=<name> model=<model>
      refusal=<sentence>, where interval is the seconds since the previous
      proven launch and `-` names a value the records do not have. The rows
      come from the root's .supervisor-launch, each worktree's
      .supervisor.log and the .refusal a run ended with; nothing is typed,
      no launch is spent, and no brief text is included.
      The last line is launches=<n> gap=<configured spacing>s, and a machine
      with no record prints only launches=0. --json emits
      {count, gap, launches: [{at, interval, name, model, refusal}]}.
      This is evidence, not a verdict: whether the vendor spaces launches is
      still open (#533), and the local gap remains a precaution.
HELP
            printf '\n'
            help_flags 'launch-gap'
            ;;
        'replay') cat <<'HELP'
  spawn-freebuff-agent replay NAME [--at EVENT] [--speed N] [--text]
                                 [--from T] [--to T] [--json] [--unredacted]
      Play NAME's session cast, in event order. --at seeks to the last
      .supervisor.log line carrying EVENT before the cast's end, prints
      `at=<seconds> event=<line>` and plays from there; `sent=yes`,
      `refused=hours` and `released=yes` are the useful ones. The seek
      aligns log timestamps with the cast header's `timestamp` and prints
      `skew=<seconds>s` when the two disagree by more than a minute. An
      event the recording does not contain exits 3 with
      `replay: no <event> in this recording`. --from T / --to T clip the
      range in seconds, and --speed N sets playback speed (default 1).
      The cast is a complete terminal recording, so the read is redacted by
      default with the same list the issue-filing path uses: $HOME as ~,
      worktree paths as <worktree>, emails as <email>, bearer tokens,
      authToken values, sk- keys and long hex or base64 runs as <token>, and
      accessTier/email fields blanked. It prints `replay=redacted name=...
      file=...` and the stripped transcript; --text asks for that transcript
      explicitly. Without asciinema on PATH, --unredacted falls back to the
      raw transcript with a note.
HELP
            printf '\n'
            help_flags 'replay'
            ;;
        gui) help_block 'gui snapshot'
            printf '\n'
            help_block 'gui serve'
            ;;
        'attach') cat <<'HELP'
  spawn-freebuff-agent attach NAME [-r|--read-only] [--detach-on-done]
                              [--timeout N] [--print]
      Attach to the tmux session (detach with Ctrl-b d). A session the tool
      reads as working is named on stderr first, because typing into a
      working agent corrupts its turn; the warning never enters the pane.
HELP
            printf '\n'
            help_flags 'attach'
            ;;
        'tail') cat <<'HELP'
  spawn-freebuff-agent tail NAME [--lines N] [--follow] [--interval N]
                              [--timeout N] [--until done]
      Print the pane without a terminal, so a script, a log file or a CI job
      can read a running agent. Without --follow it prints the last --lines
      lines and exits. --follow prints those once and then only the lines that
      changed; an unchanged pane prints nothing, and a one-line scroll prints
      one line rather than the whole pane. Output is plain pane text on
      stdout, so no TTY and no tmux client are needed. Exit 0 on a terminal
      state, 2 on timeout and 5 when the session is missing.
HELP
            printf '\n'
            help_flags 'tail'
            ;;
        send) help_block 'send text'
            printf '\n'
            help_block 'send model'
            printf '\n'
            help_block 'send resume'
            ;;
        'reuse') cat <<'HELP'
  spawn-freebuff-agent reuse NAME [--issue N] [--prompt TEXT]
                                 [--allow-issue-change] [--new-hour]
                                 [--assume-hour] [--submit-timeout N]
                                 [--poll N] [--queue-wait N]
                                 [--max-sessions N] [--launch-gap N]
                                 [--no-gh] [--json]
      Send `/new <brief>` into a live session so the next task uses the paid
      hour the session already bought, without a new worktree, branch or
      admission. It refuses a working or unknown pane (that is send's job),
      the concurrent-session, hours or released-session overlay, and a
      different issue without --allow-issue-change. The previous .agent-result
      is archived as .agent-result.<generation>, .task.md gets generation=N,
      and the brief names the generation so a second reuse is not a duplicate.
      The hour is guarded: an expired window needs --new-hour (a new admission
      and a new charge), and an unknown one needs --assume-hour, so a reuse
      never spends an hour silently. It prints
      `reuse=fb-NAME generation=N issue=N hour=active|expired|unknown
      sent=yes|no reason=...`; a swallowed Enter is sent=no, never retyped,
      and the pane is left for inspection. --json emits name, generation,
      issue, hour, sent, reason and previous_result.
HELP
            printf '\n'
            help_flags 'reuse'
            ;;
        'watch') cat <<'HELP'
  spawn-freebuff-agent watch NAME [--idle-seconds N] [--poll N] [--timeout N]
                              [--queue-wait N]
                              [--retry-released [--max-retries N]]
      Report working/released/idle/done/blocked/failed/refused/unknown/missing
      transitions. Exits 0 when the agent is done or the pane has been idle
      past the window, 1 when watching stopped, 2 when the session is gone,
      3 when the agent reported blocked, 4 when it reported failed and 5 when
      the result says done but its checks=fail, because a done CI disagrees
      with is a look, not a finish. A checks=pending result is never pass, so
      the watch keeps polling rather than calling the run over. A stop
      is not a failure: the last line names the state the pane was in and a
      `verdict=timeout` (--timeout expired) or `verdict=exhausted` (the
      released-retry budget was spent), so a retry that worked is never
      reported as a timeout. A poll already running finishes before an
      expired --timeout is honoured, so a short budget never reports a state
      no scan saw; the same line carries `polls=` and the last evidence
      block's `rule=` and `window_lines=`. Never stops anything. A capacity queue gets one bounded attempt per run: wait
      --queue-wait seconds, change the model, or print queue=exhausted; the
      ledger's 2-switch budget is shared with send and start, so a watcher
      cannot loop on a queue.
HELP
            printf '\n'
            help_flags 'watch'
            printf '\n'
            cat <<'HELP'
      Its state follow is superseded by `wait`, which reports every named
      session at once and never calls a resting pane finished. watch keeps
      its idle window and its exit codes for existing callers, and stays the
      command for --retry-released.
HELP
            ;;
        'wait') cat <<'HELP'
  spawn-freebuff-agent wait NAME [NAME...] [--timeout N] [--interval N]
                                [--any] [--all] [--json] [--quiet] [--verbose]
      Block until the named sessions are over: their .agent-result says done,
      blocked or failed, or the session is missing. A resting prompt with no
      result file is an agent between turns, so idle is never a finish. Needs
      no tty, no tmux client and no dependency; with no tmux server at all
      every name is missing at once. Observation only: it creates, sends to
      and stops nothing, and writes no evidence.
      On exit it prints one line per session,
      `name=... state=... elapsed=...s result=...`, where result is what
      .agent-result says (done, blocked or failed, `-` when there is none); nothing is printed per poll
      unless --verbose, so a wait in a log is the answer, not a heartbeat.
      Exit: 0 every session done, 3 any blocked, 4 any failed, 5 any missing,
      2 timeout, 1 usage or argument error. With --all the most severe
      outcome wins (failed, then blocked, then missing); with --any the code
      is the state that ended the wait.
HELP
            printf '\n'
            help_flags 'wait'
            ;;
        'autostop') cat <<'HELP'
  spawn-freebuff-agent autostop NAME [--idle-seconds N] [--poll N] [--timeout N]
                                      [--keep-warm]
      Watch, then stop fb-<name> and record the run evidence. This is what
      start --auto-stop runs detached. A done, blocked or failed result stops
      the session, and so does a done with checks=fail (exit 5): the run is
      over, the checks need a look. The exit status is watch's (0, 3, 4 or 5).
      --keep-warm leaves a finished session alive until its paid hour ends,
      then stops it. Without it the session is stopped as soon as the run is
      over. The hold starts even for a session launched without the flag.
HELP
            printf '\n'
            help_flags 'autostop'
            ;;
        'notify') cat <<'HELP'
  spawn-freebuff-agent notify NAME [--source @SOURCE@]
      Report the next turn end, from the worktree's .concord/events.jsonl (a
      `handoff` line, turn_outcome=review_ready|complete|closed) or the
      client's per-chat log.jsonl (a start/end pair, turn_state=finished|failed
      with turn_outcome=lastMessage|error): a turn end is an earlier signal
      than .agent-result, not a replacement for it. Each call reads from a
      cursor in the worktree and advances it, so a turn fires once; the first
      call arms at the end of the file and reports nothing, so history is not
      replayed. auto prefers the event log, then the client log, naming the
      Concord reason it fell back (concord=<reason>); a missing, truncated or
      rotated event log is such a reason. A recorded refusal fires neither:
      --source concord says reason=refused there. The last line, source=log or
      source=concord, says which path answered. Missing chat directory or
      log.jsonl prints reason=no-turn-log and exits 2. It never sends, stops
      or waits.
HELP
            printf '\n'
            help_flags 'notify'
            ;;
        'monitor') cat <<'HELP'
  spawn-freebuff-agent monitor [--interval N] [--once] [--stuck-after N]
                               [--json] [--ledger PATH] [--ledger-max-bytes N]
                               [--fail-on unknown] [--file-issues]
                               [--max-issues N] [--dry-run] [--ignore-fp FP]
      Follow every live fb-* session and record what changes, not what is
      steady. Each session is classified once per scan with the same state
      function status uses, and every transition appends one line to
      .state-monitor.jsonl in the repository root:
      {ts,name,state,prev,rule,fingerprint,stuck_seconds}, mode 0600. A
      fingerprint is the window hash behind the verdict, or the state and
      rule when a file gave it, so two scans can say whether the same pane
      produced the same state. Prints one line per transition
      (`ts=… name=… state=… prev=… rule=…`) and nothing while a session holds
      its state; a read-only monitor, it never sends, stops or waits.
HELP
            printf '\n'
            help_flags 'monitor'
            printf '\n'
            cat <<'HELP'
      Flapping is more than three transitions within ten minutes, reported
      once when the fourth arrives: a bound, not a count of polls.
HELP
            ;;
        'stop') cat <<'HELP'
  spawn-freebuff-agent stop NAME [--graceful [--wait N]]
  spawn-freebuff-agent stop --pr-merged
      Kill the tmux session; the worktree and branch are left in place.
      --graceful sends Escape, waits up to N seconds (default: 20) for the turn
      to end, then stops, recording the pane state. It refuses to kill a
      session that is still working when the wait expires.
      --pr-merged stops every live session whose PR has merged and leaves a
      session with an open or closed-unmerged PR alone, so a finished run
      cannot keep spending the rest of its paid hour. The PR's state is read
      from gh; a branch with no PR at all is merged when its tip already sits
      in origin/<base> and has moved past its worktree's creation point. It
      prints one `stop name=... reason=pr-merged` or
      `skip name=... reason=pr-...` line per live session and a
      `stopped=N kept=N` total, and takes no NAME.
HELP
            printf '\n'
            help_flags 'stop'
            ;;
        'finish') cat <<'HELP'
  spawn-freebuff-agent finish NAME [--issue N] [--area A] [--no-merge]
                                  [--no-build] [--dry-run] [--json]
      Finish a worktree whose agent turn ended, without a vendor session and
      without spending a paid hour: commit whatever is staged or dirty (the
      subject comes from the brief's issue and title, with ` (#issue)`, and
      the body only says why the commit exists), merge the base ref, rebuild
      the artifact with `./build.sh` and `./build.sh --check`, run the area
      the branch touched, then push the branch and open the PR. It refuses a
      live session (use send or stop first), a clean worktree with no commits
      of its own (`finish: nothing to finish`), an open PR for the branch
      (`pr=N url=...`, or `reason=queued` when that PR is in the merge queue),
      a missing gh or remote, and an issue it cannot name.
      A merge conflict stops with `finish=no reason=conflict files=...` and
      leaves the conflict in place: it never picks a side with -X ours or
      -X theirs. A failing area opens no PR and prints its FAIL lines. The
      count and the area are attached to the PR body, and a successful run
      writes .agent-result with state=done, so status reads the PR. Prints
      `finish=pr url=... checks=N pr=N` (or `finish=no reason=...`).
HELP
            printf '\n'
            help_flags 'finish'
            ;;
        'rebase') cat <<'HELP'
  spawn-freebuff-agent rebase NAME [--base REF] [--no-build] [--push] [--json]
      Replay a worktree's branch onto its base, without a vendor session: the
      base is `origin/REF` when it resolves (else REF), defaulting to the one
      the brief names, else main. The generated artifact is dropped when it
      is the only dirty path, because a rebuild is not work and `git rebase`
      refuses over it; what is left dirty is named with
      `reason=dirty files=...`. A replay that conflicts stops with
      `rebase=no reason=conflict files=...` and is left in place: resolve the
      files, git add them, and run it again to continue. After a clean replay
      it runs `./build.sh` and `./build.sh --check`, commits a changed
      artifact as `chore: rebuild the artifact (#N)`, and prints
      `rebase=ok name=... branch=... base=... commit=... build=ok`.
            --push then lands the head the replay rewrote: the replay
      changed the branch the PR names, so the PR reports the head it no
      longer has until `git push --force-with-lease origin BRANCH` runs.
      The verdict says `push=ok`, or `rebase=no reason=push` with git's own
      line, leaving only that push to run again with --push. Without the
      flag nothing is pushed, because a force-push is not something to do by
      surprise: the `rebase=ok` line is followed by one hint naming that
      command. `--json` carries the same fact as `pushed`.
            A branch whose PR is in the merge queue is refused as
      `rebase=no reason=queued`: the queue tests the head its entry names, so a
      replay there is the same break by another name, and --push is refused
      before it begins because that force-push is what breaks the entry.
      `gh` cannot dequeue, so the hint names the PR page.
HELP
            printf '\n'
            help_flags 'rebase'
            ;;
        'land') cat <<'HELP'
  spawn-freebuff-agent land NAME [--pr N] [--wait SECONDS] [--base REF]
                          [--force] [--retries N] [--dry-run] [--json]
      Land a green PR without the seven hand steps: stop NAME when its session
      is still live and its run is over, wait for the PR's checks, ready it
      when it is a draft, squash-merge it with the `type: sentence (#issue)
      (#PR)` subject, fast-forward the root checkout and run ./build.sh there,
      then close the issue with `gh issue close` (a squash subject does not
      close anything). The PR is found from the worktree's branch, so a wrong
      number cannot merge someone else's work; --pr N names one instead, and
      it is refused as `reason=pr-branch` unless its head is that branch.
            A head that is BEHIND or conflicting is replayed onto the base and
      force-pushed first: a moving base is what those two states mean, and a
      replay is what fixes them. One GitHub already finds up to date is merged
      as it stands, because a force-push there starts a fresh CI round (4-6
      minutes) for work that just passed -- the cost a wave of parallel PRs
      pays. `replays=N` counts the replays and `waited=Ns` the checks, so the
      verdict says what the run cost.
            --dry-run reads the PR, its checks and the merge queue and prints
      the plan with no write: nothing is stopped, readied, replayed, pushed,
      merged or closed. `land=dry-run ... replay=yes|no merge=yes|no` names
      the two decisions, and `checks`, `pending` and `checks_failed` are the
      buckets the run would poll.
            A PR that is BEHIND once its checks pass lost a race with another
      merge, not the rebase: the tree is fine and only the base moved. land
      fetches the base, replays onto it, force-pushes and waits for the new
      head's checks again, up to --retries times (default 2), so one parallel
      wave lands without a hand re-run. Every replay prints `rebase=retry n=N`
      on stderr, so a green run that did not merge its first head is visible.
      The last attempt's refusal is `reason=behind`, naming the race and
      `land NAME` again.
            A base covered by a merge queue (ADR 0003) is landed by the queue,
      not by a replay: land readies a draft, adds the PR with `gh pr merge` and
      waits for the entry to merge (`--wait`). The replay, the force-push and
      the `behind` retry are gone there, because the queue is what resolves
      "behind"; an entry the queue puts back is `reason=queue`, and a `--wait`
      budget that ends while it waits is `reason=queue-timeout`. A PR already
      in the queue is refused as `reason=queued` before anything is pushed:
      `gh` cannot dequeue, so the hint names the PR page.
            A live session is stopped only when `.agent-result` says done,
      blocked or failed. One whose result is absent or still working is an
      agent mid-task, and stopping it would kill the run and merge the branch
      as it stands, so it is refused as `reason=working` and nothing is
      rebased or merged; the hint names waiting and --force.
            Prints `land=merged pr=338 commit=3f95c94 issue=334 build=ok
      replays=1 waited=42s`, or `land=no` with a reason (`no-pr`, `pr-view`,
      `pr-branch`, `draft`, `behind`, `not-green`, `checks-failed`,
      `checks-pending`, `conflict`, `working`, `push`, `fetch`, `merge`,
      `queued`, `queue`, `queue-timeout`) and `pr=N`. A replay that conflicts
      is `reason=conflict`: the worktree is left mid-rebase with the files
      named, so a human decides. A PR whose merge state is CONFLICTING or DIRTY
      is refused as `reason=conflict` before the checks loop: GitHub creates no
      pull_request run for it, so waiting would never end. A failure after
      the merge is `land=partial` with the step that
      is left (`root`, `build` or `close`), because a merge cannot be undone.
HELP
            printf '\n'
            help_flags 'land'
            ;;
        pool) help_block 'pool add'
            printf '\n'
            help_block 'pool assign'
            printf '\n'
            help_block 'pool status'
            ;;
        'gc') cat <<'HELP'
  spawn-freebuff-agent gc [--idle-hours N] [--prune-worktrees] [--dry-run]
                          [--keep-warm]
      Stop finished sessions, sessions idle past N hours (default: 12),
      sessions stuck on the concurrent-session overlay, and fb-* sessions
      whose worktree no longer exists. Busy and approval panes are skipped.
      --keep-warm skips a finished session marked warm while its paid hour is
      still open (it prints `skip ... reason=warm`), and stops one whose hour
      has expired. Without it a warm session is stopped like any other
      finished one.
      --prune-worktrees also prints the git worktree remove / git branch -d
      command for each stopped session except a refused one; it never runs
      the command. Worktrees and branches are never removed. --all is still
      accepted, but a worktree-less session is stopped by plain gc now.
HELP
            printf '\n'
            help_flags 'gc'
            ;;
        'completion') cat <<'HELP'
  spawn-freebuff-agent completion bash|zsh|fish [--command PATH]
      Print a self-contained completion script for one shell, all three from
      the same table: the command words, each command's flags with the kind of
      value they take, the NAME a command takes and the values a kind offers.
      Tab at the command position lists the commands and the global --root;
      after a command it lists that command's flags, never another command's,
      and add|assign|status after pool. A value-taking flag offers its own
      values (the source, format, record, seal, until, fail-on and phases
      lists); any other value, and a flag already used, falls back to file
      completion or no list. A `--` ends the flags. It needs no repository and
      no Freebuff install, and it answers before the git lookup like --help.
      bash and zsh match the word as typed, so each script registers
      spawn-freebuff-agent, ./spawn-freebuff-agent and the absolute path this
      file was run from. Source it once:
        source <(./spawn-freebuff-agent completion bash)   # ~/.bashrc
        source <(./spawn-freebuff-agent completion zsh)    # ~/.zshrc, after compinit
      fish matches a command by its name, so one registration covers a path
      invocation; write the script to its completions directory:
        ./spawn-freebuff-agent completion fish > \
            ~/.config/fish/completions/spawn-freebuff-agent.fish
HELP
            printf '\n'
            help_flags 'completion'
            ;;
        'gui snapshot') cat <<'HELP'
  spawn-freebuff-agent gui --snapshot FILE [--watch N] [--no-gh] [--source S]
                              [--progressive]
      Write one self-contained HTML page from `sessions --json`: one card
      per session with done-versus-working visible at a glance and the model
      it was launched with, with its cost class, beside the hours reading.
      No server, no script, no external assets, so it opens from file://
      offline.
HELP
            printf '\n'
            help_flags 'gui snapshot'
            ;;
        'gui serve') cat <<'HELP'
  spawn-freebuff-agent gui --serve [--port N] [--host H] [--token T] [--read-only]
                              [--allow-host NAME] [--ttyd [--interactive]]
                              [--refresh N] [--session-refresh N]
                              [--events-gh N] [--source S] [--send-max N]
      Serve the dashboard and JSON API from python3's standard library:
      GET /api/sessions is `sessions --json` verbatim and
      GET /api/session/<name>/pane is `status --json`.
      GET / is the progressive page: the cards painted from the file-only
      `sessions --json-lines --phases 1` read, with the slow fields streamed
      in by /live.js. GET /live is its old name. Those two are the only
      routes with a script (`script-src 'self'`); /full and every snapshot
      keep no script and no script-src.
      /live.js follows GET /api/events, a text/event-stream of the rows and
      fields that changed since the page was painted: one connection per
      open page, fed by one shared stat tick over each worktree's
      .agent-result, .supervisor-record, paid-hour record and gitdir HEAD, so
      a stop, a finished agent or a merged PR appears with no reload and the
      tick runs no git, gh or sessions. A read happens only when a signal
      moved, or when --events-gh N (default 60; 0 keeps the first reading)
      brings the PR column's gh read round; it is bounded like any inventory
      read and a heartbeat comment notices a dead connection. A row whose
      worktree is gone is removed and a new one is added in order, and
      /live.js reconnects with a doubling delay, saying so in one note.
      GET /api/live stays the same patches as one ndjson read, which is what
      an older server fills from. --refresh N is then the no-script
      fallback.
      GET /full is the frozen page: the --snapshot page over one full
      sessions read, with the action forms, the ?gc=<key> report and
      --refresh. / and /full link to each other in the header.
      GET /session/<name> is a read-only live view: one tmux capture-pane
      (55 lines by default, ?lines=N capped), escaped as text, with the
      worktree, branch and state in its header and the card's Stop / Stop
      (graceful) / Send forms. It never runs sessions, so it opens even
      while the dashboard is slow. POST
      /api/session/<name>/stop[?graceful=1], /api/session/<name>/send (JSON
      {"text": ...}) and /api/gc[?dry=1] run the matching CLI command and
      answer 202 with its key=value output. The served page carries Stop and
      gc forms that post to those routes; a form submission is
      cookie-authenticated, so it must carry the page nonce, passes an Origin
      check, and a successful stop answers 303 See Other to / (gc to the
      report). A live card also carries a collapsed Send form: the server
      requires its confirmation checkbox, refuses text longer than
      --send-max, answers 409 when the session is not live and 429 for a
      second send to the same session within 5 s, and logs the length only.
      Binds 127.0.0.1:7788 by default; a non-loopback host is refused unless
      --token is given. Without --token one is generated and printed once.
      Every POST needs the token even on loopback; --read-only answers them
      403. The page shows when its data was captured in UTC and how old it
      was at render, plus a Refresh link that reloads it through the cookie.
      --refresh N reloads /full, the frozen page, every N seconds with a
      meta refresh (0, the default, is off; N below 5 is refused, because
      every reload shells out to sessions). / patches itself and never
      reloads, so the server prints refresh_page=/full when the flag is set.
      Read-only still emits the tag: no form is there to lose text to a
      reload.
      --session-refresh N reloads GET /session/<name> every N seconds with
      a meta refresh (default 2; 0 is off; N below 1 is refused). One view
      render is one pane capture, so this is not the dashboard's 5 s floor. Only loopback Host names (and
      --host) are served; a foreign Host is 421, so a rebinding name gets
      nothing. --allow-host adds a name a proxy keeps, repeatable. No TLS:
      put a reverse proxy in front for LAN or Tailscale access.
HELP
            printf '\n'
            help_flags 'gui serve'
            ;;
        'send text') cat <<'HELP'
  spawn-freebuff-agent send NAME TEXT
  spawn-freebuff-agent send NAME -- TEXT
  spawn-freebuff-agent send NAME --file PATH|--stdin
                                 [--submit-timeout N] [--poll N]
                                 [--launch-gap N] [--json]
      Send a follow-up message to a running agent. `send NAME -- TEXT` passes
      text that starts with a dash; --file and --stdin carry a long or
      multi-line instruction, typed literally and submitted with one Enter.
      The Enter is not proof: send prints
      `send=fb-NAME sent=yes|no proof=... elapsed=...s`, with reason=no-turn
      when the composer never cleared or no turn began (nothing is retyped and
      the pane is left for inspection). A pane already mid-turn queues the
      text: that is sent=yes proof=queued queued=yes delivered=no, not a
      failure. proof=queued is the transport's acceptance and not the agent's,
      so the steer is recorded in the worktree's .supervisor-queued: status
      prints queued=pending, sessions names it beside the table, and a session
      that ends with it still queued is logged as queued=lost with its first
      words, which resume --resend types again. A pane that later draws the
      text as a submitted turn clears the record as queued=delivered. A queued
      text then gets the bounded policy: it waits --queue-wait seconds, leaves
      the model for a clean zero-hour one, and re-sends the text, or prints
      queue=exhausted after 2 switches and sends nothing more. A pane on the
      concurrent-session, hours or released-session overlay is refused
      instead of typed into; a released pane is refused       with reason=released
      and the hint that names --retry-released. `send --new ...` is an
      alias for reuse. --json emits name, sent, proof, queued, delivered,
      reason and chars.
HELP
            printf '\n'
            help_flags 'send text'
            ;;
        'send model') cat <<'HELP'
  spawn-freebuff-agent send NAME --model TARGET TEXT
                                 [--submit-timeout N] [--poll N]
                                 [--queue-wait N]
      Leave a turn parked in the vendor's capacity queue (#267) instead of
      queueing TEXT behind it: Escape to abandon the parked turn, /model, the
      same verified picker walk `start --model` uses, then TEXT. Nothing is
      reconstructed from scrollback, TEXT is the caller's. A target that is
      the model already in the footer, a draft Escape did not clear (typing
      would append to it), a picker that never opens, a name it cannot resolve
      or a `Paid plan` entry stops the transition with one line,
      `queue=left session=... from=... to=... steps=... switched=... sent=...`,
      and sends no further keys. The re-send keeps the plain send's proof: the
      line ends proof=turn-began, or the bounded policy continues when the
      new model queues too (--queue-wait, at most 2 switches per session,
      then queue=exhausted and exit 2). Exit 1 means the transition stopped
      and the pane is left for inspection.
HELP
            printf '\n'
            help_flags 'send model'
            ;;
        'send resume') cat <<'HELP'
  spawn-freebuff-agent send NAME --resume TEXT [--new-hour] [--assume-hour]
                                               [--max-sessions N]
      Follow up a finished run: relaunch the session in its existing worktree
      and branch and type TEXT as the first message, with the same readiness
      and submission proofs a launch has. The generation is bumped and the
      previous .agent-result archived, as reuse does. It prints
      send=fb-NAME resumed=yes generation=N sent=yes proof=turn-began
      A live session is not resumed (use a plain send); it prints
      resumed=no and stops. The hour is guarded as resume: an expired window
      needs --new-hour and an unknown one needs --assume-hour.
HELP
            printf '\n'
            help_flags 'send resume'
            ;;
        'pool add') cat <<'HELP'
  spawn-freebuff-agent pool add [--slots N] [--base REF] [--issue N]
                                [--name SLOT] [--dry-run] [--json]
      Create N long-lived slot worktrees at .worktrees/slot-1..N, detached at
      --base, ready to hand a task to. A slot is the one live session whose
      checkout swaps between tasks, so its cwd never changes. With --issue,
      the first slot is assigned immediately. Slots are cheap: no session is
      launched until a slot is assigned. Prints `slot=<name> worktree=<path>
      created=yes|no` per slot and `slots=N`.
HELP
            printf '\n'
            help_flags 'pool add'
            ;;
        'pool assign') cat <<'HELP'
  spawn-freebuff-agent pool assign SLOT --issue N [--branch B] [--base REF]
                                         [--name TASK] [--seal=MODE]
                                         [--prompt TEXT] [--submit-timeout N]
                                         [--poll N] [--max-sessions N]
                                         [--launch-gap N]
                                         [--no-gh] [--dry-run] [--json]
      Give SLOT the next task without moving its live TUI: finish-gate the
      pane (a working slot or an overlay is refused, no key is typed), seal
      the old task (clean, or --seal), snapshot its evidence, check the new
      branch out in the same directory, add the old branch as a review
      worktree at .worktrees/<old-task> with the old .task.md/.agent-result,
      write the new brief, and send `/new <brief>` to the still-live pane.
      If the slot is stopped, the TUI is relaunched in the same directory
      first, and the first brief is sent without a /new prefix. Nothing is
      deleted: the slot is reused and the review worktree is the old task's
      worktree, exactly as a normal run would have left it.
HELP
            printf '\n'
            help_flags 'pool assign'
            printf '\n'
            cat <<'HELP'
      A same-issue re-assign of the branch the slot already has bumps the
      generation in place instead of making a second review worktree.
HELP
            ;;
        'pool status') cat <<'HELP'
  spawn-freebuff-agent pool status [--json]
      List every slot with the task it currently holds, its branch,
      generation, live state, whether the TUI is running, its warm hold and
      the paid-hour state. A stopped slot is still listed: its worktree is
      kept for the next assign.
HELP
            printf '\n'
            help_flags 'pool status'
            ;;
        *) return 1 ;;
    esac
}

help_nearest() {
    # help_nearest NAME -> the command a typo probably meant, or nothing. A
    # shared prefix either way (`stopp`/`stop`) is the typo worth a guess;
    # anything else is left unnamed rather than suggested to a wrong command.
    local want=${1,,} name
    # `json` is a help topic, not a command, so it is a suggestion here
    # without becoming one the dispatch or `COMMAND help` answers (#408).
    for name in $HELP_NAMES json; do
        case "$want" in
            "$name"*) printf '%s\n' "$name"; return 0 ;;
        esac
        case "$name" in
            "$want"*) printf '%s\n' "$name"; return 0 ;;
        esac
    done
    return 1
}

help_unknown() {
    # help_unknown NAME -> the exit-2 line for a topic with no section. It goes
    # to stderr, so a caller capturing help still gets nothing on stdout.
    local name=${1:-} guess=''
    # A name with no shared prefix has nothing to suggest; the failed lookup
    # must not end the script under set -e.
    guess=$(help_nearest "$name") || guess=''
    if [ -n "$guess" ]; then
        printf 'help: no help for "%s" (did you mean %s?)\n' "$name" "$guess" >&2
    else
        printf 'help: no help for "%s" (try %s help all)\n' "$name" \
            "$(basename "$0")" >&2
    fi
    exit 2
}
