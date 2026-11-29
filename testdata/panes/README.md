# Captured pane fixtures

Real captures from Freebuff 0.2.38, taken on 2026-11-28 on a Linux phone. The
suite serves each file to the fake tmux unchanged, so the classifier reads the
same bytes a session would draw. A capture is trimmed to the frame that was on
screen and redacted as noted; nothing in these files was invented, and none
contains a prompt, a real home path, a token or an account identifier.

| File | What produced it | Trimmed / redacted |
| --- | --- | --- |
| `startup-announcement.pane` | `freebuff --cwd <subdir>` in a git repository, at 120x40, while the TUI drew its subdirectory notice and logo | Removed the welcome panel and the resting prompt below it; replaced the absolute home path with `~/projects/example/.worktrees/demo` |
| `login-announcement.pane` | The same 0.2.38 binary started with a throwaway `HOME`, at 100x40, before any login | Trimmed to the logo and the login line; no account was created or used |
| `shutdown-frame.pane` | `/exit` typed at the resting prompt of a scratch session, captured with tmux `remain-on-exit` after the process exited | Replaced the real conversation id in the `--continue` line with a fixed placeholder |

None of these frames matches the idle, busy, refusal or protected rules, so
`status` reports `state=unknown` with rule `no-rule-matched`. The retry banner
already in `test/lib.sh` is not repeated here: it is recognised by the
protected-window rule, so it would not be an unknown fixture. A live
rate-limit frame that escapes that vocabulary was not reproducible without
driving an authenticated session, which this deviceless suite must never do.

When the TUI changes, replace these with fresh captures and say which release
they came from in the same row.
