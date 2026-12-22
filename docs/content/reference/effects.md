# fp.effects

`fp.effects` provides pure effect descriptions (`Reader`, `State`, `Writer`),
composable monad transformers (`ReaderT`, `StateT`, `WriterT`, `ResultT`,
`OptionalT`), compile-time capability dictionaries (Cats MTL style: `Ask`,
`Local`, `Stateful`, `Tell`, `Listen`, `Censor`), scoped resources (`Resource`,
`IOResource`), and the synchronous `IO` execution model (`Outcome`,
`EffectFailure`, `ExitCase`, `CancellationToken`).

```text
from fp.effects import (
    Reader, State, Writer, ReaderT, StateT, WriterT, ResultT, OptionalT,
    ask, asks, local, get, put, modify, inspect, tell, listen, censor,
    run, run_value, run_state, run_log,
    delay, run_io, guarantee, guarantee_case, on_cancel, fold_outcome,
    resource, resource_io, Outcome, EffectFailure, ExitCase, CancellationToken,
)
```

For multi-threaded async concurrency, lightweight fibers, and `TestControl`, use
[`fp.effects.async_runtime`](effects.async_runtime.md). For step-by-step
walkthroughs, start with the [Effects tutorial](../tutorial/effects.md) and
[Capabilities tutorial](../tutorial/capabilities.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Read or locally override configuration (`Reader`) | [`Reader`](#Reader), [`ask`](#ask), [`asks`](#asks), [`local`](#local) |
| Thread state and extract `(value, state)`, value only, or state only | [`State`](#State), [`get`](#get), [`put`](#put), [`modify`](#modify), [`inspect`](#inspect), [`run_value`](#run_value), [`run_state`](#run_state) |
| Accumulate and transform structured logs (`Writer`) | [`Writer`](#Writer), [`tell`](#tell), [`listen`](#listen), [`censor`](#censor), [`run_log`](#run_log) |
| Stack effects cleanly with monad transformers | [`ReaderT`](#ReaderT), [`StateT`](#StateT), [`WriterT`](#WriterT), [`ResultT`](#ResultT), [`OptionalT`](#OptionalT) |
| Write generic code against capabilities instead of a concrete stack | [Capability traits (MTL)](#api-capability-traits-mtl), [Lifted capability adapters](#api-lifted-capability-adapters) |
| Acquire and release resources in reverse order | [`resource`](#resource), [`resource_io`](#resource_io), [`Resource`](#Resource), [`IOResource`](#IOResource) |
| Describe sync `IO` with masked cleanup and cancellation | [`delay`](#delay), [`guarantee`](#guarantee), [`guarantee_case`](#guarantee_case), [`run_io`](#run_io), [`fold_outcome`](#fold_outcome) |
| Share synchronized state across sync `IO` scopes | [`Ref`](#Ref), [`Deferred`](#Deferred), [`Queue`](#Queue), [`Semaphore`](#Semaphore) |

## Reader, State, and Writer

`pipeline(recipe)` recognizes `Reader`, `State`, `Writer`, and `IO` recipes
automatically, keeping execution deferred until you call `.run(...)` or
`.run_io()`.

### Choose a State execution output { #choose-a-state-execution-output }

Finish a `State` pipeline with `.run(initial)` for `(value, state)`,
`.run_value(initial)` for just the payload, or `.run_state(initial)` for just
the final state (moving the kept value and dropping the other without copying):

<!-- example: docs/examples/state_outputs.mojo -->

### Choose a Writer output { #choose-a-writer-output }

Finish a `Writer` pipeline with `.run()` for `(log, value)`, `.run_value()` for
just the payload, or `.run_log()` for just the log:

<!-- example: docs/examples/writer_outputs.mojo -->

### Project without copying an environment or state { #project-without-copying-an-environment-or-state }

`asks[Reader[Config]](fn)` and `inspect[State[S]](fn)` borrow the environment or
state instead of copying it, so they work seamlessly with move-only structs
(`ask` and `get` require `Copyable`):

<!-- example: docs/examples/borrowed_projections.mojo -->

## Monad transformers and error layers

### Choose whether a failure keeps its state { #choose-whether-a-failure-keeps-its-state }

Transformer stacking order decides what survives a stored error:
`ResultT[State[Int], String]` returns `(Err("rejected"), 15)` (keeping the
updated state), while `StateT[ResultFamily[String], Int]` returns only
`Err("rejected")`:

<!-- example: docs/examples/state_result.mojo -->

### Map and recover stored errors through transformers

- `ResultT[M, E]` maps its inner error through a single `M.map`, and
  `OptionalT`, `ReaderT`, `StateT`, and `WriterT` lift `ErrorMapping` and
  `ApplicativeError` from their base `Monad`.
- Mapping a `StateT` error never needs to copy or roll back state (so move-only
  state supports `map_err` / `map_both`), whereas `StateT` recovery restores the
  input state and requires `Copyable` state. See
  [selected-layer recovery](combinators.md#recover-a-selected-error-layer).

<!-- example: docs/examples/selected_layer_error_mapping.mojo -->

<!-- example: docs/examples/selected_transport_error_mapping.mojo -->

## Programming against capabilities (MTL)

Capability traits decouple business logic from a concrete transformer stack at
zero runtime cost. Selection is always explicit and positional (`LiftAsk`,
`LiftLocal`, `LiftStateful`, `LiftTell`, `LiftListen`, `LiftCensor`), so nested
layers of the same type stay unambiguous.

### Program against environment capabilities { #program-against-environment-capabilities }

<!-- example: docs/examples/environment_capabilities.mojo -->

### Program against a selected state { #program-against-a-selected-state }

<!-- example: docs/examples/stateful_capabilities.mojo -->

### Program against a selected log { #program-against-a-selected-log }

<!-- example: docs/examples/writer_capabilities.mojo -->

## Composable native resources { #composable-native-resources }

`resource[E](acquire, release)` describes a synchronous resource scope without
acquiring it yet. Compose scopes with `product`, `flat_map`, and `map`, then run
with `.use(callback)` or `.use_void()`. Acquired resources always release in
reverse order, and both body and release failures are kept in order inside
`EffectFailure[E].errors`:

<!-- example: docs/examples/resource_scopes.mojo -->

## IO, cancellation, and finalization { #io-cancellation-and-finalization }

`delay[E](thunk)` suspends synchronous work into `IO[T, E]`. Attach cleanup with
`.guarantee(finalizer)`, `.guarantee_case(make_cleanup)` (which inspects
`ExitCase[E]`), or `.on_cancel(finalizer)`, then execute at the boundary with
`.run_io()` or `.run_io(token)` and handle the three outcomes with
`fold_outcome`:

<!-- example: docs/examples/io_execution.mojo -->

<!-- example: docs/examples/io_finalization.mojo -->

### Effectful resources { #effectful-resources }

`resource_io(acquire, release)` (and `resource_io_case` / `resource_io_full`)
pairs IO acquisition with masked IO release. Use `.use(factory)` or
`.use_void()`, compose with `product`, `flat_map`, `eval_map`, `eval_tap`, and
`surround`, and lift native scopes with `lift_resource`:

<!-- example: docs/examples/io_resources.mojo -->

## Shared state and coordination { #shared-state-and-coordination }

`Ref[T]`, `Deferred[T]`, `Semaphore`, and `Queue[T]` are shared handles whose
operations build `IO` recipes:

| Primitive | Key operations | Behavior |
|---|---|---|
| `Ref[T]` | `get`, `inspect`, `update`, `modify`, `set`, `get_and_set` | Serialized state updates; `get_and_set` and `modify` support move-only `T` |
| `Deferred[T]` | `complete`, `try_get`, `get` | Single-assignment promise; waiting readers receive copies |
| `Semaphore` | `available`, `acquire`, `with_permit` | Counting permits; `with_permit` releases on success, error, or cancellation |
| `Queue[T]` | `size`, `try_offer`, `offer`, `try_take`, `take` | Bounded FIFO queue supporting move-only payloads |

<!-- example: docs/examples/coordination.mojo -->

For lightweight scheduled fibers rather than OS-thread `unsafe_start`, use
[`fp.effects.async_runtime`](effects.async_runtime.md). For generic wrapper
contracts (`RunValueContract`, `TellContract`, `IOContract`,
`IOResourceContract`, etc.), see the
[Generic wrappers guide](../guides/generic-wrappers.md).

<!-- api: effects -->
