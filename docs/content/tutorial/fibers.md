# 13. Concurrency with fibers

A *fiber* is a lightweight concurrent task that runs an `IO` alongside its
parent. `fp.effects.async_runtime` enforces **structured concurrency**: a child
fiber can never outlive the scope that started it. When a parent finishes or
fails, the runtime cancels any still-running children and waits for their
finalizers before completing the parent.

By default on 64-bit Linux, `run` schedules ready fibers in parallel on a
work-stealing thread pool. On single-core machines, macOS, or deterministic
tests, it runs fibers one turn at a time on the current thread
([chapter 14](running.md)). Every example in this chapter produces the exact
same output on both profiles.

Because a fiber can resume on a different worker thread, every `IO` callback
must own its state. Plain functions work directly; closures that capture local
stack references are rejected at compile time. When a step needs a value from
earlier in the program—like a child `Fiber` handle—hold it in a small struct
implementing `OnceUnary`.

## Start a fiber, then join or cancel it

`io.start()` returns an `IO[Fiber[T, E], E]`. Running it spawns `io` as a child
fiber with the same error type `E` and gives you its handle. Calling
`fiber^.join()` consumes the handle, waits until the child and all of its
cleanup have finished, and hands you the child's `Outcome[T, E]` as a regular
value. A child failure doesn't automatically fail the parent—you inspect the
`Outcome` and decide how to respond.

<!-- example: docs/examples/async_fibers.mojo -->

In the first program, `IO[Int, Int].pure(6).map(times_seven)` runs on a child
fiber, `Join` waits for it, and `TakeValue` unwraps the success to print
`joined: 42`.

`fiber.cancel()` borrows the handle, requests cancellation, and waits (itself
uncancelably) for the child to finish. If you only want to send the signal
without waiting, call `fiber.request_cancel()`. In `cancel_running`, the child
signals a `Deferred` (`started`) and then blocks in `IO.never()` under a
`guarantee` finalizer. `CancelOnceStarted` waits on `started` before canceling.
That step matters: a fiber canceled before its very first step never starts at
all, so its finalizers never run. Here, the child is already inside its
`guarantee`, so `child cleanup ran` prints, the follow-up `join()` returns a
canceled outcome, and the program prints `canceled: True`.

When you want to unwrap a child straight into a plain value instead of handling
`Outcome` by hand, pick one of the shorthand joins:

| Join | Child succeeded | Child failed | Child was canceled |
|---|---|---|---|
| `join()` | `Outcome` holding the value | `Outcome` holding the failure | Absent `Outcome` |
| `join_with(fallback)` | The value | Fails with the child's errors | Runs `fallback` |
| `join_with_never()` | The value | Fails with the child's errors | Waits until the joiner is canceled |
| `join_with_unit()` (for `T = NoneType`) | `None` | Fails with the child's errors | `None` |

Dropping a `Fiber` handle neither cancels nor detaches the child—it keeps
running until it finishes or its owner finishes, and an unjoined child never
changes its owner's outcome. (A fiber trying to join its own handle aborts.)

## Report a failure that nobody joins

Every fiber failure is either joined or reported, exactly once. As soon as
nothing can join a child anymore—either when you drop its handle or, if it's
still running, when it finishes—the runtime reports any failure and drops any
unjoined success. `IORuntimeConfig.reporter` is a plain function taking one
formatted message line; by default it writes to `stderr`, and setting
`report_unhandled_fiber_errors = False` disables it.

<!-- example: docs/examples/fibers_unjoined.mojo -->

Here the child fails with `"disk full"` and signals `failed` inside its
`guarantee` finalizer so the parent knows the failure happened.
`DropAfterFailure` drops the fiber handle without joining and waits on
`failed`. When the parent ends, nobody can join that failure, so `print_report`
receives `unhandled fiber failure: disk full`—while the parent's own outcome
stays `owner: ok 1`.

Reports always run before `run` returns because the parent waits for all of its
children. Your reporter can be called from any worker thread—and concurrently
from several threads on `work_stealing`—so make sure it's thread-safe. If `E`
implements `Writable`, the line lists the errors separated by `; `; otherwise
it prints their count and type. Failures that also recorded cancellation end
with ` (canceled)`.

## Run two programs at once with both

`a.both(b)` runs both programs concurrently as fibers and produces
`IO[Tuple[T, U], E]` once both succeed. In `async_fibers.mojo`, the two sides
produce `20` and `22`, and `add_pair` prints `both: 42`.

If either side fails or cancels, `both` cancels the other side, waits for its
cleanup, and fails—listing the left side's errors before the right side's.
Canceling the sibling does not mark the failure as canceled, so
`handle_error_with` can still recover it, matching Cats Effect. Both sides must
share the error type `E`, while their value types can differ and can be
move-only.

## Take the first result with race

`a.race(b)` starts both sides as fibers and returns `IO[RaceResult[T, U], E]`
for the first side that finishes with a value or failure (not
cancellation-only). `RaceResult` is a `Choice` of `Left[T]` and `Right[U]`, so
you can tell which side won even when `T` and `U` are the same type. Before
returning, `race` cancels and drains the losing side. A losing success is
discarded; a losing failure is kept, making the race fail with the loser's
errors appended after any winner errors. Note that a failure can win—`race`
picks the first completed outcome, not the first success.

In `async_fibers.mojo`, the left side sleeps 1 ms and returns `1`, while the
right side is `IO[Int, Int].never()`. Left wins (`left won the race: True`) and
the right side is canceled and drained.

When both sides finish at nearly the same instant, the profile decides the
winner: `current_thread` reports the left side, while `work_stealing` reports
whichever worker finishes first. If one side cancels, `race` waits for the
other side. Need a different policy? `race_first` returns the first terminal
outcome *including* cancellation, and `race_pair` returns the winner's outcome
alongside the loser's `Fiber` handle so you can join or cancel it yourself.

## Bound a program with a timeout

`io.timeout_to(duration, fallback)` runs `io` on a fiber against a deadline
starting when the timeout enters. If the deadline expires first, it requests
cancellation of `io` and waits for it to finish. If `io` still produces a value
or failure while winding down, that outcome wins; `fallback` runs only if `io`
finishes canceled. Use `io.timeout(duration, error)` when you just want to fail
with `error` on timeout.

<!-- example: docs/examples/fibers_timeout.mojo -->

Each timeout above allows 20 ms:

- `IO[Int, String].pure(7)` finishes immediately, so it keeps `7` and drops the
  unused fallback.
- `IO.never()` is still waiting at 20 ms, gets canceled, and runs the fallback
  to return `-1`.
- The third program uses `timeout` with `"lookup timed out"`, failing with that
  message.

The fallback must match the source's value and error types. It never starts
while the source is draining, and it is skipped if the source's cleanup fails
or the outer fiber is canceled. Because a deadline only *requests*
cancellation, it still waits for masked work and finalizers. If you want the
deadline to win even when masked work in `io` finishes with a value, use
`timeout_after(duration, fallback)` instead—once the timer fires, it waits for
drain and then always runs `fallback`.

## Process a collection concurrently

`par_traverse(source, f)` (from `fp.algebra`) builds an `IO` for each element
and runs all of them concurrently as child fibers; `par_sequence(programs)`
does the same for a collection of `IO`s you already built. Both infer the
`Async[E]` family from the callback's return type.

<!-- example: docs/examples/async_par_traverse.mojo -->

`square_later` yields once (`cede`) before squaring, so fibers finish out of
order—yet results always come back in source order (`squares: 1 4 9 16`). Note
that `f` itself runs on the calling fiber in source order as tasks are spawned.
`par_traverse_n(2, ...)` caps concurrency at two fibers at a time (`bounded: 25
36 49`), launching the next item as soon as a slot opens. `par_sequence` prints
`sequenced: 10 20`.

At the first failed or canceled child, all other running children are canceled
and drained (cleanup included) before the program finishes, and the failure
collects every error observed so far in element order. Elements not yet pulled
from the source never start—above, `reject_odd` fails on `3` alone. An empty
source succeeds immediately with an empty list and starts zero fibers.

The last line shows the other `par_traverse` overload: when your callback
returns a `Result` instead of an `IO`, it performs error-accumulating
validation—starting no fibers and collecting both `-3` and `-5`.

## Keep fibers alive past a scope with a supervisor

Normally a child fiber belongs to the fiber that called `start()`. When a fiber
needs to outlive its starter—for example, a background worker spawned inside a
request handler—wrap the enclosing scope in `Supervisor[E].scoped(body)`. It
lends `body` a `Supervisor`, and `supervisor.supervise(io)` spawns fibers owned
by the supervisor instead. When `body` finishes, a masked release cancels any
still-running supervised fibers and waits for them (pass
`await_on_release=True` to wait for them to finish naturally instead of
canceling).

In `async_fibers.mojo`, `SuperviseAndJoin` supervises
`IO[Int, Int].pure(6).map(times_seven)` and joins it (`supervised: 42`). Copies
of a `Supervisor` share the same handle, so any fiber holding a copy can
supervise tasks. Release closes the supervisor before draining—any `supervise`
call after release starts returns an already-canceled fiber whose `IO` never
runs.

## Share state between fibers

When fibers need to coordinate or share mutable state, use the runtime's
synchronized primitives. Every operation returns an `IO` that runs when
reached, and copying a `Ref`, `Deferred`, `Queue`, or `Semaphore` gives you
another handle to the exact same underlying state.

<!-- example: docs/examples/async_coordination.mojo -->

- **`Ref(value)`** is a shared mutable cell. Updates run once under the cell's
  lock and never suspend, making them atomic across fibers. In `counted`, two
  fibers run `update(increment)` via `both` and read `counter: 2`. Updates
  can't raise (a raising update would drop the moved state). `get`,
  `get_and_update`, and `update_and_get` copy the value; `set`, `get_and_set`,
  `update`, `modify`, and `inspect` work with move-only state too.
- **`Deferred[T]()`** is a write-once promise. `complete(value)` returns `True`
  if your write won and `False` if it was already completed. `get()` suspends
  until a value arrives, giving each waiting reader its own copy (`T` must be
  `Copyable`). In `awaited`, both readers receive `42`, totaling `84`.
- **`Queue[T](capacity)`** is a bounded FIFO queue. `offer` waits for space and
  `take` waits for an item; `try_offer` and `try_take` return immediately. With
  capacity `2`, the producer in `queued` pauses when full, and items still come
  out in order (`queue: 1 2 3 4`). Move-only items work directly.
- **`Semaphore(permits)`** controls concurrency limits with permits.
  `with_permit(program)` acquires a permit (cancelable while waiting), runs
  `program`, and always releases the permit on success, failure, or
  cancellation. Above, it prints `with permit: 7` and `permits after: 1`.

`Queue` always preserves FIFO item order, and every `Deferred` reader receives
the value, while the wakeup order among multiple waiting fibers is unspecified.
Callbacks passed to these primitives follow the `IO` rule (plain functions or
owned library callables). Keep callbacks inside `Ref.update` or `modify` quick,
and never touch the same `Ref` again from inside its own callback.

## Share only what may cross threads

On `work_stealing`, a fiber can pause on one worker thread and resume on
another—so every value the runtime stores (`IO` callbacks and values,
in-flight fiber state, pending `Outcome`s, and anything inside a `Ref`,
`Deferred`, or `Queue`) may move across threads, run there, and be destroyed
there. Plain owned values like `Int`, `String`, `List`, and structs built from
them are safe.

Because Mojo doesn't have `Send`/`Sync` traits yet, `fp_mojo` checks what
compile-time reflection can inspect: if a struct's fields reach a raw or
borrowed `Pointer` without conforming to `ThreadTransferable` (from
`fp.effects`), the build rejects it. Implementing `ThreadTransferable` tells
the compiler you've synchronized access yourself. For a stricter opt-in check
that also rejects bare `ArcPointer` fields outside a conforming struct, call
`assert_thread_transferable[T]()`.

<!-- example: docs/examples/async_thread_safety.mojo -->

Above, `Counter` wraps an `ArcPointer[Atomic[Int]]` and conforms to
`ThreadTransferable` because every read and write is atomic. One thousand
fibers increment it to `1000`, matching the `Ref` version right next to it.
(By contrast, putting an `ArcPointer` around plain mutable data would be a
data race: the reference count is atomic, not the payload.)

Treat both checks as guardrails, not formal proofs—reflection can't inspect
values inside closures, `Dict`s, `Variant`s, `Tuple`s, or `OwnedPointer`s. Read
the full contract in the
[async runtime guide](../guides/async-runtime.md#share-state-across-threads).

## Write concurrent code generic over the family

Everything in this chapter is available directly on `IO`, but generic code can
ask for just the async capabilities it actually needs—just as
[chapter 11](capabilities.md) asks for `Ask` or `Stateful`. Each capability is
a compile-time dictionary forwarding to the underlying operation:

| Capability | Operations |
|---|---|
| `Spawn` | `start[I]`, `join[I, T]`, `cancel[I, T]`, `never[I, A]`, `cede[I]`, `background[I]` |
| `Concurrent` | `make_ref[I]`, `get_ref[I, T]`, `set_ref[I]`, `update_ref[I]`, `modify_ref[I, A]`, `make_deferred[I, T]`, `complete_deferred[I]`, `get_deferred[I, T]` |
| `Timing` | `monotonic[I]()`, `real_time[I]()`, `timed[I](program)` |
| `Temporal` | `sleep[I]`, `timeout_to[I]`, `timeout_after[I]`, `timeout[I]`, `delay_by[I]`, `and_wait[I]` |

`Async[E]` implements all four for `IO[T, E]`. Synchronous `SyncIO[E]`
implements `Timing` and none of the others, because it can't spawn fibers or
suspend. A function written `def f[I: Spawn & Temporal](...)` works with any
provider implementing both and rejects anything missing one at compile time.

<!-- example: docs/examples/async_capabilities.mojo -->

That example sets `A = Async[Int]` and exercises each capability: `make_ref[A](41)`
and `BumpThenRead` increment and read `ref: 42`, `start[A]` + `join[A, Int]`
give `joined: 7`, `timed[A](sleep[A](...))` measures a 5 ms sleep on the
monotonic clock, and `real_time[A]()` reads the wall clock from
[chapter 12](io.md). Generic functions express their type constraints in
`where` clauses using each provider's associated types—see the
[async runtime guide](../guides/async-runtime.md#write-programs-generic-over-the-family)
for the complete capability list, including `Defer`, `Raise`, `Cancel`,
`Blocking`, and `EvalOn`.

## Where to go next

Continue with [running and testing async programs](running.md).
