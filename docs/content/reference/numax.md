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
| **Fused map + floating-point sum (no intermediate vector)** | `indexed().map[ndtr]().sum().run(x)` | Host scalar (reassociates; `-O2`/`-O3` on Metal) |
| **Allocate a numerical zip or scalar broadcast** | `paired.run(x, y)` or `scaled.run(x)` | Completed tensor on the input context, matching shape and dtype |
| **Transform a typed vector or a view with positive stride** | `indexed().slice(1, 6, 2).map[widen]().run(x)` | Completed vector of the projected scalar type |
| **Keep a search result on the device** | `var (present, value) = indexed().find(p).run_resident(x)` | Two completed one-element vectors |
| **Read a stored Optional** | `indexed().columns[Optional[Int32]]().map[amount]().run(flags, xs)` | [Decode adjacent columns](#read-columns-as-one-value) inside the projection |
| **Reorder three axes** | `indexed().permute(2, 0, 1).run(x)` | Owned tensor with axes in the requested order |
| **Use a resident singleton** | `indexed().zip_with[delta](indexed[1]().broadcast()).run(x, total)` | Vector with the length of `x` |
| **Compute a floating statistic** | `indexed().mean().run(x)` or `indexed().maximum(axis=1).run(x)` | Host scalar for a vector, resident vector for a matrix axis |
| **Reuse one value per row** | `indexed().zip_with[normalize](indexed[1]().broadcast(axis=1)).run(x, totals)` | Completed matrix on the input context |
| **Compute row means and variances** | `indexed().mean_variance(axis=1).run(x)` | Two completed vectors from one reduction |
| **Count by column** | `indexed().filter(Above(Int32(0))).count(axis=0).run(x)` | One resident `Int32` per column |
| **Combine in order** | `indexed().combine_all[P](axis=1).run(x)` | One total per row, including the identity for an empty row |
| **Number positions** | `indexed().map_with_index[label]().run(x)` | Tensor of values computed from each flat index and item |
| **Test by row** | `indexed().all[positive](axis=1).run(x)` | One resident `Int32` flag per row |
| **Find the first match** | `indexed().find(Above(Int32(0))).run(x)` | Optional host scalar |
| **Keep the leading matches** | `indexed().take_while[positive]().run(x)` | Completed vector on the input context |
| **Average accepted values** | `indexed().filter_map[positive_ratio]().mean().run(x)` | Host scalar, raises on no matches |
| **Test a vector** | `indexed().any[positive]().run(x)` or `.all[positive]().run(x)` | Host `Bool` after completion |
| **Sum matrix rows** | `indexed().sum(axis=1).run(x)` | One scalar per row, on the input context |
| **Project two outputs** | `indexed().fork(left, right).run(x)` | Two completed tensors with independent dtypes |
| **Keep present results** | `indexed().filter_map[positive_ratio]().run(x)` | Vector of payloads in input order |
| **Reuse storage for a typed map or zip** | `indexed().map[widen]().run_into(out, x)` | Fills a disjoint contiguous vector or a matching higher-rank tensor and completes |
| **Keep a sum on the input device** | `job.sum().run_into(total, x)` | Completes with the result in a one-element vector |
| **Reserve space for a selection** | `var n = query.run_into(out, x)` | Writes the first `n` slots of each column, then returns the count |
| **Reuse scalar state and emission buffers** | `job.run_into(outputs, seeds, x)` | Writes final states and scan emissions into [two disjoint destinations](#writing-into-an-existing-tensor) |
| **Sum guarded projections** | `indexed().filter(Above(Int32(0))).map[ratio]().sum().run(x)` | Host integer in the projected dtype, with no compacted vector |
| **Write a generic numerical map, zip, or broadcast into existing storage** | `job.run_into(out, xs)` / `job.run_into(out, xs, ys)` | Writes into disjoint `out` of the same shape and **completes** |
| **Fix the type for slices or `Dual` values** | `job.specialize[Float32]()` | Standard [`Plan`](arrays.md#Plan) |
| **Filter and project a vector in order** | `indexed().filter(Above(Int32(0))).map[ratio]().run(x)` | Exact-length vector on `x`'s context (completed) |
| **Reuse a unary `flow` or `compose` after a guard** | [`indexed().filter(p).map(transform^).run(x)`](#guarded-selection-and-counts) | Completed tensor on the input context |
| **Count matches without running the final projection** | `indexed().filter(Above(Int32(0))).map[ratio]().count().run(x)` | Host `Int` (skips `ratio`) |
| **Exact integer sum over a typed vector** | `indexed().sum().run(x)` | Integral scalar of `x`'s dtype |
| **Ordered monoid reduction (empty allowed vs. nonempty)** | `indexed().combine_all[P]().run(x)` / `.reduce[P]().run(x)` | Host scalar (`reduce` raises on empty) |
| **Per-row inclusive/exclusive prefix or suffix** | `indexed().prefix[P, reverse, exclusive](rows).run(x)` | Tuple `(totals, values)` on `x`'s context |
| **Fold a vector in order** | `indexed().fold[make]().run(x)` | Native host answer, or use `run_resident` for one element per column |
| **Keep ragged rows** | `query.compact(axis=1).run(x)` | [Values and exclusive ends](#reuse-a-packed-selection) for repeated folds, searches and scans |
| **Fold each row with an independent consumer** | `indexed().fold_rows[first_two](rows).run(x)` | One completed vector per scalar result |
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
var total = score.sum().run(xs)    # also available as score.sum(xs)
score.run_into(out, xs)            # completed write into disjoint static tensor

def twice[T: FloatLike](x: T) -> T:
    return x + x

def combine[T: FloatLike](x: T, y: T) -> T:
    return x * x + y

var rhs = indexed[1]().map[twice]()
var both = indexed().map[twice]().zip_with[combine](rhs).map[twice]()
var pairs = both.run(xs, ys)       # static inputs here
var combined = both.sum().run(xs, ys)

var scaled = indexed().map[twice]().map[combine](Float32(0.5))
scaled.run_into(pairs, xs)         # reuse the result for a broadcast
var scaled_total = scaled.sum().run(xs)
```

Every function in a numerical map must be pure, total, lane-independent, and
return the same type `T` it received.

| Operation | Host lists and spans | NuMax tensors |
|---|---|---|
| **Unary `.run(xs)`** | Returns a `List[Scalar[d]]` | Returns a new tensor with matching shape, dtype, and context (accepts vectors, matrices, and `TensorView`s). **Queued asynchronously on GPU**—keep input owners alive and untouched until `to_host()` or `ctx.synchronize()`. |
| **Unary `.sum().run(xs)` or `.sum(xs)`** | Use `iterated(xs^).sum()` for an ordered host sum | Accepts contiguous floating vectors and returns a host scalar (`0` on empty). Fuses the map inside the reduction with no intermediate vector. May reassociate floating-point additions; requires `-O2` or `-O3` on Metal for nonempty vectors. |
| **Unary `.run_into(out, xs)`** | Writes into disjoint `List` or `Span` | Writes into an existing, disjoint row-major `Tensor` of the same shape, dtype, and residency, and **waits for completion**. |
| **Zip `.run(xs, ys)` / `.run_into(out, xs, ys)`** | Runs up to the shorter length (accepts any mix of `List` and `Span`) | Use equal shapes, dtype and context, including runtime extents. Both calls complete. |
| **Bound right scalar `.map[f](s)`** | Works with `.run(xs)` and `.run_into(out, xs)` | Both calls complete and accept contiguous tensors with runtime extents. |

Static numerical writes use matching NuMax tensor layouts. When an
extent is known only at runtime, the completing operations specialize
the function at the input scalar type and use the typed job. A numerical
destination must match the entire shape, including for vectors.

For a floating total, call `both.sum().run(xs, ys)` or
`scaled.sum().run(xs)`. NuMax computes each contribution inside the sum,
including any following maps. The inputs must be contiguous vectors.
A zip checks equal lengths, even when the lengths are known only at
runtime. The sum returns a host scalar, gives zero on empty input and
may reassociate additions. It allocates no vector of mapped values.

The same fusion applies to `both.product().run(xs, ys)`. A numerical
map, zip or scalar broadcast can also write its product to a one-element
tensor with `.product().run_into(out, ...)`. Use the
[statistics table](#floating-statistics) for the other reductions.

Keep these composition rules in mind:

- **Input slots:** Input `0` (`indexed()`) is always the left branch and input
  `1` (`indexed[1]()`) is the right branch. The right branch can't run alone,
  and only generic unary maps can precede a zip.
- **Binding a scalar type.** A typed map or predicate fixes the scalar type.
  If `integer` takes a `Float32` and returns an `Int32`,
  `indexed().map[twice]().map[integer]().run(x)` produces integers.
  A typed stage makes the job an ordinary FP plan.
  For example, `indexed().map[twice]().filter(Above(Float32(0))).run(x)`
  uses the typed vector rules below. This also works after a numerical
  zip or a scalar broadcast.
- **Specializing explicitly.** Call `.specialize[Float32]()` on any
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

## Typed maps and zips

A typed job can change the element type while preserving the input
shape. For example, if `widen` returns `Int64`, then
`indexed().map[widen]().run(x)` on a `2 × 3` matrix of `Int32` gives a
`2 × 3` matrix of `Int64`. Each output coordinate uses that same input
coordinate. The first tensor supplies the shape and the context.

Typed maps and zips with allocating `run` accept positive-stride reads.
A padded higher-rank input can require a [gather](#change-a-tensors-shape).
The output is dense. For two or more axes, ordinary zips
require every operand and destination to have the same rank and extents. A `3 × 2`
matrix cannot substitute for a `2 × 3` matrix. Empty axes are preserved.
A `0 × 3` input still needs a `0 × 3` destination, even though a `3 × 0`
destination also has zero elements.

Use [axis broadcast](#reuse-an-axis-result) to zip a matrix with one
value per row or column. Ordinary vector slices, `take`, `drop`, a
selection without an axis and singleton operands require vectors.
Use [axis compaction](#reuse-a-packed-selection) to retain boundaries
or [axis slicing](#change-a-tensors-shape) for a multidimensional interval.
You can filter a matrix
before a [row fold, scan or prefix](#fold-matching-values-together) or an
[axis reduction](#matrix-reductions-and-rows) and keep the original coordinates.

Use `indexed().map_with_index[label]().run(x)` when `label` needs
an `Int` position and the item. Matrix positions run from zero in
row-major order. A slice before the map starts a new numbering. A
slice afterwards preserves the numbers already assigned. A strided
vector uses logical positions, independent of its storage stride.

The operation can use a copyable record as a bound argument.
`indexed().map[adjust](settings)` stores a copy of `settings` and passes
it as the second argument to `adjust`. Use `.filter[accept](settings)`
for a vector predicate. For GPU execution the bound value must be
trivially copyable and destructible and implement `DevicePassable` with
`device_type == Self`. The same rules apply to the retained components
of a composed stage. You can pass `flow(stage[difference](), add(Int32(4)))`
as the binary operation in `zip_with` to add four after subtracting.

## Ordered reductions, prefixes, and scans

Start with rank-1 tensors or tensor views with positive strides. You can
use `slice`, `take`, `drop`, typed `map` and `zip_with` before a terminal.
A typed map can change the scalar type. These jobs complete before returning.

```text
def difference(var x: Int64, var y: Int16) -> Int64:
    return x - Int64(y)

def widen(var x: Int32) -> Int64:
    return Int64(x) * 2

var left = indexed().drop(1).take(7).map[widen]().slice(0, 7, 2)
var deltas = left^.zip_with[difference](indexed[1]())
var values = deltas.run(x, y)
deltas.run_into(out, x, y)         # reuse a contiguous Int64 vector
var total = deltas^.sum().run(x, y)
```

Pass tensors in slot order. A typed vector zip stops at the shorter
length. The numerical `FloatLike` zip above uses equal-shaped tensors.
A slice steps through logical positions. For example, a stride-two
view of `[3, 99, 7, 99, 5, 99]` exposes `[3, 7, 5]`. Slicing that view
with `.slice(0, 3, 2)` gives `[3, 5]`. A strict slice checks its bounds
against the current length. Use `take` and `drop` for clipped bounds.

### Reuse a one-element result

A scalar parameter like `map[scale](Float32(2))` is a value you already
have. When a previous job wrote a one-element vector, use that vector
as the right operand of a typed zip. For example, subtract a vector's
sum from each of its entries without transferring the sum to the host.

```text
def delta(var x: Int32, var value: Int32) -> Int32:
    return x - value

var scalar = indexed().sum().run_resident(raw)
var differences = indexed().zip_with[delta](indexed[1]().broadcast())
var centered = differences.run(raw, scalar)
```

With `raw` equal to `[2, 4, 5]`, the result is `[-9, -7, -6]`.
The broadcast plan reads position zero for each left value. It requires
exactly one right value even for an empty left input. Omitting
`.broadcast()` keeps the ordinary shortest-vector zip and yields `[-9]`.
The same job accepts lists and spans.

Use `job.run_resident(x)` to allocate a completed one-element answer on
the input context. Use `job.run_into(out, x)` to supply a destination
where the job supports one. The same operation with `run` still returns
its usual host answer.

| Vector job | Resident representation |
|---|---|
| Integral sum, ordered `combine_all` or `reduce`, generic numerical sum or product | One element in the result dtype. An ordered pair has one vector per field. |
| Floating `minimum`, `maximum`, `mean` and `product`, including projected and selected vectors | One element in the projected dtype, with the usual empty-input rules |
| `fold[make]()` | One element per [result column](#conditional-result-columns) |
| `count` | `Int64` for the logical length, `Int32` for a guarded count within its existing size limit |
| `any`, `all`, `contains`, `is_empty` | One `Int32` flag, 1 for true and 0 for false |
| `first`, `last`, `find`, `find_map`, `min_by`, `max_by`, scalar `reduce_optional` | `(present, value)` with an `Int32` flag and a separate payload in its own dtype |

For example, `indexed().first().run_resident(x)` on `[0, 4]` gives
`([1], [0])`. On an empty input the flag is `[0]`. Only read the
payload when the flag is 1. A direct search can also return a pair,
Optional or Result as its payload. For example, a search for an
Optional gives `(found, (present, values))`. A match with a missing
value has `found == 1` and `present == 0`. A search evaluates its final projection
only for the winning position. A resident query waits for completion
without reading the answer on the host. The ordinary size and Metal
rules apply. See `experiments/numax/resident_answers.mojo`.

A resident vector statistic uses the NuMax axis operation on a
one-row temporary. A mapped job writes directly into this row. A
selection first packs the accepted values. Numerical map sums and
products retain their existing direct reductions. A resident answer
does not eliminate a size read needed to allocate a temporary.

Selections also forward the choice of answer where the consumer
supports it. For example, `query.then(indexed().combine_all[Add]()).run_resident(x)`
can use a view of selected positions. With
`query.then(indexed().last()).run_resident(x)`, a completed vector
keeps those positions alive for the terminal. Both calls preserve
additional input slots.

### Conditional result columns

A typed map can return a native `Optional[T]` or `Result[T, E]`.
Keep using the native value in callbacks. At the output boundary the
job stores each scalar field in a separate tensor on the input context.

| Callback result | Tensor result | Active payload |
|---|---|---|
| `Optional[T]` | `(present, values)` | Read `values[i]` only when `present[i] == 1`. |
| `Result[T, E]` | `(is_ok, values, errors)` | Read `values[i]` for 1 and `errors[i]` for 0. |

Flags use `Int32`. Each alternative must be a native scalar, and
`T` and `E` can have different dtypes. Every column has the same
logical shape. A present zero has a different flag from an absent
value. Inactive payloads have no meaning. Returning a Result records
data for each position and does not abort the job.

```text
def keep(var x: Int32) -> Optional[Int32]:
    return Optional(x) if x <= 0 else Optional[Int32]()

var (present, values) = indexed().map[keep]().run(x)
var columns = (present^, values^)
indexed().map[keep]().run_into(columns, y)
```

Use `map[keep]()` to preserve every position and `filter_map[keep]()`
to retain only present values. A fork can combine conditional results
and a paired fold can nest them. A scan can emit them at the original
positions. A vector selection such as `indexed().filter(p).map[keep]().run(x)`
produces one column per field with the same number of matches, including
zero. Only accepted inputs reach the projection. This representation
also works for [caller storage](#writing-into-an-existing-tensor) and
[packed slices](#reuse-a-packed-selection). A direct continuation can
consume the native value without writing the columns first.

### Read columns as one value

Use `columns[T]()` immediately after `indexed()` to specify what adjacent
inputs mean. This lets the next job work with a native value, even when
the previous job wrote several tensors.

```text
def amount(var x: Optional[Int32]) -> Int32:
    return x.value() if x else 42

var (flags, values) = indexed().map[keep]().run(x)
var read = indexed().columns[Optional[Int32]]().map[amount]()
var result = read.run(flags, values)
```

For `[-2, 0, 1, 3]` the result is `[-2, 0, 42, 42]`. The flag
distinguishes a present zero from an absent value. The reader uses
zero for absence or error and accepts any nonzero `Int32` for success.

| Logical item | Inputs beginning at the selected slot |
|---|---|
| `Tuple[A, B]` | `a, b` |
| `Optional[A]` | `present, a` |
| `Result[A, B]` | `is_ok, a, b` |

Use scalar `A` and `B` with the exact column dtypes. All columns must
have equal shapes and share a context. Even vectors must agree in
length within one item. A zip with an independent vector still stops
at the shorter length. For example, `indexed[1]().columns[Tuple[Int32, Int32]]()`
reads slots 1 and 2 in `.run(x, a, b)`. The job decodes each item on
read. It needs no tensor of records. See `experiments/numax/view_jobs.mojo`
for round trips through selection, typed maps and scans.

### Produce two tensors

Use `var (a, b) = indexed().fork(left, right).run(x)` to apply two
stages to the same scalar at each position. Each output uses the
matching stage's dtype. The pair is local to the operation. For an
expensive shared producer, `plan.fork[True](left, right)` first stores
its values once in a separate tensor. Both calls complete before return.

A typed map can also return a native pair. For instance,
`var (a, b) = indexed().map(merge(left, right)).run(x)` uses
`merge` from `fp.functions`. Both fields must be native scalar tensor
elements. Each position writes one value to each output tensor.
Both outputs preserve the matrix shape, including zero extents. A
nested mapped tuple cannot be materialized directly. Mojo 1.3
can resolve a mapped pair's field types late in specialization.
If a generic caller needs to match each output to a specific scalar
type before then, use `fork` to keep both branch types visible.

Either fork branch can itself produce a pair of native scalars. For
example, `indexed().fork(merge(left, middle), right).run(x)` returns
`((a, b), c)`. Each leaf owns a tensor. Use `run` for nested results.
For a typed map, zip or fork producing one pair of scalars, supply both columns together
with `var out = (a^, b^)` and `job.run_into(out, x)`. Both destinations
must be disjoint from each other and every input. The job checks both
columns before writing either one.

### Writing into an existing tensor

Use `job.run_into(out, x)` or `job.run_into(out, x, y)` to keep the result
on the input context. Each call completes before returning. Use contiguous
storage with the result dtype. Keep the entire destination disjoint from
the physical span of every input, including gaps in a strided view.
The call validates the destination before writing. Use contiguous
higher-rank inputs with `run_into`. The padded input support above
applies to allocating calls.

| Job | Required capacity | Result |
|---|---|---|
| Typed vector map or zip | At least the logical output length | Writes the output prefix |
| Typed map or zip returning an Optional or Result | Supply the flag and every payload column together, each with the full output capacity | Checks dtype, shape, context and disjointness before writing any column |
| Numerical map, zip or scalar broadcast | Same shape as every input | Writes the entire tensor |
| Higher-rank typed map, positional zip or two-scalar fork | Exact logical shape after any coordinate changes | Writes every position of each result tensor |
| Vector fork with two scalar branches | At least the logical length in each column | Writes both results together. An expensive fork still materializes its shared scalar input once. |
| Typed zip with `.broadcast(axis=...)` | Same shape as the left matrix | Writes the entire matrix |
| Generic numerical vector `product` | Exactly one vector slot | Keeps the product on the input context |
| Numerical or integral `sum`, ordered vector `combine_all` or `reduce` | Exactly one slot in **each** output vector | Leaves the scalar or ordered pair on the input context |
| Vector `fold_rows[make](rows)` | At least `rows` slots per column | Writes one scalar, scalar pair, Optional or Result per row |
| Guarded vector selection | At least the length before filtering in every output column | Returns the host `Int` count and writes just that many matches in order |
| Vector `prefix[P](rows)` with a scalar monoid | Space for `rows` totals and the logical input length in prefixes | Writes totals and prefixes in separate vectors |
| Vector or axis `scan[step]` with scalar seed, state and emission | Space for one state per sequence, plus a vector of at least the logical length or a tensor of the exact logical shape | Writes states and emissions. Keep both disjoint from the seeds too. |

Any unused suffix stays unchanged. For a selection, capacity is checked
before testing the predicate. For example, three matches among six
candidates require six slots. Use `query.run(x)` for exact allocation.
The empty-input, arithmetic and Metal rules of each job still apply.
For a scalar scan, pass a mutable pair of outputs before the seeds.
For example, the following reverse scan reads `[0, 2, -1, 3]` as two
rows, with seeds `[10, 20]`.

```text
def advance(var carry: Int32, var x: Int32) -> Tuple[Int32, Int32]:
    return (carry + x, carry)

var outputs = (states^, emissions^)
indexed().scan[advance, True](2).run_into(outputs, seeds, x)
```

The first vector starts with `[12, 22]`. The emissions start with
`[12, 10, 23, 20]` because the reverse visit keeps each position.
Use `run` for nested outputs, axis prefixes and scans with structured
states or emissions. Reusing final storage can still require scratch
for ordered reductions, prefixes, or selection positions.

### Vector terminal results

Intermediate values such as `Optional`, `Result`, a pair or a `Dual` can
stay local to a position between maps. Only the final value written to
a tensor needs native scalar storage. On GPU each executed operation and
its local values must be device-compatible.

The following calls also work with a typed producer in place of
`indexed()`. Supply scan seeds first, followed by the input slots.

| Job | Output | Notes |
|---|---|---|
| `indexed().sum().run(x)` | Host scalar in the projected integral dtype | Exact integer sum, zero on empty. Every subset sum must fit the projected dtype. |
| `indexed().combine_all[P]().run(x)` | Host scalar | Returns `P`'s identity on empty input |
| `indexed().reduce[P]().run(x)` | Host scalar | Raises on empty input |
| `indexed().fold[make]().run(x)` | Native host result | One row with the consumer's ordinary stopping rule |
| `indexed().fold_rows[make](rows).run(x)` | One vector per scalar result on `x`'s context | The factory creates a fresh consumer for each row |
| `indexed().prefix[P, reverse, exclusive](rows).run(x)` | `(totals, values)` tensors on `x`'s context | One total per row, one prefix/suffix per position; empty rows return identity |
| `indexed().scan[step, reverse](rows).run(seeds, x)` | `(final_states, emissions)` tensors on `x`'s context | One seed per row on `x`'s context; empty rows keep their seeds |

Pass a [`ParallelMonoid`](arrays.md#ParallelMonoid) as `P`. Its `combine`
operation must be pure, non-raising, match the projected type, and give the same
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

Use a row fold when the consumer must see values in sequence or can stop
early. For example, sum the first two entries of each row of
`[0, 7, 3, 0, 0, 5]` to get `[7, 0]`.

```text
from fp.iteration import sum

def first_two() -> type_of(sum[.int32, 1]().take(2)):
    return sum[.int32, 1]().take(2)

var totals = indexed().fold_rows[first_two](2).run(x)
```

The compile-time factory and consumer must be pure and non-raising.
Each row runs independently, in order, with its own state. The consumer
can stop before the next read, including any upstream maps. Empty rows
still call `start` and `finish`. Use `-O3` for row folds on Metal,
including empty rows.

### Parallel row folds

Choose `parallel=` only when adjacent groups can be combined in order
without changing the answer. For example, reuse `OrderedFirst` above.

```text
from fp.iteration import combine_all

def first() -> type_of(combine_all[First]()):
    return combine_all[First]()

var job = indexed().fold_rows[first, parallel=OrderedFirst](2)
var totals = job.run(x)
```

For a matrix, omit the row count. For a vector you can also use
`job.run_into(out, x)`. Both tensor forms complete before returning.
The same vector job on a list or span uses the ordinary ordered fold.

The witness must name the exact monoid behind `combine_all` or `sum`.
You can compose `contramap`, `filter`, `filter_map` and a final `map`.
All stages and the factory must be pure, repeatable and non-raising.
A tensor may call the factory for each position and again to finish.
Misses contribute the identity. Final mappings run once per row, even
on empty rows.

For `left & right`, name `ProductMonoid[L, R]` in the witness, with
each algebra matching its own consumer. Products may nest. For example,
a first-nonzero consumer paired with two sums has the algebra
`ProductMonoid[First, ProductMonoid[Add, Add]]` when `Add` is the sum
monoid. Each parallel state leaf must fit one native scalar. A final
map can change the result type. The compiler checks the actual monoids
even when two leaves share a dtype. Limits and arbitrary updates keep
the ordinary ordered fold. Metal requires `-O3` for both forms.

### Fold matching values together

For `[0, 7, 3, 0, 0, 5]`, the following job returns sums `[10, 5]`
and counts `[2, 1]`. The two rows keep their original boundaries.

```text
from fp.arrays import Above
from fp.iteration import count, sum

def summary() -> type_of(sum[.int32, 1]() & count[Int32]()):
    return sum[.int32, 1]() & count[Int32]()

var positive = indexed().filter(Above(Int32(0)))
var (amounts, sizes) = positive^.fold_rows[summary](2).run(raw)
```

Each branch of `&` can stop independently. A `partition` consumer routes
an accepted item to just one side. Products can nest. Leaves can
return a scalar or a [conditional result](#conditional-result-columns).
A tensor call returns the corresponding tree of vectors, one allocation
per column. A list or span gives a list
of native results, one per row. A pair of scalar consumers can
write into caller vectors with `job.run_into(columns, x)`. Use
`run` for a nested product or a fold along a tensor axis.

A filtered prefix has a different purpose. It keeps every position and
uses the monoid identity for a rejected value. For example, a running
sum over `[2, -3, 4]` after filtering for positive numbers gives
`[2, 2, 6]`. These rules also apply to `filter_map`.

### Row sizes and traversal order

- For a vector, `rows` must be positive and divide the logical length evenly.
- Pass `reverse=True` for a suffix or right-to-left scan, and `exclusive=True`
  for a prefix or suffix that excludes the current element (both default to
  `False`).
- In `scan`, the carry (`seeds`), input (`x`), and emitted scalar types can all
  differ. A reverse scan writes each emission back to its original index.
- Reductions and prefixes support up to 2³⁰ elements and rows.
- A plain count checks all slice bounds but reads no values. You can
  count the length of a mapped or zipped job even if an unused map has
  host-only state.

## Matrix reductions and rows

For a tensor of rank two or higher, an axis names the
dimension to traverse. Remove that dimension and flatten the remaining
coordinates in row-major order. This gives the order of totals, fold
results, flags and seeds. Prefixes and scan emissions keep the input
shape and original positions, even in reverse. The default axis for
folds, prefixes and scans is 1. Specify the axis explicitly for clarity
above rank two.

For example, on a `2 × 3 × 2` tensor containing 1 through 12 in order,
`indexed().sum(axis=1).run(x)` gives `[9, 12, 27, 30]`. The first slice
contains `[1, 3, 5]`. A matching `indexed[1]().broadcast(axis=1)` reads
the first total at exactly those positions. The right operand can
be a flat vector with four entries or have the retained shape
`2 × 2`. [Singleton dimensions](#reuse-an-axis-result) can repeat.
A `1 × 4` matrix fails the shape check even though its size agrees. A `2 × 0 × 3` tensor has six empty slices
along axis 1 and no slices along axis 0.

For a contiguous matrix, the axis specifies the dimension to reduce. On `[[1, 2, 3], [4, 5, 6]]` the two choices give these results.

| Job | Completed vector on the input context |
|---|---|
| `indexed().sum(axis=0).run(x)` | Column totals `[5, 7, 9]` |
| `indexed().sum(axis=1).run(x)` | Row totals `[6, 15]` |

NuMax may regroup the additions. Every integer partial sum must fit the
dtype. A bare row-major input can use its original tile. A typed
map, zip or coordinate change first writes the dense operand on the
same device. Use contiguous inputs for axis scans and compaction.
For a generic numerical map or zip the tensor supplies the scalar type.
For example, `indexed().map[twice]().sum(axis=1).run(x)` gives `[12, 30]`
on the floating version of this matrix.
Reducing each row of a `3 × 0` matrix gives three zeros.
Reducing each row of a `0 × 3` matrix gives an empty vector.

A filter preserves the original coordinates through these reductions.
For `x = [[1, 2, 3], [4, 5, 6]]` and `p = Above(Int32(3))`, the jobs
below have the following results.

| Job | Result |
|---|---|
| `indexed().filter(p).count(axis=0).run(x)` | Column counts `[1, 1, 1]` |
| `indexed().filter(p).sum(axis=1).run(x)` | Row sums `[0, 15]` |
| `indexed().filter(p).combine_all[OrderedFirst](axis=1).run(x)` | First nonzero matches `[0, 4]` with identity zero |

Counts skip unused final projections. They use a resident `Int32`
per slice, so the length of the reduced dimension must fit `Int32`.
Guarded sums support integers and floats. Every integer partial sum must fit.
A miss contributes zero to a sum or the monoid identity to
`combine_all`. An ordered total can regroup adjacent intervals while
keeping their order, top to bottom for axis 0 and left to right for
axis 1. It allocates no prefix matrix.

Omit the row count on a matrix to work along its last dimension.
Use `axis=0` to visit columns from top to bottom. The default is
`axis=1`. Both choices also apply to a guarded job.

| Job | Result |
|---|---|
| `indexed().fold_rows[first_two]().run(x)` | One answer per row, with independent early stopping |
| `indexed().prefix[Add]().run(x)` | Vector of row totals and a prefix matrix |
| `indexed().scan[advance]().run(seeds, x)` | Vector of final carries and a matrix of emissions |

The vector jobs still take an explicit row count. Both forms use the
same ordering, seed and stopping rules. A reverse traversal preserves
the original coordinates of every emission. Supply one seed per
retained slice, even when that slice has no elements. For example,
`indexed().scan[advance](axis=0).run(seeds, x)` on a 2 × 3 matrix
uses three seeds, returns three final states and emits a 2 × 3 matrix.

### Find a value or an extremum in each slice

Use `indexed().first(axis=1)` or `indexed().last(axis=0)` on a tensor.
After a predicate, `first` implements a search. After `filter_map` it
selects the first present result. Each slice returns a presence flag
and the [payload columns](#conditional-result-columns) of the chosen item. An empty slice and a slice with no matches both give flag
zero. The first accepted value stops further pulls in that slice.

```text
from fp.iteration import minimum, maximum

var (seen, first) = indexed().filter(Above(Int32(0))).first(axis=1).run(x)
var (has_min, lows) = indexed().fold_rows[minimum[Int32]](axis=0).run(x)
var (has_max, highs) = indexed().fold_rows[maximum[Int32]](axis=0).run(x)
```

The ordinary consumers retain the earlier value on a tie. They also
work with `fold[make]()` for a single vector. The floating statistics
below have their own empty-input and NaN contracts. These ordered
folds and axis endpoints require `-O3` on Metal.

### Product totals and scans

An ordered monoid can combine a pair of scalar values. A vector total
returns the pair to the host. A matrix total or a prefix returns one
resident tensor per field. Each intermediate column uses the same native
type as its field. Provide an explicit `ParallelMonoid` for the product
and ensure that every ordered regrouping is valid.

A vector or axis scan accepts a scalar, scalar pair, Optional or Result
as its carry. Pass one contiguous seed vector per [field](#read-columns-as-one-value)
in the same order as the output. Each column needs one entry per
sequence, the exact field dtype and the input context. A transition
can emit a different type. Empty sequences preserve the seed.

```text
def advance(var c: Optional[Int32], var x: Int32) -> Tuple[Optional[Int32], Int32]:
    var v = x
    if c:
        v += c.take()
    return (Optional(v), v)

var job = indexed().scan[advance](4)
var (states, emitted) = job.run((flags^, values^), x)
var (next_states, more) = job.run(states, y)
```

Here `states` is a pair of vectors. A Result carry uses a triple
`(is_ok, values, errors)`. The next job reads those columns directly.
See `experiments/numax/sequence_jobs.mojo` for a column scan with
`Int32` and `Int64` state.

### Reuse an axis result

For weights `[[1, 3], [4, 4]]`, divide each entry by the sum of its row.
The sums `[4, 8]` stay on the input context. The output is
`[[0.25, 0.75], [0.5, 0.5]]`.

```text
def normalize(var value: Float32, var total: Float32) -> Float32:
    return value / total

var sums = indexed().sum(axis=1).run(weights)
var fractions = indexed().zip_with[normalize](indexed[1]().broadcast(axis=1))
var result = fractions.run(weights, sums)
```

Use the same axis for both calls. Axis 1 uses one vector entry per row.
Axis 0 uses one per column. Slot 0 supplies the full shape. Reserve
slot 1 for the repeated operand. Use a new slot for any further
positional tensor. Typed maps can precede the zip on either operand
or follow it. The zip repeats reads without expanding the operand.

- A vector has one entry per retained position or a single entry in total.
- A shaped operand can omit the named axis or keep it with extent one.
  Each remaining dimension must have the corresponding extent or one.
  These checks apply to empty axes too.
- For `2 × 3 × 2` and axis 1, both `1 × 2` and `1 × 1 × 2` supply
  one value per final coordinate. On `2 × 3` and axis 1, use `2 × 1`
  for one value per row. A `1 × 2` operand in this case is invalid.

Continue with a map, another positional zip, a guard, a reduction or
a row operation. Ordinary zips never infer a broadcast.

For example, the following computation reuses row means to calculate
the sum of squared deviations. The [runnable example](../tutorial/numax.md#ordered-reductions-per-row-prefixes-scans-and-guarded-selection)
defines `subtract` and `square`.

```text
var (means, variances) = indexed().mean_variance(axis=1).run(weights)
var deviations = indexed().zip_with[subtract](indexed[1]().broadcast(axis=1))
var squared = deviations^.map[square]().sum(axis=1).run(weights, means)
```

### Floating statistics

Use a contiguous floating vector or a contiguous row-major floating
matrix. Omit the axis for a vector to return a host scalar. Pass an
axis for a matrix to get a completed vector per result on the same context.
These calls also accept a typed projection with floating output or a
generic numerical map, zip or scalar broadcast.

| Terminal | Empty slice | Arithmetic |
|---|---|---|
| `.product()` or `.product(axis=1)` | One | NuMax can reassociate multiplications |
| `.minimum()` or `.minimum(axis=1)` | Raises | Smallest value, including infinities |
| `.maximum()` or `.maximum(axis=1)` | Raises | Largest value, including infinities |
| `.mean()` or `.mean(axis=1)` | Raises | NuMax's Welford reduction in the input dtype |
| `.mean_variance(axis=1, ddof=0)` | Raises | Two vectors from one NuMax Welford traversal |

For a finite floating matrix, unpack the means first and variances
second. For `[[1, 3], [4, 4]]`, the row means are `[2, 4]`. The
population variances are `[1, 0]`. Set `ddof=1` to get sample variances
`[2, 0]`. The divisor is the slice length minus `ddof`. A negative
correction or a nonpositive divisor for any output slice raises
before launch.

For example, the row means of `[[1, 2, 3], [4, 5, 6]]` are `[2, 5]`.
With no output slices, each returned vector is empty.
Pass values without NaNs for extrema. FP does no preliminary NaN scan
and makes no guarantee about NaN propagation or the sign of tied zeros.
Use finite inputs for means. Floating reductions can round differently
across devices and reduction orders.

NuMax reads a bare tensor directly. A generic vector product can fuse
its contributions. Other projected statistics first complete a temporary
tensor on the same context. These unguarded axis statistics return resident answers.

### Statistics of accepted values

Use `indexed().filter(p).mean_variance(axis=1, ddof=1).run(x)` to
compute one sample variance per row. For `[[0, 4, 2], [1, 2, 3]]` and
`p = Above(Float32(0))`, the accepted counts are 2 and 3. The means
are `[3, 2]` and the sample variances are `[2, 1]`. A rejected position
never reaches the final projection.

- A missed value contributes zero to `sum` and one to `product`. Empty
  slices use the same identities.
- Floating `minimum`, `maximum` and `mean` require a match in every
  output slice. For `mean_variance`, each accepted count must exceed
  the nonnegative `ddof`. With zero output slices, the outputs are empty.
- These four jobs keep the counts on the input context and read one
  validity flag before projecting values. The predicate may run again.
  The count limit is `Int32.max` per slice. Extrema use NuMax's axis
  reduction. Means and variances use MAX's Welford accumulator in an
  ordered fold per slice, with a separate division for variance. On
  Metal the fold requires `-O3`. Use finite values for moments and
  values without NaNs for extrema.

## Sequences and variable output sizes

The [indexed sequence operations](arrays.md#work-with-the-sequence-of-matches)
also accept tensor vectors. A selection followed by `then` normally keeps
only the matching positions. NuMax reads the count to size that vector.
A proven empty or full selection needs no index buffer. The subsequent
job reads projected values at the selected positions. Both operations
complete before those positions go out of scope.

A direct continuation such as a map, fold or seeded scan receives
the native projected item, including a pair, Optional or Result.
Only slot zero changes. Other slots still refer to the original
inputs. For example, given `[0, 2, -1, 4]`, the following job returns
`[6, 3]`. The division never sees zero.

```text
def share(var x: Int32) -> Optional[Int32]:
    return Optional(12 // x)

def amount(var x: Optional[Int32]) -> Int32:
    return x.value() if x else 0

var selected = indexed().filter(Above(Int32(0))).map[share]()
var result = selected^.then(indexed().map[amount]()).run(x)
```

Use `query.then(indexed().scan[step](1)).run(seeds, x)` to emit once
per match. It accepts [scalar or structured seeds](#product-totals-and-scans).
A direct guarded scan receives an optional item at every original position.

Terminals that require an owned input still complete a **scalar**
selection on the original context. These include endpoint and optional
queries, cuts, partitions, grouping, runs, expansion and another nested
`then`. For example,
`indexed().filter(p).then(indexed().group_by[total](stage[key]()))`
groups only the matches. The resident form of a completed continuation
can return a truth flag or an optional scalar. To pass a structured
result through that boundary, use `query.run(x)` and start the next job
with [`columns[T]()`](#read-columns-as-one-value).

`first`, `last`, `min_by` and `max_by` return an optional native value
on the host. An endpoint evaluates a one-position slice. For a key extremum,
an ordered reduction keeps the earliest winning position together with
its key. It reads that pair and evaluates the original plan at the
winning position. The ordered size limit of 2³⁰ elements applies.
A partition returns two resident
vectors. Their lengths may differ and each has its own storage.

### Reuse a packed selection

Use `fold_rows` for one pass over matching values in each slice. Use
`compact(axis=...)` if several consumers will reuse the same selection.

```text
from fp.iteration import sum, minimum

def total() -> type_of(sum[.int32, 1]()):
    return sum[.int32, 1]()

var packed = indexed().filter(Above(Int32(0))).compact(axis=0).run(x)
var sums = packed.fold[total]()
var (seen, lows) = packed.fold[minimum[Int32]]()
```

For `[[1, 0, 3], [4, -1, 6]]`, the packed column values are
`[1, 4, 3, 6]` and the exclusive ends are `[2, 2, 4]`. The first
interval starts at zero. Each later interval starts at the preceding
end. Equal ends retain the empty middle column, giving sums
`[5, 0, 9]`. Higher ranks use [the same slice order](#matrix-reductions-and-rows).

Borrow the completed values with `ref items = packed.values()`.
A scalar has one vector. A pair, Optional or Result has the same
columns as a [typed map](#conditional-result-columns). All columns
share one set of exclusive ends, available through `packed.ends()`.
Keep the owner alive and every vector unchanged during use. Ends use
`Int32`. The input size and number of slices must each fit `Int32`.
Packing uses a mask, stable positions and a cumulative count. Exact
allocation needs a size read. The final projection runs on accepted
positions only. A later fold reads the stored columns and uses fresh
consumer state per segment, including empty ones. It never retests
the predicate.

| Operation | Completed result on the input context |
|---|---|
| `packed.map[widen]()` | New packed values and an independent copy of the ends |
| `packed.zip_with[add](other)` | New packed values for exactly matching boundaries |
| `packed.find[positive]()` | Presence flags and payload columns for the first match in each segment |
| `packed.prefix[Add, reverse, exclusive]()` | Segment totals and a flat vector of prefixes |
| `packed.scan[step, reverse](seeds)` | Final states and flat emissions in packed order |

A prefix uses the same `ParallelMonoid` as an ordinary prefix. For
the example above, inclusive addition gives totals `[5, 0, 9]` and
prefixes `[1, 5, 3, 9]`. The empty segment has a total and no emission.
A scan takes one seed per segment. Pass one contiguous vector per
field of the state, in the same order as a [uniform scan](#product-totals-and-scans).
The final columns can seed the next scan. Emissions may have their
own column types. A product prefix uses an explicit product monoid. Reverse visits stay inside each segment and
write at the original packed positions. Use the existing ends to
locate the emissions.

A zip checks every boundary, even when the total lengths agree. A
scan or prefix checks for decreasing ends and a wrong final end before
writing. These checks can read one validation count on the host.
Keep all columns unchanged until the call returns. On Metal, use
`-O3` for segment folds, searches and nonempty scans or prefixes.
Boundary checks follow the [guarded count rules](#residency-lifetimes-and-metal-optimization-rules)
for the number of segments, even if all of them are empty.

### Runs, groups and expansion

These calls accept CPU or GPU tensors. Each returns completed vectors
on the input context. See `experiments/numax/segment_jobs.mojo` for
complete examples.

| Job | Result and ordering |
|---|---|
| `indexed().run_lengths().run(x)` | Two vectors holding the first value of each consecutive run and its `Int64` length. |
| `indexed().group_by[make](stage[key]()).run(x)` | First-seen numeric keys and one column per summary field. The key and the fresh, non-raising fold receive the same native item, including a pair. |
| `indexed().flat_map[size, emit]().run(x)` | One vector per output field in input order. The pure `size(x)` returns a nonnegative `Int32`. The pure `emit(x, i)` returns a scalar or a pair at local index `i`. |

For `[4, 4, 2, 4]`, runs give values `[4, 2, 4]` and lengths
`[2, 1, 1]`. Grouping by the value gives keys `[4, 2]`. A summing
consumer gives `[12, 2]`. Within each group the consumer sees original
input order and can stop independently. Grouping uses temporary vectors
for keys, values and permutations. Equal floating keys group together,
including both signs of zero. Each NaN starts a separate group because
it compares unequal to every key. Metal group folds require `-O3`.

Input lengths must fit `Int32`. Expansion checks the total before
allocating the output. That length must also fit `Int32`. A zero-size
segment never reaches the emitter. The size prefix, position queries
and source indices occupy additional device storage. Shape discovery
can wait for a count or total. Use an ordinary iterator for unsized
outputs or effectful producers.

### Change a tensor's shape

| Job | Result |
|---|---|
| `indexed().flatten().run(x)` | The scalar results in an owned row-major vector. |
| `indexed().permute(2, 0, 1).run(x)` | For a `2 × 3 × 4` input, a `4 × 2 × 3` result. Name each axis exactly once. |
| `indexed().reverse(axis=1).run(x)` | The same shape, reversing the second dimension. Use axis 0 on a vector. |
| `indexed().transpose().run(x)` | An owned matrix with rows and columns exchanged. |
| `indexed().slice(1, 3, axis=2).run(x)` | An owned tensor of the same rank, keeping positions 1 and 2 along the third axis. |

Use shape-preserving producers for multidimensional inputs. Bounds
are strict and the axis must be in range. The vector form of `slice`
keeps its existing step argument. Each change sees the shape left by
the preceding operation.

```text
var view = indexed().transpose().reverse(axis=1).slice(1, 3, axis=0)
var result = view.run(x)
var sums = view^.sum(axis=0).run(x)
```

For `[[1, 2, 3], [4, 5, 6]]` the view reads `[[5, 2], [6, 3]]` and
the sums are `[11, 5]`. Adjacent changes compose by adjusting the
base position, extents and strides. They require no intermediate
tensor. A typed `map` can appear between changes. A `map_with_index`
sees the logical flat position at that point in the job. A later
transpose carries the numbers along with their values.

A view is an ordinary plan. Use `zip_with`, `fork`, `filter`, `fold_rows`,
`combine_all(axis=...)`, `prefix`, `scan`, searches, statistics and
`compact(axis=...)` on its logical shape. A positional zip checks every
logical extent, including zero dimensions. A transposed `2 × 3` input
can zip with a `3 × 2` input. The same element count alone is insufficient.
An axis sum renders a dense operand for NuMax.

```text
var rows = indexed().transpose().filter(Above(Int32(0)))
var sums = rows^.sum(axis=1).run(x)
var (states, visits) = indexed().transpose().scan[advance](axis=1).run(seeds, x)
```

In this example, each row of the transpose corresponds to a column
of the original matrix. Supply one seed per original column. Emissions
have the transposed shape. Finish axis changes before `flatten()`.
Typed maps and numbering can still follow flattening.

Positive-stride vector reads use their physical stride directly.
A padded higher-rank input needs a NuMax gather temporary on its
original context. NuMax 0.5 rejects strided device gathers at Float64.
A caller-supplied destination must remain contiguous and disjoint.
These terminals complete on the input context.

## First matches and prefix cuts

On a vector `x` containing `[5, 3, 0, 7]` and a predicate `positive`
that tests `x > 0`, these calls have different results.

| Job | Result |
|---|---|
| `indexed().find[positive]().run(x)` | A present `5` |
| `indexed().take_while[positive]().run(x)` | A vector containing `[5, 3]` |
| `indexed().drop_while[positive]().run(x)` | A vector containing `[0, 7]` |

Use `.find_map[f]()` to select the first present result of an optional
function. Each operation also accepts a reusable stage. The predicate
or optional function must be pure, total and repeatable. A reduction
can test all positions and the winner can be evaluated again. Searches
complete and return an optional host value. No match gives `None`.
Prefix cuts complete and return a vector on the original context.
Both searches and cuts use the ordered reduction limit of 2³⁰ positions.
If every item matches, taking keeps the whole vector and dropping
leaves an empty one.

Use `indexed().reduce_optional[P]().run(x)` for a possibly empty
ordered reduction. It uses the same `ParallelMonoid` witness as
`reduce[P]()`. A zero-length vector gives `None`. An identity result
from a nonempty vector is present. Invalid slices still raise.

## Guarded selection and counts

Use `indexed().any[positive]().run(x)` or `indexed().all[positive]().run(x)`
to test a vector and read one Boolean. You can also pass a predicate
object with `indexed().any(Above(Int32(0))).run(x)` or the corresponding
`all` call. A proven count can settle the answer without reading any
elements. The predicate must be pure,
non-raising and defined for every input. Every element may be tested.
Empty vectors give `False` for `any` and `True` for `all`.

Use `.any[positive](axis=1)` or `.all(Above(Int32(0)), axis=0)`
on a matrix. Each result stays on the input context as an `Int32`
vector of zeros and ones. Axis 1 tests each row and axis 0 tests each
column. An empty slice gives zero for `any` and one for `all`.

A guarded scan preserves every position. For example,
`indexed().filter(p).map[f]().scan[step]().run(seeds, matrix)`
passes `Optional(f(x))` on a match and `None` on a miss. The step
returns both the next carry and the emission. For a vector, supply
the number of rows to `.scan[step](rows)`. The ordinary seed, reverse
traversal and Metal optimization requirements apply.

For a floating projection, `.sum()`, `.product()`, `.minimum()`,
`.maximum()` and `.mean()` first compact accepted values into a temporary
vector on the same context. The existing NuMax reduction then returns
a host scalar. For example, `[4, 2]` accepted from five positions gives
a mean of 3. An empty selection gives zero for sum and one for product.
Minimum, maximum and mean require a nonempty selection. The floating
reduction can reassociate terms. For [guarded axis statistics](#statistics-of-accepted-values),
the original coordinates determine which values belong to each slice.

Filter a rank-1 vector and project only the accepted elements in
input order:

```text
from fp.arrays import Above
from fp.numax import indexed
from numax.core.tensor import asarray

def ratio(var x: Int32) -> Int64:
    return 120 // Int64(x)

var query = indexed().filter(Above(Int32(0))).map[ratio]()
var total = indexed().filter(Above(Int32(0))).map[ratio]().sum().run(x)
var matches = query.run(x)           # exact-length Int64 vector on x's context
var count = query^.count().run(x)    # host Int; skips ratio completely
```

If a single operation already returns an `Optional`, use
`indexed().filter_map[positive_ratio]().run(x)`. For example, a function
returning `Optional(120 // Int64(x))` for positive `Int32` values and
`None` otherwise gives `[40, 24, 12]` on `[0, 3, -2, 5, 0, 10]`.
The optional is local. A count checks presence. Compaction can repeat
the function on accepted positions. A direct row fold, sum or prefix
uses the original optional stage once per read, including through
later maps and filters. A miss skips all later stages. Use a pure
repeatable stage.
If testing membership is cheaper than computing the result, separate
`.filter(...).map(...)` calls let a count skip the expensive part.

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
- **Totals without a packed vector.** Use `.sum()` on integral outputs or
  `.combine_all[P]()` on the monoid's scalar type. The projection runs
  only on matches. A miss contributes the identity. For input
  `[0, 3, -2, 5, 0, 10]`, the sum above is `Int64(76)`. Both totals
  return the identity when nothing matches.
- **Uniform predicates.** When integer bounds prove that all values match,
  selection can project directly into the result. When no value can match,
  it skips the projection. For example, `Above(Int32.max)` can never match
  an `Int32`. These shortcuts still check destination capacity, placement,
  and the Metal requirements below.
- **Exact output length.** `run(x)` returns a completed vector for each
  [result column](#conditional-result-columns) on `x`'s context. Each
  vector has one entry per match. When the positions are unknown,
  NuMax packs their indices in order. Call `.to_host()` on a vector
  to get a host `List`.
- **GPU stage contract:** Every predicate and projection running on GPU must be
  pure, non-raising, trivially copyable and destructible, and implement
  `DevicePassable` with `device_type == Self`. Counting skips this requirement
  on an unused final projection, so `filter(p).map(host_only).count().run(x)`
  still runs on GPU. A later filter changes what counts as a match.
  In `filter(p).map(transform^).filter(q).count().run(x)`, the first
  predicate guards the transformation and `q` tests its result.
- **Maximum input length.** Selection and match counts accept up to 2³¹ − 1 positions. Ordered totals accept up to 2³⁰.

## Residency, lifetimes, and Metal optimization rules

**No silent CPU fallback or hidden transfers:**

- Every operation executes on the input tensor's context. Running a GPU tensor
  on a CPU-only build raises `device tensor requires an accelerator-enabled build`.
- Multi-tensor calls (including zips, `run_into` and `scan`) require all operands to share the
  same residency—and the exact same device context on GPU—or they raise
  `numerical tensors must share a device context` without modifying outputs.
- For vectors with more than one element, typed reads require a positive
  stride. Vector floating statistics, numerical sums, scan seeds and
  vector destinations require unit stride.
- Only a generic `FloatLike` unary `run(x)` queues GPU work. Keep the input
  owner alive and unchanged until you read the output with `to_host()` or
  call `ctx.synchronize()`. Typed vector jobs, numerical zips and scalar
  broadcasts complete their own work. A length query reads metadata and
  cannot serve as a synchronization barrier.
- Ordinary pure `fp` functions also work inside your own MAX kernels.

**Metal optimization-level requirements (Mojo 1.3):**

Lower optimization levels on Apple Metal can miscompile specific reductions and
scans, so `fp.numax` checks `optimization_level` before launching and raises a
clear error instead of returning wrong answers:

| Operation on Metal GPU | Minimum optimization flag | Behavior below minimum |
|---|---|---|
| Nonempty matrix sum or guarded axis count | `-O1` | Raises `nonempty matrix sum on Metal requires at least -O1` |
| Guarded axis mean or joint mean and variance | `-O3` | Requires a row fold even for empty slices |
| Other nonempty floating product, minimum, maximum, mean or joint mean and variance | `-O2` | Raises before submitting the reduction |
| Nonempty floating `.sum().run(x)` or `.sum(x)` | `-O2` (or `-O3`) | Raises `NuMax sum on Metal requires -O2 or -O3` |
| Nonempty guarded `.count().run(x)` (`1..65,535` elements) | `-O1` | Raises `nonempty guarded count on Metal requires at least -O1` |
| Nonempty guarded `.count().run(x)` (`>= 65,536` elements) | `-O2` (or `-O3`) | Raises `two-pass guarded count on Metal requires -O2 or -O3` |
| Nonempty vector, axis or packed scan and nonempty packed prefix | `-O3` | Raises `nonempty tensor scan on Metal requires -O3` |
| Whole, row or segment fold, segment search and axis endpoints, including empty slices | `-O3` | Raises `tensor row fold on Metal requires -O3` |
| Other empty inputs, dense `.count()`, guarded `.run(x)`, reductions, uniform prefixes, unary/binary maps | Any (`-O0`–`-O3`) | Runs normally |

See [Support and limitations](../guides/status.md) and
[Troubleshooting](../guides/troubleshooting.md) for quick diagnostic lookups,
and [fp.arrays](arrays.md) for host `Executor`, `Report`, `prepare`, and the
full generated API reference.
