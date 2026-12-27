# Support and limitations

This page lists supported platforms, major capabilities, and practical compiler
or API boundaries that affect how you write FP Mojo code. For the compiler
internals behind these boundaries, see
[Native Mojo boundaries](../architecture/native-boundaries.md).

## Platforms and compiler versions

The examples on `main` use **Mojo 1.3.0** (`421b1046`). The
[Linux x86-64 checkpoint](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64)
covers commit `65be9ce`. All 24,694 checks passed across source and
precompiled imports, O0 and O3, and both async runtime profiles.
This includes the [Mojo 1.3 changes](../architecture/mojo-13.md) and the
[iterator refactor](../architecture/architecture-consolidation.md#phase-8-review-performance-and-qualify-the-result).
The [focused T4 checks](../architecture/architecture-consolidation.md#phase-7-consolidate-owners-and-prove-extensibility)
cover the optional backend. macOS arm64 and overnight load require separate
qualification.

See [Mojo compatibility](../guides/compatibility.md) for version migration notes.

## Capability overview

- **Fluent pipelines & combinators:** `Pipeline` and `Iter` share named
  operations (`map`, `filter`, `filter_map`, `flat_map`, `fill`, `replace`,
  `void`, `tuple_left/right`, `pair_with`, `tap_each`, `flat_tap`,
  `flat_pair_with`, `before`, `followed_by`, `if_effect`, `map2`, `map_n`,
  `product_n`, `ap`) that delegate to a single canonical family implementation
  (see [Combinators](../reference/combinators.md#containers-and-capabilities)).
- **Traversals & effectful reductions:** `traverse`, `sequence`, `traverse_tap`,
  `traverse_void`, `flat_traverse`, `traverse_filter`, `filter_effect`,
  `fold_effect`, `fold_map_effect`, `any_effect`, `all_effect`, `find_effect`,
  and `find_map_effect` infer native and effect targets automatically.
- **Typed errors, recovery & validation:** `Result`, `NonEmptyList`, `Ior`,
  `ValidationFamily` (`par_map_n`, `par_product_n`, `par_traverse`,
  `par_sequence`), and `ApplicativeError` / `ErrorMapping` (`recover`,
  `recover_if`, `or_else`, `or_else_if`, `tap_err`, `flat_tap_err`, `ensure`,
  `map_both`, `redeem`, `redeem_with`, `attempt_tap`) across `Result`,
  `ValidationFamily`, `ResultT`, and lifted `ReaderT`/`StateT`/`WriterT`/`OptionalT`.
- **Effects & capabilities (MTL):** `Reader`, `State`, `Writer`, monad
  transformers, and compile-time capability traits (`Ask`, `Local`, `Stateful`,
  `Tell`, `Listen`, `Censor`) with positional lifting (`Lift*`).
- **Structured async concurrency (`fp.effects.async_runtime`):** Stack-safe
  `IO[T, E]`, cancelable `Fiber`s, `both`, `race`, `race_pair`, timeouts,
  `Supervisor`, `Resource`, `BlockingPool`, `Ref`, `Deferred`, `Queue`,
  `Semaphore`, unbounded and bounded `par_traverse` / `par_traverse_n`,
  work-stealing and current-thread profiles, and virtual-time `TestControl`
  (see [Async runtime guide](async-runtime.md#run-a-collection-concurrently)).
- **Exhaustive pattern matching & DAGs:** `Choice`, `Node`, `InductiveUnion`,
  `GraphView`/`GraphScratch`, `fp.match`, `fp.when`, and `fp.rewrite`.

## Practical boundaries and workarounds

| Area | Current boundary | Workaround |
|---|---|---|
| **Partial application** | `partial` binds a positional prefix of up to 8 arguments of a plain function. No keywords, reordered args, `mut` params, capturing targets, or nesting. | Use a native closure. |
| **Lazy iteration callbacks** | Lazy stages (`map`, `filter`, `scan_map`, etc.) cannot raise. | Return `Result[T, E]` elements and handle failures at a terminal. |
| **Match clauses** | `fp.match` and `fp.rewrite` take 1–16 plain functions or non-capturing lambdas and up to 3 subjects. Guards (`fp.when`) don't count toward exhaustiveness. | Pass extra data via `context=` or as an additional tuple subject; include an unguarded fallback clause. |
| **Match ownership** | `fp.match` borrows subjects read-only and returns values, not references into the subject. | Use `Result.fold_owned`, `Choice.unwrap`, or `Optional.take` to move payloads out. |
| **Native `Variant`** | `fp.match` does not match raw stdlib `Variant` directly. | Wrap constructors with `Data`/`Cases` and `Choice[F]`. |
| **Pipeline stages** | `pipe`, `flow`, and `compose` accept 2–8 plain functions directly. | Use `pipeline(x).then(f)...get()` for unlimited stages or mixed closures; call `.raising[E]()` before raising closures. |
| **Named/defaulted params** | Library operations don't bind named or defaulted parameters of a passed function. | Wrap the call in a short closure. |
| **Capture arguments** | `Capture[E]` binds up to 8 owned positional args, or up to 3 mixed `borrow`/`mutable`/`take` args plus a homogeneous `kwargs` pack. | Wrap other call shapes in a zero-argument closure passed to `Capture[E]().run(...)`. |
| **Async `IO` callbacks** | `IO` cannot store capturing native closures (since fibers can suspend across scheduler steps). | Pass plain functions or owned library callable structs. |
| **Mutating owned captures in closures** | Raising closures that mutate an owned capture can lose updates at `-O3` on Mojo 1.2/1.3. | Borrow the variable with `{mut x}`, use a mutable library callable (`MutableUnary` / `Capture.stateful`), or mark the closure `@always_inline`. |
| **Deferred Reader/State callbacks** | Deferred recipes borrow native closures until `.run(...)` finishes. | Keep the closure alive until `.run(...)`, or pass an owned library callable (`as_unary(f^)`). |
| **Raising deferred `.run(...)`** | A raising deferred computation's typed error cannot propagate out of a plain untyped `raises` function directly. | Catch it with `try`/`except`, where it keeps its exact typed error. |
| **`State` traversal & `local`** | `State` traversal requires a base whose carrier keeps one type across steps; `local` rejects results that borrow the temporary environment. | Keep return values owned or independent of the scoped environment. |
| **`WriterT` `pure`** | Requires a `Monoid` whose `empty()` does not raise. | Use a non-raising monoid for `pure`. |

Running into a compiler error? Check [Troubleshooting](troubleshooting.md) for
exact diagnostics and fixes.
