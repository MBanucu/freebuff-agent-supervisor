# Checks for the shared suite lock in test/lib.sh (#160). Both runners take it;
# this area exercises the helpers with a lock directory of its own, so it never
# contends with the suite it is running inside.

lockdir="$TMP/suite-lock"
lock="$lockdir/fb-supervisor-suite.lock"
mkdir -p "$lockdir"
export FB_SUITE_LOCK_DIR="$lockdir"

# The header names the machine, so a timeout further down is attributable to it.
machine=$(suite_load)
check contains "$machine" ' on '
check contains "$machine" ' cpus'

# A free lock is taken, the pid file names this shell, and taking it twice does
# not start a second wait or a second owner.
SUITE_LOCK_HELD=0
check suite_lock_acquire 'test suite'
check test -d "$lock"
check test "$(cat "$lock/pid" 2>/dev/null)" = "$$"
check test "$SUITE_LOCK_HELD" -eq 1
check suite_lock_acquire 'test suite'
check test "$(cat "$lock/pid" 2>/dev/null)" = "$$"

# Releasing removes it once, and the release of an unheld lock is a no-op.
check suite_lock_release
check test ! -d "$lock"
check test "$SUITE_LOCK_HELD" -eq 0
check suite_lock_release
check test ! -d "$lock"

# A live holder is waited for and named, and the wait gives up on the cap rather
# than hanging a suite forever. The holder is the real sleep, found before any
# area put a fake sleep on PATH, and the output goes to a file rather than a
# command substitution: a subshell would take the lock the parent then believes
# it does not hold.
"$REAL_SLEEP" 60 &
holder=$!
mkdir -p "$lock"
printf '%s\n' "$holder" >"$lock/pid"
FB_SUITE_LOCK_WAIT=0 suite_lock_acquire 'test suite' 2>"$lockdir/waited.err" || true
waited=$(cat "$lockdir/waited.err")
check contains "$waited" "waiting for another suite (pid $holder)"
check contains "$waited" 'after 0s; running anyway'
check test "$SUITE_LOCK_HELD" -eq 0
check test "$(cat "$lock/pid" 2>/dev/null)" = "$holder"

# --no-wait says who holds it and runs beside them without taking the lock.
FB_SUITE_LOCK_WAIT=0 suite_lock_acquire 'test suite' --no-wait \
    2>"$lockdir/beside.err" || true
beside=$(cat "$lockdir/beside.err")
check contains "$beside" "another suite is running (pid $holder); not waiting"
check test "$SUITE_LOCK_HELD" -eq 0
check test "$(cat "$lock/pid" 2>/dev/null)" = "$holder"

# A holder that was killed outright is reclaimed instead of blocking the next
# run, which is the case a lock file with no owner would turn into a deadlock.
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
check suite_lock_acquire 'test suite'
check test "$(cat "$lock/pid" 2>/dev/null)" = "$$"
check test "$SUITE_LOCK_HELD" -eq 1

# A holder only removes the lock it owns: a suite that outlived its lock must
# not delete the one a later run has taken.
printf '999999\n' >"$lock/pid"
check suite_lock_release
check test -d "$lock"
check test "$(cat "$lock/pid" 2>/dev/null)" = "999999"
rm -rf "$lock"
SUITE_LOCK_HELD=0

# A path that is not a lock is not a holder (#289). A file where the directory
# should be is replaced, and no line claims a suite is running.
: >"$lock"
suite_lock_acquire 'test suite' 2>"$lockdir/file.err"
check test -d "$lock"
check test "$(cat "$lock/pid" 2>/dev/null)" = "$$"
check test ! -s "$lockdir/file.err"
check suite_lock_release

# A parent that does not exist is created, not reported as a holder.
FB_SUITE_LOCK_DIR="$lockdir/deep/nest" suite_lock_acquire 'test suite' \
    2>"$lockdir/deep.err"
check test -d "$lockdir/deep/nest/fb-supervisor-suite.lock"
check test "$(cat "$lockdir/deep/nest/fb-supervisor-suite.lock/pid" 2>/dev/null)" = "$$"
check test ! -s "$lockdir/deep.err"
check suite_lock_release

# A directory with no pid is a holder that died between mkdir and its own pid
# write: taken at once, with no wait line, even in wait mode.
mkdir -p "$lock"
FB_SUITE_LOCK_WAIT=0 suite_lock_acquire 'test suite' 2>"$lockdir/empty.err"
check test "$(cat "$lock/pid" 2>/dev/null)" = "$$"
check test ! -s "$lockdir/empty.err"
check suite_lock_release

# A path that cannot become a directory says so and runs unguarded, instead of
# naming a pid it does not have.
: >"$lockdir/afile"
FB_SUITE_LOCK_DIR="$lockdir/afile/lock" suite_lock_acquire 'test suite' \
    --no-wait 2>"$lockdir/notdir.err"
check contains "$(cat "$lockdir/notdir.err")" \
    "the lock path is not a directory ($lockdir/afile/lock/fb-supervisor-suite.lock); running unguarded"
check test "$SUITE_LOCK_HELD" -eq 0
rm -f "$lockdir/afile"

unset FB_SUITE_LOCK_DIR
