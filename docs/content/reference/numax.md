# fp.numax

Optional extension that runs [`fp.arrays`](arrays.md) jobs directly on
[NuMax](https://github.com/ehsanmok/numax/tree/v0.5.0) tensors—using the input
tensor's own CPU or GPU context with zero Python dependency. Core `fp` never
imports NuMax or MAX until you explicitly import `fp.numax`. For hands-on
walkthroughs, start with
[18. Numerical tensor jobs with NuMax](../tutorial/numax.md) and
[19. GPU programming with FP Mojo](../tutorial/gpu.md).

```text
from fp.numax import indexed
from fp.arrays import Above, AtLeast, ParallelMonoid
```

Install `numax==0.5.0` alongside `fp_mojo` (see
[Installation](../start/installation.md#install-with-pixi)), then switch
`from fp.arrays import indexed` to `from fp.numax import indexed`. Every
existing host `List` and `Span` job keeps working, and tensor overloads light
up automatically.

## Quick lookup

| What you want to do | Expression | Where the result lives |
|---|---|---|
| **Map generic numerical functions (`ndtr`, `log_expit`, custom `FloatLike`)** | `indexed().map[ndtr]().map[log_expit]().run(x)` | New tensor on `x`'s context (**queued** on GPU) |
| **Fused map + floating-point sum (no intermediate vector)** | `indexed().map[ndtr]().sum(x)` | Host scalar (reassociates; `-O2`/`-O3` on Metal) |
| **Write a unary map, zip, or broadcast scalar into existing storage** | `job.run_into(out, xs)` / `job.run_into(out, xs, ys)` | Writes into disjoint static `out` and **completes** |
| **Drop back to a standard `fp.arrays` plan (filters, slices, `Dual`)** | `job.specialize[Float32]()` | Standard [`Plan`](arrays.md#Plan) |
| **Filter and project a contiguous vector in order** | `indexed().filter(Above(Int32(0))).map[ratio]().run(x)` | Exact-length vector on `x`'s context (completed) |
| **Reuse a unary `flow` or `compose` after a guard** | [`indexed().filter(p).map(transform^).run(x)`](#guarded-selection-and-counts) | Completed tensor on the input context |
| **Count matches without running the final projection** | `indexed().filter(Above(Int32(0))).map[ratio]().count().run(x)` | Host `Int` (skips `ratio`) |
| **Exact integer sum over a contiguous vector** | `indexed().sum().run(x)` | Integral scalar of `x`'s dtype |
| **Ordered monoid reduction (empty allowed vs. nonempty)** | `indexed().combine_all[P]().run(x)` / `.reduce[P]().run(x)` | Host scalar (`reduce` raises on empty) |
| **Per-row inclusive/exclusive prefix or suffix** | `indexed().prefix[P, reverse, exclusive](rows).run(x)` | Tuple `(totals, values)` on `x`'s context |
| **Per-row seeded scan (forward or reverse)** | `indexed().scan[step, reverse](rows).run(seeds, x)` | Tuple `(final_states, emissions)` on `x`'s context |

## Numerical maps, zips, and scalar broadcasts

Leave your numerical functions generic over `[T: FloatLike]` (from
`numax.core`). Built-in functions from `numax.special` (`ndtr`, `log_expit`,
`xlogy`) and `numax.core.functional` (`add_op`, `max_op`) work out of the box
alongside your own helpers:

```text
from fp.numax import indexed
from numax.core import FloatLike
from numax.special import log_expit, ndtr, xlogy

var score = indexed().map[ndtr]().map[log_expit]()
var probs = score.run(xs)          # new tensor on xs's context
var total = score.sum(xs)          # fused host scalar sum
score.run_into(out, xs)            # completed write into disjoint static tensor

def twice[T: FloatLike](x: T) -> T:
    return x + x

def combine[T: FloatLike](x: T, y: T) -> T:
    return x * x + y

var rhs = indexed[1]().map[twice]()
var both = indexed().map[twice]().zip_with[combine](rhs).map[twice]()
both.run_into(out, xs, ys)         # fused binary pass on lists, spans, or static tensors

var scaled = indexed().map[twice]().map[combine](Float32(0.5))
scaled.run_into(out, xs)           # broadcast right-hand scalar
```

Every function in a numerical map must be pure, total, lane-independent, and
return the same type `T` it received.

| Operation | Host lists and spans | NuMax tensors |
|---|---|---|
| **Unary `.run(xs)`** | Returns a `List[Scalar[d]]` | Returns a new tensor with matching shape, dtype, and context (accepts vectors, matrices, and `TensorView`s). **Queued asynchronously on GPU**—keep input owners alive and untouched until `to_host()` or `ctx.synchronize()`. |
| **Unary `.sum(xs)`** | Use `iterated(xs^).sum()` or `specialize[T]()` | Accepts contiguous floating vectors and returns a host scalar (`0` on empty). Fuses the map inside the reduction with no intermediate vector. May reassociate floating-point additions; requires `-O2` or `-O3` on Metal for nonempty vectors. |
| **Unary `.run_into(out, xs)`** | Writes into disjoint `List` or `Span` | Writes into an existing, disjoint static row-major `Tensor` of the same shape, dtype, and residency, and **waits for completion**. |
| **Zip `.run(xs, ys)` / `.run_into(out, xs, ys)`** | Runs up to the shorter length (accepts any mix of `List` and `Span`) | `.run_into(out, xs, ys)` writes an equal-shape static tensor on the same context and **waits for completion**. |
| **Bound right scalar `.map[f](s)`** | Works with `.run(xs)` and `.run_into(out, xs)` | `.run_into(out, xs)` broadcasts `s` across every element and **waits for completion**. |

Keep these composition rules in mind:

- **Input slots:** Input `0` (`indexed()`) is always the left branch and input
  `1` (`indexed[1]()`) is the right branch. The right branch can't run alone,
  and only generic unary maps can precede a zip.
- **Drop back to standard `fp.arrays`:** Call `.specialize[Float32]()` on any
  unary, binary, or scalar-bound numerical job to turn it into an ordinary
  [`Plan`](arrays.md#Plan) where you can add filters, slices, or type-changing
  maps (bound scalars keep their exact type). For non-scalar `FloatLike` values
  like `Dual[Float64]`, specialize at `Dual[Float64]` and bind to indexed host
  views.
- **Composing with other NuMax ops:** Pass mapped tensors straight into NuMax
  operations like `softmax` or `rfft`, and allocate outputs with
  `empty_like(...)` to match layouts. Always keep the source of any queued map
  alive until the downstream consumer completes.
- **Using NuMax functions in plain `fp.arrays`:** Even without `fp.numax`, you
  can pass instantiated NuMax functions like `ndtr[Float32]` (or `ndtr[Pack]`
  when each element is already a SIMD pack) to ordinary `fp.arrays` plans.

## Ordered reductions, prefixes, and scans

For a contiguous rank-1 NuMax tensor or `TensorView`, the same single-input
terminals you use on host lists run on the tensor's CPU or GPU context and
**complete before returning**:

| Job | Output | Notes |
|---|---|---|
| `indexed().sum().run(x)` | Host scalar of `x`'s integral dtype | Exact integer sum (`0` on empty); every partial and total subset sum must fit `x.dtype` |
| `indexed().combine_all[P]().run(x)` | Host scalar | Returns `P`'s identity on empty input |
| `indexed().reduce[P]().run(x)` | Host scalar | Raises on empty input |
| `indexed().prefix[P, reverse, exclusive](rows).run(x)` | `(totals, values)` tensors on `x`'s context | One total per row, one prefix/suffix per position; empty rows return identity |
| `indexed().scan[step, reverse](rows).run(seeds, x)` | `(final_states, emissions)` tensors on `x`'s context | One seed per row on `x`'s context; empty rows keep their seeds |

Pass a [`ParallelMonoid`](arrays.md#ParallelMonoid) as `P`. Its `combine`
operation must be pure, non-raising, match `x`'s scalar type, and give the same
answer for any associative regrouping of adjacent elements—it does **not** need
to be commutative. For example, keeping the first nonzero value preserves input
order while still parallelizing across contiguous groups:

```text
from fp.algebra import Monoid
from fp.arrays import ParallelMonoid

struct First(Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return 0

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return left if left != 0 else right

struct OrderedFirst(ParallelMonoid):
    comptime Algebra = First
```

Row and sizing rules:

- `rows` must be positive and divide `x.size()` evenly.
- Pass `reverse=True` for a suffix or right-to-left scan, and `exclusive=True`
  for a prefix or suffix that excludes the current element (both default to
  `False`).
- In `scan`, the carry (`seeds`), input (`x`), and emitted scalar types can all
  differ. A reverse scan writes each emission back to its original index.
- Reductions and prefixes support up to 2³⁰ elements and rows.
- Tensor jobs take a single input slot; to combine multiple tensors beforehand,
  feed a completed or queued numerical map as `x` and keep its source owner
  alive until the job finishes.

## Guarded selection and counts

Filter a contiguous rank-1 vector and project only the accepted elements in
input order:

```text
from fp.arrays import Above
from fp.numax import indexed
from numax.core.tensor import asarray

def ratio(var x: Int32) -> Int64:
    return 120 // Int64(x)

var query = indexed().filter(Above(Int32(0))).map[ratio]()
var matches = query.run(x)           # exact-length Int64 vector on x's context
var count = query^.count().run(x)    # host Int; skips ratio completely
```

- **Projection runs only on matches:** Values rejected by the predicate never
  reach `ratio`, so partial projections like division stay safe.
- **Chaining projections:** Use one `.map` per step. For example, with
  `add` from `fp.arrays`, `.map[ratio]().map(add(Int64(n)))` divides
  first and then adds a runtime offset. Both steps run only on matches.
  To reuse the same transformation, build
  `var transform = flow(stage[ratio](), add(Int64(n)))` and pass
  `.map(transform^)` after the guard. Each stage of a unary `flow` or
  `compose` must meet the GPU stage contract below. Import `flow` or
  `compose` from `fp.functions` and `stage` from `fp.arrays`.
- **Exact output length:** `run(x)` reads the match count and returns a newly
  allocated rank-1 tensor of the exact matching length on `x`'s context,
  completing before it returns. Call `.to_host()` when you want a host `List`.
- **GPU stage contract:** Every predicate and projection running on GPU must be
  pure, non-raising, trivially copyable and destructible, and implement
  `DevicePassable` with `device_type == Self`. Counting skips this requirement
  on an unused final projection, so `filter(p).map(host_only).count().run(x)`
  still runs on GPU. A later filter changes what counts as a match.
  In `filter(p).map(transform^).filter(q).count().run(x)`, the first
  predicate guards the transformation and `q` tests its result.
- **Maximum input length:** Up to 2³¹ − 1 elements.

## Residency, lifetimes, and Metal optimization rules

**No silent CPU fallback or hidden transfers:**

- Every operation executes on the input tensor's context. Running a GPU tensor
  on a CPU-only build raises `device tensor requires an accelerator-enabled build`.
- Multi-tensor calls (`run_into` and `scan`) require all operands to share the
  same residency—and the exact same device context on GPU—or they raise
  `numerical tensors must share a device context` without modifying outputs.
- Vector terminals require contiguous rank-1 tensors (unit stride when
  `size > 1`); strided views raise `expected a contiguous vector`.
- Dense unary `run(x)` is the **only** queued GPU operation—keep its input
  owner alive until you read `to_host()` or call `ctx.synchronize()`. Every
  other call (`run_into`, `sum`, `reduce`, `combine_all`, `prefix`, `scan`,
  guarded `run`, and `count`) synchronizes before returning.
- Ordinary pure `fp` functions also work inside your own MAX kernels.

**Metal optimization-level requirements (Mojo 1.3):**

Lower optimization levels on Apple Metal can miscompile specific reductions and
scans, so `fp.numax` checks `optimization_level` before launching and raises a
clear error instead of returning wrong answers:

| Operation on Metal GPU | Minimum optimization flag | Behavior below minimum |
|---|---|---|
| Nonempty floating `.sum(x)` | `-O2` (or `-O3`) | Raises `NuMax sum on Metal requires -O2 or -O3` |
| Nonempty guarded `.count().run(x)` (`1..65,535` elements) | `-O1` | Raises `nonempty guarded count on Metal requires at least -O1` |
| Nonempty guarded `.count().run(x)` (`>= 65,536` elements) | `-O2` (or `-O3`) | Raises `two-pass guarded count on Metal requires -O2 or -O3` |
| Nonempty `.scan[step](rows).run(seeds, x)` | `-O3` | Raises `nonempty tensor scan on Metal requires -O3` |
| Empty inputs, dense `.count()`, guarded `.run(x)`, reductions, prefixes, unary/binary maps | Any (`-O0`–`-O3`) | Runs normally |

See [Support and limitations](../guides/status.md) and
[Troubleshooting](../guides/troubleshooting.md) for quick diagnostic lookups,
and [fp.arrays](arrays.md) for host `Executor`, `Report`, `prepare`, and the
full generated API reference.
