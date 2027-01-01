# 24. Custom cooperative machines

Most async programs only need `IO.delay`, `IO.pure`, `flat_map`, `both`,
`race`, `Resource`, and the coordination primitives from Lessons 20–22. When
you are building a **low-level async library primitive**—an event-source
adapter, a chunked compute loop that yields without allocating per-step
closures, or a scoped resource whose cleanup needs the exact `ExitCase`—you can
implement the runtime's cooperative `Machine` protocols directly from
`fp.effects.async_runtime.protocols`.

## Choose the right protocol

| Protocol | Method | Use when |
|---|---|---|
| **`Machine`** | `poll(mut self, context: Context[E]) -> Step[Value, E]` | Standalone cooperative state machine lifted with `IO.lift(machine^)` |
| **`ScopedMachine`** | `poll(mut self, ref value: Input, context: Context[E]) -> Step[Value, E]` | Suspending body that borrows a move-only `Resource` fresh on every poll (`resource^.use_scoped(...)`) |
| **`CleanupMachine`** | `poll(mut self, ref value: Input, exit: ExitCase[E], context: Context[E]) -> Step[NoneType, E]` | Custom resource release that inspects `ExitCase` (`Succeeded`, `Failed`, `Canceled`) (`Resource.make_case(...)`) |

Every `poll` call must return promptly—never block an OS thread—with either:

- **`Step.ready(Optional(result^))`** (completed with `Ok(value)` or
  `Err(EffectFailure)`),
- **`Step.ready(None)`** (completed as canceled after checking
  `context.canceled()`), or
- **`Step.pending(wait)`** (suspend until the `Wait` descriptor fires).

## Three ways to suspend (`Wait`)

| Descriptor | When the runtime polls your machine again |
|---|---|
| **`Wait()`** | Immediately runnable on the next scheduler turn (cooperative yield) |
| **`Wait.changed(signal, revision)`** | As soon as `signal.notify()` advances `signal.revision()` past `revision` |
| **`Wait.until(deadline)`** | When `context.now() >= deadline` (works on both real clocks and `TestControl` virtual time) |
| **`Wait.never()`** | Only on cancellation (when the context is not masked) |

## Build chunked yielding, signal gates, and virtual-time pauses

<!-- example: docs/examples/async_machine_batch.mojo -->

Study the three contracts demonstrated in this program:

- **Zero per-step allocation with `ChunkedSum`.** Each `poll` adds up to `3`
  elements of `items`, then returns `Step.pending(Wait())` so sibling fibers
  get scheduler turns. For 8 items, it sums to `36` across `2` cooperative
  yields without allocating any `IO` frame or closure between chunks, and exits
  cleanly with `Step.ready(None)` if `context.canceled()` becomes `True`.
- **Race-free wake-on-signal with `SignalGate`.** Always capture
  `var rev = self.ready_signal.revision()` **before** reading the shared atomic
  state (`Atomic[Int64].load(...)`). If another thread stores `99` and calls
  `ready_signal.notify()` in between your read and `Wait.changed(sig, rev)`
  registration, the runtime compares `rev` against the current revision and
  wakes the machine immediately—no lost wakeups and no polling loops.
- **Inherited clock access with `VirtualPause`.** Reading `context.now()` and
  returning `Wait.until(deadline)` uses whichever clock the caller provided.
  Under `TestControl`, the 10-second pause registers a single `10`-second
  interval and completes immediately when `tick_all()` advances virtual time.

## Borrow move-only resources across suspensions (`ScopedMachine` & `CleanupMachine`)

`Resource.use` builds an `IO` from a borrowed resource once, so a move-only
resource cannot stay borrowed across later `IO` suspensions. When a suspending
body needs a fresh borrow of the resource on every `poll`, use
`Resource.make_case` with `CleanupMachine` and `resource^.use_scoped(...)` with
`ScopedMachine`:

<!-- example: docs/examples/async_machine.mojo -->

- `YieldOnce` acquires `21` after one cooperative yield.
- `Double` implements `ScopedMachine`: on every `poll` it receives a fresh
  immutable borrow `ref value: Int` of the acquired resource and returns `42`.
- `Release` implements `CleanupMachine`: it runs masked after `Double` finishes,
  receives both the resource borrow and the body's `ExitCase[Int]`, and calls
  `self.released.notify()`.

For file-descriptor readiness helpers (`await_readable`, `await_writable`) and
the full protocol reference, see
[`fp.effects.async_runtime.protocols`](../reference/effects.async_runtime.protocols.md)
and the [Async runtime guide](../guides/async-runtime.md).

That completes the 24-lesson FP Mojo course. From here, keep the
[Quick reference](../guides/quick-reference.md) and
[API reference](../reference/index.md) handy, or browse the full
[Example gallery](../examples/index.md).
