# fp.effects.async_runtime.protocols

Low-level extension traits for building custom cooperative asynchronous leaves
and scoped resource bodies on top of [`fp.effects.async_runtime`](effects.async_runtime.md).
Everyday application code only needs `fp.effects.async_runtime`; use this
package when integrating a custom OS event source, non-blocking socket, or
zero-copy scoped borrow across suspension points.

```text
from fp.effects.async_runtime.protocols import (
    Machine, ScopedMachine, CleanupMachine, Step, Wait, Signal, Context,
    await_readable, await_writable,
)
```

Start with [24. Custom cooperative machines](../tutorial/machines.md) for a
hands-on walkthrough, or see the
[Async runtime guide](../guides/async-runtime.md#extension-and-accelerator-boundary)
for background on the extension boundary.

## Quick lookup

| What you want to do | Use |
|---|---|
| **Implement a custom cooperative async leaf for `IO.lift(...)`** | [`Machine`](#Machine) |
| **Borrow a move-only `Resource` across suspension points in `use_scoped`** | [`ScopedMachine`](#ScopedMachine) |
| **Write an exit-aware cleanup machine for `Resource.make_case`** | [`CleanupMachine`](#CleanupMachine) |
| **Return progress, suspension, or completion from `poll`** | [`Step`](#Step), [`Wait`](#Wait), [`Signal`](#Signal) |
| **Park a fiber until a POSIX file descriptor is ready** | [`await_readable`](#await_readable), [`await_writable`](#await_writable) |
| **Access scheduler wake hooks and clock inside `poll`** | [`Context`](#Context) |

## How cooperative machines work

1. `poll` runs synchronously on a worker thread and must return promptly without
   blocking the OS thread.
2. Return `Step.ready(outcome)` when finished. Use `Step.pending(Wait())` to
   yield and stay runnable, or `Step.pending(wait)` with a deadline or signal
   to suspend until the next wake.
3. For `ScopedMachine`, the runtime lends a fresh immutable reference to the
   acquired resource on every `poll`, so your state machine never stores a
   dangling pointer across suspension points.

## Yield and release a resource

The first poll yields; the next returns `21`. The body doubles it, and cleanup
signals that the scope released the resource:

<!-- example: docs/examples/async_machine.mojo -->

<!-- api: effects.async_runtime.protocols -->
