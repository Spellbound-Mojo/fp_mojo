# fp.arrays

Start with `slot()` to describe a reusable computation. A plan holds
its operations and constants. Supply lists or spans when asking an executor
to inspect or run the plan.

<!-- example: docs/examples/array_job.mojo -->

The result contains 8 and 12 in that order. Use `ex.run(job, Count(), xs)`
to get the number of matches without adding five.
`explain` inspects placement without reading the values. A host executor
can choose scalar or SIMD execution. Supplying `fp_gpu.Executor(ctx)`
also permits a synchronous GPU result, including transfers and a wait.
The plan and terminal stay the same. See [managed requests](#multiple-slots-and-terminal-results)
for the result types and [calibration](#calibrate-automatic-placement)
for optional measurements.

A zip stops at the shorter input. Here the second call counts positions
over budget. Swapping the lists gives the amounts under budget.

<!-- example: docs/examples/array_compare.mojo -->

## Work with bound inputs

Use `indexed(Span(values))` when each position can be read independently.
Each transformation consumes the expression. A named expression moves with
`^`. The original owner must stay live and its values stable through the last
read. For a stream or a callback that depends on evaluation order, use
[`iterated`](iteration.md) instead.

In this example, the shorter offsets determine the zip length. Counting tests
the four differences without dividing. Compaction divides only by the two
positive differences, preserving their order. It requires output space for
every position and leaves the unused suffix intact.

<!-- example: docs/examples/indexed_arrays.mojo -->

## Bind a plan to inputs

Import `slot` from `fp.arrays`. For example,
`var job = slot[0]().slice(1, 9, 2).map(shift).zip_with(slot[1](), combine)`
defines a job without choosing storage. Use
`job.bind(indexed(Span(xs)), indexed(Span(ys)))` for spans or
`job.bind(tensor(xs_device), tensor(ys_device))` for MAX inputs.
Append `.select(test, project)` before binding for a guarded job.

Use `drop(n)` to skip up to n positions and `take(n)` to retain up to n.
Each uses the length at its place in the plan when the inputs arrive.
A nonpositive take keeps nothing and a nonpositive drop skips nothing.
Apply these operations before a filter. A strict `slice` still rejects
out-of-range bounds even if a later take would discard everything.

Slots are zero-based. `slot()` and `slot[0]()` name the same input. A slot
can recur in either branch. The element types,
origins and availability are checked at specialization. Binding validates
each slice against the new inputs and copies the referenced descriptors
and operations. It leaves the job reusable. Keep using a bound expression
directly when a stage has to move exactly once.

## Supply static functions

For a plan, use `.map[transform]()` for a named function taking a
value by borrow or by `var` and returning its result. Use `.filter[positive]()` for
a Boolean test, `.zip_with[difference](other)` for a two-argument
function, or `.map[offset_by](Int32(2))` to fix its second argument.
For an explicit adapter or a bound expression, import `stage` from
`fp.arrays` and use `.map(stage[offset_by](Int32(2)))`. That scalar
is copied when the job is constructed. The function is a compile-time
parameter. It must be non-raising, and all code reached from a GPU job
must compile for the target. A dynamic closure over host storage cannot
be used here. Chain maps to compose operations in the job. Within a
kernel, `flow(stage[shift](), stage[square]())` keeps the functions static.

To [calibrate](#calibrate-automatic-placement) a custom function, give it
a name when you adapt it. The same stage works with the scalar, SIMD and
GPU executors when its implementation is legal on that target.

| Function | Use in a plan |
| --- | --- |
| Unary | `.map(stage[normalize, name="scores.normalize"]())` |
| Predicate | `.filter(stage[eligible, name="scores.eligible"]())` |
| Binary | `.zip_with(other, stage[combine, name="scores.combine"]())` |
| Binary with a fixed right operand | `.map(stage[boost, name="scores.boost"](Int32(5)))` |

Choose a distinct name for each operation. Two functions with the same
name and signature can share measurements. The library reserves the
`fp.` prefix and `?`. Omitting the name keeps an opaque function usable
for execution. Calibration requires an identity for every operation that
survives simplification, including those in composed predicates. Naming
a function adds no kernel arguments and does not promise that a device
can execute it.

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
requirements and measurements as `filter(p).count()`. In
`filter(p).map(f).filter(q).count()`, the second predicate reads the
result of `f`, so its implementation still matters. All stages must
satisfy the original type and error contracts.

### Use NuMax functions

With [NuMax](https://github.com/ehsanmok/numax/tree/v0.5.0) installed
in the caller's environment, import `ndtr` from `numax.special`.
For a list of standard scores in Float32,
`slot().map[ndtr[Float32]]().filter(AtLeast(Float32(0.95)))`
describes the upper tail in cumulative probabilities. Pass this job
to `ex.run` or use `Count()` to request only its size. FP imports
remain unchanged.

See [the optional native client](../architecture/unified-computation.md#89-optional-numerical-client)
for a pinned environment. Its host example shows how to apply
`ndtr[Pack]` when each input is already a native SIMD value. Ordinary
`ndtr[Float32]` jobs keep their scalar callback.

The GPU example writes scaled logits with `submit_into`, calls NuMax
`softmax` over rows of the same buffer, and passes the probabilities
to `submit`. It also shows an FFT that consumes its input and can
synchronize. Use a single stream and keep all owners alive through
completion.

### Run one numerical job on CPU or GPU

With the optional `fp_numax` package and NuMax 0.5.0, use
`from fp_numax import slot` and `from numax.special import log_expit, ndtr`.
Leave the numerical functions generic. For example, define
`var score = slot().map[ndtr]().map[log_expit]()` once.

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
`slot().zip_with[xlogy](slot[1]()).run_into(out, xs, ys)` to combine
two tensors. Use `slot().map[xlogy](Float32(0.5)).run_into(out, xs)`
to supply one right-hand scalar for every element.

For an ordinary Float32 sequence, `score.specialize[Float32]()`
produces a standard FP job. A generic map chain starts at the original
`slot()`. Specialize first to use ordinary filters and other FP stages.
See [the numerical plan design](../architecture/unified-computation.md#numerical-plans-over-numax-tensors)
for the supported signatures and [the pinned client](../architecture/unified-computation.md#89-optional-numerical-client)
for build instructions.

## One job over spans and tensors

Import `ArrayBinding` and `Expression` from `fp.arrays`. Bind each input
once with `Expression(indexed(span))` or, in a MAX client,
`Expression(tensor(source))`. Use two bindings of the same kind. Each
can have its own length, element type and storage origin.

The generic job in `tests/device/test_expression_host.mojo` takes every
other left value starting at position one, widens it and adds an offset.
It subtracts the corresponding right value and keeps positive differences.
The projection can safely divide by each retained value.

The function takes `left: Expression[L]` and `right: Expression[R]`,
with `L: ArrayBinding` and `R: ArrayBinding`. Its body builds
`left^.slice(1, stop, 2).map(shift(offset)).zip_with(right^, Difference()).select(Above(Int16(0)), Transform[True](numerator))`.
The client in `tests/device/test_expressions.mojo` describes the same
computation with `slot` and `stage`. It binds one plan twice and compares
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

Import `tensor` from `fp_gpu` and pass an immutable rank-one MAX tensor.
The returned `TensorExpr` retains tensor descriptors and explicit operands.
Transformations consume their inputs. Submission borrows the expression,
so it can feed multiple consumers. Keep every referenced buffer stable and
disjoint from the outputs until completion.

| Expression | Meaning |
|---|---|
| `tensor(x).slice(start, stop, step)` | Take a checked half-open interval with a positive stride. Bounds and stride must fit signed 32-bit launch indices. |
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

## Automatic dense execution

A portable job can be written entirely with `fp.arrays`. Use
`var executor = Executor()` from that package for a host-only client.
An application with MAX can instead supply `fp_gpu.Executor(ctx)`.
A generic function taking `mut executor: E` with `E: Execution` uses
the same plan, request, inputs and return type on either path.
Pass ordinary lists or native spans directly, including a subrange
like `Span(xs)[1:5]`. Slots can mix both forms. Use `X: ArraySource` to accept a borrowed
descriptor from either `fp.arrays.source(xs)` or `fp_gpu.source(xs, mirror)`.
Use `J: ArrayJob` for a function that accepts plain, guarded, forked
or complete jobs. For a parameter `job: J`, the return type
`type_of(executor.run(job, xs))` preserves the concrete scalar, list or pair of
lists. The `evaluate` function in `tests/device/test_expression_host.mojo`
also forwards a variable number of slots.

For example, on an Int16 list `xs`, build
`var job = slot().map(convert[.int16, .int32]()).map(add(Int32(2)))`.
Inspect `executor.explain(job, xs)` and call
`executor.run(job, xs)`. Each run returns an independent list.
Use `subtract[.int32]()` with `zip_with` to combine two inputs and
`subtract(Int32(2))` with `map` for a constant right operand.
`positive_quotient(Int32(60))` emits zero at nonpositive positions.
For a shorter output, append `.filter(predicate)` to keep matching
inputs in order. Add `.map(project)` to transform just
the matches. This is the same job as `.select(predicate, project)`.
Further filters and maps stay inside the guard. In
`slot().filter(p).map(f).filter(q).map(g)`, only inputs passing `p`
reach `f` and `q`. A count needs `f` to test `q` and skips `g`.
Compaction can evaluate `f` again on matches. Keep every stage pure
and repeatable.

Use `job^.fork(left, right)` to request two dense maps. Pass the resulting
job and `xs` to `executor.run` to receive a pair of independent lists.
Each consumer reads the producer directly, just as with
`fork[False]`. Use `fork[True]` to store an expensive producer once.

A synchronous MAX run authorizes staging and a wait when placement
selects the device. The executor retains the context and reuses buffers.
If a stored stage has no native device representation, the managed
executor reports `Exclusion.layout` for the GPU and can run on eligible
host inputs. Forcing the GPU then fails before submission. Explicit
tensor bindings still require device-compatible stages at compile time.
After a submission error keep the executor alive and call
`executor.finish()` successfully before reuse.

### Multiple slots and terminal results

With just a job and its inputs, `run` returns the natural result below.
`explain` and `calibrate` infer the same request and return a placement
report. The explicit and inferred forms share calibration data.

| Job | Natural result | Equivalent request |
|---|---|---|
| Input, slice, map or zip | One list | `Dense()` |
| Filter or selection, including later maps | Matching values in order | `Compact()` |
| Fork | Two independent lists | `Dense()` |
| `.count()` on a dense or filtered plan | Length or number of matches | `Count()` |
| `.combine_all[P]()` on a dense or guarded plan | One value, including the identity for no matches | No separate request |
| `.reduce[P]()` | One combined value | `Reduction[P]()` |
| `.prefix[P](rows)` | Totals and prefixes | `Prefix[P](rows)` |
| `.scan[step](rows)` | Final carries and emissions | `scan[step](rows)` |

Attach the result when defining a complete job, or supply the request
after the job to reuse a plan for different results.
Pass one list, span or source descriptor per slot. For a guarded
two-input job, `executor.run(job, xs, ys)` returns a new
list in input order. The same arguments work with `executor.explain` and `executor.calibrate`.
If you need both the values and their count, keep this list and use
`len(values)`. Calling `run` again with `Count()` starts a separate
request. Use `Count()` alone when you can skip the projection.

Use `source(xs)` from `fp.arrays` for an explicit host descriptor or
`source(ys, mirror)` from `fp_gpu` to supply a current copy on this
stream. For a span, the mirror must cover exactly that range.
Keep both copies identical and stable. A repeated slot shares its upload.
The upload covers the first through last demanded position, including
any gaps. For instance, a zip with a three-element input can consume
just three contiguous positions from a longer input. All original
bounds are still validated. Two distinct slots remain independent even
when supplied the same list.

| Managed request | Result |
|---|---|
| `Dense()` | A list with one entry per position |
| `Count()` | The length or the number of matches, skipping the final projection |
| `Compact()` | A list containing just the matching projections |
| `Reduction[P]()` | One scalar |
| `Prefix[P](rows)` | A pair of lists containing row totals and prefixes |
| `scan[step](rows)` | A pair of lists containing final carries and emissions |

Attach `reduce[P]()` or `prefix[P](rows)` to a dense plan to reuse
the same request for inspection, calibration and execution. Both require
an explicit `ParallelMonoid`. A reduction requires a nonempty input.
A prefix over empty rows gives one identity per row.

Use `slot().filter[positive]().map[divide]().combine_all[Sum]()` to
combine only the matches in input order. Rejected positions contribute
the monoid identity without calling `divide`. A dense plan can also use
`combine_all[Sum]()`. Both forms return the identity on an empty input.
Automatic placement handles empty inputs on the host. Forcing a device
on an empty input raises the usual placement error.
The same explicit `ParallelMonoid` permission as for `reduce` applies.
Floating-point and wide integer inputs can be counted or compacted
without granting any arithmetic permission.

For a prefix, set `reverse=True` to accumulate from the end and
`exclusive=True` to exclude the current item. Both default to false.

For a complete scan use `var job = slot().scan[step](rows)` and
`ex.run(job, seeds, xs)`. The same order works for inspection and
calibration. Each invocation borrows its seed list or span. Calibration
requires an identifiable transition. An opaque step can still be
inspected and run. With an
explicit request, pass seeds between the request and the first slot.
`scan[step](rows)` infers `C`, `X` and `Y` from a static non-raising
`def step(var carry: C, var item: X) -> Tuple[C, Y]`. The result has
the same type as `Scan[C, X, Y, step](rows)`. Use
`scan[step, reverse=True](rows)` for a right-to-left scan.
Use explicit codecs and `enqueue` for structured device words.
Row terminals traverse each host row in order. For a compact result,
`download_bytes` includes the count and the maximum possible prefix.
The executor reads the count before transferring the valid prefix.
If a proof supplies the answer, `known_count` reports it. A dense count
requires only valid shapes.

Here each row contains two positions. The reverse exclusive prefix gives
the sum still to come. The scan emits the carry before each step.

<!-- example: docs/examples/array_rows.mojo -->

### Calibrate automatic placement

Use `Costs(scalar, simd, device, upload, download, submit, wait)` from
`fp.arrays` or `fp_gpu` for any terminal. An inspection reports the first
applicable estimate in this order.

| `info.estimate_source()` | Evidence |
|---|---|
| `.supplied` | Rates set in `executor.costs` |
| `.exact` | A matching measurement on this executor |
| `.interpolated` | Two compatible measurements when interpolation is enabled |
| `.absent` | No applicable estimate |

Costs cannot make an ineligible route available. Check `info.decision`
and the route exclusions before forcing a backend.

Automatic placement defaults to an eligible host path for a host
result. Call `info = executor.calibrate(job, xs)` to measure a
repeatable job on this executor. Calibration runs every eligible backend,
including transfers and waits for a GPU result. It discards the first
time for each route and records the median of five warm batches in
nanoseconds. Use representative data and allow for repeated evaluations.
Only calibration performs this timing. Both `explain` and `run` use
existing measurements.

Clear `executor.force` before comparing routes. An empty input or known
answer returns a report without timing. A failed call leaves earlier
measurements intact. The returned report reflects current settings,
including any explicit `executor.costs`. Unmeasured routes have no
price. Rerun calibration after expanding the temporary storage budget
to include a newly eligible device.

Use the argument list from `run` for a fork, guarded count, compact
result, reduction or prefix. For a scan, row and seed validation still
applies. The pinned compiler leaves the transition function's identity
unprintable. Calibration rejects such a scan before evaluation.
Ordinary scan execution is unaffected.

Call `calibrate` once for each representative input. Here two completed
compactions supply an estimate for the same job at a third length.

<!-- example: docs/examples/array_calibration.mojo -->

You can also supply rates measured on the intended target.
With `info = executor.explain(job, Dense(), xs)`, use
`executor.tuning.record(info, rates, compilation=cost, scratch=per_byte)`.
See the rate units below. Set `executor.tuning.uses` to the expected
number of calls sharing compilation and `executor.tuning.scratch_limit`
to the temporary device byte budget. A new inspection shows
`calibrated`, `preparation_cost`, `movement_cost` and the three totals.
Preparation includes the amortized compilation and scratch charges.
Avoid counting transfers or waits twice with end-to-end measurements.

Use a report for the same job, target, layout, size and residency.
Measurements stay local to the executor. Captured values and data
distributions can still change performance. Unidentifiable callbacks
and metadata-only answers cannot be recorded. Setting `executor.costs`
explicitly overrides the calibration table. Clear it with `None`.

#### Estimate between measured lengths

Set `executor.tuning.interpolate = True` to opt in. Record two or more
comparable lengths with `calibrate` or `tuning.record`. The executor uses the nearest
shorter and longer measurements when there is no exact match. Estimates
require consistent pack eligibility and the same representation, starting
offset, stride and residency for every input use. This includes zipped
inputs and repeated uses of one slot. Multiple rows use exact lookup.
Both neighbours must use the same measurement convention. A manual
rate and a timed call cannot bracket an estimate.
No estimate is extrapolated. Leave this option off for workloads whose
cost changes unpredictably with the data.

Only exact matches set `info.calibrated`. For interpolation,
`info.interpolation_bounds()` gives the two measured lengths. Otherwise
it returns `None`. The decision still honors eligibility and overrides.

`info.proven_count()` returns a known match count, including when
every position matches and compaction must still write the results.
An unknown count returns `None`. Inspecting the job reads no values.

### Reuse output storage

Use `ex.run_into(job, output, xs)` for a dense job. Supply a mutable
list or span of the exact result type with at least one initialized
slot per output position. Any suffix stays untouched. The usual
synchronous placement and completion rules apply. The call returns
no value. Keep the destination disjoint from all inputs. Timings from
`calibrate(job, xs)` describe allocating a result and do not apply to
`run_into`.

For a guarded job, `var n = ex.run_into(job, output, xs)` writes matches
in order. Provide space for every candidate before filtering. Only the
first `n` positions change. A mutable subspan works the same way.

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

Use `var x = executor.upload(xs)` once, then
`var y = executor.submit(job, x)`. To upload just a range, pass
`Span(xs)[1:5]`. A dense job returns a device buffer. Pass it directly
to another job on this stream. Inputs can mix device buffers, rank-one
MAX tiles and explicit bindings. Keep their owners alive through completion.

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

### Caller-owned transfer buffers

For a portable one-input plan and a synchronous host result, import
`execute`, `Backend` and `Costs` from `fp_gpu`. Use
`execute(ctx, job, Dense(), source, output, staged, destination, allow_transfer=True, allow_wait=True, costs=Optional(rates))`.
The first two buffers are MAX host buffers. The last two are matching
device buffers. Keep all four disjoint and live. The source must be ready
for host reads. Use exactly one output slot per result. The job must
specialize for both bindings.

Use `explain` with the same arguments to inspect a request before any
submission. Its `Report` gives the first exclusion for each route, the
decision, logical length, estimated scalar, SIMD and device costs, and
the byte counts for the device candidate. Missing rates give absent
estimates. A denied override reports `.unavailable`. Execution raises
before touching the output in that case.

The returned decision has `backend` and `reason` fields. A capability
constraint, an explicit override, a cost comparison or residence can
decide placement. Use `force=Optional(Backend.simd)` to require a path.
An unavailable forced path raises before submission. Both permissions
default to false. With equal or absent costs the host result stays local.
Set `resident=True` only for an identical, already staged copy.

Supply measured rates in one time unit as
`Costs(scalar, simd, device, upload, download, submit, wait)`.
The first three are per result, the next two per byte and the last two
fixed per call. Include fixed copy costs in the fixed terms. Values must
be finite and nonnegative. The CPU needs no staging. Device output always
moves back. On a submission or wait error, keep the owners live until
quiescence is independently established. The executor propagates the
failure. Use `enqueue` for a queued result that stays on the accelerator.

## Host SIMD traversal

A zip can read complete packs when both scalar sources support contiguous
reads. Maps preserve this option for scalar results. The shorter input
limits the zip. A strided source, a structured result or an incomplete
pack uses scalar reads where needed. Reduction combines lanes in order.
Guarded compaction still evaluates a partial projection only on matches.

<!-- api: arrays -->
