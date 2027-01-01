# fp.arrays

Import `indexed` from `fp.arrays`. Pass the input now to read selected
positions, or later to reuse a job.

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
| MAX device buffer or tile | [Queue](#continue-on-the-device) with `executor.submit(job, x)` | On the submitting stream until an explicit read |

A zip stops at the shorter input. Here the second call counts positions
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
`job.bind(indexed(xs), indexed(ys))` for spans or
`job.bind(resident(xs_device), resident(ys_device))` for MAX inputs.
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
uses the same functions for scalar, SIMD and compatible MAX inputs.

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

See [the optional native client](../architecture/unified-computation.md#89-optional-numerical-client)
for a pinned environment. Its host example shows how to apply
`ndtr[Pack]` when each input is already a native SIMD value. Ordinary
`ndtr[Float32]` jobs keep their scalar callback.

The GPU example uses `indexed().map[twice]().run(x)` to scale two rows of
logits, calls NuMax `softmax` along the last axis and writes percentages
with `run_into`. It also passes a mapped tensor to `rfft` and uses
`empty_like(real)` for the exact layout of the output bins. Both NuMax
operations synchronize in this example. Keep the source of each queued
map alive until the consumer finishes.

### Run one numerical job on CPU or GPU

With the optional `fp_numax` package and NuMax 0.5.0, use
`from fp_numax import indexed` and `from numax.special import log_expit, ndtr`.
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

Import `indexed` from `fp_numax` and `FloatLike` from `numax.core`. A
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
The `transformed` example in `experiments/numax/host.mojo` checks both
values and derivatives. Direct tensor execution requires a floating
element dtype.

See [the numerical plan design](../architecture/unified-computation.md#numerical-plans-over-numax-tensors)
for the supported signatures and [the pinned client](../architecture/unified-computation.md#89-optional-numerical-client)
for build instructions.

## One job over spans and tensors

Import `ArrayBinding` and `Expression` from `fp.arrays`. Bind each input
once with `Expression(indexed(span))` or, in a MAX client,
`Expression(resident(source))`. Use two bindings of the same kind. Each
can have its own length, element type and storage origin.

The generic job in `tests/device/test_expression_host.mojo` takes every
other left value starting at position one, widens it and adds an offset.
It subtracts the corresponding right value and keeps positive differences.
The projection can safely divide by each retained value.

The function takes `left: Expression[L]` and `right: Expression[R]`,
with `L: ArrayBinding` and `R: ArrayBinding`. Its body builds
`left^.slice(1, stop, 2).map(shift(offset)).zip_with(right^, Difference()).select(Above(Int16(0)), Transform[True](numerator))`.
The client in `tests/device/test_expressions.mojo` describes the same
computation with `indexed` and static functions. It binds one plan twice and compares
host and GPU results with independent arithmetic.

The return type records the stages and borrows. For a dense result,
`into_binding()` moves the expression to the native reader or writer.
After `select`, a span job provides `count()` and `compact(output)`.
A tensor job provides `enqueue_compact(ctx, work)`. This direct tensor method requires a positive length. The shared
`enqueue` terminal also accepts empty input. Both retain the workspace
and completion rules below. Construction never transfers data or waits.

Use pure shared `Unary` and `Binary` stages with the exact input types
and no raised errors. Tensor stages must also be trivially copyable and
destructible, implement Mojo's `DevicePassable` with `device_type` equal
to the stage type, and be valid on the target. MAX encodes their fields at
submission. The explicit builders below remain available when a stage is
constructed from a different launch representation. Host jobs can still use
ordinary `as_unary` and `as_binary` adapters.

`Above(Int16(0))` and `AtLeast(Int16(0))` are shared stages for strict and
inclusive thresholds. The typed operand fixes the input dtype. They use the
same comparison for scalar and packed inputs. The planner can use exact
integer bounds without invoking a stage. An ordinary user predicate remains
opaque. For instance, counting `AtLeast(Int16.min)` needs only the input
length. Compacting that selection still needs all its values.

## Shared terminals

Describe the result with a value from `fp.arrays`. For example, use
`request = Compact()` with the selection above. On a span,
`run(job, request, output)` returns the number written. On a tensor,
`fp_gpu.enqueue(ctx, job, request, work)` queues the writes on the supplied
stream. A CPU context is rejected before submission. The count stays on the device. The caller owns completion and
keeps every source, destination and workspace alive until then.

| Request | Host arguments after the request | MAX arguments after the request |
|---|---|---|
| `Count()` | None. Returns an `Int` | `work`. Writes only the count and any scratch |
| `Compact()` | Full-capacity output list | `work`. Writes the stable prefix and count |
| `Dense()` | Output list | Mutable output tensor |
| `Reduction[P]()` | None. Returns the combined value | Scratch and answer buffers |
| `Prefix[P, reverse, exclusive](rows)` | Totals and prefixes | Scratch, totals and prefixes |
| `Scan[C, X, Y, step, reverse](rows)` | Seed expression, final carries and emissions | Seed expression and two mutable tensors for carries and emissions |

The last four requests consume a dense `Expression`. Use `enqueue[Words]`
for reduction and prefix, and `enqueue[CarryWords, OutputWords]` for scan.
For a dense structured result, use `enqueue[Words](ctx, job, Dense(), dst)`.
Reserve `Words.Size` consecutive words per logical item. The codec must
describe the complete result type. Scalar output infers its own codec.
Only the MAX submission needs word codecs. The host uses lists of native
values. Both imports of `ParallelMonoid` refer to the same permission for
ordered regrouping. See [parallel algebra](#parallel-algebra-and-ordered-scans)
for the associated laws and buffer sizes.

For a guarded count use `CountWorkspace[input].allocate(ctx, capacity)`
from `fp_gpu`. Reuse it with different projection dtypes over that input.
A compatible `CompactWorkspace[input, result]` also accepts counts.
Compaction needs the compact workspace. Both types expose
`.requirements(capacity)` before allocation. The `scratch` and `answer`
fields count Int64 slots. The `output` field counts result slots and is
zero for counts. A reduction still needs one scratch slot for its native
descriptor even when all positions fit in one group.

Count skips the final projection. Shared count and compact accept zero elements and
write a zero length without touching output. Allocate the device workspace
with a positive capacity even then. Reduction requires a nonempty input.
A positive row count must divide the input length. Empty rows produce the
identity for prefix and the seed for scan. Each output keeps its unused
suffix. Keep the source and result storage disjoint.

## Fixed-size local computations

`tests/device/test_pure_host.mojo` defines a shared stage called `Local`.
It reads the current element as an environment, modifies a local state
and combines two log entries. The result is a nested pair containing the
read value, final state, log and computed value. No state is shared between
positions. The captured offset is one Int32.

The host uses `run(job, Dense(), output)` with a list of pairs.
`tests/device/test_pure_arrays.mojo` uses the same expression and
`Dense()` request with nested `ProductWords`. It compares all four
fields and checks a short destination before the successful submission.
The [device qualification](../architecture/unified-computation.md#8-qualify-additional-pure-computations)
lists the tested specializations.

## Native MAX submission

The optional `fp_gpu` package runs independent stages over rank-one MAX
tensors on the supplied `DeviceContext`. Use `pixi run --locked -e device`
with `mojo -I src tests/device/test_public_arrays.mojo` on a supported GPU
to run the complete example. For package imports, precompile `fp`, `_fp_gpu`
and `fp_gpu` in that order, passing the package directory to each later build.

Import `enqueue_into`, `enqueue_compact` and `CompactWorkspace` from `fp_gpu`.
Use explicit device-passable operands of type `A`. A thin builder constructs
the same pure stages from those operands on each target. No host closure or
buffer owner needs to travel with the stage.

| Call | Contract |
|---|---|
| `enqueue_into[A, F, build](ctx, source, args, output)` | The builder returns a total shared stage of type `F`. Every input produces one output. The destination may be longer. |
| `CompactWorkspace[input, result].allocate(ctx, capacity)` | Allocate reusable scratch, result storage and one count. The capacity must be positive and at most 2³⁰. |
| `enqueue_compact[A, P, F, build](ctx, source, args, work)` | The builder returns a pair of a total Boolean predicate and a guarded projection. A nonempty source must fit the workspace. |

Keep the source immutable and all written storage disjoint, with a unique
position for each write. Both calls enqueue work. Keep buffers and the
workspace alive through completion, including after a partial submission
failure. After synchronizing, read element zero of `work.count()` for the
valid prefix length of `work.output()`. The rest of the buffer can contain
results from a previous submission.

## Lazy tensor expressions

Import `resident` from `fp_gpu` and pass an immutable rank-one MAX tile
or a device buffer.
The returned `TensorExpr` retains tensor descriptors and explicit operands.
Transformations consume their inputs. Submission borrows the expression,
so it can feed multiple consumers. Keep every referenced buffer stable and
disjoint from the outputs until completion.

| Expression | Meaning |
|---|---|
| `resident(x).slice(start, stop, step)` | Take a checked half-open interval with a positive stride. Bounds and stride must fit signed 32-bit launch indices. |
| `x^.map[A, F, build](args)` | Construct a total non-raising unary stage from device operands. A map may change the element type. |
| `x^.zip_with[T, combine](y^)` | Apply a pure thin binary function at corresponding positions through the shorter length. |
| `x^.pair(y^)` | Build a native pair. Nest pairs and use `fp.functions.split` to transform their fields independently. |
| `x.enqueue_into(ctx, dst)` | Write scalar results to a disjoint rank-one tensor. |
| `x.enqueue_rows[Encoding](ctx, dst)` | Write one complete encoded row per position. Reserve at least `len(x) * Encoding.Size` words. |
| `x.enqueue_compact[A, P, F, build](ctx, args, work)` | Apply guarded stable compaction directly to the expression using the same workspace rules as the native call. |
| `x^.prepare[uses, expensive](ctx, temp)` | Retain the expression for cheap or single-use work. For expensive repeated work, queue a write and return a view over the initialized prefix of `temp`. |

Use `ScalarWords`, `BooleanWords`, `ProductWords`, `OptionalWords` and
`ResultWords` for native scalar storage and recursively structured values.
All fields of a row share one word type. Integer leaves can widen losslessly
with the same signedness. Tagged encodings transport only active values.
Custom `ValueCodec` implementations must preserve values losslessly and may
never transport local references or transfer ownership between lanes.
The public clients in `tests/device/test_expressions.mojo`,
`test_evaluation.mojo` and `test_tree_map.mojo` show complete submissions.

## Batch axes

`Batch(batches, width)` describes equal-length sequences laid out one after
another. The number of sequences must be in 1 through 65,535. Width can be
zero and the product must fit 2³⁰ positions. A batch binds each operand with
an explicit `BatchAxis` before mapping a binary function.

| Axis | Required length | Value at sequence `i`, position `j` |
|---|---:|---|
| `.item` | `batches * width` | `x[i * width + j]` |
| `.sequence` | `batches` | `x[i]` |
| `.position` | `width` | `x[j]` |
| `.constant` | 1 | `x[0]` |

For example, `batch.vmap[.sequence, .position, T, combine](x^, y^)`
combines one value per sequence with one value per position. Use
`batch.axis[.sequence](x^)` to lift just one operand before composing
other operations. Both return lazy, flattened expressions. Bindings check
exact source lengths before pairing, even for empty sequences. Broadcast
reads use the existing repetition views without allocating tiled copies.
See `tests/device/test_vmap.mojo` for a composed loop example.

## Parallel algebra and ordered scans

Import the following operations from `fp_gpu`. The inputs are tensor
expressions. All buffers are caller-owned. Keep written regions distinct from
each other and from the inputs through completion. For reductions and prefixes,
define a `ParallelMonoid` with `comptime Algebra` equal to an existing
`fp.algebra.Monoid`. This is an explicit promise of pure, non-raising
identity and combination operations that permit every adjacent regrouping
within the admitted domain, including intermediate results. The runtime
does not prove associativity or numeric bounds. Choose a lossless codec
`C` for exactly the algebra's value type.

| Call | Storage in words of type `C.Word` |
|---|---|
| `enqueue_reduce[P, C](ctx, source, scratch, answer)` | A nonempty input of at most 2³⁰ positions. Reserve `reduction_scratch[C](len(source))` scratch words and `C.Size` answer words. |
| `enqueue_prefix[P, C, reverse, exclusive](ctx, source, batch, scratch, answer, output)` | Reserve `prefix_scratch[C](batch)` scratch words, `C.Size` answer words per sequence and `C.Size` output words per position. |

Prefixes are inclusive and forward by default. The full reduction is always
returned for each sequence, including the identity for width zero. These
parallel operations require a 32-lane warp and a supported shuffle word.

Use `enqueue_scan[C, Y, step, reverse](ctx, source, seeds, batch, final, output)`
for an ordered recurrence. Each sequence starts with one seed. The non-raising
thin step consumes a carry and an input and returns a new carry and an emitted
value. Independent sequences may execute concurrently. The carry can depend
on every earlier step in traversal order. Reverse scans preserve input
positions. Supply dense rank-one tensors with dynamic row-major layouts,
reserving `C.Size` words per final carry and `Y.Size` words per emission.
Empty sequences return their seeds. See `tests/device/test_public_algebra.mojo`
for a complete example using pair carries.

## Submission and completion

Import `Submission`, `SubmissionState`, `SubmissionReport` and
`submit_and_wait` from `fp_gpu`. A submission supplies a native typed
`Failure` and three borrowed methods, `validate`, `submit` and `complete`.
Validation must not enqueue. Submission may fail after queuing a prefix.
Completion must handle an empty queue and establish completion before returning.

`submit_and_wait(job, token)` borrows the caller's job and uses the existing
host `Resource` and `IO` implementation. After successful validation, masked
release attempts completion once, including after cancellation or submission
failure. It preserves both typed failures in order. A blocking native wait
belongs on a dedicated host thread when other fibers must make progress.

The report records `.unsubmitted`, `.unconfirmed` or `.completed` independently
of the outcome. Inspect `quiescent()` before consuming `into_outcome()`.
An inconclusive wait leaves storage owned by the caller until completion is
established separately. The report concerns only work from this scope.
It does not cancel device kernels or establish completion for earlier work
on the same stream. MAX Graph retains its own stream and lifetime management.

## Share computed results

A dense length is metadata. Use `len(job)` or the host terminal
`run(job, Count())` to inspect it without evaluating any stage. For
guarded output, keep the count returned by `run(job, Compact(), output)`
or the device count buffer written by compaction. Requesting a second
count would start a fresh evaluation. Inputs can change between uses.

Use `prepare[2, True](job^, Span(scratch))` from `fp.arrays` for an
expensive host job used twice. Provide a disjoint writable span with one
initialized slot per position. The returned expression borrows exactly
the written prefix. A single use or a cheap job preserves the original
expression and needs no slots. The tensor counterpart is
`job^.into_binding().prepare[2, True](ctx, storage)` on the supplied stream.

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
Use explicit codecs and `enqueue` for structured device words.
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

Use `ex.read_into(result, output)` to complete a queued device result
into a disjoint list or mutable span. A dense read needs room for the
whole buffer. For a compact result the call returns the number of
matches. It waits for the count and checks space for just that many
values. If space is short, the destination stays unchanged and you
can try again.

Use `ex.submit_into(job, output, x)` on a GPU executor
for a device buffer or writable rank-one MAX tile. The destination
must have distinct positions. Keep all owners live on this stream
until `finish()` succeeds, including after submission errors.
Submission alone performs no host transfer or wait.

### Continue on the device

Create `var executor = Executor(ctx)` from `fp_gpu`. A raw device
buffer or tile borrows the submitting stream from the caller. Supply
only inputs and destinations valid on that stream. Raw tiles do not
carry a context that FP can compare. NuMax tensors expose their
contexts and FP checks those before dispatch.

Use `var x = executor.upload(xs)` once, then
`var y = executor.submit(job, x)`. To upload just a range, pass
`Span(xs)[1:5]`. A dense job returns a device buffer. Pass it directly
to another job on this stream. Inputs can mix device buffers, rank-one
MAX tiles and explicit bindings. Keep their owners alive through completion.

A fork returns two device buffers in branch order. For an expensive
producer, the executor keeps the shared temporary through completion.
For reductions, prefixes and scans use [typed submissions](#parallel-algebra-and-ordered-scans)
with explicit device storage and scratch.

A guarded job queues stable compaction. A guarded job ending in `count()`
queues only membership testing. Import `resident` from `fp_gpu` and use
`resident(result)` to feed the compacted positions or a single count
to another job.
`resident(result.count())` borrows the count of a compacted result.

With an explicit request, a submitted `Count()` or `Compact()` returns
a workspace. If you name it `work`,
`resident(work.count())` can feed a one-element job directly. A single
`Compact()` submission supplies both that count and the live prefix of
`work.output()`. Keep the workspace alive while either consumer uses it.

Use `resident(work)` after a queued compaction to read a capacity-sized
input of optional elements. For example, a consumer of compacted Int32
values can map a function from `Optional[Int32]` to `Int32`. Values
past the device count are absent. No host length read is needed. Submit
the consumer on the same stream and keep the workspace alive through
completion.

Read a result on the executor that submitted it. For example,
`var pending = executor.submit(job, x)` queues the job.
`var values = executor.read(pending)` explicitly requests a completed
host result. A dense buffer yields an owned list. A submitted guarded
count yields an Int. A submitted compaction yields an owned list of just
the matching values. It waits for the count first, then transfers the
valid prefix and waits again only when the count is positive.
A raw workspace cannot be read this way because a count-only operation
can reuse compaction storage without initializing its output.

Use `executor.finish()` for completion alone. Queued submissions
keep results on device and never fall back to a CPU after an error.
External buffer owners must stay live and unchanged until completion.
See `tests/device/test_chain.mojo` for a complete example.

## Migrating to indexed

| Earlier call | Current call |
|---|---|
| `slot()` or `slot[1]()` | `indexed()` or `indexed[1]()` from the same package |
| `ex.run(job, source(xs))` | `job.run(xs)` or `ex.run(job, xs)` when using a CPU override |
| `Expression(indexed(Span(xs))).map(stage[f]())` for a positional read | `indexed(xs).map[f]()` |
| `plan.select(p, f)` or `indexed(xs).select(p, f)` | `plan.filter(p).map(f)` or `indexed(xs).filter(p).map(f)` |
| `Selection[V, R]` | Infer the selection type or write `Selection[V, P, F]` with the predicate and projection types. |
| Explicit type arguments on executor row requests | Use `ex.run(plan, request, xs)` or `ex.explain(plan, request, xs)`. For scans insert the seeds before `xs`. |
| `ex.run(plan, Dense(), xs)` or `ex.run(query, Compact(), xs)` | Omit the output request. The same applies to `ex.explain`. |
| `E: Execution` as a host executor parameter | Accept `Executor` directly. Generic jobs can still use `J: ArrayJob`. |
| `fp_gpu.tensor(tile)` | `fp_gpu.resident(tile)` for a read-only tile, or pass the tile directly to `submit`. |
| `executor.submit(job, Dense(), x)` | `executor.submit(job, x)` |
| `ArraySource` as an input parameter | Accept the actual list or span, preserving its origin. |

The generic `Expression.select` operation, `Count()` on a reusable plan, and low-level
`Dense()` and `Compact()` requests retain their separate uses. For example,
`ex.run(job, Count(), xs)` lets you keep the original job to compute values
later. Use `Expression` for a helper that takes a generic `ArrayBinding` or
for typed terminals that require a bound expression.

## Migrating from automatic placement

| Earlier code | Current equivalent |
|---|---|
| `fp_gpu.Executor(ctx).run` on host data | Use `job.run(xs)` on the host. For the GPU, explicitly upload, submit and read using the same executor. |
| `source(xs, mirror)` | Pass either the current host input to `run` or the device buffer to `submit`. |
| `execute` with paired host and device buffers | Use MAX copies and `submit_into` with a disjoint destination. |
| `stage[fn, name="app.fn"]()` | Use `stage[fn]()` or the direct `.map[fn]()` spelling. |
| `Costs`, `Tuning`, `EstimateSource`, `calibrate` and estimate fields | Remove the configuration. Measure explicitly in application benchmarks. |
| `Backend.device` or GPU placement reports | Choose resident storage and submit on its stream. Host reports describe CPU execution only. |

## Host SIMD traversal

A zip can read complete packs when both scalar sources support contiguous
reads. Maps preserve this option for scalar results. The shorter input
limits the zip. A strided source, a structured result or an incomplete
pack uses scalar reads where needed. Reduction combines lanes in order.
Guarded compaction still evaluates a partial projection only on matches.

<!-- api: arrays -->
