# fp.arrays

Import `indexed` from `fp.arrays` (or from the root `fp` prelude). Pass the
input now to read selected positions, or later to reuse a job across inputs.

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

| When the input is available | Example | Result |
|---|---|---|
| Now | `indexed(xs).map[transform]().at(i)` | An optional value at position `i` |
| Later | `var job = indexed().map[transform]()` | A job you can run on different inputs with `job.run(xs)` |

Both forms build lazy operations. A view borrows its list or span. A job
stores only the operations, bounds and constants until you supply its inputs.

<!-- example: docs/examples/array_job.mojo -->

The result contains 8 and 12 in that order. To count without adding five,
use `job^.count().run(xs)`. To reuse the same job afterwards, pass a
`Count()` request to a [host executor](#inspect-host-execution).

| Input storage | How to run | Where the result lives |
|---|---|---|
| Lists or spans | `job.run(xs)` | An owned host value |
| NuMax tensor or view | [Numerical maps](#run-one-numerical-job-on-cpu-or-gpu) use `job.run(x)` | A tensor on the input context |
| Contiguous NuMax vector | [Ordered jobs and filters](#one-job-over-spans-and-tensors) use the same `run` calls as lists | Completed tensors on the input context or a host scalar |

A host zip stops at the shorter input. Here the second call counts positions
over budget. Swapping the lists gives the amounts under budget.

<!-- example: docs/examples/array_compare.mojo -->

## Work with bound inputs

Use `indexed(values)` for a list or span. To borrow a range, use
`indexed(Span(values)[1:5])`.
Each transformation consumes the expression. A named expression moves with
`^`. The original owner must stay live and its values stable through the last
read. For a stream or a callback that depends on evaluation order, use
[`iterated`](iteration.md) instead.

Use the same `.filter[positive]().map[quotient]()` on `indexed(xs)` or
`indexed()`. A borrowed selection has `.count()` and `.compact(output)`
terminals. A reusable job takes its inputs at execution. Each additional
filter sees the result of the preceding maps on earlier matches only.

In this example, the shorter offsets determine the zip length. Counting tests
the four differences without dividing. Compaction divides only by the two
positive differences, preserving their order. It requires output space for
every position and leaves the unused suffix intact.

<!-- example: docs/examples/indexed_arrays.mojo -->

## Bind a plan to inputs

For example,
`var job = indexed().slice(1, 9, 2).map(shift).zip_with(indexed[1](), combine)`
defines a job without choosing storage. Use
`job.bind(indexed(xs), indexed(ys))` for spans or lists.
Append `.filter(test).map(project)` before binding for a guarded job.

Use `drop(n)` to skip up to n positions and `take(n)` to retain up to n.
Each uses the length at its place in the plan when the inputs arrive.
A nonpositive take keeps nothing and a nonpositive drop skips nothing.
Apply these operations before a filter. A strict `slice` still rejects
out-of-range bounds even if a later take would discard everything.

Inputs are zero-based. `indexed()` and `indexed[0]()` name the same input.
An input can recur in either branch of an ordinary FP plan. The element types,
origins and availability are checked at specialization. Binding validates
each slice against the new inputs and copies the referenced descriptors
and operations. It leaves the job reusable. Keep using a bound expression
directly when a stage has to move exactly once.

## Supply static functions

For a plan, use `.map[transform]()` for a named function taking a
value by borrow or by `var` and returning its result. Use `.filter[positive]()` for
a Boolean test, `.zip_with[difference](other)` for a two-argument
function, or `.map[offset_by](Int32(2))` to fix its second argument.
Use the same map and zip syntax on a borrowed view. The scalar is copied
when the operation is constructed. If you need the operation itself as a
value, import `stage` from `fp.arrays` and write `stage[offset_by](Int32(2))`. The function is a compile-time
parameter. It must be non-raising, and all code reached from a GPU job
must compile for the target. A dynamic closure over host storage cannot
be used here. Chain maps to compose operations in the job. Within a
kernel, `flow(stage[shift](), stage[square]())` keeps the functions static.

A custom operation needs only its function and any scalar argument.
For instance, `indexed().map[normalize]().zip_with[combine](indexed[1]())`
composes two numerical functions before you supply either input.

A predicate accepts a scalar capture too. This example skips a header
and counts readings strictly above a threshold.

<!-- example: docs/examples/array_counts.mojo -->

`count()` on a plan builds another job. Running it returns an Int.
It uses the validated length of a dense input or tests membership
in a guarded job, skipping the final projection. To reuse a named
plan for both counts and values, pass `Count()` at the call site.
To finish building it instead, move it with `var n = job^.count()`.

A count can run on the GPU even if the final projection needs host
storage. For example, `filter(p).map(f).count()` has the same placement
requirements as `filter(p).count()`. In
`filter(p).map(f).filter(q).count()`, the second predicate reads the
result of `f`, so its implementation still matters. All stages must
satisfy the original type and error contracts.

### Use NuMax functions

With [NuMax](https://github.com/ehsanmok/numax/tree/v0.5.0) installed
in the caller's environment, import `ndtr` from `numax.special`.
For a list of standard scores in Float32,
`indexed().map[ndtr[Float32]]().filter(AtLeast(Float32(0.95)))`
describes the upper tail in cumulative probabilities. Pass this job
to `ex.run` or use `Count()` to request only its size. FP imports
remain unchanged.

When each input is already a native SIMD pack, `ndtr[Pack]` applies directly
while ordinary `ndtr[Float32]` jobs keep their scalar callback.

The GPU example uses `indexed().map[twice]().run(x)` to scale two rows of
logits, calls NuMax `softmax` along the last axis and writes percentages
with `run_into`. It also passes a mapped tensor to `rfft` and uses
`empty_like(real)` for the exact layout of the output bins. Both NuMax
operations synchronize in this example. Keep the source of each queued
map alive until the consumer finishes.

### Run one numerical job on CPU or GPU

With the optional `fp.numax` module and NuMax 0.5.0, use
`from fp.numax import indexed` and `from numax.special import log_expit, ndtr`.
Leave the numerical functions generic. For example, define
`var score = indexed().map[ndtr]().map[log_expit]()` once.

For a contiguous floating vector `xs`, choose `score.run(xs)` to keep
every value or `score.sum(xs)` to obtain only the sum. Each call
evaluates the job once on the input's context. A CPU tensor uses
NuMax's CPU implementation, including SIMD. A device tensor requires
an accelerator build. Functions must be pure, total, lane-independent
and preserve the input type.

- `run` returns a new tensor with the same shape and dtype. It also
  accepts matrices and borrowed views. Device work is queued. Keep
  input owners alive and unchanged until you read the output with
  `to_host()` or synchronize the context.
- `sum` accepts vectors and returns a host scalar. It sums during the
  traversal, may reassociate floating-point additions and returns zero
  for an empty vector. A nonempty sum on Metal requires `-O2` or
  `-O3`. Other Metal builds raise before launch. Use an ordered FP
  fold when order matters.
- `run_into` writes to an existing, disjoint tensor and waits for
  completion. It accepts static row-major owners of the same shape,
  dtype and residency. Device operands must share a context.

For example, write directly to `out` with `score.run_into(out, xs)`.
With `xlogy` imported from `numax.special`, use
`indexed().zip_with[xlogy](indexed[1]()).run_into(out, xs, ys)` to combine
two tensors. Use `indexed().map[xlogy](Float32(0.5)).run_into(out, xs)`
to supply one right-hand scalar for every element.

### Compose custom numerical operations

Import `indexed` from `fp.numax` and `FloatLike` from `numax.core`. A
numerical job accepts floating lists and spans, including one of each.
Inputs must share the element type. A scalar binding also needs that type.

| Operation | Lists and spans | NuMax tensors |
|---|---|---|
| Unary map | `job.run(xs)` or `job.run_into(out, xs)` | `run` queues a GPU result. `run_into` completes the write. |
| Zip | `job.run(xs, ys)` or `job.run_into(out, xs, ys)` through the shorter length | `job.run_into(out, xs, ys)` completes an equal-shape write. |
| Bound right scalar | `job.run(xs)` or `job.run_into(out, xs)` | `job.run_into(out, xs)` completes the write. |

Define `def twice[T: FloatLike](x: T) -> T` with the body
`return x + x`. Build `var job = indexed().map[twice]()` once. For a
device context `gpu`, import `linspace` from `numax.core.tensor` and create
`var x = linspace[1024, DType.float32](0.0, 1.0, gpu)`.
`var y = job.run(x)` keeps the result on that GPU. Use `y.to_host()`
to read it, keeping `x` alive until the read completes. The same
`job.run(xs)` on a host list returns a list.

For two inputs, define `def combine[T: FloatLike](x: T, y: T) -> T`
with the body `return x * x + y`. Use
`var rhs = indexed[1]().map[twice]()` and
`var both = indexed().map[twice]().zip_with[combine](rhs).map[twice]()`.
Call `both.run_into(out, xs, ys)` with either host inputs or matching
static tensors. NuMax evaluates both input maps, the combination and
the final map inside one binary operation. To bind a scalar instead,
use `indexed().map[twice]().map[combine](Float32(0.5))`.

Use input zero for the left branch and input one for the right branch.
The right branch cannot run alone. Only generic unary maps can precede
the combination. To add ordinary FP filters, slices or type-changing
maps, call `both.specialize[Float32]()` first. This produces a standard
FP plan that accepts two inputs. The same specialization works for
unary and scalar-bound jobs. A bound scalar keeps its original precision.

You can also pass NuMax functions directly. Import `add_op` and `max_op`
from `numax.core.functional`. Use `indexed().zip_with[add_op](indexed[1]())`
to add two inputs or `indexed().map[max_op](Float32(0.5))` to clamp a
single input from below.

For a non-scalar element such as `Dual[Float64]`, specialize a unary
map or zip at that element type and use `bind` with indexed host views.
These generic numerical maps require a floating element dtype.

## One job over spans and tensors

Import `indexed` from `fp.numax` and `Above` from `fp.arrays`. To keep
positive readings, use `var positive = indexed().filter(Above(Int32(0)))`.
Pass an Int32 list, span or contiguous NuMax vector to `positive.run(xs)`.
The result keeps the input order. For a tensor input the result is a new
vector of exactly the matching length on the same context.

These operations accept a contiguous rank-one tensor or vector view.
Start each job at `indexed()`. A host tensor uses the CPU and a
device tensor uses its own GPU. Each call in this table completes before
returning. Use `to_host()` when you want a list of the resulting values.

| Job | Result with tensor input |
|---|---|
| `indexed().filter[positive]().map[ratio]().run(x)` | A vector of projected matches. Only accepted values reach `ratio`. |
| `indexed().filter[positive]().count().run(x)` | An `Int` on the host. A final projection can be skipped. |
| `indexed().sum().run(x)` | An integral scalar of the input dtype. Every subset sum must fit. |
| `indexed().combine_all[P]().run(x)` | One scalar, using the identity for an empty input |
| `indexed().reduce[P]().run(x)` | One scalar. An empty input raises an error. |
| `indexed().prefix[P](rows).run(x)` | Two vectors containing row totals and one prefix per position |
| `indexed().scan[step](rows).run(seeds, x)` | Two vectors containing final states and one emission per position |

The tensor forms above use a single input slot. Host plans also support
slices, zips, forks and arbitrary maps before these terminals. On tensors,
use a completed or queued numerical map as a separate input and retain
the original owner through completion. Tensor zips require equal shapes.

### Parallel algebra and ordered scans

Supply your own `ParallelMonoid` as `P`. Its operation must be pure,
non-raising and valid for every grouping of adjacent elements. The value
type must match the tensor scalar. For example, a monoid that keeps the
first nonzero value may regroup adjacent intervals while preserving order.
See the `First` example in `experiments/numax/ordered.mojo`.

A positive number of rows must divide the length. For a suffix, pass
`reverse=True`. For a prefix or suffix that excludes the current item,
also pass `exclusive=True`. Empty rows return the identity. Each scan
needs a vector with one seed per row on the same device context. The
carry, input and emission may have different scalar types. A reverse
scan writes each emission at its original position. Empty rows return
their seeds. Reductions and prefixes accept up to 2³⁰ elements and rows.

For a guarded job, use pure, non-raising predicates and project only
values that satisfy the predicate. A GPU stage must be a trivially
copyable and destructible `DevicePassable` value with its own type as
`device_type`. Counting skips this requirement on the unused final
projection. The maximum input length for selection is 2³¹ − 1.
NuMax reads the selected length to allocate the exact output.

On Metal, use `-O3` for nonempty seeded scans. Counting matches requires
at least `-O1` for 1 to 65,535 inputs and `-O2` for 65,536 or more. Lower
optimization levels raise before launching the operation because they can
produce incorrect results. These limits do not apply to empty inputs,
dense length queries, collecting matches, reductions or prefixes.

### Migrating from raw GPU submissions

Replace `fp_gpu.Executor` and its upload, submit and read calls with a
NuMax tensor on your context, `job.run(x)` and an explicit `to_host()`
when a host copy is needed. Use `run_into` for supported static numerical
maps and zips. The old queued workspace API, raw MAX buffers, structured
word encodings and shared GPU forks have no public replacement. Use the
[host executor](#inspect-host-execution) for full host plan support.
Ordinary FP functions remain available inside your own MAX kernels.

## Shared terminals

For an already bound host expression use `run` from `fp.arrays`.
Keep the inputs and initialized output storage disjoint. Each write
leaves any unused suffix intact.

| Request | Arguments after the request | Result |
|---|---|---|
| `Count()` | None | Number of positions or matches |
| `Compact()` | Full-capacity output list | Number written in order |
| `Dense()` | Output list | One value per position |
| `Reduction[P]()` | None | One value from a nonempty expression |
| `Prefix[P](rows)` | Totals list and output list | One total per row and one prefix per position |
| `scan[step](rows)` | Bound seeds, final states list and output list | One final state per row and one emission per position |

## Fixed-size local computations

`tests/device/test_pure_host.mojo` defines a shared stage called `Local`.
It reads the current element as an environment, modifies a local state
and combines two log entries. The result is a nested pair containing the
read value, final state, log and computed value. No state is shared between
positions. The captured offset is one Int32.

The host uses `run(job, Dense(), output)` with a list of pairs.
The device example in `tests/device/test_pure_arrays.mojo` calls
`Local` inside MAX's elementwise traversal. The caller chooses how to
store the four scalar fields and checks the untouched output suffix.

## Share computed results

A dense length is metadata. Use `len(job)` or the host terminal
`run(job, Count())` to inspect it without evaluating any stage. For
guarded output, keep the count returned by `run(job, Compact(), output)`
or read the length of the returned NuMax vector with `size()`. Requesting a second
count would start a fresh evaluation. Inputs can change between uses.

Use `prepare[2, True](job^, Span(scratch))` from `fp.arrays` for an
expensive host job used twice. Provide a disjoint writable span with one
initialized slot per position. The returned expression borrows exactly
the written prefix. A single use or a cheap job preserves the original
expression and needs no slots.

## Inspect host execution

Use `Executor()` from `fp.arrays` for inspection, destination writes
or explicit requests. `ex.run(job, xs)` and `job.run(xs)` use the same
host binding. Generic helpers taking `J: ArrayJob` use `ex.run(job, xs)`.
Mojo 1.3 supports the variadic method on a concrete job but cannot
resolve that method through the generic trait.

`ex.explain(job, xs)` validates the inputs without invoking the stages.
The report includes `length`, `scratch_bytes`, `decision.backend` and
`simd`. A `known_count` means the entire answer can be supplied without
reading values. `proven_count()` also includes the cardinality of a
nonempty compaction that still has to write projected values.

Use `Executor(force=Backend.scalar)` or `Executor(force=Backend.simd)`
to check a specific host traversal. An incompatible layout or a short
input can rule out SIMD. In that case forcing SIMD gives an unavailable
decision and running raises. Clearing `ex.force` restores local selection.
Input length never triggers an upload.

### Multiple inputs and terminal results

A concrete job returns its natural result. An explicit request lets
you reuse a plan for different results.

| Job | Natural result | Optional host executor request |
|---|---|---|
| Input, slice, map or zip | One list | No separate request |
| Filter or selection, including later maps | Matching values in order | No separate request |
| Fork | Two independent lists | No separate request |
| `.count()` on a dense or filtered plan | Length or number of matches | `Count()` |
| `.sum()` on an integral dense or guarded plan | One scalar of the projected type, zero when empty | No separate request |
| `.combine_all[P]()` on a dense or guarded plan | One value, including the identity for no matches | No separate request |
| `.reduce[P]()` | One combined value | `Reduction[P]()` |
| `.prefix[P](rows)` | Totals and prefixes | `Prefix[P](rows)` |
| `.scan[step](rows)` | Final carries and emissions | `scan[step](rows)` |

Pass one list or span per input. For a
two-input selection, `job.run(xs, ys)` returns matching values in order.
If you also need their count, use `len(values)` on that result.
`ex.run(job, Count(), xs, ys)` starts a fresh evaluation.

Attach `reduce[P]()` or `prefix[P](rows)` to a dense plan to reuse
the same request for inspection and execution. Both require
an explicit `ParallelMonoid`. A reduction requires a nonempty input.
A prefix over empty rows gives one identity per row.

For an integral sum, use `indexed().sum().run(xs)` or
`indexed().filter[positive]().map[divide]().sum().run(xs)`.
Rejected positions never call `divide`. Every subset sum must fit the
projected integer type, including partial sums. This is a caller guarantee.
The job uses native addition without widening or checking for overflow.
For ordered floating-point addition, use `iterated(xs^).sum()`.
The [NuMax vector sum](#run-one-numerical-job-on-cpu-or-gpu) has its own
regrouping and completion contract.

Use `indexed().filter[positive]().map[divide]().combine_all[Sum]()` to
combine only the matches in input order. Rejected positions contribute
the monoid identity without calling `divide`. A dense plan can also use
`combine_all[Sum]()`. Both forms return the identity on an empty input.
The same explicit `ParallelMonoid` permission as for `reduce` applies.
Floating-point and wide integer inputs can be counted or compacted
without granting any arithmetic permission.

For a prefix, set `reverse=True` to accumulate from the end and
`exclusive=True` to exclude the current item. Both default to false.

For a complete scan use `var job = indexed().scan[step](rows)` and
`job.run(seeds, xs)`. Each invocation borrows the seed list or span.
Use the same argument order with `ex.explain`. With an
explicit request, pass seeds between the request and the first slot.
`scan[step](rows)` infers `C`, `X` and `Y` from a static non-raising
`def step(var carry: C, var item: X) -> Tuple[C, Y]`. The result has
the same type as `Scan[C, X, Y, step](rows)`. Use
`scan[step, reverse=True](rows)` for a right-to-left scan.
Row terminals traverse each host row in order.

Here each row contains two positions. The reverse exclusive prefix gives
the sum still to come. The scan emits the carry before each step.

<!-- example: docs/examples/array_rows.mojo -->

### Reuse output storage

Use `job.run_into(output, xs)` for a dense job. Pass a mutable
list or span of the exact result type with at least one initialized
slot per output position. Keep the destination disjoint from the inputs.
Any suffix stays untouched. The call returns no value.

For a guarded job, `var n = job.run_into(output, xs)` writes matches
in order. Provide space for every candidate before filtering. Only the
first `n` positions change. A mutable subspan works the same way.
Use `ex.run_into(job, output, xs)` to apply an explicit CPU override.

## Host SIMD traversal

A zip can read complete packs when both scalar sources support contiguous
reads. Maps preserve this option for scalar results. The shorter input
limits the zip. A strided source, a structured result or an incomplete
pack uses scalar reads where needed. Reduction combines lanes in order.
Guarded compaction still evaluates a partial projection only on matches.

<!-- api: arrays -->
