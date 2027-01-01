# 18. Numerical tensor jobs with NuMax

[Lesson 17](arrays.md) introduced reusable `indexed()` jobs over host lists and
spans. With the optional `fp.numax` extension, those same jobs run directly on
[NuMax](https://github.com/ehsanmok/numax/tree/v0.5.0) tensors—on CPU or GPU,
with zero Python dependency and zero silent host/device transfers.

## Set up `fp.numax`

Core `fp` never imports NuMax or MAX until you import `fp.numax`:

- **From Mojo Forge:** Run `pixi add "numax==0.5.0"` in a project that already
  has `fp_mojo`, then change `from fp.arrays import indexed` to
  `from fp.numax import indexed`.
- **From a repository checkout:** Assemble the optional package tree alongside
  `src/fp` and run inside the locked NuMax environment:

```sh
bash recipe/assemble.sh .cache/tensors
pixi run --locked --manifest-path experiments/numax/pixi.toml \
  mojo run -O3 -I .cache/tensors docs/examples/numax/numerical_pipeline.mojo
```

Every host `List` and `Span` job continues to work unchanged after switching
the import; NuMax tensor overloads activate automatically whenever you pass a
tensor or `TensorView`.

## Generic `[T: FloatLike]` maps, fused sums, zips, and `Dual` AD

Write numerical helper functions generically over `[T: FloatLike]` (from
`numax.core`). Built-in functions from `numax.special` (`ndtr`, `log_expit`,
`xlogy`) and `numax.core.functional` (`add_op`, `max_op`) compose directly with
your own helpers:

<!-- source: docs/examples/numax/numerical_pipeline.mojo -->

Here are four ways to use the same numerical functions.

- **Fused unary `.run(xs)` and `.sum(xs)`.** `score` chains `ndtr` and
  `log_expit` into a single fused pass. `score.run(xs)` returns a new tensor on
  `xs`'s context (CPU here, or GPU if `xs` was created with a `DeviceContext`),
  while `score.sum().run(xs)` reduces the mapped values directly into a host scalar
  (`-1.7689354`) with no intermediate vector.
- **Allocate a result or reuse a buffer.** `zipped` pairs input
  `0` (`indexed().map[twice]()`) with input `1` (`indexed[1]()`) through
  `combine`, writing `[9.0, 22.0, 43.0, 72.0]` into a fresh static
  tensor `out` with `zipped.run(left, right)`. `broadcast` binds a right-hand scalar `Float32(0.5)` and writes
  `[1.5, 4.5, 9.5, 16.5]` into the same buffer with `broadcast.run_into(out, left)`.
- **Compute just the total.** `zipped.sum().run_into(scalar, left, right)`
  writes 146 into a one-element tensor. The write completes on the input
  context. Only the example's `to_host()` reads the value back. Use
  `broadcast.sum().run(left)` to return 32 directly to the host.
  The same jobs also work with contiguous vectors of runtime length.
  A numerical zip requires equal lengths. To pass a completed total
  to a typed vector zip, use [a singleton operand](../reference/numax.md#reuse-a-one-element-result).
- **Dropping back with `.specialize[T]()`.** Calling `.specialize[Dual[Float64]]()`
  turns the exact same `zipped` plan into an ordinary `fp.arrays` plan over
  NuMax dual numbers. For `f(x, y) = (2x)^2 + y` at `(3, 4)`, `ad_view.at(0)`
  computes both the value (`40.0`) and exact forward-mode derivative (`24.0`).
  Use `.specialize[Float32]()` to add a slice or inspect a numerical map
  with the host executor. A typed filter already supplies that information.
  Try `indexed().map[twice]().filter(Above(Float32(0))).run(xs)` with
  `Above` from `fp.arrays`.

Every function used in a generic numerical map must be pure, total,
lane-independent, and return the same type `T` it took.

## Ordered reductions, per-row prefixes, scans, and guarded selection

For rank-1 tensors or views with positive strides, `fp.numax` runs the same
ordered reductions, prefixes, seeded scans, and guarded selections you learned
in [Lesson 17](arrays.md) directly on the tensor's own CPU or GPU context:

<!-- source: docs/examples/numax/ordered_and_selection.mojo -->

- **Associative, non-commutative `ParallelMonoid`.** `FirstNonZero` keeps the
  leftmost nonzero value. Reordering elements would break it, but regrouping
  adjacent sub-ranges preserves the answer—so `combine_all[OrderedFirst]()`
  returns `7` and `prefix[OrderedFirst](rows=2)` returns row totals `[7, 5]`
  and inclusive prefixes `[0, 7, 7, 0, 0, 5]`.
- **Fold part of each row.** `fold_rows[first_two](2)` starts a fresh
  consumer for each row. The first row contributes `0 + 7`, the second
  `0 + 0`. Neither consumer reads the third position. The fold writes
  `[7, 0]` into the previous totals buffer. The next job reuses the
  completed prefix vector, writing just two positions and leaving
  the other four unchanged.
- **Sum and count matches in one pass.** The consumer `summary` pairs
  `sum` with `count`. Filtering out zeros keeps `[7, 3]` in the first
  row and `[5]` in the second. Unpack the result to get the sums
  `[10, 5]` and counts `[2, 1]` in separate tensors. See
  [Fold matching values together](../reference/numax.md#fold-matching-values-together).
- **Per-row reverse seeded scans.** `scan[advance, reverse=True](rows=2)` runs
  each row right-to-left using one `Int32` seed per row (`[10, 20]`), `Int16`
  inputs, and `Float32` emissions, writing each emission back to its original
  index (`finals == [16, 15]`).
- **Guarded vector selection.** `indexed().filter(Above(Int32(0))).map[ratio]()`
  rejects `0` and `-2` before `ratio` (`120 // x`) ever executes, returning an
  exact-length 3-element `Int64` tensor `[40, 24, 12]` on `divisors`'s context.
  To reuse space, reserve one slot per candidate. Here
  `query.run_into(buffer, divisors)` returns `3` and writes only the first
  three of six slots. Calling `query^.count().run(divisors)` skips
  `ratio` entirely. For just the total, finish the guarded map with
  `.sum().run(divisors)`. The three quotients add up to 76 without
  allocating a vector for the matches. A shifted sum gives 85.
- **Reusing a transformation.** The example passes
  `flow(stage[ratio](), add(Int64(3)))` to both an iterator and a guarded
  tensor job. Both produce `[43, 27, 15]`. The iterator borrows the chain
  during collection. The tensor job takes ownership with `.map(transform^)`
  and can run again on another input.
- **Reusing the result.** A typed zip with `indexed[1]().broadcast()`
  reads the one-element sum directly. The two-output `fork` produces
  a vector of successors and a separate vector of quotients. Neither
  example needs an intermediate host list.
- **Keeping matrix coordinates.** All four divisors in the integer matrix
  are positive, so the example can map `ratio` directly. The result
  still has two rows and two columns. Calling `sum(axis=1)` on the
  original matrix gives row totals `[5, 9]`. Using `axis=0` gives column
  totals `[6, 8]`. Use the same approach with a zip
  when both inputs have the same shape. See the
  [layout rules](../reference/numax.md#typed-maps-and-zips).
- **Normalize each row.** For weights `[[1, 3], [4, 4]]`, first reduce
  axis 1. Use `indexed[1]().broadcast(axis=1)` to pass the two totals
  directly to a typed zip. The result is `[[0.25, 0.75], [0.5, 0.5]]`.
  The example then calls `mean_variance(axis=1)` once to get row means
  `[2, 4]` and population variances `[1, 0]`. It broadcasts the means
  directly, subtracts them, squares the deviations and sums each row.
  The result `[2, 0]` equals the variances times the row length. See
  [Reuse an axis result](../reference/numax.md#reuse-an-axis-result).

## Compose FP jobs with native NuMax operations

Because a generic unary `.run(x)` returns a standard NuMax `Tensor` with matching shape,
dtype, and context, you can feed FP outputs straight into `softmax`, `rfft`,
and other NuMax operations, and allocate matching output buffers with
`empty_like`:

<!-- source: docs/examples/numax/compose_softmax_fft.mojo -->

- In the first pipeline, `indexed().map[twice]().run(x)` doubles a `2 × 4`
  matrix of logits before `softmax` normalizes each row and a broadcast
  `scale(100.0)` writes percentages into `percentages` (`25.0` on row 0;
  `4.3164535` for the trailing element of row 1).
- In the second pipeline, `rfft` consumes the scaled 8-sample real signal and
  returns `(real, imag)` frequency tensors; `indexed().zip_with[power](indexed[1]())`
  fuses `re * re + im * im` into one pass over both outputs (`spectrum[0] == 4.0`,
  `spectrum[4] == 0.0`).
- Passing `run_pipeline[gpu=True](ctx)` with a `DeviceContext` moves the entire
  workflow onto the GPU without changing any FP job definition.

## Residency, synchronization, and Metal rules

`fp.numax` never hides copies or silently falls back to CPU:

| Rule | What happens if violated |
|---|---|
| **Device context comes from the input tensor** | Passing a GPU tensor on a CPU-only build raises `device tensor requires an accelerator-enabled build`. |
| **Multi-tensor calls share one residency and context** | Mixing host and GPU tensors (or two different GPU contexts) in a zip, `run_into` or `scan` raises `numerical tensors must share a device context` without modifying outputs. |
| **Typed reads accept positive strides** | Keep the destination, scan seeds and numerical floating sum inputs contiguous. A multi-element vector with the wrong stride raises before launch. |
| **Only generic unary `FloatLike` maps queue GPU work** | Keep input owners alive and unchanged until `to_host()` or `ctx.synchronize()`. A plain count only checks the length. |
| **Metal GPU optimization minimums (Mojo 1.3)** | Use `-O3` for row folds and nonempty seeded scans. Use at least `-O2` for nonempty floating statistics. Lower levels can also reject floating sums and guarded counts. See the [Metal requirements](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules). |

For every signature and limit in one place, see the
[`fp.numax` reference](../reference/numax.md). Next, look closely at running
both `fp.numax` jobs and your own custom MAX GPU kernels in
[19. GPU programming with FP Mojo](gpu.md).
