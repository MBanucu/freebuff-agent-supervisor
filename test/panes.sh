#!/usr/bin/env bash
# The captured pane fixtures: what the client actually drew, kept verbatim so
# the classifier and the picker are tested against the real bytes (#141).
# Sourced by test/lib.sh.
#
# shellcheck shell=bash
PANE_DIR="$ROOT/testdata/panes"
pane_fixture() {
    cat "$PANE_DIR/$1"
}

# The lifecycle corpus (#256): one capture per vendor pane state, each with a
# `# key=value` header naming its state, the marker that recognises it and the
# key or action that cleared it. The first non-`#` line begins the pane, so a
# fixture is served without its header. `pane_corpus` is the name list later
# classification tests assert against; a truncated or unlabelled file fails in
# `pane_corpus_check` instead of weakening those tests.
PANE_CORPUS_DIR="$ROOT/test/fixtures/panes"
pane_corpus() {
    local file
    for file in "$PANE_CORPUS_DIR"/*.pane; do
        [ -f "$file" ] || continue
        printf 'fixture=%s\n' "$(basename -- "$file" .pane)"
    done
}

pane_corpus_field() {
    # pane_corpus_field NAME KEY -> the fixture header's value, empty when
    # absent. The header is comments only, so it never reaches the pane.
    sed -n "s/^# $2=//p" "$PANE_CORPUS_DIR/$1.pane" 2>/dev/null | head -n 1
}

pane_corpus_fixture() {
    # pane_corpus_fixture NAME -> the capture bytes, header comments removed.
    awk 'body || !/^#/ { body = 1; print }' "$PANE_CORPUS_DIR/$1.pane"
}

pane_corpus_check() {
    # pane_corpus_check NAME -> 0 when the capture is non-empty, labelled with
    # its state and clearing action, and contains the marker it names.
    local name=$1 body marker
    body=$(pane_corpus_fixture "$name") || return 1
    marker=$(pane_corpus_field "$name" marker) || return 1
    [ -n "$body" ] || return 1
    [ -n "$marker" ] || return 1
    [ -n "$(pane_corpus_field "$name" state)" ] || return 1
    [ -n "$(pane_corpus_field "$name" cleared)" ] || return 1
    grep -qF -- "$marker" <<<"$body"
}

# Panes as captured from Freebuff 0.2.38.
IDLE_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
BUSY_PANE='thinking...                                      7s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# A pane with no busy marker and no idle prompt: no rule can classify it, so
# it is `unknown` with evidence instead of the old working fallback.
NOMARKER_PANE='⎘ • 6s • △▽
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
REFUSED_PANE='Your concurrent-session limit across CLI and Desktop is reached.
Enter: take over  Esc: back to draft'
# The per-model overlay (#304), captured from 0.2.38 while another session
# held the same model: it is narrower than the account-wide limit above, and
# its Enter moves the session here instead of submitting the brief.
MODEL_BUSY_PANE='Your paid session is in use elsewhere. Take over to move it here and stop its current instance.
Enter: take over  Esc: back to draft'
# The hours overlay (#107): the account has no hours left for the chosen
# model. Its Enter opens the model picker, so it is a refusal that takes no
# keys either, and it must not be waited out as a submit timeout.
HOURS_PANE='Not enough hours for DeepSeek V4.1 Flash: an hour on it takes 2 hours.
Choose another model or visit https://freebuff.com/plans.
Enter: choose another model   Esc: back to draft'
# The released-session overlay (#121): the model slot is gone, there is no
# composer behind it, and Enter retries with a model instead of submitting.
RELEASED_PANE='This session was released. Choose a model to start a new session.
Enter: retry  Esc: back to draft
╭──────────────────╮
│  ▍Add to the current task (/ for commands)
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# The TUI also draws the account's usage in its footer, with no overlay open:
# that is a footer reading in the hours ledger (#108).
HOURS_FOOTER_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · Hours today: 3/4'
# The trust gate runs in the plain terminal before the TUI mounts, so this
# pane never draws the resting prompt and the readiness wait must name it.
TRUST_PANE='Found agent configuration in /tmp/x/repo/.worktrees/test-trust/.agents
Load and run these? [y/N]'
# The anti-automation refusal is a finished turn, not chrome: the sentence
# sits above the resting prompt, so a chrome-only check reads this as idle.
STRIKE_PANE='Freebuff did not send this message to the model. It breaks the usage policy (Scripted or automated use): it is the same message sent over and over, or automated account or site farming. It counts as strike 1 today. Strikes reset at midnight, when your daily hours refill.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# Agent prose that quotes the refusal vocabulary while the turn is in flight
# (#63): the thinking paragraph is a mention of the policy, not the vendor's
# answer, and the busy marker below it is the evidence.
POLICY_PROSE_PANE='The refusal docs mention the concurrent-session limit and "Not enough hours" for the day.
thinking...                                      12s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# The sentence the vendor added in 2026-11 (#481): the same anti-automation
# frame as the strike refusal, but it says the message was not counted as a
# strike. It is a refusal row of its own, so it is refused without a strike.
AUTOMATED_LOOP_PANE='Freebuff did not send this message to the model. It breaks the usage policy (Automated loop): it is one step of an automated loop running the same job again and again. It was not counted as a strike.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# A sentence in the vendor's refusal envelope that no row models: it is
# `unknown` with the sentence attached, not a busy pane and not a silent idle.
UNMODELLED_REFUSAL_PANE='Freebuff did not send this message. It breaks the usage policy (Concurrent devices): one account may run one session at a time.
⎘ • 6s • △▽
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# The account budget line is part of the same refusal vocabulary.
BUDGET_PANE='Your account budget for today is exhausted.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
APPROVAL_PANE='Run command: git status
Allow once   Allow always   Deny'
# Captured from 0.2.38: the startup banner sits inside the 12-line window
# together with the resting prompt, so the prompt has to win.
BANNER_IDLE_PANE=' Can.t reach Freebuff.s servers. Retrying… Try another network.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash 10/17 • high · /tmp/x/proj · /model to change · Chat: New chat'
# The welcome panel (#106) draws the account's budget as `N/M hours remaining`
# above the resting prompt. Its figure differs from the footer's, so a read
# that prefers the panel is visible in its answer.
HOURS_PANEL_PANE=' Welcome to Freebuff
 0/21 hours remaining
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash 10/17 • high · /tmp/x/proj · /model to change · Chat: New chat'
# A submitted brief: the composer is empty again, the turn is in flight and
# the chat title now names the task instead of `New chat`.
TURN_PANE='thinking...                                      7s  ■ Esc
╭──────────────────╮
│  ▍Add to the current task (/ for commands)
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
# The swallowed Enter (#39), exactly as observed: the composer is empty again
# and the session rests at the idle prompt with the title untouched.
SWALLOWED_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# An Enter that never arrived: the brief is still drawn in the input line.
TYPED_PANE='╭──────────────────╮
│  ▍Read the file .task.md in this directory and execute it…
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'
# The client took the brief and named the chat, but the turn chrome has not
# been drawn yet: the changed title is the only proof the send was accepted.
TITLE_ONLY_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: Read .task.md'
# Same banner with a turn in flight: no busy marker, mid-turn prompt.
BANNER_BUSY_PANE=' Can.t reach Freebuff.s servers. Retrying… Try another network.
⎘ • 6s • △▽
╭──────────────────╮
│  ▍Add to the current task (/ for commands)'
# Agent prose mentioning a permission must not outrank the resting prompt.
PROSE_AT_PROMPT_PANE='No permission was required for that deletion.
╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 DeepSeek V4.1 Flash • high · /tmp/x/proj · /model to change · Chat: New chat'

# The /model picker (#125) as 0.2.38 draws it: an aid line, a section
# heading, one box per model, and under each name the only per-model price the
# client prints (`2x` for a model whose hour costs two, a phrase with no
# multiplier for one that spends none). `›` marks the selection.
MODEL_PICKER_PANE=' ┌──────────────────────────────────────────────────────────────────┐
 │ 1/21 hours remaining                                             │
 │ 13 day streak                                                    │
 └──────────────────────────────────────────────────────────────────┘
 ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 PREMIUM · Strongest price-to-performance models
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › DeepSeek V4.1 Flash Fast • high · Fastest · Images                         │
 │                  Recommended · May use data for AI training                  │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   DeepSeek V4.1 Flash • high · Steady speed · Images                         │
 │                      2x · May use data for AI training                       │
 └──────────────────────────────────────────────────────────────────────────────┘
 POWERFUL · Frontier models like GPT-6.1 Sol and more
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   GPT-6 Luna • high · Strong all-around · Images                             │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'
# A picker page whose free entries are promotional (#271). These boxes draw
# their name with `·` separators and no `•`, which used to leave the name empty
# and the entry unselectable exactly when the account had no hours left.
MODEL_PROMO_PICKER_PANE=' ┌──────────────────────────────────────────────────────────────────┐
 │ 1/21 hours remaining                                             │
 │ 15 day streak                                                    │
 └──────────────────────────────────────────────────────────────────┘
 ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 PROMOTIONAL · Free while the promotion runs
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › Solar Pro 4 · Upstage flagship · Promotional                               │
 │                         May use data for AI training                         │
 │ Temporary price. It goes up when the promotion ends.                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   Solar Mini 4 · Fast and light · Promotional                                │
 │                         May use data for AI training                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'
# A free entry the vendor still charges for: the account refused an hour on
# `DeepSeek V4.1 Flash Efficient` (#259), though this frame draws no hourly
# multiplier under it. The observed refusal, not this line, is what marks it.
MODEL_CHARGED_PICKER_PANE=' ┌──────────────────────────────────────────────────────────────────┐
 │ 1/21 hours remaining                                             │
 │ 15 day streak                                                    │
 └──────────────────────────────────────────────────────────────────┘
 ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 PROMOTIONAL · Free while the promotion runs
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › DeepSeek V4.1 Flash Efficient · Efficient · Promotional                    │
 │                         May use data for AI training                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   Solar Pro 4 · Upstage flagship · Promotional                               │
 │                         May use data for AI training                         │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'
# The pane after Enter on the picker: the footer names the model that was
# chosen, which is the proof start reads back. @MODEL@ is the selected name.
MODEL_AFTER_PANE='╭──────────────────╮
│  ▍Enter a coding task or / for commands
╰──────────────────╯
 @MODEL@ • high · /tmp/x/proj · /model to change · Chat: New chat'
# The picker one page further down: the frame draws what fits 55 rows, so a
# model below the fold only appears after the list scrolls. Shown by the fake
# on the first arrow key through $FAKE_DIR/picker_next_pane, with the `›`
# marker where the scroll left it.
MODEL_PICKER_SCROLLED_PANE=' ↑↓ choose model · Tab reasoning · Enter select · Esc cancel
 POWERFUL · Frontier models like GPT-6.1 Sol and more
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   Claude Haiku 5.5 · 100k context • medium · Anthropic · fast · Images       │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ › GPT-6.1 Terra • medium · OpenAI · 2 sessions a day · Images · 2 per day   │
 │                                  Paid plan                                   │
 └──────────────────────────────────────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │   GPT-5.5 • high · Strong all-around · Images                                │
 │                              2 sessions a day                                │
 └──────────────────────────────────────────────────────────────────────────────┘
 DeepSeek V4.1 Flash Fast • high · /tmp/x/proj · /model to change · Chat: New chat'

# The default outcome of an Enter: the brief was taken and a turn is running.
printf '%s\n' "$TURN_PANE" >"$FAKE_DIR/turn_pane"
