# fp.arrays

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

<!-- api: arrays -->
