# API reference

This reference covers the public API on `main` for Mojo 1.3.0. Every package
page opens with a quick-lookup table, core usage rules, and runnable examples,
followed by its types and functions grouped by task. Core types and key
functions include short examples. Choose **Full program** below a snippet
to get the tested Mojo file with its imports and setup.

New to FP Mojo? Start with the [Quick reference](../guides/quick-reference.md)
for everyday patterns, [Choose an API](../start/choosing-api.md) to pick the
right entry point, or the [Tutorials](../tutorial/index.md) for a hands-on
walkthrough.

## Packages

Import each symbol from the package that owns it, or import everyday names
directly from the root `fp` prelude (see
[Import from source](../start/installation.md#import-from-source)).

### Everyday core

| Package | What it gives you |
|---|---|
| [`fp.functions`](functions.md) | Fluent `pipeline`, eager `pipe`, `flow`, `compose`, `partial`, and `kleisli` |
| [`fp.iteration`](iteration.md) | Zero-allocation lazy `iterated(...)` chains, folds, reductions, scans, and searches |
| [`fp.arrays`](arrays.md) | Reusable jobs, executor placement, borrowed spans and queued MAX operations |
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
| [`fp.algebra.contracts`](algebra.contracts.md) | Compile-time operation contracts (`MapContract`, `TraverseContract`, etc.) for writing [generic wrappers](../guides/generic-wrappers.md) |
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
