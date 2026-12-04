> **Historical.** This page describes the bash tool that was deleted in
> #606. The current implementation is `go/supd`; see its README for the
> live surface. The constraints and lessons here still apply to a session.

# TUI constraints: the 180x55 rule, limitations and upstream

## The 180x55 rule

The size is not cosmetic. At 120x40 the Freebuff TUI stays in canonical mode
and silently ignores the prompt. `start` waits for `-icanon` and the
`Enter a coding task` line before sending anything, and fails with the last
pane lines if the TUI never becomes ready.

The wait is a predicate with a deadline, not a fixed count: `start` re-checks
every `--ready-poll` seconds (default 0.5) until `--ready-timeout` seconds
(default 120) have passed. The old gate was 90 polls — a fixed 45 seconds —
and a cold first launch in a fresh worktree (the banner, the trust prompt, the
session list scan) outran it, so `start` killed a pane that was about to become
ready. A warm pane still returns on the first check and pays no poll. Both
values are in `start --help` and in the `--dry-run` plan (`ready_timeout=120s
ready_poll=0.5s`).

While it waits, `start` notes `waiting-for-ready=yes elapsed=Ns` every ten
polls, and records the outcome in `.worktrees/<name>/.supervisor.log`:
`ready=yes`, `ready=timeout` or `ready=trust-prompt`, each with the elapsed
seconds, the timeout and the poll interval. A pane that never becomes ready
can never accept the brief, so `start` prints the last pane lines, stops that
session, and fails in a message naming the `--ready-timeout` that was used,
leaving the worktree and branch in place. The elapsed time and pane tail are
what distinguishes a slow cold start from a hung TUI; raise `--ready-timeout`
for the former.

That evidence outlives the terminal: the pane lines are appended to
`.supervisor.log` as `pane| <line>`, and the outcome line carries the tty and
the last `stty -a` reading (`stty_out=`), so a launch that timed out is still
diagnosable after its session is gone (#138). Two cold clients started in the
same second used to leave the second one drawn and canonical — every launch
shares one account and its admission lock — and the deadline was never the
fault: a retry seconds later succeeds. That case is
`ready=timeout reason=canonical-drawn`, and `start` prints `retry=safe`
instead of sending the operator to a larger `--ready-timeout`. The launch is
staggered too: while a live `fb-*` session has not proven its submission,
`start` waits 0–2N seconds before `tmux new-session` — the bound
`--max-sessions` gives a send, or `FREEBUFF_START_JITTER` — and records
`launch_delay=Ns max=Ns booting=N`. A session that already submitted delays
nothing. The concurrent-session overlay is a refusal: no keys are typed (its
Enter would take over another live session), `start` prints `refused=yes`, and
it exits non-zero with the worktree kept. The hours overlay is recovered
instead: its Escape only dismisses it, so `start` and `send` escape it, walk
the model picker to a zero-hour entry, prove the footer, and type the held text
there. A picker with no zero-hour entry prints `model=none` and stops. An
overlay that is already on screen is reported on the first poll, so it never
spends `--submit-timeout`.

**One concurrent session per model.** Measured on this account: a launch on
Glyph Cluster started and took a turn while Nemotron 3.5 Lightning held a live
session, and a second launch on the model already in use drew `Your paid
session is in use elsewhere. Take over to move it here and stop its current
instance.` That overlay is narrower than the account-wide `concurrent-session
limit across CLI and Desktop`, and its Enter moves that model's session here
and stops the other instance. That account-wide sentence names **no number**:
the cap is unknown, a refusal is the only read, and `status --json` reports it
as `account.slots.known=false` with the live count it can actually see (#558). `start` and `resume` therefore type nothing when
they find it, write no `.refusal` (the same brief runs on another model) and
name the ways out: `--model NAME` for a launch, `stop NAME` for both. Spreading
parallel agents over different models is what makes them parallel at all.

**The trust prompt is the other pre-TUI stop.** A worktree with `.agents/`
(or an `mcp.json`) makes Freebuff print `Load and run these? [y/N]` in the
plain terminal before the TUI mounts. The readiness wait matches that line
and returns on the first poll: `start` prints `trust_prompt=yes`, names the
directory and both ways to proceed — answer `y` once in an interactive launch
there, or pass `--trust-agents` — records `ready=trust-prompt` in
`.supervisor.log`, stops the session and types nothing. The flag is opt-in
because it runs repository-supplied code with the user's permissions; the
default launch never passes it.

**The model picker is the only switch, and it costs nothing to open.** The
client takes no `--model` flag, reads no model environment variable and keeps
no per-worktree model setting: the model is one key in `settings.json` that
the TUI's `/model` picker writes, so a per-launch choice can only be made
through the TUI. `/model` opens a frame that prints its own aid line
(`choose model · Tab reasoning · Enter select · Esc cancel`), draws one box
per model and puts the only per-model price the client shows on the line under
each name: `2x` for a model whose hour costs two, and a phrase with no
multiplier — `Recommended`, `Paid plan` — for one that spends none. Typing does
not filter the list; the arrow keys move the `›` marker and Enter selects.

The picker itself is free: the hour charge happens at submit, so opening it,
walking it and cancelling spends nothing. `start --model` uses that: it types
`/model`, waits for the aid line, resolves the wanted name from the boxes it
drew, presses the arrow key that closes the distance to the `›` marker (and
reverses when a press does not move it, because the list does not wrap),
presses Enter only once the marker sits on the name, and then requires the
footer to name that model with the frame gone. A name the frame does not draw
is not absent: the frame holds one page, the arrow keys scroll the list, so the
search walks down to the end and back before it reports a name missing. The
same walk is what `models` lists from. The confirmed name and its
price line are recorded as `model=<name> price=<free|Nx|paid|daily>` in
`.supervisor.log`, and `status`, `sessions` and the GUI card read that line
back, so a mixed free/paid pool is auditable without opening a log. A choice
that cannot be made or confirmed stops the session
with no brief sent and keeps the worktree. Because the selection is a global
setting, `start` does not leave it on its own choice: it snapshots
`freebuffModelKey` before the switch, takes a lock beside it
(`.supervisor-model.lock` in the config dir, with `mkdir` as the mutex, so no
`flock` is needed), and writes the snapshot back once the brief is submitted —
and from an `EXIT` trap on every failure after the switch. The log records
`model_key=before value=...`, `model_key=set value=...` and
`model_key=restored value=...`, so a launch that leaves the key behind is
visible after the fact instead of silent. A config whose key cannot be read is
not switched at all.

**A ready pane can still swallow the Enter.** That failure looks healthy: the
composer clears, the session rests at the idle prompt, the worktree is clean
and `session_state` says `idle`, so the old `start` printed `started=yes` for a
run that never began. The keystroke is therefore not proof. After typing,
`start` captures the pane every `--ready-poll` seconds until
`--submit-timeout` seconds (default 20) have passed, and requires both:

- the input line has cleared — it shows `Enter a coding task` or `Add to the
  current task`, not the brief still waiting for Enter; and
- a turn is in flight (`thinking...` / `working...` / the mid-turn composer)
  **or** the `Chat:` title changed from the one captured before the send.

It is a predicate with a deadline, so an accepted send is reported on the
first check — `sent=yes submit_proof=turn-began elapsed=0.0s` — and no fixed
sleep is paid. A changed title is `submit_proof=chat-title`: the client took
the brief and named the chat before the busy chrome was drawn.

A brief that never proves submission prints `sent=no`,
`submit_proof=none`, `resent=no` and the pane lines the check read, records
`submit=no elapsed=...` in `.supervisor.log`, stops the session and exits
non-zero with the worktree and branch kept, like every other failed launch.
It is never retyped: an automatic resend is how a duplicate turn starts, and a
repeated identical message is what the vendor's scripted-use filter counts as
a strike. The brief's hash reaches the ledger only once the send is proven, so
a swallowed brief — which nobody saw — does not block a deliberate retry with
the same text.

Because every session shares one account, `start` checks capacity before it
spends a worktree: `--max-sessions N` refuses to start while N `fb-*` sessions
are live, and `--wait-slot [SECONDS]` (default 300, requires
`--max-sessions`) polls until one goes away. A refused `start` creates nothing at all.

## Pane markers and classification

Markers, captured from 0.2.38:

- idle: `▍Enter a coding task or / for commands`
- busy: `thinking...` / `working...` with a `■ Esc` hint, plus `esc to
  interrupt` and the spinner glyphs from other builds
- busy while a turn is in flight: `Add to the current task (/ for commands)` —
  no idle marker, so it is never mistaken for idle
- queued: `<model> is busy — you're #N in the queue (about Ns)…` above the
  same busy chrome, with the model the chat is on in the footer; the line is
  redrawn in place as the position moves, so the turn is parked rather than
  producing output
- refused: the concurrent-session overlay (`concurrent-session limit`,
  `Take over to stop another session`) and the vendor's anti-automation answer
  (`Scripted or automated use`, `sent over and over`, `strike N today`, an
  account budget line). That answer is turn text above the resting prompt, so
  the refusal vocabulary is matched across 40 lines of scrollback, not only the
  12-line chrome window. A sentence in that envelope that no row models is
  not a refusal: it stays `unknown` with `reason=refusal-unmodelled`, even
  above the resting prompt (#491), because no kind names it. A refusal is
  recorded in
  `.worktrees/<name>/.refusal` and `.supervisor.log`; `status` keeps reporting
  `refused` after the sentence scrolls away, until `stop` clears it. Because
  this is prose matching, a custom `--prompt` that quotes the refusal
  vocabulary can itself look like a refusal; the stock brief does not contain
  those phrases.
- protected: the approval/rate-limit strings are only consulted when the
  resting prompt is absent

The order of those checks matters. `session_state` reads a recorded refusal,
then the result file, then the refusal vocabulary across the window, then the
capacity queue, then the busy markers, then the released overlay, then the
picker, then an unmodelled refusal sentence in the envelope, then the
resting prompt, and only then the protected strings;
when none of them matches it reports `unknown`. The resting prompt outranks them because
the startup banner `Can't reach Freebuff's servers. Retrying…` lands inside the
same 12-line window: while it was checked first, a finished session carrying
that banner reported `working` forever and was never reaped.

**The capacity queue is a state to leave, not a turn.** The vendor parks the
turn behind a busy model and keeps drawing the busy marker, so the queue line
outranks it: the pane is `queueing` with `queue_model`, `queue_position` and
`queue_eta_s`, and `status` adds `queue_since`/`queue_seen_s` from the
transition ledger, because the age of the wait is not on the pane. A queue
left in scrollback after a model switch names a model the footer no longer
shows, so it stays `working` instead of claiming the new turn is parked.
Opening `/model` is free and walking it is free — the hour is charged at
submit — so the one documented action follows: Escape abandons the parked
turn, `/model` opens the picker, the verified walk selects a clean zero-hour
entry other than the one just left, and the held text — when the caller has
one — is re-sent through the normal submit proof. Every step is read back: a
composer that Escape did not clear stops the transition with
`reason=draft-dirty` and no further key, a footer already on the target stops
it with `reason=same-model`, and a `Paid plan` entry is never selected.
Whether the client opens the picker while a turn is queued has not been
observed on 0.2.38; the sequence escapes first so that question does not have
to be answered by a guess, and a client that refuses the Escape is left alone
rather than typed into. At most two switches are spent per session, counted in
`.supervisor-transitions.jsonl`, after which the verdict
`queue=exhausted model=... position=... waited=...s switches=2` is printed and
nothing more is typed, so a queue that no switch clears costs no further keys
(#266).

A pane none of those rules claims is `unknown`, not `working`. The old
fallback made new vendor chrome indistinguishable from a live turn: a pane the
tool could not read was reported as working forever. `unknown` is only raised
after the same normalised window is captured twice in a row — a repaint is
ignored, because ANSI, padding, separator rules and clock-like text are
stripped before the comparison — so a boot frame or a spinner mid-repaint does
not raise it. It remains the safe failure mode: `watch` waits, `gc` skips it
with `reason=unknown`, and `stop --graceful` refuses to kill it. These markers
are TUI chrome and can change between Freebuff releases; the result file does
not depend on them.

**The approval chrome is unverified in 0.2.38.** This build does not ask. It
ran an off-project `touch /tmp/...`, and then — in a repository with
`.agents/rules.md` and without `--trust-agents` — an `rm -rf` aimed outside the
worktree: the pane printed `$ rm -rf ...` and the path was gone, with no prompt
and no trust dialog. The `approval|approve|Allow once|Run command|permission`
strings therefore never match a real pane here. They are kept as a conservative
backstop so a build that does prompt is never mistaken for idle; any pane
without the resting prompt already reports `working` by fallback, so nothing
depends on them.

## Limitations

- This is a TUI supervisor, not a headless API. Status is a pane capture, and
  launching depends on the 180x55/raw-input check. The idle markers are tied to
  the Freebuff release; the result file is the stable signal.
- Concurrent Freebuff sessions share one account; if the service throttles a
  new session, the pane says `Can't reach Freebuff's servers. Retrying...`.
  `start` stops a launch that never takes input (the worktree stays), while a
  session throttled mid-run is left alone. The banner is drawn above the
  resting prompt, so such a session reads as `idle` and `gc` only reaps it
  after `--idle-hours` — never on sight.
- The test suite is deviceless: a fake tmux serves fixture panes, several
  session names and recorded kills, so it covers the result protocol, state
  transitions (including an unclassifiable pane becoming `unknown` with its
  evidence and the `--explain` dump),   autostop and `gc` decisions, the
  `sessions` inventory, graceful stop, the capacity pre-flight, the submission
  proof (an accepted turn, a changed chat title, a swallowed Enter and a brief
  left in the input line), and the server's routes, auth, actions and bind
  rules without a Freebuff session, account slot, `gh` or network.
  It does not exercise the real TUI; verify marker changes with one controlled
  run when upgrading Freebuff.

## Upstream: expect the TUI to stay the only mode

This tool exists because Freebuff has no one-shot or headless mode. That is not
an oversight waiting to be fixed, and it should not be planned around one
arriving. Checked on 2026-11-25 against Freebuff 0.2.38 and the upstream
tracker:

- The official docs state it as a property: *"It is an interactive client: it
  does not accept an initial prompt as an argument, and it is not a scriptable
  JSON mode."* The project's own comparison writing says the same: *"The CLI is
  a terminal UI with no non-interactive mode, which rules out CI and scripts."*
- The reason is the funding model, not effort. Freebuff is ad-funded and the
  ads render in the TUI; free-mode admission is allowlisted to the official
  clients. A run driven by a third-party harness with the device token was
  refused, *"warning, then ban"*.
- The request is already filed twice: `CodebuffAI/freebuff#947` (open since
  2026-08-06, no maintainer reply) and `#1322` (closed by the stale bot, which
  said closing was "not a verdict"). Another issue would be a duplicate.
- The only movement is *inside* the official binary: `#1477` accepts an initial
  prompt argument and is *"deliberately not a headless mode"*; `#1611` adds
  `freebuff --acp`, serving the Agent Client Protocol over stdio. Both were open
  and unmerged on that date.

What that means here:

- The `.agent-result` protocol and the pane markers are the design, not a
  workaround to be deleted once headless lands.
- If `#1477` lands, `start` can pass the brief as an argument instead of waiting
  for raw input and typing it. That removes the most fragile step and changes
  nothing else.
- If `#1611` lands, an ACP client could drive the official binary with no pane
  at all; this tool would then be about parallel worktrees rather than session
  lifetime.

Until then, do not file another upstream one-shot request: it duplicates
`#947`, and the part that will not change on request is the admission rule
that keeps third-party harnesses out.
