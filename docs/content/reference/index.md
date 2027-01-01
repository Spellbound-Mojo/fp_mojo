# API reference

Look up any type, method, or function in FP Mojo on `main` (Mojo 1.3.0). Each
package page puts its quick lookup and essential rules at the top, followed by
an in-page symbol filter, core types, key functions, and click-to-expand tables
with full signatures, arguments, and inline examples.

## Find any symbol

<div id="api-finder" class="api-finder">
  <input id="api-finder-query" type="search" placeholder="Jump to any type, method, or function (e.g. pipeline, iterated, flat_map, Capture, TestControl, tail_rec_m)…" aria-label="Find any API symbol" autocomplete="off">
  <div class="api-finder-chips" role="group" aria-label="Filter by package">
    <button type="button" class="api-chip active" data-pkg-filter="all">all</button>
    <button type="button" class="api-chip" data-pkg-filter="functions">functions</button>
    <button type="button" class="api-chip" data-pkg-filter="iteration">iteration</button>
    <button type="button" class="api-chip" data-pkg-filter="arrays">arrays</button>
    <button type="button" class="api-chip" data-pkg-filter="data">data</button>
    <button type="button" class="api-chip" data-pkg-filter="control">control</button>
    <button type="button" class="api-chip" data-pkg-filter="adt">adt</button>
    <button type="button" class="api-chip" data-pkg-filter="matching">matching</button>
    <button type="button" class="api-chip" data-pkg-filter="effects.async_runtime">async_runtime</button>
    <button type="button" class="api-chip" data-pkg-filter="effects">effects</button>
    <button type="button" class="api-chip" data-pkg-filter="algebra">algebra</button>
    <button type="button" class="api-chip" data-pkg-filter="callables">callables</button>
    <button type="button" class="api-chip" data-pkg-filter="algebra.contracts">contracts</button>
    <button type="button" class="api-chip" data-pkg-filter="effects.async_runtime.protocols">protocols</button>
  </div>
  <div id="api-finder-status" aria-live="polite">Loading symbol index…</div>
  <div id="api-finder-results" class="api-finder-results"></div>
</div>

On any package reference page, use the filter box above **Core types** to narrow
types, methods, and functions in place, and click any row to expand its full
arguments, return contract, additional overloads, and example.

New to FP Mojo? Start with the [Quick reference](../guides/quick-reference.md),
[Choose an API](../start/choosing-api.md), or the [Tutorials](../tutorial/index.md).

## Packages

Import each symbol from the package that owns it, or import everyday names
directly from the [root `fp` prelude](#root-fp-prelude).

### Everyday core

| Package | What it gives you |
|---|---|
| [`fp.functions`](functions.md) | Fluent `pipeline`, eager `pipe`, `flow`, `compose`, `partial`, and `kleisli` |
| [`fp.iteration`](iteration.md) | Zero-allocation lazy `iterated(...)` chains, folds, reductions, scans, and searches |
| [`fp.arrays`](arrays.md) | Reusable `indexed()` jobs, executor placement, borrowed spans, and shared terminals |
| [`fp.numax`](numax.md) *(optional)* | Run the same `indexed()` jobs on CPU or GPU NuMax tensors (numerical maps, ordered scans, guarded selection) |
| [`fp.data`](data.md) | `Result`, `Ior`, `NonEmptyList`, `ControlFlow`, and `Capture` for catching raised errors |
| [`fp.control`](control-flow.md) | Functional loops (`while_loop`, `fori_loop`) and carry/output `scan` |
| [`fp.adt`](adt.md) | Stack-allocated sum types (`Choice`), shared recursive trees (`Node`), and DAG traversals |
| [`fp.matching`](matching.md) | Exhaustive pattern matching (`fp.match`), guards (`fp.when`), and bottom-up `fp.rewrite` |

### Effects & structured async concurrency

| Package | What it gives you |
|---|---|
| [`fp.effects.async_runtime`](effects.async_runtime.md) | Async `IO`, cancelable `Fiber`s, `Supervisor`, `Resource`, `Ref`/`Deferred`/`Queue`/`Semaphore`, `Runtime`, and virtual-time `TestControl` |
| [`fp.effects`](effects.md) | `Reader`, `State`, `Writer`, monad transformers (`ResultT`, `OptionalT`, `ReaderT`, `StateT`, `WriterT`), capability dictionaries (MTL), and sync `IO` |
| [`fp.effects.async_runtime.protocols`](effects.async_runtime.protocols.md) | Cooperative `Machine`, `ScopedMachine`, and `CleanupMachine` traits for custom async leaves |

### Generic programming & callables

| Package | What it gives you |
|---|---|
| [`fp.algebra`](algebra.md) | `Functor`, `Applicative`, `Monad`, `Traversable`, `ApplicativeError`, `Semigroup`, `Monoid`, and native container families |
| [`fp.callables`](callables.md) | Callable traits (`Unary`, `Binary`, `Thunk`, `BorrowCallable`), `as_unary`, `as_binary`, `shared_ref`, and `mut_ref` |
| [`fp.algebra.contracts`](algebra.contracts.md) | Compile-time operation contracts (`MapContract`, `TraverseContract`, …) for writing [generic wrappers](../guides/generic-wrappers.md) |
| [Combinators reference](combinators.md) | Side-by-side guide to named collection and effect combinators shared by `Pipeline`, `Iter`, and `fp.iteration` |

## Root `fp` prelude

Import everyday names from `fp` directly without naming subpackages (`from fp import ...`). Every symbol is the same declaration as in its owning package:

| Source package | Re-exported names |
|---|---|
| [`fp.functions`](functions.md) | `pipeline`, `flow`, `partial` |
| [`fp.arrays`](arrays.md) | `indexed` |
| [`fp.iteration`](iteration.md) | `iterated`, `fold_map`, `combine_all`, `sum_by`, `find_map` |
| [`fp.data`](data.md) | `Result`, `Ok`, `Err`, `Capture` |
| [`fp.algebra`](algebra.md) | `map`, `filter`, `flat_map`, `traverse`, `sequence`, `StringMonoid`, `ListMonoid`, `IntSumMonoid`, `IntProductMonoid`, `Accumulate`, `ValidationFamily` |
| [`fp.matching`](matching.md) | `match`, `when`, `rewrite` |

Root `map` and `filter` are eager (`fp.algebra`); for lazy zero-allocation streaming, use `iterated(source).map(...)` or [`fp.iteration`](iteration.md).

## Reading signatures

Rendered signatures hide internal compiler plumbing so you can focus on how to
call each symbol:

| Shorthand | What it means |
|---|---|
| `[Family]` / `[Target = auto]` | Compile-time type parameter. `= auto` means Mojo infers the family or monoid automatically from your arguments unless you pass one explicitly. |
| `Fn`, `UnaryFn`, `BinaryFn`, `BorrowFn`, `ThunkFn` | Any matching plain function, closure, stored thin function pointer, or library callable. |
| `Iterable` | An existing native iterator (resumed from its current position) or an owned collection (`values^`). |
| `CaptureArgs` | The intermediate argument bundle returned by `Capture.args`, `.borrow`, `.mutable`, `.take`, and `.kwargs` before `.run(callback)`. |
| `var` / `mut` / `ref` | Native Mojo argument conventions: `var` consumes ownership (`x^`), `mut` borrows exclusively, and plain/borrowed parameters read without copying. See [Ownership and errors](../start/ownership.md). |
| `raises` / `raises E` | The call propagates exact typed errors from your callback or operation (`Never` means it cannot raise). |

## Shared rules

- **Lifetimes:** Owners must outlive every borrowed reference derived from them.
- **Stored errors vs. raised errors:** A `Result.Err` is ordinary data and never
  becomes a raised exception unless you call `raise_on_err()`. Conversely, a
  raised native error never turns into `Result.Err` unless you catch it with
  `Capture`.
- **Algebraic laws:** Typeclass laws assume pure, terminating callbacks; the
  library does not restrict side effects at compile time.
- **Compiler boundaries:** See [Support and limitations](../guides/status.md)
  for callback forms and arity limits.
