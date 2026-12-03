### Fixed

- the tmux staleness probe no longer reads a healthy server as stale (#530).
  The throwaway session it starts was created without a size, so its pane was
  80 columns wide and `pwd` wrapped while this repository's worktree paths are
  longer than that: the path never appeared on one line, the probe could not
  match it and `start` refused with `reason=stale-tmux` — whose named recovery,
  `--restart-tmux`, kills every `fb-*` session on the server, including the
  ones still working. The probe now asks for a 300-column session, and the
  fake tmux wraps its pane at the width it was given, so a probe that stops
  asking for the width fails the launch checks instead of passing them.

- the `Driven by another agent` refusal is modelled `strike=yes` (#522). The
  same sentence ends both `It was not counted as a strike` and `It counts as
  strike 1 today`, and the row said `no`, so a strike the account had already
  charged was never written to the ledger and `strike_read` kept answering
  nothing. Both endings are captures under `testdata/vendor/`, and the number
  the sentence carries is what decides, which is the rule `scripted` has
  always used.

- `start --dry-run` is no longer refused by `--launch-gap` (#501). The spacing
  is a gate on typing, and a dry run types nothing and spends nothing, so a
  supervisor kept waiting out the gap can now still ask what the next launch
  would do. The clock is untouched: the launch that follows a dry run is still
  spaced. The gap's refusal now also names the recovery a refused session
  actually needs — `stop NAME`, then `resume NAME` in the worktree it left —
  instead of pointing `send` at a pane a refusal makes unsteerable.

- The vendor's `Driven by another agent` refusal is its own kind (#502). The
  refusal table listed the envelope sentence `did not send this message to the
  model` above every sentence a refusal is about, so the new answer matched it
  first and was read as `scripted` with a strike — for a sentence that ends
  "It was not counted as a strike". A `driven-by-agent` row now sits above the
  envelope with `strike=no`, the corpus carries the capture, and a supervisor
  that reads the strike gate no longer backs off for a refusal the vendor
  explicitly did not charge for.

- `start` names the worktree holding a leftover branch again (#497). The
  holder lookup read the listing with an `awk` that exits on the first match,
  which kills `git` with SIGPIPE once the tree is large enough, and under
  `set -euo pipefail` that returned 141 from the substitution and exited
  before `branch already exists: … checked out in <path>` was printed — so the
  one message that says what to do next was lost on a machine with 239
  worktrees. The reader now consumes the whole stream, in the picker's
  `picker_selected`/`picker_price` too, and the area reproduces it with a fake
  `git` whose listing outruns the pipe buffer.

