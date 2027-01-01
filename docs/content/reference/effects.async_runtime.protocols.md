# fp.effects.async_runtime.protocols

`fp.effects.async_runtime.protocols` defines the low-level extension traits for
building custom asynchronous leaves and scoped resource bodies on top of
`fp.effects.async_runtime`. Everyday application code only needs
[`fp.effects.async_runtime`](effects.async_runtime.md); use this package when
integrating a custom OS event source, non-blocking socket, or zero-copy scoped
borrow that spans suspension points.

```text
from fp.effects.async_runtime.protocols import (
    Machine, ScopedMachine, CleanupMachine, Step, Wait, Signal, Context,
    await_readable, await_writable,
)
```

For background on how the cooperative state-machine engine drives custom
machines, see the [Async runtime guide](../guides/async-runtime.md) and
[Explicit async state machines](../architecture/async-state-machines.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Implement a custom cooperative async leaf for `IO.lift(...)` | [`Machine`](#Machine) |
| Borrow a move-only `Resource` across suspension points in `use_scoped` | [`ScopedMachine`](#ScopedMachine) |
| Write an exit-aware cleanup machine for `Resource.make_case` | [`CleanupMachine`](#CleanupMachine) |
| Return progress, suspension, or completion from `poll` | [`Step`](#Step), [`Wait`](#Wait), [`Signal`](#Signal) |
| Park a fiber until a POSIX file descriptor is readable or writable | [`await_readable`](#await_readable), [`await_writable`](#await_writable) |
| Access scheduler wake hooks and clock inside `poll` | [`Context`](#Context) |

## How cooperative machines work

1. `poll` runs synchronously on a worker thread and must return promptly without
   blocking the OS thread.
2. Return `Step.ready(outcome)` when finished. Use `Step.pending(Wait())` to
   yield and stay runnable, or `Step.pending(wait)` with a deadline or signal
   to suspend until the next wake.
3. For `ScopedMachine`, the runtime lends a fresh immutable reference to the
   acquired resource on every `poll`, so your state machine never has to store a
   dangling pointer across suspension points.

## Yield and release a resource

The first poll yields. The next poll returns 21. The body doubles it, and cleanup signals that the scope has released the resource.

<!-- example: docs/examples/async_machine.mojo -->

<!-- api: effects.async_runtime.protocols -->
