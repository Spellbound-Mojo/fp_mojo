# fp.effects

Pure effect descriptions (`Reader`, `State`, `Writer`), composable monad
transformers (`ReaderT`, `StateT`, `WriterT`, `ResultT`, `OptionalT`),
compile-time capability dictionaries (Cats MTL style), scoped resources
(`Resource`, `IOResource`), and synchronous `IO` with masked finalization.
For multi-threaded async concurrency, fibers, and `TestControl`, use
[`fp.effects.async_runtime`](effects.async_runtime.md).

```text
from fp.effects import (
    Reader, State, Writer, ReaderT, StateT, WriterT, ResultT, OptionalT,
    ask, asks, local, get, put, modify, inspect, tell, listen, censor,
    run, run_value, run_state, run_log,
    delay, run_io, guarantee, guarantee_case, on_cancel, fold_outcome,
    resource, resource_io, Outcome, EffectFailure, ExitCase, CancellationToken,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Read or locally override config (`Reader`)** | [`Reader`](#Reader), [`ask`](#ask), [`asks`](#asks), [`local`](#local) |
| **Thread state & choose `(val, state)`, value, or state** | [`State`](#State), [`get`](#get), [`put`](#put), [`modify`](#modify), [`inspect`](#inspect), [`run_value`](#run_value), [`run_state`](#run_state) |
| **Accumulate & transform structured logs (`Writer`)** | [`Writer`](#Writer), [`tell`](#tell), [`listen`](#listen), [`censor`](#censor), [`run_log`](#run_log) |
| **Stack effects with monad transformers** | [`ReaderT`](#ReaderT), [`StateT`](#StateT), [`WriterT`](#WriterT), [`ResultT`](#ResultT), [`OptionalT`](#OptionalT) |
| **Code against capabilities instead of a concrete stack** | [Capability traits (MTL)](#api-capability-traits-mtl), [Lifted capability adapters](#api-lifted-capability-adapters) |
| **Acquire & release resources in reverse order** | [`resource`](#resource), [`resource_io`](#resource_io), [`Resource`](#Resource), [`IOResource`](#IOResource) |
| **Suspend sync `IO` with cancellation & cleanup** | [`delay`](#delay), [`guarantee`](#guarantee), [`guarantee_case`](#guarantee_case), [`run_io`](#run_io), [`fold_outcome`](#fold_outcome) |
| **Share synchronized state across sync `IO` scopes** | [`Ref`](#Ref), [`Deferred`](#Deferred), [`Queue`](#Queue), [`Semaphore`](#Semaphore) |

## Essential rules

- **Deferred composition:** `pipeline(recipe)` recognizes `Reader`, `State`,
  `Writer`, and `IO` automatically. Nothing runs until `.run(...)`,
  `.run_value(...)`, `.run_state(...)`, `.run_log()`, or `.run_io()`.
- **Zero-copy projections:** `asks` and `inspect` borrow the environment or
  state without copying (supporting move-only structs), while `ask` and `get`
  require `Copyable`.
- **Transformer stacking order decides failure state:**
  `ResultT[State[S], E]` keeps updated state on `Err`; `StateT[ResultFamily[E], S]`
  discards state on `Err` (see [13. Reader, State and Writer](../tutorial/effects.md)
  <span id="choose-whether-a-failure-keeps-its-state" class="api-anchor"></span>).
  Mapping `StateT` errors works on move-only state, while `StateT` recovery
  requires `Copyable` state (see [selected-layer recovery](combinators.md#recover-a-selected-error-layer)).
- **Explicit positional capabilities (MTL):** `LiftAsk`, `LiftLocal`,
  `LiftStateful`, `LiftTell`, `LiftListen`, and `LiftCensor` target an exact
  stack layer at zero runtime cost—never ambiguous when two layers share a type
  (see [15. Programming against capabilities](../tutorial/capabilities.md)
  <span id="program-against-environment-capabilities" class="api-anchor"></span>
  <span id="program-against-a-selected-state" class="api-anchor"></span>
  <span id="program-against-a-selected-log" class="api-anchor"></span>).
- **Sync coordination primitives:** `Ref[T]` (serialized updates; `get_and_set`
  and `modify` support move-only `T`), `Deferred[T]` (single-assignment promise),
  `Semaphore` (counting permits with `with_permit`), and `Queue[T]` (bounded FIFO
  supporting move-only payloads). For scheduled fibers rather than OS-thread
  `unsafe_start`, use [`fp.effects.async_runtime`](effects.async_runtime.md).

## Runnable examples

### Composable native resources { #composable-native-resources }

`resource[E](acquire, release)` composes lazily with `product`, `flat_map`, and
`map`, releases in reverse order, and preserves both body and release errors in
`EffectFailure[E].errors`:

<!-- example: docs/examples/resource_scopes.mojo -->

### Sync IO, cancellation, and finalization { #io-cancellation-and-finalization }

<!-- example: docs/examples/io_execution.mojo -->

<details class="api-examples" id="choose-a-state-execution-output" markdown="1">
<summary>More examples: State/Writer outputs, zero-copy projections, and transformer error mapping (5 programs)</summary>

**State execution outputs (`run`, `run_value`, `run_state`):**

<!-- example: docs/examples/state_outputs.mojo -->

<span id="choose-a-writer-output" class="api-anchor"></span>**Writer execution outputs (`run`, `run_value`, `run_log`):**

<!-- example: docs/examples/writer_outputs.mojo -->

<span id="project-without-copying-an-environment-or-state" class="api-anchor"></span>**Zero-copy `asks` and `inspect` over move-only structs:**

<!-- example: docs/examples/borrowed_projections.mojo -->

<span id="map-and-recover-stored-errors-through-transformers" class="api-anchor"></span>**Map and rebind stored errors through transformers:**

<!-- example: docs/examples/selected_layer_error_mapping.mojo -->

<!-- example: docs/examples/selected_transport_error_mapping.mojo -->

</details>

<details class="api-examples" id="effectful-resources" markdown="1">
<summary>More examples: exit-aware finalization, effectful IO resources, and sync coordination (3 programs)</summary>

**Exit-aware cleanup (`guarantee_case`):**

<!-- example: docs/examples/io_finalization.mojo -->

**Effectful `IOResource` scopes:**

<!-- example: docs/examples/io_resources.mojo -->

<span id="shared-state-and-coordination" class="api-anchor"></span>**Shared state & coordination (`Ref`, `Deferred`, `Semaphore`, `Queue`):**

<!-- example: docs/examples/coordination.mojo -->

</details>

For generic wrapper contracts (`RunValueContract`, `TellContract`, `IOContract`,
`IOResourceContract`), see [Generic wrappers](../guides/generic-wrappers.md).

<!-- api: effects -->
