# fp.effects.async_runtime

Pure-Mojo structured asynchronous runtime modeled on Cats Effect and Tokio:
suspended `IO[T, E]` programs, cancelable `Fiber`s, scoped `Resource`
lifecycles, cooperative `Ref`/`Deferred`/`Queue`/`Semaphore`, `Supervisor`,
`BlockingPool`, work-stealing `Runtime`, and virtual-time `TestControl`. For
the full walkthrough, see the [Async runtime guide](../guides/async-runtime.md)
and [20. Programs with IO](../tutorial/io.md) → [22. Running and testing](../tutorial/running.md).

```text
from fp.effects.async_runtime import (
    IO, Fiber, Resource, Supervisor, Runtime, IORuntimeConfig, Profile,
    BlockingPool, Duration, TestControl, Ref, Deferred, Queue, Semaphore, run,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Wrap a pure value or deferred thunk** | [`IO.pure`](#IO.pure), [`IO.delay`](#IO.delay), [`IO.defer`](#IO.defer) |
| **Sequence steps or handle errors** | [`IO.map`](#IO.map), [`IO.flat_map`](#IO.flat_map), [`IO.attempt`](#IO.attempt), [`IO.handle_error_with`](#IO.handle_error_with) |
| **Guarantee cleanup on exit or cancellation** | [`IO.guarantee`](#IO.guarantee), [`IO.guarantee_case`](#IO.guarantee_case), [`IO.on_cancel`](#IO.on_cancel), [`Resource`](#Resource) |
| **Run two programs concurrently or race them** | [`IO.both`](#IO.both), [`IO.race`](#IO.race), [`IO.race_pair`](#IO.race_pair) |
| **Spawn structured child or supervised fibers** | [`IO.start`](#IO.start), [`IO.background`](#IO.background), [`Supervisor`](#Supervisor) |
| **Sleep, delay, or enforce deadlines** | [`IO.sleep`](#IO.sleep), [`IO.delay_by`](#IO.delay_by), [`IO.timeout_to`](#IO.timeout_to), [`Duration`](#Duration) |
| **Offload blocking syscalls or CPU work** | [`IO.blocking`](#IO.blocking), [`IO.interruptible`](#IO.interruptible), [`IO.eval_on`](#IO.eval_on), [`BlockingPool`](#BlockingPool) |
| **Synchronize fibers cooperatively** | [`Ref`](#Ref), [`Deferred`](#Deferred), [`Queue`](#Queue), [`Semaphore`](#Semaphore) |
| **Execute on a real runtime or virtual clock** | [`run`](#run), [`Runtime`](#Runtime), [`Profile`](#Profile), [`TestControl`](#TestControl) |
| **Process a collection concurrently (unbounded or bounded)** | `par_traverse` / `par_traverse_n` in [`fp.algebra`](algebra.md#par_traverse_n) via [`AsyncPar`](#AsyncPar) |

## Essential rules

- **Suspended & single-use:** Constructing an `IO[T, E]` runs nothing;
  `run(program^)` or `runtime.run(program^)` executes it once and returns an
  `Outcome[T, E]` (`fp.effects`).
- **Structured ownership:** Every child fiber belongs to the fiber (or
  `Supervisor`) that started it. When an owner finishes or cancels, live
  children are canceled and drained before the owner completes.
- **Owned callbacks only:** Because fibers suspend across scheduler steps,
  callbacks stored inside `IO` must be plain functions or owned library
  callables—capturing native closures are rejected at compile time.
- **Deterministic virtual time:** Wrap any timed `IO` in `TestControl(program^)`
  and call `.tick()` or `.tick_all()` to advance deadlines instantaneously
  without wall-clock sleeps (see
  [22. Running and testing](../tutorial/running.md#test-timeouts-on-virtual-time)
  and [21. Concurrency with fibers](../tutorial/fibers.md#start-a-fiber-then-join-or-cancel-it)).

## Sequence async steps and inspect the outcome { #sequence-async-steps-and-inspect-the-outcome }

<!-- example: docs/examples/async_sequencing.mojo -->

<!-- api: effects.async_runtime -->
