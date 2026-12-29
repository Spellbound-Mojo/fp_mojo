# Portable indexed execution

This eight-pass plan starts at `4a6eab0` on main. It follows the
[GPU programming model](gpu-programming-model.md) and the earlier
[backend measurements](gpu-compatibility.md). Each pass ends with targeted
verification and a local commit. Results and supported domains follow below.

## Common contract

An indexed expression describes independent, stable positions. A computation
can skip or repeat reads and can fuse with a consumer. Its operations must be
pure and non-raising on the domain where they run. A partial projection stays
behind its predicate. Ordered iterators, typed failures, effects and recursive
host ownership keep their existing contracts.

The shared representation lives with the indexed views. A binding supplies
native operands and validates extents. A plan determines the reads and storage
that a consumer needs. Each executor chooses its schedule. Callers keep
disjoint storage alive through completion. The optional MAX package is the
only public entry point for device execution. Ordinary host imports remain
independent of MAX. New surface area requires public contract review.

## Passes and acceptance criteria

1. **Indexed expressions.** Bind the same lazy slice, map and zip nodes to
   native tensors. Fuse a composed expression into both materialization and
   stable compaction. Preserve shorter-input zip, borrows and validation before
   writes. Compare with host indexed reads, including empty and strided inputs.
2. **Planning.** Centralize domain and reuse decisions separately from kernel
   launch. Single-use work can fuse. Repeated expensive work can materialize
   explicitly into caller-owned storage. Eliminate redundant positional work
   where lawful. Exercise two consumers, empty domains and capacity failures.
3. **Structured transformations.** Reuse product and leaf representations for
   a recursive structure-preserving transformation. Change leaf types without
   editing traversal, handle nested mixed fields and exercise two independent
   transformations. Keep inactive alternatives and transport validation intact.
4. **Batching.** Map one computation across an explicit axis with checked
   shape and stride. Reuse the expression and binding machinery. Test unequal
   dimensions, multiple input axes, broadcast, empty batches and invalid axes.
5. **Algebra and control.** Make an explicit associative policy, reduction,
   inclusive and exclusive prefixes and ordered carry/output scan usable
   through optional imports. Share workspace planning, enforce native output
   capacities and retain ordering and error constraints. Compare every output
   with CPU references, including reverse traversal and empty sequences.
6. **MAX Graph.** Lower shared operations through reusable Graph adapters.
   Derive output types from checked operands and dimensions. Graph owns stream
   and placement. Check composition, invalid inputs and native equivalence
   using the full locked environment. Keep unsupported shapes explicit.
7. **Resource lifetime.** Move the tested submission scope to a reusable owner.
   Retain validation, cancellation, partial submission and completion failures.
   Exercise deterministic host failure combinations and real multi-launch
   work. An inconclusive wait never grants permission to recycle storage.
8. **Indexed recursion.** Separate topology validation and evaluation from
   expression-specific node operations. Reuse a validated topology for another
   workload with a distinct algebra. Compare both with host memoized folds and
   measure storage, transfer and completed execution costs. Keep recursive
   ownership, context-sensitive memoization and pruning on the host.

Use source and precompiled package imports at O0 and O3 where applicable.
Run all Mojo checks on High-RAM Colab CPU or T4 instances with at least
40 GiB of RAM. Keep diagnostics, assertions and qualification limits intact.
Record measurement limitations and any failed or skipped checks. The release
matrix remains a separate freeze.

## Implementation record

### 1. Indexed expressions

The tensor binding builds the same `_Reindexed`, `_Pointwise` and `_ZipView`
nodes used for independent host reads. It stores launch descriptors until
submission, preserving native tensor origins. Immediate and deferred map
bindings share device construction. A slice participating in a shorter zip
can bind a prefix. Explicit batch axes still require an exact extent.

The new T4 client compares materialization and guarded compaction of a strided,
type-changing zip against `fp.arrays`. Its four source/package O0/O3 cases,
16 batch, loop, array and nested-record regressions, eight host cases, the
layer checks and strict site build passed. Local evidence for these passes
lives under `.cache/targets-4a6eab0/`.

### 2. Evaluation policy

`_Evaluation` derives a static storage decision and a capacity requirement from
the declared use count, cost classification and logical length. The user knows
whether recomputing a stage is costly. The plan introduces no timing threshold.
The tensor consumer can keep a computation fused or enqueue one materialization
and rebind only its initialized prefix. A host SIMD client uses the same plan
to size a shared result for two traversals. Windows now validate bounds and
compute their stride without constructing a redundant identity view.

The initial conditional result type did not expose expression methods to
generic callers. The corrected implementation selects the binding inside
the expression. All 20 host checks passed, including origin rejection and
the two-consumer control.

All 12 T4 cases passed for the prepared and direct paths, composed views and
strict batch axes. The tests check storage suffixes and early rejection of a
short intermediate.

### 3. Structured transformation

The product node pairs independent expressions in logical order. Existing
`fp.functions.split` recursively maps the native product, so a leaf may
change its own type without knowing how siblings are stored. A product
codec selects the final layout. Materialization now uses the same row writer
as reduction and scan. A scalar is the one-word case. Capacity is checked
in whole rows, with any physical stride accounted for before the launch.

The nested client maps `((Int8, Int16), Int32)` to
`((Int16, Int32), Int32)` with independent additive and multiplicative
operations. Both write three words per position. Tests include a destination
one word short, a preserved suffix and existing inactive-payload cases.

The structured executor passed 24 T4 checks at O0/O3 across both import
routes. Four CPU split checks passed. After public API approval the three
expression clients switched to `fp_gpu` imports. All 12 public source and
rejection checks passed. See [lazy tensor expressions](../reference/arrays.md#lazy-tensor-expressions)
for the submission and lifetime contracts.

### 4. Explicit batching

`Batch.axis` and `Batch.vmap` lift item, sequence, position or constant inputs
into one checked rectangular domain. The operation stays independent of
axis choice. A source may itself be a strided expression. Existing repetition
views compute source coordinates. Existing zip and map nodes consume them.
The batch test composes a two-axis projection with a counted loop, covers
zero width and lengths around 32 and rejects wrong lengths and invalid shapes.

The initial Mojo encoding inferred the original binary operand from its
element type after broadcasting. The shared zip constructor now takes both
binding types explicitly. All 24 public expression and rejection checks from
the preceding pass completed successfully, including package imports.

Both optimization levels passed for the three source clients on the T4.

### 5. Public reductions, prefixes and ordered scan

The optional package exposes the existing algebra witness as
`ParallelMonoid`. A policy grants regrouping rights. An independent codec
describes the row layout. Scratch queries share checked schedules with
the executors. `enqueue_reduce`, `enqueue_prefix` and `enqueue_scan`
accept the lazy tensor expressions directly. A prefix requires an associative
policy. An ordered scan requires only a pure non-raising step and separate
carry and emission encodings. See the [storage requirements](../reference/arrays.md#parallel-algebra-and-ordered-scans).

The public client checks totals, per-position output and final pair carries,
including zero width, reverse exclusive prefixes and mismatched domains.
All 12 checks for the preceding batching pass passed. The initial alias
rejection harness omitted the experiment include directory. The corrected
run uses the same fixture, diagnostic and compiler settings.

Sixteen first-run cases passed. The corrected alias checks and two additional
codec rejection clients passed all 12 cases, covering source and package at
O0 and O3 on the T4.


### 6. MAX Graph adapters

The registered native operations now call the public tensor and scan APIs.
The Python lowering derives output shape, dtype and placement from checked
operands. Guarded projections accept dynamic lengths. Ordered scans require
static rectangular dimensions and matching seed columns. Private output
overrides exist only to exercise the native rejection boundary.

The original composed Graph fed projection into reverse scan and verified every
output for three input sets. The full pinned MAX environment passed this
client, eight guarded configurations, 12 scan configurations, three built-in
scan controls and four native rejection checks. All 12 native source/package
O0/O3 checks passed on the T4. These are functional checks and cost probes,
without a release performance claim.


The [standard Graph lowering](unified-computation.md#4-lower-supported-work-to-max)
now exposes that particular projection as native MAX operations. The
registered callback remains available for comparison.

### 7. Submission ownership

The host implementation now lives in `fp.effects._submission` and is
re-exported by `fp_gpu`. It delegates acquisition, cancellation and masked
release to the existing Resource and IO implementations. Host-only tests
import its private owner without MAX. The native client imports the public
scope and retains the shared lower prefix executor because its immutable
job borrow differs from the public prefix's mutable buffer signature.
No ownership guarantee is weakened to adapt that boundary.

All four host failure and cancellation checks and all eight T4 submission
and public-algebra checks passed across source/package O0/O3. Strict docs
and the 24 module-layer checks passed. The same typed failures and original
assertions remain in place. A failed wait requires the caller to retain
storage until completion is established.


### 8. Indexed recursion

`indexed_dag.mojo` owns validation, the host graph adapter and flat device
evaluation. Node algebra and scalar input generation are parameters supplied
by the client. Both root results stay available to the consumer. The same
validated immutable table and uploaded buffers serve bounded arithmetic and
a longest-path algebra with leaf weights. Memoization is independent for each
input and algebra. Transport remains separate from native recursive ownership.

The first prototype passed overlapping borrows of an output view and its
buffer owner. Moving view creation inside the owner's mutable borrow corrected
the native origin error. All four corrected source/package O0/O3 T4 cases
passed. They cover Int16 and Int32, 31 and 127 nodes, chains, trees, diamonds,
duplicate edges, six invalid-table cases and every root value against both
memoized and flat CPU evaluation.

The O3 source cost probe recorded the following observations on the T4.
Each row reuses its topology across both algebras. Completed device times
include submission and synchronization. They exclude compilation, upload
and result download. CPU controls include their correctness checks.

| Int32 diamond | Arithmetic flat CPU | Arithmetic warmed GPU | Longest-path flat CPU | Longest-path warmed GPU |
|---|---:|---:|---:|---:|
| 31 nodes, 1 input | 0.275 us | 14.0–14.6 us | 0.135 us | 13.2–13.6 us |
| 31 nodes, 4096 inputs | 775 us | 15.8–16.9 us | 362 us | 15.3–15.9 us |
| 127 nodes, 4096 inputs | 3209 us | 37.9–39.6 us | 1480 us | 34.8–36.4 us |

Allocation and topology upload took 15.5–17.5 us for these warmed cases.
Topology storage is eight bytes per node. Logical memo storage is 124 or
508 bytes per Int32 evaluation before register allocation or spilling.
Input generation is synthetic and incurs no input-vector transfer.
Five warmed samples in a shared Colab session do not establish a crossover
threshold. The experimental scope remains fixed immutable binary DAGs
with two final roots and pure non-raising algebras.

### Completion

All eight passes are committed separately. The strict site build and module
layer checks pass. All 108 tooling tests passed remotely after fixing the
harness PATH to include pixi. The full MAX composition was rebuilt and passed
after the public submission exports were added. Evidence is retained locally
under `.cache/targets-4a6eab0/`, including the Graph logs and qualification
archives. The full release matrix and production performance qualification
remain separate work.
