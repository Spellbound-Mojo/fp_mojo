# Delegating GPU execution to MAX

This plan follows the [first integration pass](max-integration.md) on
`main` at `75b1f18`. The reference implementation is
[MAX 26.8.0](https://github.com/modular/modular/tree/10bc34d0f7556a865a901890a862fc7d1e4fe06b)
with stable Mojo 1.3.0. Each pass has its own local commit.

## Contract

FP owns logical shape, simplifications, evaluation order, callback effects,
algebraic permissions, ownership and validation. MAX owns physical layouts,
device memory, streams, traversal, launch geometry and standard collectives.
Use native MAX operations wherever the invocation and semantics match.
Keep the existing [public contracts](../reference/arrays.md) and all negative
tests. Preserve caller storage limits, untouched suffixes, alias rejection,
no speculative projection and exact operand order where required. Admission
depends on the operation and its representation. A particular dtype alone
does not grant permission to reorder work or copy a capture.

## Passes

1. Audit each physical launch, identify its logical contract and pin package boundaries.
2. Separate safe value captures from operands that require MAX launch encoding.
3. Delegate independent writes and contiguous device copies.
4. Lower physical slices and eligible batch axes to native views. Preserve lazy logical indexing.
5. Centralize arithmetic and order permissions independently of the execution algorithm.
6. Delegate eligible whole reductions. Check order, scratch, numeric bounds and stream behavior.
7. Delegate dense additive prefixes and independent prefix distribution. Keep totals and shifts exact.
8. Delegate traversal across batches. The FP recurrence retains sequential carry semantics.
9. Investigate native stable selection with partial projections and a device-resident count.
10. Remove redundant scheduling, workspace and binding machinery after migrating consumers.
11. Qualify source and package imports, host behavior, MAX Graph, emitted code,
    memory use and device timings. Report limitations alongside results.

Use High-RAM Colab CPU and T4 environments with at least 40 GiB for Mojo
builds and runs. A proposed delegation must pass the corresponding host
oracle and boundary cases. Retain a narrower fallback when a native path
cannot meet the same contract. No changes to the public API or the compiler
are part of these passes.

## Pass results

### 1. Launch inventory

| Baseline kernel | FP semantics | MAX candidate | Eligibility |
|---|---|---|---|
| `_store` | Independent logical reads and encoded writes | Device copy or elementwise traversal | Exact physical range for copies, safe capture for traversal |
| `_reduce_groups` | Regroup adjacent segments | Native row reduction | Permutation permitted, compatible representation and workspace |
| `_local_prefixes` | Inclusive summaries in traversal order | Tensor cumulative sum | Dense input, compatible arithmetic and totals |
| `_distribute` | Propagate parent summaries and write final results | Elementwise traversal | Intermediate steps only use scratch. Final scatter needs a guarded source |
| `_scan_batches` | One ordered recurrence per independent batch | Elementwise traversal over batches | Both source and seeds can cross the closure boundary |

Preserve the existing logical owners. `_SelectionPlan` supplies membership
and required space, `_Evaluation` decides reuse, and `_ParallelMonoid` grants
adjacent regrouping. Device-specific decisions belong below the public
adapters. The layer tests enumerate physical launch owners so adding a new
one requires an explicit review.

### 2. Operand representation

Bindings default to encoded launches. A native default-engine tensor, its
axes and a product of safe bindings can travel by value. A map also requires
a native scalar capture. Equality of host and device types alone cannot prove
that a user-defined encoder is a no-op. The scoped borrow remains in use
for such operands and for owners with observable copies or destruction.
The expression, public array and bound-source checks passed at O0 on T4,
including copy counters and a noncopyable device representation.

### 3. Independent materialization

Contiguous native tensors use MAX device copies with both operands bounded
to the active prefix. Safe value operands use MAX elementwise traversal.
A named native type parameter preserves composite closure captures in Mojo
1.3. The existing encoded launch remains available for custom encoders and
noncopyable device representations. Both traversal routes share the same
position writer and validation.

The T4 evaluation, expression, public array and bound-source checks passed
at O0 and O3, eight checks in total. They cover strided sources, staged
storage, untouched suffixes, composite captures and observable ownership.
The bound-source test also checks capture eligibility at compile time.
The module layer tests and strict documentation checks passed. Source and
package qualification remains part of pass 11.

### 4. Physical views

Tensor-backed slices lower through MAX `slice_dim_as_view` after the existing
logical validation. The binding retains the native tensor origin and offset
engine. Computed expressions use the shared logical reindexing implementation.
A zero-stride MAX layout now maps broadcast coordinates, including truncated
zips. No temporary device storage or additional launch is introduced.

Evaluation, expression, batch, vmap and record-field checks passed at O0 and
O3 on T4, ten checks in total. Existing rejection and sentinel assertions
remain intact. One redundant move annotation was removed because the axis
descriptor became a native register value in pass 3. Module boundaries admit
`nn.slice` only in its binding adapter. All 26 layer tests and strict
documentation checks passed.

### 5. Algebraic admission

Representation and arithmetic permissions now have no GPU execution
dependencies. MAX warp operations live in the collective adapter. Both
adjacent addition and addition with a proof for every subset have named
admission checks, which whole-reduction adapters can reuse.

The ordered reduction, public algebra, prefix and value-codec tests passed
on T4 at O0. Additional compile-time assertions verify that an adjacent-only
integer algebra, a product and a floating-point algebra do not acquire
permission to permute operands. All 27 layer tests and strict documentation
checks passed.

### 6. Native reduction rows

The first implementation used MAX `reduce_launch` for the rows of the validated reduction
plan when the algebra permits permutations and operands support native
captures. The representation remains generic across element and word types.
Separate native sub-buffer descriptors retain the disjoint source and
destination regions. MAX owns physical launch geometry and row reduction.

A single whole-row submission was rejected because it bypassed observable
scratch writes, and larger native single rows allocate additional buffers.
Reducing the planned rows preserves every intermediate region and remains
below that native allocation threshold for every supported input size.
Adjacent-only, multiword and encoded-operand cases retain their existing
collective path. No assertions or storage limits were relaxed.

Selection workspace, projected types and bound-source checks passed at O0
and O3 on T4. Coverage now includes 127, 128 and 129 positions. All 27 layer
tests and strict documentation checks passed. Performance and emitted-code
qualification follow in pass 11, which replaces this launch with MAX `rowwise`.

### 7. Prefix distribution

MAX elementwise now traverses independent intermediate prefix rows and
eligible final outputs. Prefix combination remains shared across native
and encoded invocations. Row storage and output adapters retain each native
origin. Guarded compaction still evaluates its projection only after the
predicate accepts a position.

The general dense cumulative-sum candidate remains deferred. MAX's
dispatcher can allocate internal chunk storage and does not populate this
API's intermediate scratch rows. The existing summary path already uses
the native warp prefix primitive when arithmetic permissions allow it.
Copying MAX's private scheduling decisions would introduce another owner
for those policies.

Four O0 T4 checks passed for prefixes, public algebra, projected selection
and bound sources. Prefix, selection and bound-source checks also passed at
O3. Reverse and exclusive prefixes, products, noncommutative operations and
untouched suffixes retain their assertions. Layer and strict documentation
checks passed.

### 8. Independent scan batches

MAX elementwise owns traversal across batches when source and seed operands
can be captured by value. Native and encoded invocations share one row
recurrence. Carry evaluation stays sequential, including reverse traversal,
empty rows and multiword carry values. Output origins and the existing
overlap check are preserved.

Public algebra and the native batched-scan host-oracle comparison passed
at O0 and O3 on T4, four checks in total. Layer and strict documentation
checks passed.

### 9. Stable selection compatibility

The device-length consumer now opts into native value capture when both its
storage and count bindings do. The producer and consumer remain queued on
one stream. The guarded division and device-count consumer check passed at
O0 and O3 on T4, with no host read between submissions.

[MAX arg_nonzero](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/kernels/src/nn/arg_nonzero.mojo)
accepts a materialized tensor and writes coordinates into a shaped output.
Its GPU implementation allocates its own count buffer. The public operation
does not accept the existing scratch and device-count destinations or a
guarded value projection. Its shape helper counts on the host.
[MAX Graph nonzero](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/python/max/graph/ops/nonzero.py)
provides a symbolic output dimension within a Graph.

These remain the native owners for coordinate extraction. FP's current
capacity-sized value output, device-resident length and partial projection
require the existing logical selection and rank protocol. Its eligible
scatter traversal now delegates to MAX through pass 7. No additional
compaction implementation or public API was added.

### 10. Shared bindings and storage

Reduction levels now bind intermediate tensor rows through the existing
tensor binding. The same native row-reduction invocation handles original
expressions and stored summaries. This removes the per-element source-kind
branch and the unused input descriptor for a leaf.

The row-storage alias has one owner. Public adapters and experiments import
it from storage, and the indexed DAG no longer imports sequential scan code
just to name a tensor. Final prefix distribution no longer carries the
intermediate-row write branch or its unused offset argument.

Public algebra, projected selection and the indexed DAG passed on T4 at O3.
All three packages and five representative clients also cross-compiled for
T4 on a High-RAM CPU instance. All 27 layer tests and strict documentation
checks passed. Session losses interrupted earlier GPU runs. Their incomplete
results are excluded from qualification.

### 11. Qualification and reduction correction

The first 140 checks passed at `9e31b46`. The timing comparison exposed
a problem with the native row reduction chosen in pass 6. At 1,048,576
positions the fused recurrence total took 351.5 µs against 210.8 µs at
`75b1f18` in a balanced comparison. The reduction has many short rows.
`reduce_launch` used a block for each one.

[MAX rowwise](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/kernels/src/algorithm/rowwise.mojo)
can process several short rows per block. It owns traversal, cooperation
and the choice of a single writer. FP supplies the existing validated
level, binds its input and guards the last partial row. The adapter uses
the level's group count directly. No dispatch depends on a workload name,
a timing threshold or a particular element type.

The pinned Mojo package does not expose the graph compiler's
`builtin_kernels.monoids.ReduceSum` import. The small
[`ReduceOp` adapter](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/kernels/src/algorithm/reduce_op.mojo)
uses the admitted FP sum for its identity and local combination. MAX
provides both the native scalar collective and the generic collective
for other word sizes. Only exact, permutation-safe scalar addition with
safe captures qualifies. The ordered path retains all other cases.

The new Int16 and UInt32 checks cover every intermediate row of a
1,025-element reduction, both partial levels and the untouched suffixes
of the answer and scratch buffers.
