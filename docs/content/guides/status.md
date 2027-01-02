# Support and limitations

This page lists supported platforms, major capabilities, and practical compiler
or API boundaries that affect how you write FP Mojo code.

## Platforms and compiler versions

FP Mojo on `main` targets **Mojo 1.3.0** (`421b1046`) on **Linux x86-64** and
**macOS arm64** (host runtime and async `Runtime` / `BlockingPool`). The
optional `device` environment pairs Mojo 1.3.0 with MAX 26.8.0.

See [Installation](../start/installation.md) to set up the locked environment
and [Ownership and errors](../start/ownership.md#choosing-lambda-annotations)
for Mojo 1.3 lambda annotation rules.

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
  `ValidationFamily` (`accumulate_errors()`, `par_traverse`,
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
- **Independent array jobs (`fp.arrays`):** Reusable `indexed()` plans over
  independent positions, borrowed spans (`Indexed`, `Selection`), scalar/SIMD
  host execution and inspection (`Executor`, `Report`), and shared terminals
  (`Count`, `Compact`, `Dense`, `Reduction`, `Prefix`, `Scan`).
- **[Tensor jobs](../reference/numax.md) (`fp.numax`, optional)**
  run on the input tensor's CPU or GPU context. Use floating-point numerical
  maps and zips, or compose typed maps, slices and positional zips
  before ordered reductions, row folds, prefixes, seeded scans and guarded selection.
  Read and write pairs, Optional and Result values as
  [separate scalar columns](../reference/numax.md#read-columns-as-one-value).
  Compose [axis changes](../reference/numax.md#change-a-tensors-shape) before
  a reduction. Map, zip, search or scan [packed segments](../reference/numax.md#reuse-a-packed-selection)
  or fold the matches directly. Pair row and group consumers with `&`, count matches along a tensor
  axis or compute means and variances on just the accepted values.
  Use [`run_resident`](../reference/numax.md#reuse-a-one-element-result)
  to feed a scalar or optional answer into another tensor job.
- **Functional control flow (`fp.control`):** Carry-threading `while_loop`,
  `fori_loop`, `_mut` variants for stateful library bodies, carry/output `scan`
  (forward and reverse), and compile-time loop unrolling (`unroll=0` or fixed
  chunk factors).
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
| **Mutating owned captures in closures** | Raising closures that mutate an owned capture can lose updates at `-O3` on Mojo 1.3. | Borrow the variable with `{mut x}`, use a mutable library callable (`MutableUnary` / `Capture.stateful`), or mark the closure `@always_inline`. |
| **Generic adapter composition** | A single generic factory that combines `map` and `scan_left` (or drops standard `T`/`U`/`A` callback parameter names) can lose callback metadata during Mojo specialization. | Keep generic adapter factories separate and compose them at a concrete call site; use [`fp.algebra.contracts`](../reference/algebra.contracts.md) for generic algebra wrappers. |
| **Deferred Reader/State callbacks** | Deferred recipes borrow native closures until `.run(...)` finishes. | Keep the closure alive until `.run(...)`, or pass an owned library callable (`as_unary(f^)`). |
| **Raising deferred `.run(...)`** | A raising deferred computation's typed error cannot propagate out of a plain untyped `raises` function directly. | Catch it with `try`/`except`, where it keeps its exact typed error. |
| **`State` traversal & `local`** | `State` traversal requires a base whose carrier keeps one type across steps; `local` rejects results that borrow the temporary environment. | Keep return values owned or independent of the scoped environment. |
| **`WriterT` `pure`** | Requires a `Monoid` whose `empty()` does not raise. | Use a non-raising monoid for `pure`. |
| **`fp.numax` tensor jobs** | Requires `numax==0.5.0`. Allocating typed maps and zips accept positive strides. Ordinary higher-rank zips require equal shapes. [Padded inputs](../reference/numax.md#change-a-tensors-shape) can require a gather. Use contiguous destinations, one shared device context across operands, and trivially copyable/destructible `DevicePassable` GPU stages (with `device_type == Self`). Only generic unary `FloatLike` maps queue GPU work. | Keep inputs alive until `to_host()` or `ctx.synchronize()`. Use `.specialize[T]()` for ordinary host `fp.arrays` plans. |
| **`fp.numax` on Metal GPU** | Mojo 1.3 requires `-O2`/`-O3` for nonempty floating `.sum(x)` and guarded `.count()` on ≥65,536 elements, `-O1`+ for guarded `.count()` on 1–65,535 elements, and `-O3` for whole, row and segment folds, axis endpoints, segment searches, nonempty scans and nonempty packed prefixes. Boundary checks use the count rules. Unsafe levels raise before launch. | Use `-O3` for all supported operations. See [`fp.numax`](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules). |

Running into a compiler error? Check [Troubleshooting](troubleshooting.md) for
exact diagnostics and fixes.
