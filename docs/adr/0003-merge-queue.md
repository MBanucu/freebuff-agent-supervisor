# 0003 — Landing on `main`: a merge queue instead of strict checks and a hand rebase

- **Issue:** [#475](https://github.com/MBanucu/freebuff-agent-supervisor/issues/475)
- **Related:** [#466](https://github.com/MBanucu/freebuff-agent-supervisor/issues/466)
  (the required contexts), [#461](https://github.com/MBanucu/freebuff-agent-supervisor/issues/461)
  (what a run costs), [#438](https://github.com/MBanucu/freebuff-agent-supervisor/issues/438)
  (`land`'s retry), [#341](https://github.com/MBanucu/freebuff-agent-supervisor/issues/341)
  (`land`), [#220](https://github.com/MBanucu/freebuff-agent-supervisor/issues/220)
  (`--changed` on a pull request)
- **Decided:** 2026-12-02
- **Status:** accepted. The ruleset is **not** changed by this record: the one
  `gh api` call is below, for a maintainer to run.
- **Numbering:** [0001](../runtime.md) is the runtime decision (#355),
  [0002](0002-dashboard-index.md) the dashboard's index (#445).

## The decision

**`main` takes GitHub's merge queue. The ruleset stops requiring branches to be
up to date, and the queue replays each queued PR onto its own
`gh-readonly-queue/main/pr-N` branch, so `deviceless` and `gui` run once against
the combined tip instead of once per PR per merge.**

Three things have to be true for that to be safe, and two of them are not true
yet:

1. **The two required workflows must gain the `merge_group` trigger.** #475
   says the workflows need no edit. That is wrong: a queue run is a
   `merge_group` event, not a `pull_request` event, and GitHub's documentation
   is explicit that "you **must** use the `merge_group` event" and that
   otherwise "the merge will fail as the required status check will not be
   reported". The edit is two lines, and it goes in [#475]'s follow-up, not in
   this record.
2. **A queued branch must not be rewritten by an agent.** The queue builds its
   own branch from the PR's head, so the head is not locked in git's sense, but
   rewriting it mid-queue leaves the entry testing a commit nobody will merge.
   What would have to refuse is named below, and it is `finish` and `land`, not
   a `push` subcommand — there is no `push` subcommand.
3. **The queue must be available.** It is: the repository is public
   (`gh api repos/MBanucu/freebuff-agent-supervisor` →
   `"private": false, "visibility": "public"`), which is the plan the queue is
   offered on.

## The ruleset as it is now

`main` has one authority. `gh api
repos/MBanucu/freebuff-agent-supervisor/branches/main/protection` answers
`{"message": "Branch not protected"}` (HTTP 404), so the classic protection API
holds nothing; the ruleset #466 read is the whole rule:

```text
$ gh api repos/MBanucu/freebuff-agent-supervisor/rulesets
[{"id": 28076241, "name": "main: pull requests only", "target": "branch",
  "enforcement": "active", ...}]

$ gh api repos/MBanucu/freebuff-agent-supervisor/rulesets/28076241
rules:
  deletion
  non_fast_forward
  pull_request        required_approving_review_count 0,
                      allowed_merge_methods merge, squash, rebase
  required_status_checks
      strict_required_status_checks_policy: true
      required_status_checks: [{"context": "deviceless"}, {"context": "gui"}]
bypass_actors: []
current_user_can_bypass: never
```

So the two contexts are exactly `deviceless` and `gui`; `go-port` is not among
them, and `go.yml` says so in its own header ("This job is a measurement, not a
gate"). `strict_required_status_checks_policy: true` is the rule that costs the
night.

## What one night of N parallel PRs costs

Every push to a PR triggers three workflows — `deviceless` (`--changed`, the
areas the diff touches), `gui`, and `go-port` (not required, but it runs, and
since [#466](https://github.com/MBanucu/freebuff-agent-supervisor/issues/466)
it also narrows to the areas a diff touches except on `go/`, `src/`, the
artifact and `build.sh`). Measured from `gh run list` over the runs of
2026-12-01, before #466 landed:

| workflow | wall clock | notes |
| --- | --- | --- |
| `deviceless` | 176–262 s | a `pull_request` run; docs-only diffs 32–56 s |
| `gui` | 54–59 s | |
| `go-port` | 154–215 s | `FB_TOOL=go/fbgo`, the whole deviceless suite then |

One revision of one PR was about 8 runner-minutes across the three jobs. On the
night of 2026-12-01, four branches that were rebased past each other cost **42
workflow runs** — `issue/460` 12, `issue/461` 12, `issue/463` 9, `issue/472` 9
(`gh run list --limit 100`: run ids 46760679816 onwards). #475 counts eight PRs
against an unchanged tree at "on the order of 36 full CI runs", which is the
right shape: with strict up-to-date checks, the k-th merge invalidates the N−k
PRs still open, so the re-runs are

```text
today, per workflow:  N first runs + N(N-1)/2 re-runs   = N(N+1)/2
queued, per workflow: N merge-group builds, one per entry
both, per merge:      one push-to-main run (3 workflows), unchanged
```

For N = 8: **36 runs per workflow today against 8 queued**, i.e. 108 workflow
runs against 24, before the 8 push-to-main runs both worlds pay.

Two things this document must not hide:

- **A queued run is a fuller run.** `merge_group` has no `GITHUB_BASE_REF`, so
  `--changed` cannot select areas and `deviceless` runs the whole suite: about
  4 minutes, what a push to `main` costs, against the 32–56 s a docs-only PR
  costs today. Fewer, longer runs still win by about 4×, but the margin is not
  the 4.5× the run counts suggest.
- **The queue is serial by configuration.** This repository's PRs almost all
  regenerate `spawn-freebuff-agent` and `docs/cli.md`, so two of them in one
  merge group is a textual conflict on the generated files. `max_entries_to_merge`
  is therefore 1, and `max_entries_to_build` is 1 so the queue does not spend a
  group on PRs ahead of an entry that will merge anyway. Eight PRs are about
  32 minutes of queue, which is what 36 re-runs cost in runner time today.

## The one real risk: the queue owns the branch

While an entry is in the queue, the commit it tests is the PR's head as the
queue captured it. An agent that force-pushes that head mid-queue — which is
exactly what `land`'s retry loop does today — leaves the entry validating
history that will never be merged. This repository has three writers and none
of them knows about the queue:

| writer | what it runs | what it must do |
| --- | --- | --- |
| `finish` (step 5, `src/96-finish.sh:562`) | `git -C "$wt" push -u origin "$branch"`, then `gh pr create` | refuse with `reason=queued` before the push when the branch's PR is in the queue |
| `land` (`src/96-finish.sh:1285–1291`) | `rebase "$name"`, then `git -C "$wt" push --force-with-lease origin "$branch"` | stop replaying and pushing: `gh pr merge` already enqueues on a base that requires a queue ("If required checks have passed, the pull request will be added to the merge queue"), so `land` becomes *enqueue and wait*, and its `behind` retry disappears with the rule that caused it |
| `rebase` (`src/96-finish.sh`, the `# ---- rebase ----` area) | a replay only; it pushes nothing | it is safe as written, but replaying a queued branch is the same break by another name, so it should refuse too |

`finish`'s push is a plain `-u`, not a force, so it *adds* a commit rather than
rewriting one; the queue entry still goes stale, which is why it refuses.

**Detection is one GraphQL call, not a `gh pr view` field.** `gh` 2.106 has no
`isInMergeQueue` in `pr view --json` (it answers `Unknown JSON field:
"isInMergeQueue"`), but the API has it and it answers today:

```text
$ gh api graphql -f query='{ repository(owner:"MBanucu",
    name:"freebuff-agent-supervisor") { pullRequest(number: 474)
    { isInMergeQueue mergeQueueEntry { position state } } } }'
{"pullRequest":{"isInMergeQueue":false,"mergeQueueEntry":null}}
```

**The friction that comes with it: `gh` cannot dequeue.** GitHub's own
documentation says removal is the web UI or the API, "You cannot use GitHub CLI
to remove a pull request from a merge queue". So a queued branch that turns out
to need a change costs a human one click on the PR page before the agent may
push again. That is the price of the decision and it is accepted: a green PR
with a `reason=queued` refusal and one link is a better failure than a night of
hand rebases, and the refusal can name the button.

## The call, not run

`PUT` replaces the whole ruleset, so the body is the current one, echoed back,
with `strict_required_status_checks_policy` set to `false` and the
`merge_queue` rule appended. The merge method stays `SQUASH`, which is what
`land` merges with, and the check timeout is 15 minutes against the jobs'
10-minute `timeout-minutes`.

```bash
gh api --method PUT repos/MBanucu/freebuff-agent-supervisor/rulesets/28076241 --input - <<'JSON'
{
  "name": "main: pull requests only",
  "target": "branch",
  "enforcement": "active",
  "bypass_actors": [],
  "conditions": { "ref_name": { "include": ["refs/heads/main"], "exclude": [] } },
  "rules": [
    { "type": "deletion" },
    { "type": "non_fast_forward" },
    {
      "type": "pull_request",
      "parameters": {
        "required_approving_review_count": 0,
        "dismiss_stale_reviews_on_push": false,
        "required_reviewers": [],
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "required_review_thread_resolution": false,
        "require_extra_approval_for_unattributed_changes": true,
        "allowed_merge_methods": ["merge", "squash", "rebase"]
      }
    },
    {
      "type": "required_status_checks",
      "parameters": {
        "strict_required_status_checks_policy": false,
        "do_not_enforce_on_create": false,
        "required_status_checks": [
          { "context": "deviceless" },
          { "context": "gui" }
        ]
      }
    },
    {
      "type": "merge_queue",
      "parameters": {
        "check_response_timeout_minutes": 15,
        "grouping_strategy": "ALLGREEN",
        "max_entries_to_build": 1,
        "max_entries_to_merge": 1,
        "merge_method": "SQUASH",
        "min_entries_to_merge": 1,
        "min_entries_to_merge_wait_minutes": 0
      }
    }
  ]
}
JSON
```

Order matters: the `merge_group` triggers must land **before** this call. A
queue whose required checks never report is a queue that holds every merge
until `check_response_timeout_minutes` removes the entry.

## What would make us reverse it

- **A merge-group run that cannot fit the check timeout.** The queue run is the
  full suite, and the full suite is already about 4 minutes; if the areas grow
  it past ~8 minutes, serial queue builds become the bottleneck and the answer
  is to teach `deviceless` to diff the merge group's own commits instead of
  widening the timeout.
- **A night that needs the human dequeue more than once.** If queued branches
  routinely need a rewrite, the ownership rule is not enforceable by refusal
  and the queue costs more than it saves.
- **`go-port` becoming required.** It would have to gain `merge_group` too,
  and its full run — for a diff under `go/`, `src/`, the artifact or
  `build.sh`, 154–215 s — would roughly double the queued run.

## Follow-ups

- [#475](https://github.com/MBanucu/freebuff-agent-supervisor/issues/475): add
  `merge_group:` to `.github/workflows/deviceless.yml` and
  `.github/workflows/gui.yml` (not `go.yml`), then the ruleset call above.
- `finish` and `land` gain `reason=queued`, the GraphQL read in the table above,
  and a hint naming the PR page; `land` stops replaying and force-pushing and
  enqueues with `gh pr merge`, with `test/finish.sh` covering the refusal.
- Nothing here changes the CLI's observable surface until that follow-up: no
  new flag, no new `key=value` line, no new exit code.
