### Fixed

- A refusal sentence no refusal row models reads `unknown` above the resting
  prompt instead of `idle` (#491). The envelope check ran after the
  resting-prompt rule, so a vendor answer that named no kind was claimed by
  the composer below it and a refused turn looked finished. The check now
  runs before that rule when the frame carries an envelope line; a counted
  strike is still `refused`, a busy marker, a queue, a release or a picker
  still wins, and a frame with no envelope line classifies as it did. The
  corpus carries the resting shape beside the mid-turn one, and both mutated
  captures prove the area red when the sentence's verdict moves.

- `gui --snapshot` names the FILE it needs instead of swallowing the next flag
  (#470). `--snapshot --progressive` took `--progressive` as the path and
  reported `dirname: unrecognized option '--progressive'` from inside the
  render; a flag-shaped word is now refused with the working spelling, and
  `--snapshot` with no value refuses too rather than shifting past itself.

- `runner-areas` proves `--areas` on `suite-lock` instead of `build-sync`
  (#452): the nested run repeated `build-sync`'s first check, the manual's
  render in `./build.sh --check`, so one failed render failed two areas of
  one job — the nested run failed on one CI attempt and passed on the next
  while the same tree passed — and a test ran a whole build inside a suite.
  The proof is the same: a real area, run on its own through the real
  runner, printing `source=areas` and its own count of 39 checks rather
  than the suite's. The nested run is now told the artifact check this run
  already answered, as a `--jobs` child is, so it repeats no render.

- `build.sh --edited` reads the changed names on a here-string instead of a
  pipe (#452): `printf ... | grep -q` let the reader exit at the first
  match, and under `set -o pipefail` a printf still writing failed the
  pipeline — which read as "the artifact did not change". 7 of 10 runs on a
  long diff called a hand edit unchanged and passed the commit, and the same
  tree passed on a retry. The manual's render already reads its text that
  way (#443) and its failure was the CI log that named this issue.

- `--json` escapes a pane in one pass per character class instead of one bash
  iteration per byte (#441): the loop's `${s:i:1}` is quadratic in the length,
  so `status NAME --json` spent 37 s of user CPU on a 77 KB pane and both
  `sessions --json` and the dashboard's `GET /` paid it. A quote, a backslash,
  a tab, a newline, a CR, a backspace and a form feed are now pattern
  substitutions, and the rest of the control range — which a pane usually does
  not carry — is one pass per code that is present. The output is unchanged.

- `land` retries a base that moves between the checks and the merge instead of
  refusing the very case it exists for (#438). Another PR merging after a green
  poll leaves GitHub answering "head branch is not up to date" and every other
  green PR in the wave became `land=no reason=behind` with a hint pointing at a
  tree that was fine. The race is now replayed — fetch the base, rebase onto
  it, rebuild the artifact, force-push with `--force-with-lease`, wait for the
  new head's checks, merge — up to `--retries N` (default 2), each retry
  printing `rebase=retry n=N` on stderr so a green run that did not merge its
  first head is visible. The capped attempt is still `reason=behind`, and its
  hint says the checks passed and the base moved rather than reading the PR.

- `start` adopts the worktree a failed launch left behind (#434): a launch
  that dies before the client starts keeps its worktree and branch, and both
  commands then refused it — `start` because the worktree existed, `resume`
  because a clean tree with no commit of its own has nothing to finish — so
  the name stayed unusable until someone removed the worktree by hand. A
  worktree on the requested branch with a clean tree, no commit of its own, no
  `.supervisor-hour` record, no `.agent-result`, no warm marker and no live
  `fb-*` session is adopted by the same `--name` and `--branch`, since nothing
  ever ran in it; anything else still refuses, naming `resume`. The
  stale-tmux refusal, the failure that produces that state, now says the kept
  worktree is adopted by the retry instead of only saying it is kept.

- `rebase` never asks for an editor (#431): the environment has no `$EDITOR`,
  so a hand `git rebase --continue` stopped at `nano` with `there was a problem
  with the editor` even though the conflict was resolved, and left the replay
  mid-flight — the state a dirty `git status` reports as uncommitted work.
  Both the replay and the continue now run with `GIT_EDITOR=true`, and
  `docs/development.md` and the brief name the same form for continuing by
  hand.

- `land` no longer stops a live session whose run is not over (#425):
  `tmux has-session` says the session is live, not that the agent finished,
  so landing a name mid-task killed the run and merged whatever the branch
  held at that moment. A session whose `.agent-result` is absent or still
  working is now refused as `land=no reason=working`, with nothing rebased,
  pushed or merged, and the hint names waiting for the run and `--force` to
  stop a wedged agent anyway. A result that says done, blocked or failed is
  still stopped as before.

- A follow-up to a live session is no longer refused by the launch gap
  (#412): `send` to a running agent creates no slot and spends no new hour, so
  the spacing that keeps a wave of launches from reaching the vendor's
  automated-use detector never freezes the one channel a reviewer has to steer
  it. Such a send neither reads the clock nor moves it. `start`, `resume`,
  `reuse` and `pool assign` keep the gap, and the refusal names `--force` as
  the escape.

- A stale tmux server is named instead of `reason=no-session` (#396): a server
  that outlived a filesystem drop is alive and still lists its sessions, and
  every shell it starts dies in `getcwd` before the client runs, so the launch
  pointed at the vendor and kept an empty `.supervisor-client.err`. `start`
  and `resume` probe the server before launching and refuse with
  `reason=stale-tmux` and `tmux kill-server` named, so the one failure a user
  can fix with a single command no longer looks like one they cannot; a launch
  whose session vanishes mid-flight names the same reason.

- The HOURS cell and `status` name the source of a ledger reading (#393):
  `hours=0/21 age=1d source=footer` instead of a bare `0/21 age=1d`, so one
  pane's own drawing of a refused launch no longer reads as the account having
  no hours left. A reading made from a live pane this run is still printed
  without a source, `source=account` keeps the account's figure when that is
  what the ledger holds, and `stale=yes` keeps its #384 meaning.

- One vendor strike no longer becomes a streak (#388): the refusal was visible
  in `session_state=refused` but nothing acted on it, so the next issue was
  dispatched into the same automated-use detector. `.supervisor-strike` is one
  file for the account's day, every other refusal still behaves as before, and
  `.supervisor-strike` is excluded from the tree like the other ledgers.

- The hours ledger follows the account, and a stale reading is named (#384):
  `hours --source account` now appends its reading to `.supervisor-hours`, at
  most one line a minute, so `sessions` still shows the budget after a refill
  the machine never launched into, and a ledger reading older than an hour
  prints `hours=N/M age=… stale=yes` instead of reading like a live figure.

- `watch`'s timeout note says what its verdict rests on (#378): a poll already
  running finishes before an expired `--timeout` is honoured, so a 1s budget on
  a loaded runner can no longer report `state=unknown` with no scan behind it,
  and the line now carries `polls=`, `rule=` and `window_lines=` so an empty
  capture (`window_lines=0`) reads differently from a full window no rule
  claimed.

- `start --dry-run` prints no plan a real start would refuse (#375): the name
  and branch refusals now run before the plan, so a name that already has a
  worktree answers `worktree already exists: … on branch <actual> (not the
  requested <branch>)` and exits non-zero instead of printing
  `branch=<requested>` and 0. That mismatch was the second half of a silent
  dispatch: the plan named a branch the dispatch never touched, and the real
  start's refusal went to stderr.

- `land` names the branch the root checkout is on when its catch-up cannot
  fast-forward, and the hint that follows carries the two commands that fix it.
  A root on a local feature branch refuses `merge --ff-only` with a git fatal
  that says nothing about the branch, so the refusal used to cost a `git
  status` to read (#366).

- The `hint=` line after a `land` refusal is printed again: `land_stop` used to
  return 2 for a refusal, and the artifact runs under `set -e`, so the hint was
  dead code and every failure named its reason without the sentence that fixes
  it (#366).

- `land` polls an empty `gh pr checks` answer instead of refusing on it: right
  after the push GitHub has not registered a run for the new head and answers
  nothing, which is pending rather than unreadable, so `--wait` applies and
  the same command no longer has to be run twice. `reason=checks` is reported
  once the deadline is reached, and a PR with no checks at all still refuses
  as `no-checks` (#363).

- A `done` result whose branch adds nothing to its base is no longer `ok`: a
  replay of an already-merged commit reads `commit-already-merged` and a
  branch still at the base reads `no-own-commits`, with a reason that says the
  PR would merge nothing. One run reset its branch and amended an
  already-merged commit while `status` still said `result_check=ok` (#360).

- A launch whose client dies at once names the sessions that were already
  live: `others=fb-a` plus the hint that freebuff admits one interactive client
  per account, instead of only `disappeared before it reached raw input after
  0.0s` (#349).

- A launch whose client dies at once also quotes what the client printed: its
  stderr is kept in the worktree's `.supervisor-client.err`, so the refusal
  says `client=error: An unknown error occurred (Unexpected)`, and a checkout
  that could not be read (`getcwd:` / `Transport endpoint is not connected`)
  is named `cause=worktree-unreadable` with a retry hint instead of the elapsed
  time alone (#349).

- `rebase` commits the regions `./build.sh` rewrites along with the artifact,
  so a branch rebased over a conflict in the generated map block no longer
  passes `--check` locally and then fails CI with `stale=map` (#339).

- The CI-only suite policy (`--no-local-suite`, #311) now guards every test
  area, not only a run through the two runners: a direct
  `bash test/<area>.sh` used to walk past the gate and spend the phone's
  cores on a suite CI runs. The refusal lives in `test/lib.sh`, the one file
  every area sources, and the runners export the `--local-ok` opt-in for the
  run they were told to make (#319).
- A read no longer writes the hours ledger: `sessions` and `status` show a
  live pane's fraction without appending it, so an inventory leaves the
  file's bytes and mtime alone and a read-only root cannot fail the JSON
  read. The launch path is the one writer (`hours_note`), which keeps the
  observation a later inventory can show with its age (#232).
- The live view keeps a session's last frame instead of turning into a `409`
  when it ends: the route answers `200` with the frame it last rendered (or
  the `.agent-result` evidence when it never rendered one), a `session ended`
  banner names the state and when the result was written, the refresh tag is
  dropped, and Stop/Send are not offered for a run that is over (#249).
- `sessions` reads each row's branch from the worktree's own gitdir `HEAD`
  instead of running `git rev-parse` per row, which was 0.25s of every row's
  phase 2 across a large worktree set. A detached HEAD, an unreadable gitdir
  and the `HEAD` sentinel still fall back to the launch record (#230).
- `watch` reports the state it reached with a separate verdict instead of
  calling every non-done outcome a timeout: `state=working verdict=timeout`
  when `--timeout` stops it, and `state=released-retry attempts=N/M
  verdict=exhausted` when the retry budget is spent, at which point it stops
  once instead of polling on (#260).
- `gc` reaps a `record-writer` whose session is gone but whose pid file still
  names it, instead of skipping that worktree: a writer that outlives a session
  that died without `stop` kept a core busy for hours (#276).
- `start --model` names a promotional picker entry, which the frame draws with
  `·` separators and no `•`, so a zero-hour model is selectable instead of
  reported as missing (#271).
- The browser GUI documentation records the phased page: the field-to-phase
  table, what `/live` promises (first paint from the phase-1 read, patches
  after), and the fence that `gui --snapshot` and `/` still carry no script
  and no `script-src`. The threat model argues why the one same-origin
  `live.js` is acceptable where injected markup is not, and names its limits;
  `--help` and the README point at the `/live` URL and the `--progressive`
  snapshot opt-in (#244).
- `gui --serve` always states whether terminal links are on, off or missing —
  naming the ttyd it found — and probes ttyd on every render, so a binary
  installed under a running server shows up at the next reload (#254).

