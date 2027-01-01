# 12. Programs with IO

An `IO[T, E]` from `fp.effects.async_runtime` is a description of asynchronous
work—a plain value you build and compose before anything executes. Nothing runs
until you hand the finished program to `run`, which executes it and returns an
`Outcome[T, E]` holding either a `T` value, a typed failure in `E`, or
cancellation.

Like `Reader` and `State` in [chapter 9](effects.md), `IO` separates describing
a program from running it. Its typeclass family is `Async[E]`, so it works
directly with `pipeline` and the combinators from [chapter 8](algebra.md)—while
also supporting non-blocking sleeps, cancellation, and concurrent fibers.

This chapter covers single-fiber `IO` programs, error recovery, timers,
callback bridges, guaranteed cleanup, and safe resource brackets. Core async
types come from `fp.effects.async_runtime`, and outcome helpers (`Outcome`,
`EffectFailure`, `fold_outcome`) come from `fp.effects`.

## Describe a program before running it

Three constructors turn work into an `IO`:

| Constructor | What it holds | When it runs |
|---|---|---|
| `IO[T, E].pure(value)` | An already-computed value | Never—`value` already exists |
| `IO[T, E].delay(f)` | A function returning `T` | Once, when execution reaches this step |
| `IO[T, E].defer(factory)` | A function returning an `IO[T, E]` | Once when reached, then runs the `IO` it returns |

Chain steps with `map(f)` to transform a result or `flat_map(f)` to build the
next `IO` from it. Below, a small order-pricing program shows the exact moment
each step runs:

<!-- example: docs/examples/io_program_first.mojo -->

Because `order()` is an ordinary function, calling it runs its body immediately
(printing `build order`) and returns an `IO` whose inner steps haven't run yet—
so `built` prints before `read quantity`. Wrapping it in `defer(order)` delays
even calling `order` until `run` reaches it.

When `run(built^)` executes, `delay` calls `read_quantity` (`3`), `map(subtotal)`
produces `36`, and `flat_map(add_shipping)` returns `IO.pure(41)`. The second
`run` hits `defer(order)` first, prints `build order`, and runs the same steps.

`pipeline(io)` automatically selects `Async[String]` and `.get()` unwraps the
finished `IO`, doing the exact same thing as chaining methods directly:
`IO[Int, String].delay(read_quantity).map(subtotal).flat_map(add_shipping)`.
Every step consumes the previous `IO`, and `run` consumes the whole program—an
`IO` runs once, so build a fresh one when you want to run it again.

Because an `IO` holds its callbacks until execution (potentially on another
thread), every callback must own its state. Plain functions and owned library
callables work directly; capturing closures and borrowed callback views are
rejected at compile time. Native `map` and `flat_map` callbacks take their
argument as `var` (copyable values like `Int` can also take a plain argument,
like `subtotal` above).

## Run a program and read its outcome

`run(program^)` consumes your `IO`, runs it on the calling thread, and returns
once the program and all of its cleanup have finished. While a fiber sleeps or
waits, the thread parks cleanly without burning CPU—and a single-fiber program
like the ones in this chapter never spawns extra threads.
([Chapter 14](running.md) and
[run programs on a runtime](../guides/async-runtime.md#run-programs-on-a-runtime)
cover multi-threaded runtimes.)

`run` returns an `Outcome[T, E]` (an alias for
`Optional[Result[T, EffectFailure[E]]]`) with three possible cases:

| Case | Value | `fold_outcome` calls |
|---|---|---|
| Success | Present `Ok(value)` | `on_success(value)` |
| Failure | Present `Err(failure)` | `on_failure(failure)` with the full `EffectFailure[E]` |
| Cancellation | Absent (`None`) | `on_cancel()` |

`EffectFailure[E]` stores `errors` (a `NonEmptyList[E]` in the order they
occurred) plus `canceled` (whether cancellation also occurred during the
failed run). Both can be true at once: if cleanup fails *after* cancellation,
you get a failure with `canceled == True`, not a plain cancellation (see the
[cleanup example](#run-cleanup-whatever-the-outcome) below).

`fold_outcome(outcome^, on_success, on_failure, on_cancel)` consumes the
outcome and invokes the one matching handler, destroying the other two unused.
All three handlers must return the same type. Above, `total` returns `41`, and
`failed` and `canceled` never run.

## Fail with a domain error and recover

`IO[T, E].raise_error(error)` creates an `IO` that fails with a single-error
`EffectFailure` (`canceled=False`), skipping every following `map` and
`flat_map`. A native callback declared `raises E` fails the exact same way—its
error becomes the `IO` failure instead of escaping `run` as an exception. The
callback must either be non-raising or raise the exact type `E`. (Notice how
this differs from [chapter 3](results.md), where `Result` callbacks let native
exceptions propagate out.)

Use `handle_error_with(handler)` to recover from a failure by returning a
replacement `IO`:

<!-- example: docs/examples/async_error_recovery.mojo -->

`raise_error(41)` fails with `41`. `recover` consumes the `EffectFailure`,
reads `errors.first()`, and returns `IO.pure(42)`, so the run succeeds with
`42` and `failure` never runs. The handler runs at most once on failure (never
on success); if it raises, its new error replaces the original failure. To keep
failing, return `IO[T, E].raise_error(...)`.

If you'd rather inspect the failure as a regular value in the next step, call
`attempt()` to turn `IO[T, E]` into `IO[Result[T, EffectFailure[E]], E]`:

```text
var checked = IO[Int, String].raise_error("out of stock").attempt()
# running checked succeeds with Err(EffectFailure(["out of stock"], canceled=False))
```

Neither `handle_error_with` nor `attempt` catches cancellation—or a failure
whose `canceled` flag is `True`. Those pass straight through to `run` and
`fold_outcome`.

## Iterate with an asynchronous step

To loop asynchronously without growing the call stack, use
`tail_rec_m[Async[E]](initial, step)`. Each iteration moves the current state
into `step`, which returns `IO[ControlFlow[S, A], E]`: `Continue(next)` feeds
the next iteration, and `Break(result)` finishes the loop.

<!-- example: docs/examples/async_iteration.mojo -->

`Increment` counts from `0` up to `42` and breaks with `42`. Even though it
runs 43 steps, the loop executes on the runtime's own trampoline in constant
native stack space and yields back to the scheduler periodically during long
runs. `Increment` is a library callable because every `IO` callback must own
its state (capturing closures are rejected at compile time).

## Pause with IO.sleep

`IO[NoneType, E].sleep(duration)` suspends the fiber for at least `duration`
(without blocking an OS thread) and then yields `None`. Cancellation wakes a
sleep immediately unless it's inside a masked region like cleanup. Two
shorthands wrap common patterns: `io.delay_by(duration)` sleeps before running
`io`, and `io.and_wait(duration)` runs `io`, sleeps, and keeps `io`'s value
(skipping the sleep on failure).

```text
var pause = Duration.milliseconds(20)    # raises Error for a negative count
var nap = IO[NoneType, String].sleep(pause)
var later = IO[Int, String].delay(read_quantity).delay_by(pause)
```

`Duration.nanoseconds`, `milliseconds`, and `seconds` validate their input and
raise `Error("duration outside supported range")` if negative or above `10**18`
nanoseconds. Construct durations where you can handle that error (such as a
raising `main`), since a non-raising callback can't build one. See the
[async runtime guide](../guides/async-runtime.md) for clocks, `timed`, and
timeouts.

Sleeps and timeouts use a monotonic clock. Wall-clock time is separate:
`IO.real_time()` returns a `SystemTime` (signed nanoseconds since Unix epoch).
Because system clocks can jump backward on NTP adjustments, measure durations
with the monotonic clock (`timed`), not by subtracting two `SystemTime` values
(`later.since(earlier)` returns `None` if the clock stepped backward). Under
`TestControl`, the wall clock starts at the epoch and advances alongside
virtual time.

## Wrap a callback-based API

To integrate an external library that reports results through callbacks, wrap
it with `IO.async(register, withdrawal)`. When execution reaches it, `register`
receives a `Completion[T, E]`, hands it to the producer, and returns; the fiber
suspends until any thread calls `complete` on that handle. `withdrawal` is an
`IO[NoneType, E]` that always runs once registration has started—on completion,
failure, or cancellation—giving you a place to unregister callbacks or free
handles. Use `IO.async_` if you need no withdrawal step.

<!-- example: docs/examples/async_callback_timeout.mojo -->

Above, `Register` stashes the completion where an external producer could reach
it, and nobody ever completes it. `timeout_to(duration, IO.pure(-1))` cancels
the wait at 5 ms, drains the source (running `withdrawn`), and runs the
fallback—printing `withdrawn` and `-1`. Because the example drives the program
with a `Driver` on a manual clock, the 5 ms timeout fires instantly with zero
real waiting (see [chapter 14](running.md) for drivers and `TestControl`).

Copies of a `Completion` share one atomic slot: the first `complete` wins, and
any duplicate or late value is destroyed on the thread that sent it. Like all
`IO` callbacks, `register` must be an owned library callable.

## Run cleanup whatever the outcome

Attach `io.guarantee(finalizer)` to run cleanup after `io` no matter whether
it succeeds, fails, or is canceled. Attach `io.on_cancel(finalizer)` to run
cleanup *only* on cancellation (dropping it unopened otherwise). Both take an
`IO[NoneType, E]` and keep the body's outcome. Here is the same cleanup wrapped
around five different bodies:

<!-- example: docs/examples/io_program_cleanup.mojo -->

`protected` constructs fresh finalizers each time because every `IO` runs once.
Since `guarantee` attaches first, it is the inner finalizer—finalizers always
run innermost first after the body:

- `write_lines` succeeds with `3`: `close report` runs, `on_cancel` is dropped,
  and `fold_outcome` runs `describe`.
- `reject` fails with `disk full`: `close report` still runs, and you get that
  failure with `canceled: False`.
- `IO.canceled()` requests self-cancellation: the next step sees it, so
  `stop_after` never runs (`not reached` never prints), both `close report` and
  `note cancellation` run, and the outcome is canceled.
- When both the body and cleanup fail, both errors stay in order:
  `[disk full] [close failed]`.
- When cleanup fails *after* cancellation, the outcome becomes a failure with
  `canceled: True`—`fold_outcome` calls `describe_failure`, and neither
  `attempt` nor `handle_error_with` recovers it.

Cleanup always runs masked so cancellation can't cut a finalizer in half, and
dropping an `IO` without running it skips both body and finalizers. If cleanup
needs to inspect how the body ended, use `guarantee_case` with an owned library
callable receiving a borrowed `ExitCase[E]` (covered alongside
`IO.uncancelable` and `Poll` in the
[async runtime guide](../guides/async-runtime.md)).

## Acquire and release resources

`Resource[T, E]` pairs acquiring a resource with releasing it safely.
`Resource.make(acquire, release)` takes the acquiring `IO[T, E]` and a release
function that borrows the resource and returns `IO[NoneType, E]`. Chain
dependent resources with `flat_map`, and run your work inside `use(body)`,
which borrows the resource and returns an `IO`. Building a `Resource` acquires
nothing—acquisition happens only when the `IO` returned by `use` runs.

<!-- example: docs/examples/async_resources.mojo -->

Above, the outer resource acquires `20`, `next_resource` borrows `20` to
acquire `21`, and `use` borrows `21` to return `IO.pure(42)`. When the body
finishes, releases run in reverse order—`21` first, then `20`.

The exact same reverse cleanup order holds if the body fails (`raise_error(21)`)
or cancels. Acquisition and release both run masked so cancellation can't leave
a resource half-open. A failed acquisition runs no release for itself, and any
error during release is appended after the body's errors.

Note that `use` and `release` borrow the resource only while building their
`IO`—the returned `IO` can't store that borrow. If your work suspends while
holding a move-only resource, use `use_scoped` (which lends the resource again
on each poll), and use `make_case` when release needs to see the exact
`ExitCase`.

Next, run tasks concurrently in [Concurrency with fibers](fibers.md).
