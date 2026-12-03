# ---- the dispatch ----
# The --root peel, the help shortcut and the case over $cmd.
# --root is accepted before the subcommand so tests can point at a temp repo.
ROOT="${FREEBUFF_SUPERVISOR_ROOT:-}"
args=("$@")
while [ ${#args[@]} -gt 0 ]; do
    case "${args[0]}" in
        --root)
            [ ${#args[@]} -ge 2 ] || die "--root needs a directory"
            ROOT=${args[1]}
            args=("${args[@]:2}")
            ;;
        *) break ;;
    esac
done
set -- "${args[@]}"

# Help and completion are about the tool, not about a checkout: answer them
# before the root lookup, so `--help` and `completion bash` work from any
# directory (and the suites can run from anywhere, not only from inside the
# repo).
case "${1:-}" in
    -h|--help|help)
        # No name is the index, `all` the whole manual, `env` and `notes` the
        # two closures, and a command its own text (#407).
        shift
        help_entry "$@"
        ;;
    completion)
        shift
        completion "$@"
        exit 0
        ;;
esac

if [ -z "$ROOT" ]; then
    ROOT=$(git rev-parse --show-toplevel 2>/dev/null || true)
fi
[ -n "$ROOT" ] || die "not inside a git repository"
[ -d "$ROOT" ] || die "root does not exist: $ROOT"

cmd=${1:-}
if [ $# -gt 0 ]; then
    shift
fi
# `COMMAND help` is `help COMMAND`, so a user who types the topic after the
# command gets that command's text instead of a whole manual scrolled past.
if [ $# -eq 1 ] && [ "$1" = help ]; then
    case " $HELP_NAMES " in
        *" $cmd "*) usage_for "$cmd"; exit 0 ;;
    esac
fi
case "$cmd" in
    start) start "$@" ;;
    claims) claims "$@" ;;
    # Internal: the pipe-pane writer `start --record=builtin` runs. Not in
    # usage, because nobody calls it by hand.
    record-writer) record_writer "$@" ;;
    resume) resume "$@" ;;
    status) status "$@" ;;
    list|ls) list_agents "$@" ;;
    sessions|ps) sessions "$@" ;;
    hours) hours "$@" ;;
    models) models "$@" ;;
    states) states "$@" ;;
    probe) probe "$@" ;;
    export) export_chat "$@" ;;
    launch-gap) launch_gap "$@" ;;
    replay) replay "$@" ;;
    recordings) recordings "$@" ;;
    gui) gui "$@" ;;
    attach) attach "$@" ;;
    tail) tail_session "$@" ;;
    send) send "$@" ;;
    reuse) reuse "$@" ;;
    wait) wait_for "$@" ;;
    watch) watch "$@" ;;
    autostop) autostop "$@" ;;
    notify) notify "$@" ;;
    monitor) monitor "$@" ;;
    gc) gc "$@" ;;
    stop) stop "$@" ;;
    finish) finish "$@" ;;
    rebase) rebase "$@" ;;
    land) land "$@" ;;
    pool) pool "$@" ;;
    completion) completion "$@" ;;
    -h|--help|help) usage ;;
    '') usage; exit 2 ;;
    *) die "unknown command: $cmd (try --help)" ;;
esac
