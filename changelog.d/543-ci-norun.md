### Fixed

- A head GitHub creates no run for no longer leaves an agent polling out its
  hour (#543). Event delivery for `pull_request` is not guaranteed: #527 and
  #541 both had an empty `gh pr checks` answer until a second push produced
  the three runs. The brief now names the whole path — wait for a run on the
  head commit, push once more (`git commit --allow-empty -m "ci: trigger"`),
  and when the head still has no run note `ci=none head=<sha>` on the PR and
  finish — so the failure is in the text an agent follows rather than in it
  noticing the silence. `checks=none` is a value of its own: `status` prints
  it, `status --json` carries `"checks": "none"`, `sessions` names it beside
  the table (`checks=none name=<name> job=-`) and leaves it out of
  `finished=`, and `watch` logs `state=done checks=none ci=none` in the
  session log and exits `0`, so a script can tell "no run" from "not started"
  and a reviewer sees why the run ended without a green check.
