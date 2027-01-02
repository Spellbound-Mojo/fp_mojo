# Troubleshooting

When a program fails to compile, first verify your Mojo toolchain and run a
known-good example beside your file:

```sh
pixi run mojo --version                                   # Mojo 1.3.0 (421b1046)
pixi run mojo run -I src docs/examples/quickstart.mojo    # prints 42
pixi run mojo run -I src my_program.mojo
```

If the quickstart works and your file doesn't, look up the diagnostic below or
compare your call with the [Quick reference](quick-reference.md) and
[API reference](../reference/index.md).

## Common diagnostics and fixes { #symptoms }

| Symptom or compiler message | What's happening & how to fix it |
|---|---|
| `cannot import fp` | `-I src` (or `-I <package-dir>`) is missing. If installed via Pixi, run inside `pixi run mojo ...`; see [Installation](../start/installation.md). |
| `a copied value is required` / cannot implicitly copy `List` | Collections and move-only values are consumed by pipelines and folds. Transfer ownership with `values^`, borrow an iterator with `iter(values)`, or copy explicitly with `values.copy()`. |
| Incompatible native error | Two callbacks (or a callback and `.raising[E]()`) raise different error types. Map errors into one common type `E`, or declare `.raising[E]()` before raising closures. |
| `cannot call function that may raise '...Error' in context that supports an error type of 'Error'` | Running a raising deferred `Reader` or `State` action inside a plain `raises` function can fail to reduce the error alias. Wrap the `.run(...)` call in `try`/`except`, where the caught error keeps its exact type. |
| `invalid redefinition of 'def(...)'` across modules | Two modules define same-named structs and spell the same function type over them. Give the structs distinct names. |
| `pipe: stage N should take X, return Y and raise …` | Stage `N` (0-indexed in execution order) doesn't match the previous stage's output or error type. Align the types or switch to `pipeline(x).then(...)`. |
| `pipe: stage N must take one argument` | Mixing plain functions with closures/library callables in `pipe`/`flow`/`compose`. Wrap plain functions with `as_unary(...)`, or use `pipeline(x).then(...)` directly. |
| `no matching function in call to 'match'` | A `fp.match` clause captures variables or has the wrong parameter count. Pass extra data with `context=...` and give every clause one parameter per subject (plus `context` if used). |
| `fp.match: constructor X has no clause that cannot decline` | Constructor `X` is missing or only covered by guarded `fp.when[...]` clauses. Add an unguarded clause for `X` (or a catch-all clause taking the whole type). |
| `fp.match: None has no clause that cannot decline` | Matching an `Optional` without a `NoneType` clause. Add `lambda (n: NoneType) -> ...`. |
| `fp.match: clause N is never selected` | An earlier unguarded clause already covers the same constructors. Reorder clauses or guard the earlier one with `fp.when[...]`. |
| `fp.match: clause N declares field F ... as T` | A recursive field in a `Node` clause must be typed either as the folded result type (evaluated) or as the `Node` type itself (unevaluated). |
| `Choice: field F of C is recursive` | `Choice` is stack-allocated and cannot hold recursive fields. Use `Node[F]` instead. |
| Cannot copy `Result`/`Choice` into `fp.match((a, b), ...)` | A tuple of subjects owns its elements. Write `(a.copy(), b)` or move with `a^`. |
| `partial` rejects the target function | `partial` supports plain functions with up to 8 bound positional args and no `mut`/`var` remaining params. Write a short native closure instead (see [`partial`](../reference/functions.md#partial)). |
| `O0` works, `O3` loses updates in a closure capture | A known Mojo optimization issue with raising closures mutating an owned capture. Borrow with `{mut state}`, use a `MutableUnary`/`Capture.stateful` callable, or mark the closure `@always_inline`. |
| `constraint failed: OS threads are qualified only on 64-bit Linux and macOS` | `run`, `Runtime`, and `BlockingPool` require 64-bit Linux or macOS. On other targets, test async logic with `TestControl`. |
| `constraint failed: cannot erase '...': it reaches a 'Pointer' field ... not ThreadTransferable` | Payloads crossing async worker threads must own their data safely or conform to `ThreadTransferable` (see [Share state across threads](async-runtime.md#share-state-across-threads)). |
| `cannot infer type parameter` in `traverse` | Pass `traverse(collection^, fn)` without explicit type brackets, or check that `fn` returns a recognized effect (`Optional`, `Result`, `List`, `Reader`, `State`, `Writer`, `IO`). |
| `Result.fold` with two raising branches fails to compile | Both handlers must raise the exact same error type (or one must raise `Never`). In a generic wrapper with error params `X` and `Y`, add `where X == Never or Y == Never or X == Y`. |
| `NuMax sum on Metal requires -O2 or -O3` / `nonempty tensor scan on Metal requires -O3` / `tensor row fold on Metal requires -O3` / `guarded count on Metal requires ...` | `fp.numax` blocks Metal optimization levels where Mojo 1.3 can silently miscompile reductions, folds or scans. Build with `-O3` (or `-O2` for floating statistics, sums and large guarded counts); see [`fp.numax`](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules). |
| `numerical tensors must share a device context` | `run_into` or `scan` received tensors on different devices (or mixed host/GPU residency). Place every operand on the same `DeviceContext` before running—`fp.numax` never copies implicitly. |
| `device tensor requires an accelerator-enabled build` | A GPU tensor was passed to a CPU-only build (`NUMAX_CPU_ONLY` or no accelerator target). Build with accelerator support or move the tensor to host first. |
| `tensor stages must be DevicePassable ...` | A GPU filter or projection stage isn't trivially copyable/destructible or doesn't conform to `DevicePassable` with `device_type == Self`. Use a plain static function or a trivial scalar-capturing stage (counting skips this check on an unused final projection). |
| `expected a contiguous vector` | A floating sum input, scan seed vector or typed destination has a non-unit stride. Use contiguous storage for that operand. |
| `expected a positive vector stride` | A typed input with multiple elements has a zero or negative stride. Pass a forward view with a positive stride. |
| `missing tensor columns` or `column dtypes must match the logical value` | Check the starting slot and pass one tensor per [field](../reference/numax.md#read-columns-as-one-value). Optional and Result flags use `Int32`. |
| `columns require equal lengths` | A single logical item needs one entry in every field. Check the column lengths before zipping with another vector. |
| `invalid or unequal segment boundaries` | Equal lengths can hide different partitions. Compare the exclusive ends, including repeated ends for empty segments. Keep them unchanged during use. |
| `broadcast shape must match the retained axes` | Use the [retained shape](../reference/numax.md#reuse-an-axis-result) or keep the repeated dimension with extent one. Other axes can match or have extent one. |
| `destination must be disjoint from every input` | The output overlaps an input's physical span, including gaps in a strided view. Use separate storage. |
| First build is slow, later builds are fast | Mojo caches compiled generics in `MODULAR_CACHE_DIR`. Measure cold compile times with an empty cache dir (see [Benchmarks](../contributing/benchmarks.md)). |

## Tips for diagnosing failures

- **Reading `fp.match` errors:** Clause indices are 0-based. At runtime,
  clauses matching the active constructor run top to bottom; a failing `fp.when`
  guard falls through to the next matching clause, while a raised error stops
  the match immediately.
- **Keep error channels separate:** Don't catch every exception and treat it as
  iterator exhaustion or a failed match. See
  [Keep failure channels apart](../start/ownership.md#keep-failure-channels-apart)
  and the [Results tutorial](../tutorial/results.md).
- **Reporting a compiler crash or hang:** A compiler crash or timeout is never a
  valid rejection. Save a minimal reproducer with the Mojo version, optimization
  level (`-O0` vs `-O3`), platform, and full stderr. See
  [Support and limitations](status.md) for known compiler boundaries and
  workarounds.
