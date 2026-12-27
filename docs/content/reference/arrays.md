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

<!-- api: arrays -->
