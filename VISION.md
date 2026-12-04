# Vision

What this project is for, in one page. A person sets the direction here;
everything below this file — code, docs, tests, CI — is the supervisor's own to
improve.

> A person starts an agent and can then walk away knowing three things: the work
> is isolated, the evidence of what happened survives the session, and nothing
> was done behind their back.

`supd` is the layer between a person (or a loop, like
[`fb-team`](https://github.com/MBanucu/freebuff-team)) and Freebuff's terminal
client. It owns the things the client deliberately does not: a session that can
be inspected and steered, the account's slots and the spacing between launches,
and a result that can be read by a script hours later. What the agent does with
the files it edits is the agent's own work.

## What the supervisor is trying to be

1. **Isolation is absolute.** One session, one working directory named by the
   caller. A launch does not modify that directory, and a session that dies
   leaves its evidence behind rather than cleaning up after itself.
2. **Evidence beats inference.** A session's state is what the daemon recorded,
   and the pane is the evidence behind it. `unknown` is a real answer when no
   rule matches; "probably running" is never reported as fact.
3. **The vendor's limits are facts.** Hours, strikes, the concurrent-session
   cap and the client's refusals are the account's, not the tool's. The tool
   backs off, names the sentence it read, and never retries into a window the
   vendor has already closed.
4. **Claimed spacing must be measured.** A precaution that no observation
   supports is a cost pretending to be safety: the launch gap stays a flag with
   a default, not a rule, and its documentation says what was and was not
   measured.
5. **Scriptable first.** Every command answers in lines a shell can parse and
   `--json` where an object is useful; the human table is a rendering of the
   same read, not a second implementation. Exit codes are the contract CI and
   the loops depend on.
6. **One binary, copied in.** The tool ships as one static `supd` binary plus
   `tmux` and the client — no download step, no package manager, no database,
   no JSON helper, and it has to be as usable on a Termux install as on a
   server. The singleton that owns the machine's sessions is that same binary,
   not a second program: starting a session goes through it, so two loops on
   one phone queue instead of racing for the vendor's slots.
   [ADR 0004](docs/adr/0004-one-binary-daemon.md) records the one-binary
   decision.
7. **It never decides for the person.** The supervisor does not alter the
   caller's files, send anything the caller did not ask for, or choose what the
   agent should work on.

## How improvement is judged

A change that either:

- makes a documented check pass that did not before,
- makes the code or a doc true again after it drifted, or
- adds a capability the list above names, with a test that would fail without
  it.

The suite is the evidence. This project's agents open a change and let CI run
it; a green local run on one phone is not the same claim. A change that only
moves code around is not an improvement unless a principle above needs it.

## What the supervisor must never do

- Invent a vendor policy, a limit or a threshold. If a number is not measured,
  the documentation says so.
- Report a session as finished when it cannot show why.
- Stop, kill or delete something the calling person did not ask it to.
- Type into a session that is on a refusal, or retry a refusal it just read.
- Add a runtime dependency, a second shipped file or a JSON helper. The daemon
  is the one binary, not a second thing to install.
- Hide a failure in a log line no reader prints.

## How the vision changes

A person edits this file. The supervisor's own agents may propose a change in an
issue with evidence, but a vision change is a person's to accept. Nothing has to
restart when this file changes: the next agent reads it from the current tree.

## What is deliberately out of scope

- A general multi-agent framework or a scheduler service. This is one supervisor
  with a fixed set of commands, and a caller that wants a team builds it on top.
- Hosting, accounts or a control plane. Sessions belong to one machine, and
  their state is files beside the working directory.
- A GUI-first product. `GET /status` serves an existing read; it is not the
  interface.
- Deciding what work is worth doing. Choosing what to work on is the caller's
  job; the supervisor runs the session it was given, well and honestly.
