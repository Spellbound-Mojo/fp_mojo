# fp.effects.async_runtime

`fp.effects.async_runtime` is FP Mojo's pure-Mojo structured asynchronous
runtime, modeled on Cats Effect and Tokio. Describe suspended async work with
`IO[T, E]`, coordinate lightweight cancelable `Fiber`s, manage scoped
`Resource` lifecycles, synchronize with `Ref`, `Deferred`, `Queue`, and
`Semaphore`, and test timeouts instantly with `TestControl`.

```text
from fp.effects.async_runtime import (
    IO, Fiber, Resource, Supervisor, Runtime, IORuntimeConfig, Profile,
    BlockingPool, Duration, TestControl, Ref, Deferred, Queue, Semaphore, run,
)
```

For a complete conceptual walkthrough—including Cats Effect concept mapping and
host integration—see the [Async runtime guide](../guides/async-runtime.md) and
the async tutorials ([Programs with IO](../tutorial/io.md),
[Concurrency with fibers](../tutorial/fibers.md),
[Running and testing](../tutorial/running.md)).

## Quick lookup

| What you want to do | Use |
|---|---|
| Wrap a pure value or deferred thunk | [`IO.pure`](#IO.pure), [`IO.delay`](#IO.delay), [`IO.defer`](#IO.defer) |
| Sequence steps or handle errors | [`IO.map`](#IO.map), [`IO.flat_map`](#IO.flat_map), [`IO.attempt`](#IO.attempt), [`IO.handle_error_with`](#IO.handle_error_with) |
| Guarantee cleanup on exit or cancellation | [`IO.guarantee`](#IO.guarantee), [`IO.guarantee_case`](#IO.guarantee_case), [`IO.on_cancel`](#IO.on_cancel), [`Resource`](#Resource) |
| Run two programs in parallel or race them | [`IO.both`](#IO.both), [`IO.race`](#IO.race), [`IO.race_pair`](#IO.race_pair) |
| Spawn structured child or supervised fibers | [`IO.start`](#IO.start), [`IO.background`](#IO.background), [`Supervisor`](#Supervisor) |
| Sleep, delay, or enforce deadlines | [`IO.sleep`](#IO.sleep), [`IO.delay_by`](#IO.delay_by), [`IO.timeout_to`](#IO.timeout_to), [`Duration`](#Duration) |
| Offload blocking syscalls or CPU work | [`IO.blocking`](#IO.blocking), [`IO.interruptible`](#IO.interruptible), [`IO.eval_on`](#IO.eval_on), [`BlockingPool`](#BlockingPool) |
| Synchronize fibers without blocking OS threads | [`Ref`](#Ref), [`Deferred`](#Deferred), [`Queue`](#Queue), [`Semaphore`](#Semaphore) |
| Execute on a real runtime or virtual clock | [`run`](#run), [`Runtime`](#Runtime), [`Profile`](#Profile), [`TestControl`](#TestControl) |
| Run collections concurrently (unbounded or bounded) | `par_traverse` / `par_traverse_n` in [`fp.algebra`](algebra.md#par_traverse_n) via [`AsyncPar`](#AsyncPar) |

## Essential rules

- **Suspended & single-use:** Constructing an `IO[T, E]` does no work; calling
  `run(program^)` or `runtime.run(program^)` executes it once and returns an
  `Outcome[T, E]` (`fp.effects`).
- **Structured ownership:** Every child fiber belongs to the fiber (or
  `Supervisor`) that started it. When an owner finishes or cancels, live
  children are automatically canceled and drained before the owner completes.
- **Owned callbacks only:** Because fibers can suspend and resume across
  scheduler steps, callbacks stored inside `IO` must be plain functions or owned
  library callables—capturing native closures are rejected at compile time.
- **Deterministic virtual time:** Wrap any timed `IO` in `TestControl(program^)`
  and call `.tick()` or `.tick_all()` to advance deadlines instantaneously
  without wall-clock sleeps.

## Runnable examples

### Sequence async steps and inspect the outcome

<!-- example: docs/examples/async_sequencing.mojo -->

### Spawn fibers, race branches, and supervise background work

<!-- example: docs/examples/async_fibers.mojo -->

### Test timeouts deterministically with TestControl

<!-- example: docs/examples/async_test_control.mojo -->

<!-- api: effects.async_runtime -->
