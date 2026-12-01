# ---- the GUI ----
# The static snapshot and the served page, both over `sessions --json`.
json_line_field() {
    # json_line_field LINE KEY -> the bare value of KEY in one line of
    # `sessions --json-lines`, empty when the key is absent. A row line is flat
    # except its trailing hours object, and the keys a phase-1 row carries
    # into the card (name, worktree, result) are words: the name is validated,
    # worktree is yes|missing and result is a `.agent-result` state, so a scan
    # to the comma or the closing quote is exact. The value comes back
    # unquoted for the caller's json_str.
    local line=$1 key=$2 rest
    rest=${line#*\"$key\": }
    [ "$rest" != "$line" ] || return 0
    case "$rest" in
        \"*) rest=${rest#\"}; printf '%s' "${rest%%\"*}" ;;
        *) rest=${rest%%,*}; printf '%s' "${rest%\}}" ;;
    esac
}

json_rows_to_records() {
    # json_rows_to_records -> the `sessions --json` record shape from a
    # `--json-lines` stream, so a progressive page and a full page share one
    # card path (#241). Only the phase-1 fields the card writes are kept; a
    # patch or the done summary carries no row and is skipped, so a
    # `--phases 1` stream and a complete one both render.
    local line field value
    while IFS= read -r line; do
        case "$line" in
            '{"type": "row"'*) ;;
            *) continue ;;
        esac
        printf '  {\n'
        for field in name worktree result; do
            value=$(json_line_field "$line" "$field")
            case "$value" in
                ''|null) ;;
                *) printf '    "%s": %s,\n' "$field" "$(json_str "$value")" ;;
            esac
        done
        printf '  }\n'
    done
}

field_attr() {
    # field_attr NAME FIELD -> the data-field attribute a progressive card
    # leaves for the patcher (#241): `NAME:FIELD`, escaped like every value so
    # the attribute cannot end early.
    printf 'data-field="%s"' "$(html_escape "$1:$2")"
}

snapshot_html() {
    # snapshot_html FILE JSON META [LINK_PREFIX] [NOTE] [FORM_NONCE] [FLASH]
    #               [SEND_MAX] [REFRESH_LINK] [GENERATED] [GENERATED_EPOCH]
    #               [SESSION_PREFIX] [PROGRESSIVE]
    # -> one self-contained page. `sessions --json` is the input: fixed keys,
    # one per line, so the reader below is a field scan rather than a general
    # JSON parser. META is empty for a page that does not reload itself and a
    # whole number of seconds for the meta refresh. LINK_PREFIX is `/tty/`
    # when the served page should carry a terminal link per session; NOTE is
    # one line under the header. FORM_NONCE adds the action forms and is empty
    # for a static snapshot, which stays read-only; FLASH is the output of an
    # action that redirected here (the gc report) and is shown above the cards.
    # SEND_MAX is the send form's textarea hint, matching the server's
    # --send-max. REFRESH_LINK adds the Refresh link that reloads `/`; the
    # server passes it, because a file:// snapshot has no server to reload.
    # GENERATED and GENERATED_EPOCH are the UTC label and the epoch at which
    # this page's data was captured, taken before `sessions` runs, so the
    # header's age is that capture lag and not an always-zero delta between two
    # render reads (#55).
    # SESSION_PREFIX is `/session/` on the served page, where each tile's
    # heading links to that session's live view (#248); a static snapshot has
    # no such route, so it keeps the plain heading and its bytes.
    # PROGRESSIVE writes every phase-2/3 value as an empty cell carrying
    # `data-field="NAME:FIELD"` on an `<article data-name="NAME">`, so a
    # patch can fill it without a reload (#241). Its JSON is the
    # `sessions --json-lines --phases 1` stream, which is folded into the
    # record shape below; without it the page and its bytes are unchanged.
    # The CSS is inlined from gui/page.css, shared with gui/server.py's action
    # pages, so the page stays a single file with no external asset.
    local file="$1" json="$2" meta=${3:-} link_prefix=${4:-} note_text=${5:-}
    local form_nonce=${6:-} flash_text=${7:-} send_max=${8:-2000}
    local refresh_link=${9:-} generated=${10:-} generated_epoch=${11:-}
    local session_prefix=${12:-} progressive=${13:-0}
    local line key value name state idle watcher worktree result branch pr
    local pr_mergeable result_check='' model_name model_hours phrase in_model=0
    local tests="" commit="" wt total=0 live=0 trees=0 cards='' card heading
    local cls pr_html refresh='' css_file age=0 rendered
    css_file=$(stylesheet_file)
    [ -f "$css_file" ] ||
        die "gui: missing $css_file (the shared stylesheet next to the tool)"
    # One clock read for both values when the caller did not take them before
    # `sessions` ran: the label and the age then stay consistent even across a
    # second boundary, and a fixed clock in a test fixes both.
    if [ -z "$generated" ] || [ -z "$generated_epoch" ]; then
        read -r generated_epoch generated <<<"$(date -u '+%s %Y-%m-%d %H:%M:%S UTC')"
    fi
    rendered=$(date +%s)
    if is_num "$generated_epoch" && is_num "$rendered"; then
        age=$((rendered - generated_epoch))
        [ "$age" -ge 0 ] || age=0
    fi
    if is_num "$meta" && [ "$meta" -gt 0 ]; then
        refresh="<meta http-equiv=\"refresh\" content=\"$meta\">"
    fi
    if [ "$progressive" = 1 ]; then
        json=$(json_rows_to_records <<<"$json")
    fi

    while IFS= read -r line; do
        case "$line" in
            '  {'*)
                name='' state='' idle='' watcher='' worktree='' result=''
                result_check='' branch='' pr='' pr_mergeable=''
                model_name='' model_hours='' phrase='' in_model=0
                continue
                ;;
            '  }'*)
                total=$((total + 1))
                [ "$worktree" = yes ] && trees=$((trees + 1))
                [ -n "$idle" ] && live=$((live + 1))
                tests=''
                commit=''
                if [ "$worktree" = yes ] && valid_name "$name"; then
                    wt="$ROOT/.worktrees/$name"
                    if [ -f "$wt/$RESULT_FILE" ]; then
                        tests=$(result_key "$wt/$RESULT_FILE" tests)
                        commit=$(result_key "$wt/$RESULT_FILE" commit)
                    fi
                    if [ -z "$commit" ]; then
                        commit=$(git -C "$wt" log -1 --format='%h %s' \
                            2>/dev/null || true)
                    fi
                fi
                # A progressive card colours from the phase-1 result and
                # leaves the badge empty: the state patch moves both (#241).
                if [ "$progressive" = 1 ]; then
                    cls=$(state_class "${result:-}")
                else
                    cls=$(state_class "$state")
                fi
                # A done the result check could not verify is not the green a
                # reviewer trusts without reading the diff (#310): same word,
                # different colour. A check that did not run (`-`, no value)
                # changes nothing.
                if [ -n "$result_check" ] && [ "$result_check" != ok ]; then
                    cls=unverified
                fi
                card="<article class=\"card state-$cls\""
                if [ "$progressive" = 1 ]; then
                    card+=" data-name=\"$(html_escape "$name")\""
                fi
                card+=">"$'\n'
                # A tile is a door on the served page (#248). A row with no
                # worktree has no session to open, so it stays a plain
                # heading whatever the page is.
                if [ -n "$session_prefix" ] && [ "$worktree" = yes ] &&
                    valid_name "$name"; then
                    heading="<a href=\"$(html_escape "$session_prefix$name")\">$(html_escape "$name")</a>"
                else
                    heading=$(html_escape "$name")
                fi
                card+="<header><h2>$heading</h2>"
                if [ "$worktree" != yes ]; then
                    card+="<span class=\"tag\">no worktree</span>"
                fi
                card+="<span class=\"badge\""
                if [ "$progressive" = 1 ]; then
                    card+=" $(field_attr "$name" state)"
                fi
                card+=">"
                if [ "$progressive" = 1 ]; then
                    card+="</span></header>"$'\n'
                else
                    card+="$(html_escape "${state:-unknown}")</span></header>"$'\n'
                fi
                card+="<dl>"$'\n'
                if [ "$progressive" = 1 ]; then
                    # The slow rows exist before their values do, so a patch
                    # fills a cell instead of inserting a row (#241).
                    card+="<dt>idle</dt><dd $(field_attr "$name" idle)></dd>"$'\n'
                    card+="<dt>state</dt><dd $(field_attr "$name" phrase)></dd>"$'\n'
                    card+="<dt>watcher</dt><dd $(field_attr "$name" watcher)></dd>"$'\n'
                else
                    if [ -n "$idle" ]; then
                        card+="<dt>idle</dt><dd>${idle}s</dd>"$'\n'
                    fi
                    # The ledger's short phrase, not a second pane read (#261):
                    # `released, 3 retries, since 17:31`. A session the ledger
                    # has never seen gets no row at all, so its card is
                    # unchanged.
                    if [ -n "$phrase" ]; then
                        card+="<dt>state</dt><dd>$(html_escape "$phrase")</dd>"$'\n'
                    fi
                    card+="<dt>watcher</dt><dd>$(html_escape "${watcher:--}")</dd>"$'\n'
                fi
                card+="<dt>worktree</dt><dd>$(html_escape "$worktree")</dd>"$'\n'
                card+="<dt>result</dt><dd>$(html_escape "${result:--}")"
                if [ -n "$result_check" ] && [ "$result_check" != ok ]; then
                    card+=" <span class=\"tag\">$(html_escape "$result_check")</span>"
                fi
                card+="</dd>"$'\n'
                if [ "$progressive" = 1 ]; then
                    card+="<dt>branch</dt><dd><code $(field_attr "$name" branch)></code></dd>"$'\n'
                else
                    card+="<dt>branch</dt><dd><code>$(html_escape "${branch:--}")</code></dd>"$'\n'
                fi
                # The model and its cost class are one row, so `free` and
                # `2x` are visible at a glance next to the hours reading (#136).
                # The phase-2 patch carries both, so the skeleton has one
                # cell each (#241).
                if [ "$progressive" = 1 ]; then
                    card+="<dt>model</dt><dd><span $(field_attr "$name" model)></span>"
                    card+=" <span class=\"tag\" $(field_attr "$name" model_hours)></span></dd>"$'\n'
                elif [ -n "$model_name" ]; then
                    card+="<dt>model</dt><dd>$(html_escape "$model_name")"
                    card+=" <span class=\"tag\">"
                    card+="$(html_escape "$model_hours")</span></dd>"$'\n'
                fi
                # A terminal link exists only for a served page with ttyd
                # behind it, and only for a name the tool accepts.
                if [ -n "$link_prefix" ] && [ "$worktree" = yes ] &&
                    valid_name "$name"; then
                    card+="<dt>terminal</dt><dd><a href=\"$(html_escape "$link_prefix$name")\">open in ttyd</a></dd>"$'\n'
                fi
                # The PR and its merge state are phase 3: two empty cells
                # until gh answers, so the patch for each lands beside the
                # other (#428). The merge state is a tag, because `conflicting`
                # is the one word the row has to say and it is not a URL.
                if [ "$progressive" = 1 ]; then
                    card+="<dt>pr</dt><dd><span $(field_attr "$name" pr)></span>"
                    card+=" <span class=\"tag\" $(field_attr "$name" pr_mergeable)></span></dd>"$'\n'
                else
                    if [ -n "$pr" ]; then
                        case "$pr" in
                            http://*|https://*)
                                pr_html="<a href=\"$(html_escape "$pr")\">"
                                pr_html+=$(html_escape "$pr")
                                pr_html+='</a>'
                                ;;
                            *) pr_html=$(html_escape "$pr") ;;
                        esac
                    else
                        pr_html='-'
                    fi
                    # GitHub cannot build a conflicting PR's merge commit, so
                    # the row says so instead of looking like CI still to come
                    # (#406, #428). An empty answer prints nothing, as it
                    # prints nothing in `status`.
                    card+="<dt>pr</dt><dd>$pr_html"
                    if [ -n "$pr_mergeable" ]; then
                        card+=" <span class=\"tag\">$(html_escape "$pr_mergeable")</span>"
                    fi
                    card+="</dd>"$'\n'
                fi
                if [ -n "$commit" ]; then
                    card+="<dt>commit</dt><dd><code>$(html_escape "$commit")</code></dd>"$'\n'
                fi
                if [ -n "$tests" ]; then
                    card+="<dt>tests</dt><dd>$(html_escape "$tests")</dd>"$'\n'
                fi
                card+='</dl>'$'\n'
                # Actions only for a running session the action could end.
                # `done` and `blocked` are result states: the session is
                # already over, so a Stop button would be a lie.
                if [ -n "$form_nonce" ] && [ "$worktree" = yes ] &&
                    valid_name "$name" && [ -n "$idle" ]; then
                    case "${state:-}" in
                        done|stopped|failed|blocked) ;;
                        *)
                            card+='<div class="actions">'
                            card+=$(action_form "$form_nonce" \
                                "/api/session/$name/stop" 'Stop')
                            card+=$(action_form "$form_nonce" \
                                "/api/session/$name/stop?graceful=1" \
                                'Stop (graceful)')
                            # `send` types into the agent, so it gets the
                            # collapsed form and the confirmation box (#54).
                            card+=$(send_form "$form_nonce" "$name" \
                                "$send_max")
                            card+='</div>'$'\n'
                            ;;
                    esac
                fi
                card+='</article>'$'\n'
                cards+=$card
                continue
                ;;
            '    "model": {'*)
                in_model=1
                continue
                ;;
            # The model object is the only nested one the card reads; its
            # closing brace ends the read so the account hours object below it
            # is not mistaken for the model's own hours.
            '    }'*)
                in_model=0
                continue
                ;;
            '      "name": '*)
                [ "$in_model" = 1 ] || continue
                value=${line#*: }
                value=${value%,}
                model_name=$(json_scalar "$value")
                continue
                ;;
            '      "hours": '*)
                [ "$in_model" = 1 ] || continue
                value=${line#*: }
                value=${value%,}
                model_hours=$(json_scalar "$value")
                continue
                ;;
            '    "'*) ;;
            *) continue ;;
        esac
        key=${line#    \"}
        key=${key%%\"*}
        value=${line#*: }
        value=${value%,}
        value=$(json_scalar "$value")
        case "$key" in
            name) name=$value ;;
            state) state=$value ;;
            phrase) phrase=$value ;;
            idle_seconds) idle=$value ;;
            watcher) watcher=$value ;;
            worktree) worktree=$value ;;
            result) result=$value ;;
            result_check) result_check=$value ;;
            branch) branch=$value ;;
            pr) pr=$value ;;
            pr_mergeable) pr_mergeable=$value ;;
        esac
    done <<<"$json"

    {
        printf '<!DOCTYPE html>\n'
        printf '<html lang="en">\n<head>\n'
        printf '<meta charset="utf-8">\n'
        printf '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        # connect-src 'self' is here for Chrome DevTools, which fetches
        # /.well-known/appspecific/com.chrome.devtools.json from the page's
        # origin; without it the probe is blocked and the console shows two
        # violations per load. Same origin only, and there is no script to
        # use the allowance anyway.
        printf '<meta http-equiv="Content-Security-Policy" content="default-src %s; style-src %s; img-src data:; connect-src %s">\n' \
            "'none'" "'unsafe-inline'" "'self'"
        printf '<meta name="referrer" content="no-referrer">\n'
        [ -z "$refresh" ] || printf '%s\n' "$refresh"
        printf '<title>freebuff agents</title>\n'
        printf '<style>\n'
        cat "$css_file"
        printf '</style>\n</head>\n<body>\n'
        printf '<header class="page">\n<h1>freebuff agents</h1>\n'
        # The stamp is UTC and the age is the capture lag at render: a
        # snapshot label, not a clock, because the page has no script to tick
        # it. "at render" says so instead of implying a live count.
        printf '<p class="meta">repo %s · generated %s · %s s ago at render · sessions %s · running %s · worktrees %s · orphans %s' \
            "$(html_escape "$ROOT")" "$(html_escape "$generated")" "$age" \
            "$total" "$live" "$trees" "$((total - trees))"
        if [ -n "$refresh_link" ]; then
            # The cookie path is /, so this reload carries the token without
            # putting it back in the URL.
            printf ' · <a href="/">Refresh</a>'
        fi
        printf '</p>\n'
        # A meta refresh eats a half-written message, so a page with forms says
        # so before it reloads. A read-only page has no forms to eat.
        if [ -n "$refresh" ] && [ -n "$form_nonce" ]; then
            printf '<p class="note">This page reloads every %s s; a reload discards unsaved form text.</p>\n' \
                "$meta"
        fi
        if [ -n "$note_text" ]; then
            printf '<p class="note">%s</p>\n' "$(html_escape "$note_text")"
        fi
        # The safe action comes first: a dry run reports, it does not stop
        # anything, and its report is useful without a terminal. Nothing to
        # reap means no form.
        if [ -n "$form_nonce" ] && [ "$live" -gt 0 ]; then
            printf '<div class="actions">%s</div>\n' \
                "$(action_form "$form_nonce" '/api/gc?dry=1' 'gc --dry-run')"
        fi
        printf '</header>\n'
        if [ -n "$flash_text" ]; then
            printf '<section class="flash">\n<h2>gc --dry-run</h2>\n<pre>%s</pre>\n</section>\n' \
                "$(html_escape "$flash_text")"
        fi
        printf '<main class="grid">\n'
        if [ "$total" = 0 ]; then
            printf '<p class="empty">no sessions</p>\n'
        else
            printf '%s' "$cards"
        fi
        printf '</main>\n'
        if [ -n "$form_nonce" ]; then
            printf '<footer>Actions are plain server-rendered forms; no script. Stop asks for confirmation before it acts; Send needs its box ticked.</footer>\n'
        else
            printf '<footer>Read-only view from spawn-freebuff-agent sessions --json. No script.</footer>\n'
        fi
        printf '</body>\n</html>\n'
    } >"$file.tmp.$$"
    mv "$file.tmp.$$" "$file"
}

gui() {
    # Two modes over the same inventory:
    #   --snapshot FILE [--watch N] [--no-gh]      write one page
    #   --serve [--port N] [--host H] [--token T]  serve that page and the API
    # The server itself is gui/server.py; python3 stays optional so the rest
    # of the CLI works on a host that does not have it.
    local snapshot='' watch='' no_gh=0 serve=0 first=1 json args py dir
    local links='' note_text='' ttyd=0 interactive=0 source=pane
    local form_nonce='' flash_file='' flash_text='' send_max=2000
    local meta_refresh='' refresh_link='' page_refresh captured_epoch captured
    local session_prefix='' progressive=0
    local passthrough=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --snapshot) snapshot=${2:-}; shift 2 ;;
            --watch) watch=${2:-}; shift 2 ;;
            --no-gh) no_gh=1; shift ;;
            --serve) serve=1; shift ;;
            --ttyd) ttyd=1; passthrough+=(--ttyd); shift ;;
            --interactive) interactive=1; passthrough+=(--interactive); shift ;;
            --source) source=${2:-}; passthrough+=(--source "${2:-}"); shift 2 ;;
            --terminal-links) links=/tty/; shift ;;
            # The served page links each tile's heading to its live view; a
            # snapshot does not pass this, so its bytes are unchanged (#248).
            --session-links) session_prefix=/session/; shift ;;
            # The phased page's skeleton: empty data-field cells the patcher
            # fills, from the phase-1 stream (#241).
            --progressive) progressive=1; shift ;;
            --terminal-note) note_text=${2:-}; shift 2 ;;
            --form-nonce) form_nonce=${2:-}; shift 2 ;;
            --flash-file) flash_file=${2:-}; shift 2 ;;
            --send-max) send_max=${2:-}; passthrough+=(--send-max "${2:-}"); shift 2 ;;
            # Server plumbing, not user flags: the served page always carries
            # the Refresh link, and `--refresh` on the server arrives here as
            # --meta-refresh so the renderer knows the interval.
            --meta-refresh) meta_refresh=${2:-}; shift 2 ;;
            --refresh-link) refresh_link=1; shift ;;
            --port|--host|--token|--allow-host|--refresh|--session-refresh)
                [ $# -ge 2 ] || die "gui: $1 needs a value"
                passthrough+=("$1" "$2"); shift 2 ;;
            --read-only) passthrough+=(--read-only); shift ;;
            -h|--help) usage_for gui; exit 0 ;;
            *) die "gui: unsupported argument: $1" ;;
        esac
    done
    source_arg gui "$source"
    if ! is_num "$send_max" || [ "$send_max" -lt 1 ]; then
        die "gui: --send-max must be a positive number of characters"
    fi
    if [ -n "$meta_refresh" ]; then
        is_num "$meta_refresh" || die "gui: --meta-refresh must be a number"
        [ "$meta_refresh" -ge 5 ] ||
            die "gui: --meta-refresh must be at least 5 seconds"
    fi

    if [ "$serve" = 0 ] && { [ "$ttyd" = 1 ] || [ "$interactive" = 1 ]; }; then
        die "gui: --ttyd and --interactive belong to --serve"
    fi
    if [ "$progressive" = 1 ] && [ "$serve" = 1 ]; then
        die "gui: --progressive belongs to --snapshot"
    fi

    if [ "$serve" = 1 ]; then
        [ -z "$snapshot" ] ||
            die "gui: --serve and --snapshot are separate modes"
        py=$(command -v python3 2>/dev/null || true)
        [ -n "$py" ] ||
            die "gui: --serve needs python3 (pkg install python on Termux); the rest of the CLI works without it"
        case "$0" in
            */*) dir=$(cd "$(dirname "$0")" && pwd) ;;
            *) dir=$(cd "$(dirname "$(command -v "$0" 2>/dev/null || printf '%s' "$0")")" && pwd) ;;
        esac
        [ -f "$dir/gui/server.py" ] ||
            die "gui: gui/server.py is missing next to the tool"
        exec "$py" "$dir/gui/server.py" --root "$ROOT" \
            ${passthrough[@]+"${passthrough[@]}"}
    fi

    [ -n "$snapshot" ] || die "gui: --snapshot FILE or --serve is required"
    if [ -n "$watch" ]; then
        is_num "$watch" || die "gui: --watch must be a number"
        [ "$watch" -ge 1 ] || die "gui: --watch must be at least 1 second"
    fi
    mkdir -p "$(dirname "$snapshot")"
    page_refresh=$watch
    [ -z "$meta_refresh" ] || page_refresh=$meta_refresh
    while :; do
        args=(--json --source "$source")
        if [ "$progressive" = 1 ]; then
            # Phase 1 only: the skeleton must not wait for tmux or gh (#241).
            args=(--json-lines --phases 1 --source "$source")
        fi
        if [ "$no_gh" = 1 ]; then
            args+=(--no-gh)
        fi
        # The page's stamp is when its data was captured, not when the last
        # byte was written: `sessions` can take seconds on a phone, and the
        # header's age is exactly that lag (#55).
        read -r captured_epoch captured \
            <<<"$(date -u '+%s %Y-%m-%d %H:%M:%S UTC')"
        json=$(sessions "${args[@]}")
        flash_text=''
        if [ -n "$flash_file" ] && [ -f "$flash_file" ]; then
            flash_text=$(cat "$flash_file")
        fi
        snapshot_html "$snapshot" "$json" "$page_refresh" "$links" \
            "$note_text" "$form_nonce" "$flash_text" "$send_max" \
            "$refresh_link" "$captured" "$captured_epoch" "$session_prefix" \
            "$progressive"
        if [ "$first" = 1 ]; then
            note "snapshot=$snapshot"
            [ -z "$watch" ] || note "watch_seconds=$watch"
            first=0
        fi
        [ -n "$watch" ] || return 0
        sleep "$watch"
    done
}

