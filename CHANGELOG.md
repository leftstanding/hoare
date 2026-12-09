# Changelog

## 0.5.0 (2026-12-09)

### Changed

- `Hoare.Transition.discharge/3`'s commit answers with the context the run
  ends on, not the record, so a commit can return more than where it arrived.
- `Hoare.Transition.position/2` is public: the no-op rule every commit shares.

### Fixed

- A transition whose `to` is also a `from` runs its body; it used to converge
  without committing, since every record it leaves is already in `to`.

### Added

- `Hoare.Decision`: a transition over an event-sourced subject, committed as
  a conditional append to a `Sourced` store; needs the optional `sourced`
  dependency. Reads its slices, matches `from` on the subject, runs the
  guards, folds the decided events and asserts `to` before appending; a
  competing append refreshes and checks again, then `{:error, :contended}`.
- `transition/0` on `use Hoare.Intake`, so `Hoare.Graph` reads intakes.
- `Hoare.Transition.explain/2`: `from`, then every guard's verdict, past a
  failing one; `explain/1` on `use Hoare.Transition`, `Hoare.Intake` and
  `Hoare.Decision`.
- `Hoare.Decision.Case`: given / when / then for decisions on a fresh
  in-memory `Sourced` store per test; `decided/2` answers with the appended
  events' data or the refusal.
- `Hoare.Decision.read/3`: the decision's slices read into the context, for
  the pure `check/1` and `explain/1` it injects alongside `read/2`.
- `Hoare.Result.map/2`.
- `Hoare.Store.journal/4`, optional: told inside the commit's transaction of
  every move, `{from, via, to, record}`, after `to` is asserted; an error fails
  the commit. Not told when a run converges or an intake replays.
  `Hoare.Store.journal/5` calls it when the store defines it.
- `via` on `%Hoare.Transition{}`: the declaring module, set by
  `use Hoare.Transition` and `use Hoare.Intake`; `nil` when built by hand.
- `Hoare.Store.Memory.journaled/0`.
- `Hoare.Graph.candidates/2`: the transitions whose `from` a record is in,
  guards unrun, and `Hoare.Graph.available/2`: those whose whole check passes,
  on the context the caller builds per transition.

## 0.4.0 (2026-09-25)

### Breaking

- `Hoare.Store` gains `read_by/3`, a preloaded read by natural key. An
  `Ecto.Repo` satisfies it with `get_by/2`; `Hoare.Store.Memory` scans what
  the process holds.

### Added

- `Hoare.Intake`: a transition whose subject changes, committed by natural
  key. `from` is a state of the payload, an untagged state over the incoming
  map, so validation becomes the precondition rather than a step before it
  and the way in appears on the graph. `key` and `identity` name witnesses of
  the payload state: the key locks and reads, identity tells a replay from a
  collision. Nothing under the key runs the body and asserts `to` on what it
  created; a row matching identity converges as `{:ok, record}`, or
  `{:error, :already_exists}` when an effect must be undone; a row that does
  not match is `{:error, :conflict}`.
- `Hoare.Transition.discharge/3`: the guards, the effects and a given commit,
  with the undo and `stranded` cascade around them. `run/4` is it with
  `commit/5`; `Hoare.Intake` passes its own.

## 0.3.1 (2026-09-23)

### Fixed

- `Hoare.State.tag/1` and `preloads/1` wait for a state module the compiler
  has not reached yet (`Code.ensure_compiled!/1`), so a module attribute may
  ask a transition for its `from_statuses/0`.

## 0.3.0 (2026-09-23)

### Added

- Untagged states: a state that declares no `status:` *is* its properties, and
  they alone decide whether the record is in it. `match/2` runs them without a
  tag check; `match_any/2` decides by tag where one matches and otherwise
  tries the untagged states in declared order; the commit positions an
  untagged state by a full match and writes no tag, so the body's own writes
  are the move, with `to` asserted on the re-read all the same.
- `field:` on a state: the tag is read from the named column rather than
  `:status`.
- `Hoare.State.tag/1`, `{field, value}` or `nil`.
- `Hoare.State.classify/2`: the one state of a list the record is in, else
  `:unclassified` or `{:ambiguous, states}`. Exhaustive and exclusive, made
  executable; run it over the rows before moving a writer onto a transition.
- A module declaring states with `defstate/3` gains `all/0`, in declared
  order, and `classify/1` over them.
- `Hoare.Graph.leaving/2` and `entering/2`.

### Changed

- `status/0`, `field/0` and `missing/0` are optional `Hoare.State` callbacks;
  an untagged state defines none of them.
- `Hoare.Transition.from_statuses/1` returns the tag values of the tagged
  `from` states and skips the untagged ones.

## 0.2.0 (2026-09-21)

### Breaking

- `Hoare.Store`: `fetch/2` is replaced by `read/3`, which takes the preloads
  the commit needs.
- The commit re-reads the record with the transition's preloads and runs the
  whole check on it under the lock, properties and guards, not the status
  alone. Guards therefore run twice and must be functions of the context. The
  body receives the re-checked context, the status is written on the record
  just read, and `to` is asserted on a second read rather than on what the
  caller loaded.

### Added

- `preloads/0` on `Hoare.State` (optional) and `preloads` on
  `Hoare.Transition`; `Hoare.Transition.preloads/1` is the one list the
  caller's fetch and the commit's read share.
- `stranded` on a transition: told when a run fails after a bare effect.
- `Hoare.Transition.commit_error/0` and `error/1` types; `from_statuses/1`.
- `use Hoare.State` and `Hoare.State.defstate/3`, which declares several
  states in one module; `:missing` defaults to `:not_<status>` and the
  struct's type is `t/0`.
- `use Hoare.Transition`: the declaration as a module, with `transition/0`,
  `check/1`, `run/3`, `preloads/0` and `from_statuses/0`.
- `Hoare.Result.ensure/2` lifts a predicate into an arrow.
- `Hoare.Graph`: edges, states and a Mermaid diagram from transition modules.
- `Hoare.Store.Memory`: a process-local store for tests.
- `.formatter.exs` exports `defstate` without parentheses.

### Fixed

- An undo that fails no longer stops the older undos from running; the first
  failure is raised once all have had their turn.

## 0.1.0 (2026-09-20)

Initial release.

- `Hoare.State`: a behaviour naming the status that tags a record, the reason
  when it does not, and the properties that refine it into a struct of
  witnesses; `match/2` and `match_any/2` build that struct or say why not.
- `Hoare.Transition`: `from` and `to` states, guards and effects composed as
  Kleisli arrows; `run/4` checks, performs the effects, then commits through
  the store in one locked transaction with a `from` re-check and a `to`
  assertion. Bare effects are idempotent and retried by re-running; effects
  paired with an undo are reverted newest first when anything after them
  fails. A record already in `to` converges only when every completed effect
  was bare.
- `Hoare.Store`: the three operations the commit needs, `transact_with_lock/2`,
  `fetch/2` and `update/1`.
- `Hoare.Result`: `bind/2`, `kleisli/1`, `tap_ok/2`, `tap_error/2`,
  `map_error/2` over tagged tuples.
