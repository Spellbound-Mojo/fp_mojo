# fp.arrays

Import `indexed` from `fp.arrays` (or from the root `fp` prelude). Pass your
input now to read selected positions lazily, or leave it out to build a reusable
job you can run across different inputs.

```text
from fp.arrays import (
    indexed, stage, run, prepare, scan,
    Executor, Backend, Count, Compact, Dense, Reduction, Prefix, Scan,
    Above, AtLeast, ParallelMonoid,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| Borrow a list or span for lazy positional reads | [`indexed`](#indexed)`(xs)` (`Indexed`, `Selection`) |
| Build a reusable job over independent positions | [`indexed`](#indexed)`()` (`Plan`) |
| Wrap a static function (with optional scalar capture) as a stage value | [`stage`](#stage) |
| Filter with typed scalar thresholds (`>` / `>=`) | [`Above`](#Above), [`AtLeast`](#AtLeast) |
| Run a job on lists/spans, inspect placement, or override scalar/SIMD | [`Executor`](#Executor), [`Report`](#Report), [`Backend`](#Backend) |
| Request an explicit terminal (`Count`, `Compact`, `Dense`, `Reduction`, `Prefix`, `Scan`) | [Terminal requests](#api-terminal-requests) |
| Apply built-in arithmetic & math stages (`add`, `multiply`, `square`, `convert`, …) | [Built-in elementwise operations](#api-built-in-elementwise-operations) |

| When your input is ready | Example | Result |
|---|---|---|
| Now | `indexed(xs).map[transform]().at(i)` | An optional value at position `i` |
| Later | `var job = indexed().map[transform]()` | A job you can run on different inputs with `job.run(xs)` |

Both forms stay lazy until you read or run them. A view borrows its list or
span; a job stores only its operations, bounds, and constants until you pass
inputs.

<!-- example: docs/examples/array_job.mojo -->

That run returns `[8, 12]`. To count matches without adding five, call
`job^.count().run(xs)`. To reuse `job` afterward instead of consuming it, pass a
`Count()` request to a [host executor](#inspect-host-execution).

| Input storage | How to run | Where the result lives |
|---|---|---|
| Lists or spans | `job.run(xs)` | An owned host value |
| NuMax tensor or view | [Numerical maps](#run-one-numerical-job-on-cpu-or-gpu) use `job.run(x)` | A tensor on the input's context |
| Contiguous NuMax vector | [Ordered jobs and filters](#one-job-over-spans-and-tensors) use the same `run` calls as lists | Completed tensors on the input's context, or a host scalar |

Host zips stop at the shorter input. In the example below, the second call
counts positions over budget; swapping the lists gives the amounts under budget.

<!-- example: docs/examples/array_compare.mojo -->

## Work with bound inputs

Pass a list or span directly to `indexed(values)`, or borrow a slice with
`indexed(Span(values)[1:5])`. Each transformation consumes its receiver, so move
named expressions with `^`. Keep the underlying owner alive and unchanged
through the last read. If you need streaming or callbacks that depend on
evaluation order, use [`iterated`](iteration.md) instead.

The same `.filter[positive]().map[quotient]()` chain works on both `indexed(xs)`
and `indexed()`. A borrowed selection exposes `.count()` and `.compact(output)`
terminals, whereas a reusable job takes its inputs when you call `run`. Any
later filter sees the mapped output of earlier matches only—rejected positions
never run the intervening maps.

In the example below, the shorter `offsets` slice sets the zip length. Counting
checks all four differences without ever dividing. Compaction divides only by
the two positive differences, keeps their order, requires enough output capacity
for every candidate position, and leaves the unused suffix untouched.

<!-- example: docs/examples/indexed_arrays.mojo -->

## Bind a plan to inputs

You can write a full plan without committing to storage yet:

```text
var job = indexed().slice(1, 9, 2).map(shift).zip_with(indexed[1](), combine)
```

Bind it to lists or spans with `job.bind(indexed(xs), indexed(ys))`, or add
`.filter(test).map(project)` first for a guarded job.

Use `drop(n)` to skip up to `n` positions and `take(n)` to keep up to `n`. Both
measure the length at their spot in the plan once inputs arrive. A nonpositive
`take` keeps nothing and a nonpositive `drop` skips nothing. Apply `drop` and
`take` before a filter. Note that a strict `slice` still rejects out-of-range
bounds even if a later `take` would discard everything.

Input slots are zero-based, so `indexed()` and `indexed[0]()` refer to the same
input. In a regular host plan, the same input slot can appear in more than one
branch; element types, origins, and availability are checked at specialization.
Binding validates every slice against the new inputs and copies the stage
descriptors, leaving `job` reusable. If a stage must move exactly once, use a
bound expression directly instead.

## Pass static functions { #supply-static-functions }

On a plan, pass your function as a compile-time parameter:

- `.map[transform]()` for a named function taking a value by borrow or `var`
- `.filter[positive]()` for a `Bool` predicate
- `.zip_with[difference](other)` for a two-argument function
- `.map[offset_by](Int32(2))` to fix the second argument to a scalar

The same map and zip syntax works on a borrowed view. Any scalar argument is
copied when you construct the stage. If you need the stage itself as a value,
import `stage` from `fp.arrays` and write `stage[offset_by](Int32(2))`. Because
the function is a compile-time parameter, it must be non-raising, and everything
called from a GPU job must compile for the target—you can't pass a dynamic
closure over host storage here. Chain `.map` calls to compose stages in a job,
or use `flow(stage[shift](), stage[square]())` inside a kernel to keep the
functions static.

Custom stages need no extra wrapper traits—just your function and any scalar
capture. For example,
`indexed().map[normalize]().zip_with[combine](indexed[1]())` composes two
numerical functions before you pass either input.

Predicates accept a scalar capture too. This example skips a header and counts
readings strictly above a threshold:

<!-- example: docs/examples/array_counts.mojo -->

Calling `count()` on a plan returns a new job whose result is an `Int`. On a
dense plan, it reads the validated length directly; on a guarded plan, it checks
membership and skips the final projection. To reuse a named plan for both counts
and values, pass `Count()` to an `Executor` instead of consuming the plan; to
consume and finish building it, move it with `var n = job^.count()`.

Because the final projection is skipped, a count can still run on the GPU even
when that final projection needs host storage. Specifically,
`filter(p).map(f).count()` has the same placement requirements as
`filter(p).count()`. By contrast, in `filter(p).map(f).filter(q).count()`, the
second predicate depends on `f`, so `f` must still compile for the target. Every
stage still checks its normal type and error contracts.

### Use NuMax functions

If you have [NuMax](https://github.com/ehsanmok/numax/tree/v0.5.0) installed,
you can plug functions like `ndtr` from `numax.special` straight into your
plans—your `fp` imports don't change. For a `Float32` list of z-scores,
`indexed().map[ndtr[Float32]]().filter(AtLeast(Float32(0.95)))` keeps the upper
tail in cumulative probability space. Pass that job to `ex.run`, or pass
`Count()` when you only want the count.

When your input is already a native SIMD pack, `ndtr[Pack]` applies directly,
while ordinary `ndtr[Float32]` jobs keep their scalar callback.

In the GPU example, `indexed().map[twice]().run(x)` scales two rows of logits,
calls NuMax `softmax` along the last axis, and writes percentages with
`run_into`. It also feeds a mapped tensor into `rfft` and allocates the output
bins with `empty_like(real)` to match the exact layout. Both NuMax operations
synchronize there; in general, keep the source of any queued map alive until its
consumer finishes.

### Run one numerical job on CPU or GPU

With the optional `fp.numax` module and NuMax 0.5.0, import `indexed` from
`fp.numax` and leave your numerical functions generic:

```text
from fp.numax import indexed
from numax.special import log_expit, ndtr

var score = indexed().map[ndtr]().map[log_expit]()
```

For a contiguous floating vector `xs`, call `score.run(xs)` to keep every value
or `score.sum(xs)` to get only the sum. Each call runs once on the input's
context—CPU tensors use NuMax's CPU path (including SIMD), while device tensors
need an accelerator build. Every function in the chain must be pure, total,
lane-independent, and return the same type it took.

- **`run`** returns a new tensor with the same shape and dtype, and works on
  matrices and borrowed views too. Device work is queued asynchronously, so keep
  input owners alive and unmodified until you call `to_host()` or synchronize
  the context.
- **`sum`** accepts vectors and returns a host scalar. It sums on the fly, may
  reassociate floating-point additions, and returns zero on an empty vector. On
  Metal, a nonempty sum requires `-O2` or `-O3` (other Metal builds raise before
  launching). If you need strict left-to-right addition order, use an ordered
  `fp` fold instead.
- **`run_into`** writes into an existing, disjoint tensor and waits for
  completion. All operands must be static row-major owners with matching shape,
  dtype, and residency, and device operands must share a context.

For example, write straight to `out` with `score.run_into(out, xs)`. With
`xlogy` from `numax.special`, combine two tensors with
`indexed().zip_with[xlogy](indexed[1]()).run_into(out, xs, ys)`, or fix a
right-hand scalar for every element with
`indexed().map[xlogy](Float32(0.5)).run_into(out, xs)`.

### Compose custom numerical operations

Import `indexed` from `fp.numax` and `FloatLike` from `numax.core`. A
numerical job accepts floating lists and spans (including one of each) as long
as all inputs—and any bound scalar—share the same element type.

| Operation | Lists and spans | NuMax tensors |
|---|---|---|
| Unary map | `job.run(xs)` or `job.run_into(out, xs)` | `run` queues a GPU result; `run_into` waits for completion |
| Zip | `job.run(xs, ys)` or `job.run_into(out, xs, ys)` up to the shorter length | `run_into(out, xs, ys)` waits for an equal-shape write |
| Bound right scalar | `job.run(xs)` or `job.run_into(out, xs)` | `run_into(out, xs)` waits for completion |

Write a generic unary helper like `def twice[T: FloatLike](x: T) -> T: return x + x`
and build `var job = indexed().map[twice]()` once. On a device context `gpu`,
create `var x = linspace[1024, DType.float32](0.0, 1.0, gpu)` (from
`numax.core.tensor`). Calling `var y = job.run(x)` keeps the result on `gpu`;
call `y.to_host()` when you want to read it back, keeping `x` alive until the
read completes. Calling the exact same `job.run(xs)` on a host list returns a
host list.

For two inputs, write `def combine[T: FloatLike](x: T, y: T) -> T: return x * x + y`,
then build:

```text
var rhs = indexed[1]().map[twice]()
var both = indexed().map[twice]().zip_with[combine](rhs).map[twice]()
```

Call `both.run_into(out, xs, ys)` with host lists/spans or matching static
tensors. NuMax fuses both input maps, `combine`, and the final map into one
binary pass. To fix a right-hand scalar instead, use
`indexed().map[twice]().map[combine](Float32(0.5))`.

Keep these rules in mind when building numerical jobs:

- Input `0` is always the left branch and input `1` is the right branch; the
  right branch can't run on its own, and only generic unary maps can precede the
  zip.
- To follow a numerical job with ordinary `fp` filters, slices, or type-changing
  maps, call `both.specialize[Float32]()` first. That turns unary, binary, or
  scalar-bound numerical jobs into standard `fp` plans while preserving any
  bound scalar's original precision.
- You can pass NuMax ops directly too: import `add_op` and `max_op` from
  `numax.core.functional` to write
  `indexed().zip_with[add_op](indexed[1]())` or
  `indexed().map[max_op](Float32(0.5))`.
- Generic numerical maps require a floating element dtype. For non-scalar
  elements such as `Dual[Float64]`, specialize a unary map or zip at that type
  and bind it to indexed host views.

## One job over spans and tensors

Import `indexed` from `fp.numax` and `Above` from `fp.arrays`. Define
`var positive = indexed().filter(Above(Int32(0)))`, then pass an `Int32` list,
span, or contiguous NuMax vector to `positive.run(xs)`. Results always keep
input order, and for a tensor input you get back a new vector of the exact
matching length on the same context.

Every job below accepts a contiguous rank-1 tensor or vector view, starts at
`indexed()`, runs on CPU for host tensors and GPU for device tensors, and
finishes before returning. Call `to_host()` when you want a host list of the
result.

| Job | Result with tensor input |
|---|---|
| `indexed().filter[positive]().map[ratio]().run(x)` | Vector of projected matches (only accepted values reach `ratio`) |
| `indexed().filter[positive]().count().run(x)` | Host `Int` (final projection skipped) |
| `indexed().sum().run(x)` | Integral scalar of the input dtype (every subset sum must fit) |
| `indexed().combine_all[P]().run(x)` | One scalar (returns identity on empty input) |
| `indexed().reduce[P]().run(x)` | One scalar (raises on empty input) |
| `indexed().prefix[P](rows).run(x)` | Two vectors: row totals and one prefix per position |
| `indexed().scan[step](rows).run(seeds, x)` | Two vectors: final states and one emission per position |

These tensor forms take a single input slot (host plans also allow slices, zips,
forks, and arbitrary maps ahead of these terminals). On tensors, you can pass a
completed or queued numerical map as an input—just keep its original owner alive
until the job completes. Tensor zips require equal shapes.

### Parallel algebra and ordered scans

Pass your own `ParallelMonoid` as `P`. Its combine operation must be pure,
non-raising, and valid for any associative grouping of adjacent elements, with a
value type matching the tensor scalar. For example, a monoid keeping the first
nonzero element can regroup adjacent slices while still preserving order (see
`First` in `experiments/numax/ordered.mojo`).

Row-based terminals follow a few sizing and flag rules:

- `rows` must be positive and divide the input length evenly.
- Pass `reverse=True` for a suffix or right-to-left scan, and `exclusive=True`
  for a prefix or suffix that excludes the current element.
- Empty rows return the monoid identity (for prefixes) or their initial seeds
  (for scans).
- Each scan needs a seed vector with one seed per row on the same device
  context. The carry, input, and emission types can all differ, and a reverse
  scan writes each emission back to its original position.
- Reductions and prefixes accept up to 2³⁰ elements and rows; selections accept
  up to 2³¹ − 1 elements (NuMax reads the match count to allocate the exact
  output).

For guarded jobs, use pure, non-raising predicates and project only accepted
values. Every GPU stage must be trivially copyable and destructible, and
implement `DevicePassable` with itself as `device_type`. Counting skips this
requirement on an unused final projection.

On Metal, use `-O3` for nonempty seeded scans. Counting matches requires
at least `-O1` for 1 to 65,535 inputs and `-O2` for 65,536 or more. Lower
optimization levels raise before launching the operation because they can
produce incorrect results. These limits do not apply to empty inputs,
dense length queries, collecting matches, reductions or prefixes.

### Migrating from raw GPU submissions

If you have older code using `fp_gpu.Executor` with manual upload, submit, and
read steps, replace it with a NuMax tensor on your context, `job.run(x)`, and an
explicit `to_host()` when you need a host copy. Use `run_into` for supported
static numerical maps and zips. The old queued workspace API, raw MAX buffers,
structured word encodings, and shared GPU forks have no public replacement—use
the [host executor](#inspect-host-execution) for full host plans. Ordinary `fp`
functions still work inside your own MAX kernels.

## Shared terminals

For a bound host expression, call `run` from `fp.arrays`. Keep inputs and
initialized output storage disjoint; every write leaves any unused suffix
untouched.

| Request | Arguments after the request | Result |
|---|---|---|
| `Count()` | None | Number of positions or matches |
| `Compact()` | Full-capacity output list | Number written in order |
| `Dense()` | Output list | One value per position |
| `Reduction[P]()` | None | One value from a nonempty expression |
| `Prefix[P](rows)` | Totals list and output list | One total per row and one prefix per position |
| `scan[step](rows)` | Bound seeds, final states list, and output list | One final state per row and one emission per position |

## Fixed-size local computations

`tests/device/test_pure_host.mojo` shows a shared stage called `Local` that
reads the current element as an environment, updates local state, and combines
two log entries into a nested pair of `(read value, final state, log, computed
value)`. Nothing is shared across positions, and the stage captures a single
`Int32` offset.

On the host, you can run it with `run(job, Dense(), output)` into a list of
pairs. On a device, `tests/device/test_pure_arrays.mojo` calls the same `Local`
stage inside MAX's elementwise traversal, letting you decide how to store the
four scalar fields while leaving any output suffix untouched.

## Share computed results

A dense plan's length is just metadata: read it with `len(job)` or
`run(job, Count())` without evaluating any stages. After a guarded run, keep the
count returned by `run(job, Compact(), output)`—or call `size()` on the returned
NuMax vector—because asking for a count again runs the job from scratch (inputs
may have changed between calls).

If you need to read an expensive host job twice, materialize it once with
`prepare[2, True](job^, Span(scratch))` from `fp.arrays`, passing a disjoint
writable span with one initialized slot per position. The returned expression
borrows the written prefix. For a single use or a cheap job, `prepare` leaves
the original expression as-is and needs no scratch space.

## Inspect host execution

Create an `Executor()` from `fp.arrays` when you want to inspect execution
plans, write into pre-allocated storage, or pass explicit terminal requests.
`ex.run(job, xs)` and `job.run(xs)` bind inputs the same way. In generic helpers
taking `J: ArrayJob`, use `ex.run(job, xs)`—Mojo 1.3 resolves the variadic
`.run(...)` method on concrete jobs, not through the generic trait.

Call `ex.explain(job, xs)` to validate inputs without running any stages. The
returned `Report` gives you `length`, `scratch_bytes`, `decision.backend`, and
`simd`. A `known_count` means the count is known without reading elements;
`proven_count()` also covers a nonempty compaction whose output count is known
even though it still has to write projected values.

To test a specific CPU path, construct `Executor(force=Backend.scalar)` or
`Executor(force=Backend.simd)`. If an incompatible layout or short input rules
out SIMD, forcing SIMD produces an unavailable decision and running raises.
Clear `ex.force` to restore automatic selection. Input length never triggers a
GPU upload.

### Multiple inputs and terminal results

Every concrete job returns its natural result by default; an explicit request
lets you reuse one plan for different outputs.

| Job | Natural result | Optional host executor request |
|---|---|---|
| Input, slice, map, or zip | One list | No separate request |
| Filter or selection, including later maps | Matching values in order | No separate request |
| Fork | Two independent lists | No separate request |
| `.count()` on a dense or filtered plan | Length or match count | `Count()` |
| `.sum()` on an integral dense or guarded plan | One scalar of the projected type (`0` when empty) | No separate request |
| `.combine_all[P]()` on a dense or guarded plan | One value (identity when no matches) | No separate request |
| `.reduce[P]()` | One combined value | `Reduction[P]()` |
| `.prefix[P](rows)` | Totals and prefixes | `Prefix[P](rows)` |
| `.scan[step](rows)` | Final carries and emissions | `scan[step](rows)` |

Pass one list or span per input slot. For a two-input selection,
`job.run(xs, ys)` returns the matching values in order; if you also want their
count, read `len(values)` instead of calling `ex.run(job, Count(), xs, ys)`,
which evaluates the job a second time.

Attach `reduce[P]()` or `prefix[P](rows)` to a dense plan when you want the same
request for both `explain` and `run`. Both need an explicit `ParallelMonoid`.
`reduce` requires nonempty input; `prefix` over empty rows yields one identity
per row. Set `reverse=True` to accumulate from the end and `exclusive=True` to
exclude the current element (both default to `False`).

For integral sums, call `indexed().sum().run(xs)` or
`indexed().filter[positive]().map[divide]().sum().run(xs)`. Rejected positions
never call `divide`. Addition uses native integer arithmetic without widening or
overflow checks, so make sure every partial and total subset sum fits in the
projected integer type. For strictly ordered floating-point addition, use
`iterated(xs^).sum()` instead; the
[NuMax vector sum](#run-one-numerical-job-on-cpu-or-gpu) has its own regrouping
and completion contract.

Use `indexed().filter[positive]().map[divide]().combine_all[Sum]()` to combine
only accepted values in input order—rejected positions contribute the monoid
identity without calling `divide`. Dense plans support `combine_all[Sum]()` too,
and both return the identity on empty input under the same explicit
`ParallelMonoid` contract as `reduce`. You can still count or compact
floating-point and wide-integer inputs without defining a monoid.

For a seeded scan, write `var job = indexed().scan[step](rows)` and run
`job.run(seeds, xs)` (borrowing `seeds` on each call; `ex.explain` takes the
same argument order). With an explicit request, pass `seeds` between the request
and the first input slot. `scan[step](rows)` infers `C`, `X`, and `Y` from any
static non-raising `def step(var carry: C, var item: X) -> Tuple[C, Y]`, matching
`Scan[C, X, Y, step](rows)`. Pass `reverse=True` for a right-to-left scan. Row
terminals always traverse each host row in order.

In the example below, each row has two positions. The reverse exclusive prefix
gives the remaining sum ahead of each item, and the scan emits the carry before
each step:

<!-- example: docs/examples/array_rows.mojo -->

### Reuse output storage

Call `job.run_into(output, xs)` for a dense job, passing a mutable list or span
of the exact result type with at least one initialized slot per output position.
Keep `output` disjoint from the inputs; any extra suffix stays untouched, and
the call returns nothing.

For a guarded job, `var n = job.run_into(output, xs)` writes matching values in
order and returns how many were written. Give `output` space for every candidate
position before filtering; only the first `n` slots change. Mutable subspans
work the same way, and `ex.run_into(job, output, xs)` applies any forced CPU
backend.

## Host SIMD traversal

A zip reads full SIMD packs whenever both scalar sources support contiguous
reads, and maps preserve that fast path for scalar outputs. The shorter input
caps the zip length. Strided sources, structured outputs, or trailing elements
that don't fill a pack fall back to scalar reads automatically. Reductions
combine lanes in order, and guarded compaction still runs partial projections
only on accepted positions.

<!-- api: arrays -->
