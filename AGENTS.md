# AGENTS.md

Rules for anyone — agent or person — changing this repository.

## One implementation

`go/supd` is the tool. The bash CLI, its `src/` parts, the concatenated
artifact, the HTML dashboard and the `fbgo` spike were deleted in #606. Do not
add a second implementation, a shell wrapper or a generated artifact.

## Git is not a feature

No code in this repository may invoke `git`. Branches, worktrees, commits,
rebases and pull requests belong to the agent or to a person. A change that
needs git is not a change to this tool.

## Checks

Agents run the suite on CI, not on the phone: push the branch, open the pull
request early (a draft is fine), read `gh pr checks NAME --watch` and fix what
it reports. A re-run is another push.

Locally, the gate is:

```bash
cd go
gofmt -l .        # must print nothing
go vet ./...
go test ./...
```

The `deviceless` job runs `go test ./...`; the `gui` job (a required check name
left over from the deleted dashboard) runs `gofmt` and `go vet`. Both answer a
merge-queue build.

To look at the running phone, unlock it from the host with `phone-unlock` from
the phone-tools suite; `phone-unlock --check` only reports whether the keyguard
is showing.

## Conventions

- One verb, one file section in `go/supd/verbs.go`; the daemon dispatch is in
  `go/supd/daemon.go`.
- State lives in the root: `.supd.pid`, `.supd.lock`, `.supd.sock`,
  `.supd.sessions`, `.supd.log`, `.supd.refusal`, `.supd-events.jsonl`, and the
  dashboard's `.supd-tls.crt` / `.supd-tls.key`. Do not add a per-session file
  inside a checkout the tool does not own.
- The client is `freebuff`; tmux is the pane. A verb that starts or stops a
  session goes through the daemon, never around it.
- Tests use the fake tmux in `go/supd/roundtrip_test.go`; a test that needs a
  checkout may create one with `git init` as a fixture, but production code may
  not call git.
- Commit style: `type: sentence (#issue)`. No AI attribution, no
  `Co-Authored-By` trailer.
- A behaviour change carries a `changelog.d/<issue>.md` fragment; render the
  changelog with `scripts/changelog.sh` into `CHANGELOG.md` between the
  markers.

## Vision

`VISION.md` is a person's file. A change to it takes the `vision` label and a
person merges it; a normal pull request does not edit it.

## Code standards

Follow these standards on every edit, refactor, and new file. Prioritize
readability, explicit intent, and minimal cognitive load over cleverness.

### 1. Meaningful Names

**Do:**
- Use intention-revealing, pronounceable, searchable names that explain *why* something exists and *what* it holds or does.
- Name classes and objects with nouns (`InvoiceParser`) and functions with verbs (`calculateTotal`, `isEligible`).
- Pick one term per concept and use it consistently across the repository (e.g., use `fetch` everywhere rather than mixing `fetch`, `retrieve`, and `get`).
- Match name length to scope: short names are fine in tiny scopes; longer, more descriptive names belong in wider scopes.

**Don't:**
- Use single-letter names outside trivial loop counters or standard math/coordinate conventions.
- Use cryptic abbreviations, encodings, or type prefixes (no Hungarian notation).
- Append meaningless noise words (`Data`, `Info`, `Manager`, `Helper`, `Util`) that fail to distinguish one abstraction from another.

### 2. Functions

**Do:**
- Keep functions small, focused on a single responsibility, and operating at one level of abstraction.
- Limit parameters to 0–2; group 3 or more related arguments into a named options/parameter object.
- Separate commands (mutate state) from queries (return a value).
- Flatten control flow using guard clauses and early returns.

**Don't:**
- Pass boolean flag arguments to switch behavior inside a function—split it into two clearly named functions instead.
- Hide temporal coupling or unexpected side effects inside functions whose names imply a pure read or check.
- Nest loops and conditionals deeply when extracting a named helper clarifies the logic.

### 3. Comments

**Do:**
- Express intent through clear naming and code structure before reaching for a comment.
- Write comments only to explain *why*—business rules, non-obvious invariants, intentional workarounds, or warnings about subtle consequences.
- Update or delete affected comments immediately whenever you modify adjacent code.

**Don't:**
- Narrate *what* self-evident code is doing (e.g., `// increment index` or `// return user`).
- Leave commented-out dead code in the repository—rely on version control instead.
- Add noisy banner dividers, closing-brace labels, or change-log headers.

### 4. Formatting & File Organization

**Do:**
- Strictly follow the repository's existing linter, formatter, and style conventions.
- Structure files top-down like a newspaper: high-level public entry points first, supporting details and helpers below.
- Keep conceptually related declarations and callers vertically close; declare variables close to their first use.

**Don't:**
- Mix unrelated reformatting into functional diffs.
- Grow monolithic "god files" when clear module boundaries belong in separate files.

### 5. Error Handling

**Do:**
- Fail fast with explicit, context-rich exceptions or typed error results (`Result` / `Option`).
- Separate core business logic from error-handling and retry boilerplate.
- Define clear error boundaries and handle recovery at the appropriate architectural layer.

**Don't:**
- Swallow errors with empty `catch` blocks or silently fall back without explicit justification.
- Return `null` (or force callers to pass `null`) when an empty collection, Null Object, typed result, or explicit error prevents defensive null checks everywhere.

### 6. Classes, Data & Third-Party Boundaries

**Do:**
- Keep classes small and cohesive around a single reason to change (Single Responsibility Principle) with minimal instance state.
- Distinguish pure data structures (expose data, minimal behavior) from objects (hide data, expose behavior).
- Wrap third-party libraries and external APIs behind thin local adapters so vendor changes stay isolated.

**Don't:**
- Chain calls across object internals (`a.getB().getC().run()`); respect the Law of Demeter.
- Leak raw third-party SDK types across core domain logic.
- Expose unnecessary getters and setters that turn encapsulated objects into mutable global state.

### 7. Unit Tests

**Do:**
- Hold test code to the same readability and maintainability standards as production code.
- Keep tests **F.I.R.S.T.**: Fast, Independent, Repeatable, Self-Validating, and Timely.
- Structure tests clearly (Arrange–Act–Assert) and focus each test case on one logical behavior.

**Don't:**
- Couple tests to private implementation details instead of observable behavior.
- Share mutable state or execution-order dependencies across test cases.
- Skip boundary conditions, invalid inputs, and error paths.

### 8. Refactoring & Emergence (Boy Scout Rule)

**Do:**
- Leave every file you touch slightly cleaner than you found it, while staying within the task's blast radius.
- Remove true knowledge duplication (DRY) and keep abstractions minimal (YAGNI).
- Run existing tests and linters after every refactor to verify behavior is preserved.

**Don't:**
- Introduce speculative abstractions or design patterns for one-off logic.
- Perform sweeping, unrequested refactors outside the scope of the current task.
- Leave behind unused imports, dead variables, TODO placeholders, or temporary debug logging.
