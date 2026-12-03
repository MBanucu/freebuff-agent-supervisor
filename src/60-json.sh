# ---- escaping and JSON ----
# The escapers and emitters: JSON strings and numbers, HTML text, page
# classes, action forms and the JSON PR array.
json_str_into() {
    # json_str_into VAR STRING -> VAR gets the quoted JSON string json_str
    # returns, without the subshell `$(json_str ...)` costs. The row loops
    # escape every field of every row, and on a large worktree set one fork
    # per field is the whole cost of a read (#229). Session names are already
    # restricted by valid_name, so only values need escaping: a pane carries
    # tabs, newlines and CR from tmux, and prose may carry quotes and
    # backslashes. This is not a general JSON writer, only a string escaper for
    # values this tool produces. Byte-wise in the C locale so a multibyte glyph
    # is re-emitted unchanged instead of being split.
    #
    # One pattern substitution per character class, not one bash iteration per
    # byte (#441): `${s//...}` walks the string in C, while the per-byte loop's
    # `${s:i:1}` is quadratic in the length and cost a `status --json` 37 s of
    # user CPU for a 77 KB pane. The seven classes below are the escapes JSON
    # spells as a character, so only the rest of the control range is left for
    # a loop.
    local __dest=${1:?} s=${2-} bs='\' q='"' char esc code
    local LC_ALL=C
    s=${s//"$bs"/"$bs$bs"}
    s=${s//"$q"/"$bs$q"}
    s=${s//$'\n'/"${bs}n"}
    s=${s//$'\r'/"${bs}r"}
    s=${s//$'\t'/"${bs}t"}
    s=${s//$'\b'/"${bs}b"}
    s=${s//$'\f'/"${bs}f"}
    # The rest of the control range becomes \u00XX, one pass per code that is
    # there, and the common case has none: the scan below answers that and the
    # loop never runs. Walking to each match with a substring index instead
    # re-copied the tail and went quadratic on a pane full of ESC.
    if [[ $s == *[[:cntrl:]]* ]]; then
        for ((code = 1; code < 32; code++)); do
            printf -v char "\\$(printf '%03o' "$code")"
            [[ $s == *"$char"* ]] || continue
            printf -v esc '\\u%04x' "$code"
            s=${s//"$char"/"$esc"}
        done
        if [[ $s == *$'\177'* ]]; then
            # Through a variable: a backslash written into a substitution's
            # replacement is consumed as an escape, and `\u007f` came out as
            # `u007f`.
            printf -v esc '\\u%04x' 127
            s=${s//$'\177'/"$esc"}
        fi
    fi
    # The buffer is not named after the destination: a wrapper that passes its
    # own `out` must not have it shadowed by this function's local (#229).
    printf -v "$__dest" '"%s"' "$s"
}

json_str() {
    # json_str STRING -> a quoted JSON string (json_str_into VAR STRING sets a
    # variable without a subshell, which is how a row loop calls it).
    local out
    json_str_into out "${1-}"
    printf '%s' "$out"
}

json_nullable_str_into() {
    # json_nullable_str_into VAR VALUE -> VAR gets `"value"`, or null for
    # empty and for the `-` placeholder the human views print for "not
    # applicable".
    local __dest=${1:?} value=${2-}
    if [ -n "$value" ] && [ "$value" != '-' ]; then
        json_str_into "$__dest" "$value"
    else
        printf -v "$__dest" '%s' null
    fi
}

json_nullable_str() {
    # json_nullable_str VALUE -> "value", or null for empty and for the `-`
    # placeholder the human views print for "not applicable"
    local out
    json_nullable_str_into out "${1-}"
    printf '%s' "$out"
}

json_nullable_num_into() {
    # json_nullable_num_into VAR VALUE -> VAR gets a bare number, or null when
    # it is not one.
    local __dest=${1:?} value=${2-}
    if is_num "$value"; then
        printf -v "$__dest" '%s' "$value"
    else
        printf -v "$__dest" '%s' null
    fi
}

json_nullable_num() {
    # json_nullable_num VALUE -> a bare number, or null when it is not one
    local out
    json_nullable_num_into out "${1-}"
    printf '%s' "$out"
}

html_escape_into() {
    # html_escape_into VAR STRING -> VAR gets the text html_escape returns,
    # without the subshell `$(html_escape ...)` costs. A snapshot escapes a
    # dozen values per card and has one card per session, so a fork per value
    # was most of a large page's render (#449).
    local __dest=${1:?} s=${2-}
    # The ampersands are backslash-quoted: bash 5.2 replaces an unquoted `&`
    # in a substitution's replacement with the matched text.
    s=${s//&/\&amp;}
    s=${s//</\&lt;}
    s=${s//>/\&gt;}
    s=${s//\"/\&quot;}
    s=${s//\'/\&#39;}
    printf -v "$__dest" '%s' "$s"
}

html_escape() {
    # html_escape STRING -> text that cannot leave its element. Branch names,
    # PR URLs, commit subjects and result text are arbitrary, so every value
    # in the snapshot goes through here; session names are constrained but
    # are escaped too so no value is trusted.
    local out
    html_escape_into out "${1-}"
    printf '%s' "$out"
}

json_unescape_into() {
    # json_unescape_into VAR STRING -> VAR gets the decoded content of a JSON
    # string, for display. Only the escapes json_str emits are decoded; a
    # \uXXXX sequence is left as written, which is safe because html_escape
    # runs afterwards.
    local __dest=${1:?} s=${2-} out='' c i
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}
        if [ "$c" = '\' ] && [ $((i + 1)) -lt ${#s} ]; then
            i=$((i + 1))
            c=${s:i:1}
            case "$c" in
                n|r|t) c=' ' ;;
                b|f) c='' ;;
                '"'|'\'|'/') ;;
                *) c='\'$c ;;
            esac
        fi
        out+=$c
    done
    printf -v "$__dest" '%s' "$out"
}

json_unescape() {
    # json_unescape STRING -> the decoded content of a JSON string, for display
    local out
    json_unescape_into out "${1-}"
    printf '%s' "$out"
}

json_scalar_into() {
    # json_scalar_into VAR VALUE -> VAR gets the decoded value json_scalar
    # returns, empty for null, without a subshell per key line. The snapshot's
    # reader asks this of every key of every card (#449).
    local __dest=${1:?} v=${2-}
    printf -v "$__dest" '%s' ''
    [ "$v" != null ] || return 0
    case "$v" in
        \"*\")
            v=${v:1:${#v}-2}
            json_unescape_into "$__dest" "$v"
            return 0
            ;;
    esac
    printf -v "$__dest" '%s' "$v"
}

json_scalar() {
    # json_scalar VALUE -> a decoded value, empty for null
    local out
    json_scalar_into out "${1-}"
    printf '%s' "$out"
}

state_class_into() {
    # state_class_into VAR STATE -> VAR gets the CSS class state_class
    # returns, without a subshell per card (#449). The class is the state's own
    # column in the model's table (src/15-model.sh), `other` for a word the
    # table does not name, so the markup cannot drift from the states (#482).
    # The found class is `found`, never `cls`: the destination variable is
    # often named `cls`, and a local by that name would take the write.
    local __dest=${1:?} state=${2:-} pair found=other
    for pair in $MODEL_STATE_CLASSES; do
        [ "${pair%%=*}" = "$state" ] || continue
        found=${pair#*=}
        break
    done
    printf -v "$__dest" '%s' "$found"
}

state_class() {
    # state_class STATE -> a CSS class, so only known words reach the markup
    local out
    state_class_into out "${1-}"
    printf '%s' "$out"
}

action_form() {
    # action_form NONCE ACTION LABEL -> one server-rendered POST form.
    # The nonce is the server's CSRF secret: a cookie-authenticated POST has
    # no other way to prove the form came from this page. No script, so a
    # stray click is the only risk left, and the stop routes answer with a
    # confirmation page before they act.
    local nonce=$1 action=$2 label=$3
    printf '<form method="post" action="%s">' "$(html_escape "$action")"
    printf '<input type="hidden" name="nonce" value="%s">' \
        "$(html_escape "$nonce")"
    printf '<button type="submit">%s</button></form>' "$(html_escape "$label")"
}

send_form() {
    # send_form NONCE NAME MAX -> the collapsed send form for one live card.
    # A <details> keeps the textarea shut until it is asked for, so a card is
    # not a composer by accident, and with no script there is no auto-submit:
    # Enter inside the textarea inserts a newline and only the button submits.
    # The checkbox is the second proof of intent and the server requires it
    # too, so a mis-click cannot type into an agent. MAX is a client-side hint
    # only; the server enforces its own --send-max and answers 413 above it.
    local nonce=$1 name=$2 max=$3
    printf '<details class="send"><summary>Send a message</summary>'
    printf '<form method="post" action="%s">' \
        "$(html_escape "/api/session/$name/send")"
    printf '<input type="hidden" name="nonce" value="%s">' \
        "$(html_escape "$nonce")"
    printf '<textarea name="text" rows="3" maxlength="%s" placeholder="A follow-up for fb-%s"></textarea>' \
        "$(html_escape "$max")" "$(html_escape "$name")"
    printf '<label><input type="checkbox" name="confirm" value="yes">'
    printf ' I understand this types into the agent</label>'
    printf '<button type="submit">Send</button></form></details>'
}

stylesheet_file() {
    # stylesheet_file -> gui/page.css next to the tool. It is the one
    # stylesheet: this renderer inlines it into the snapshot, and
    # gui/server.py inlines the same file into the stop confirmation and the
    # action-result page. Resolved from $0, not ROOT, because the asset ships
    # with the tool rather than with the repository it inspects.
    local dir
    case "$0" in
        */*) dir=$(cd -- "$(dirname -- "$0")" && pwd) ;;
        *) dir=$(cd -- "$(dirname -- "$(command -v -- "$0" 2>/dev/null || printf '%s' "$0")")" && pwd) ;;
    esac
    printf '%s/gui/page.css' "$dir"
}

pr_json_array() {
    # pr_json_array "pr=#N URL TITLE" lines -> [{number,url,title}, ...]
    # The human `pr=` lines already carry all three, so nesting them loses
    # nothing. Empty input is [] rather than null: null means gh was not asked.
    local line number url title first=1
    printf '['
    while IFS=$'\t' read -r number url title; do
        case "$number" in
            ''|*[!0-9]*) continue ;;
        esac
        [ "$first" = 1 ] || printf ', '
        first=0
        printf '{"number": %s, "url": %s, "title": %s}' \
            "$number" "$(json_str "$url")" "$(json_str "${title:-}")"
    done <<<"$(printf '%s\n' "${1:-}" |
        sed -E 's/^pr=#([0-9]+) ([^ ]+)( (.*))?$/\1\t\2\t\4/')"
    printf ']'
}

hour_window_json_into() {
    # hour_window_json_into VAR -> VAR gets the `hour` object sessions and
    # status share (#129). `local` is the tool's own record when there is one,
    # so an account window that disagrees with it is visible beside it instead
    # of replacing it. The fields are escaped into variables: a row loop that
    # asked for this object through `$(hour_window_json)` paid a fork per row
    # for it (#229).
    local __dest=${1:?} local_json=null disagree=false
    local start_json ends_json remaining_json state_json source_json
    if [ -n "$HOUR_LOCAL_ENDS_AT" ]; then
        json_nullable_str_into start_json "$HOUR_LOCAL_STARTED_AT"
        json_nullable_str_into ends_json "$HOUR_LOCAL_ENDS_AT"
        printf -v local_json '{"started_at": %s, "ends_at": %s}' \
            "$start_json" "$ends_json"
    fi
    [ "$HOUR_DISAGREE" = 0 ] || disagree=true
    json_nullable_str_into start_json "$HOUR_STARTED_AT"
    json_nullable_str_into ends_json "$HOUR_ENDS_AT"
    json_nullable_num_into remaining_json "$HOUR_REMAINING"
    json_str_into state_json "$HOUR_STATE"
    json_nullable_str_into source_json "$HOUR_SOURCE"
    printf -v "$__dest" '{"started_at": %s, "ends_at": %s, "remaining_seconds": %s, "state": %s, "source": %s, "local": %s, "disagree": %s}' \
        "$start_json" "$ends_json" "$remaining_json" "$state_json" \
        "$source_json" "$local_json" "$disagree"
}

slots_json() {
    # slots_json -> the account's slots object status --json carries (#558).
    # `used` is the live fb-* sessions this machine can see. The account-wide
    # cap has no measured number (docs/tui-constraints.md quotes the refusal
    # but no figure), so `known` stays false and says why: the supervisor does
    # not invent a limit it never saw.
    local used reason
    used=$(live_session_count 2>/dev/null || printf 0)
    is_num "$used" || used=0
    if [ "$used" -gt 0 ]; then
        reason='the vendor names the limit only when it refuses'
    elif [ -d "$ROOT/.worktrees" ] && [ -n "$(ls -A "$ROOT/.worktrees" 2>/dev/null)" ]; then
        reason='no live session to count a cap against; a refusal is the only read'
    else
        reason='no launch has run on this machine yet'
    fi
    printf '{"used": %s, "known": false, "unknown_reason": %s}' \
        "$used" "$(json_str "$reason")"
}

hour_window_json() {
    # hour_window_json -> the `hour` object sessions and status share (#129).
    local out
    hour_window_json_into out
    printf '%s' "$out"
}

hour_reuse_json() {
    # hour_reuse_json -> status's one-line reuse verdict as one object. The
    # remaining_seconds is the window's own, null when nothing was recorded.
    printf '{"verdict": %s, "reason": %s, "remaining_seconds": %s}' \
        "$(json_str "$(hour_reuse_verdict)")" \
        "$(json_nullable_str "$(hour_reuse_reason)")" \
        "$(json_nullable_num "$HOUR_REMAINING")"
}

