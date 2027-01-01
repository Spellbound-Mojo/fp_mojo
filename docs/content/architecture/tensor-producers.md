# Composing array jobs on tensors

A job such as `indexed().filter(Above(Int32(0))).map[ratio]().sum()`
works unchanged on a list, a span and a NuMax vector. If
`ratio(x)` computes `120 // Int64(x)`, the input `[0, 3, 5, 10]` gives
an `Int64` total of 76. The guard keeps zero out of the division.
The reduction reads contributions directly, without packing the matches.

## Design contract

- Build one logical job. Binding validates the requested positions without
  evaluating callbacks. Use the existing indexed views for independent
  reads, including the shorter length of a typed vector zip. Require
  equal shapes for higher-rank jobs and generic NuMax numerical zips.
- Keep each tensor owner borrowed through completion. Check rank, actual
  stride, residency and shared device context before submitting work.
  Use the input context for allocations. A rejected job performs no
  implicit transfer, host fallback or retry.
- Only pure, repeatable, non-raising operations qualify for independent
  reads. Preserve scalar types, capture values and short-circuit guards.
  A count needs no final projection. Plain length queries need no reads.
- Reduce in the projected type. Exact sums require every subset sum to
  fit. Ordered monoids may regroup adjacent segments while retaining
  operand order. An empty combine returns the identity, an empty reduce
  raises. Floating-point reassociation remains a separate numerical contract.
- Preserve row order, reverse positions, exclusive prefixes and empty-row
  seeds. Apply the producer only to original positions. Never map a
  partially reduced value again.
- Keep the [existing completion and Metal rules](../reference/numax.md).
  Typed tensor calls complete. Generic unary numerical maps stay queued.
  NuMax and MAX own storage, submission and applicable numerical operations.
  Keep the [core Python-free](principles.md#python-free-execution) and
  independent of the tensor package.

## Implementation and acceptance plan

| Pass | Change | Evidence required |
|---|---|---|
| 291 | Check how a NuMax tile can bind to the existing expression and indexed view machinery. | Retain each borrow. Compare positions and bounds with a span. Check that no callback runs at binding. |
| 292 | Share preparation of native callable arguments across tensor consumers. | Exercise stateless functions, scalar captures and composed guards. Reject unsupported used captures. |
| 293 | Evaluate typed maps, including changes of element type, into a fresh vector. | Compare empty, singleton and uneven lengths with the host job. Verify the result context and type. |
| 294 | Feed the same reads into ordered reduction. | Check a non-idempotent map over multiple levels, exact widening sums, ordered noncommutative operations and empty behavior. |
| 295 | Reuse the existing guarded contribution to implement conditional aggregation. | Guard division by zero. Test no matches, mixed matches and custom identities without compaction. |
| 296 | Carry slices and positional zips through the consumers. | Check nested strides, bounds, unequal lengths, placement rejection and counts with unused work. |
| 297 | Read mapped values in prefixes and seeded scans. | Compare rows, reverse order, exclusivity, distinct scalar types and empty rows with the existing host operations. |
| 298 | Offer allocating numerical zip and scalar-bound calls. Investigate delayed specialization and a reusable mapped floating sum. | Reuse the NuMax write and sum paths. Keep existing calls and completion guarantees. |
| 299 | Investigate device-resident scalar destinations and eliminating the intermediate count mask. | Check dtype, aliasing, readback, synchronization and exact count limits before recommending an interface. |
| 300 | Investigate parallel composition of fold consumers. | Separate lawful adjacent regrouping from a sequential fold. Account for product storage, early exit and typed errors. |
| 301 | Verify the public workflow and document supported combinations. | Test source and packaged clients at O0 and O3, Linux hosts, Metal and CUDA. Record unavailable machines separately. |

Use [the development checks](../contributing/development.md) for precompilation,
diagnostics and native execution. Test CPU and device results against the
same scalar reference. Check launch and allocation costs before claiming a
performance gain. The investigations in passes 299 and 300 do not authorize
new storage formats, relaxed arithmetic or an additional scheduler.

## Findings on storage and parallel consumers

### Where a result can stay on the device

NuMax 0.5.0 `rowwise.reduce_all` accepts a destination tile. A floating
sum and a count of integer flags both write one scalar there. The
completed scalar calls read position zero. Ordered reductions likewise
produce a tensor of row totals before the scalar call reads its only
element. Existing `prefix` and `scan` jobs already return resident results.

Pass 327 added `run_into` for one-element destinations. It checks the
extent, dtype, writable layout, context and overlap with every input
before writing. The lifetime of ordered scratch extends through completion.
Keeping a scalar resident saves the readback. The write still completes
before returning. Existing `run` calls keep their scalar results.

On a GPU, NuMax's `count_nonzero` turns each input into an Int32 flag
before invoking `reduce_all`. FP already produces exactly those flags.
Reducing them directly removes one launch and a second allocation of
four bytes per input. The remaining flag array lets predicates operate on
a different dtype from the count. NuMax requires the input, contribution
and accumulator types of this collective to agree. Accumulating in the
original input type could round a large count or overflow a narrow integer.
The ordered FP reduction has a lower length limit than selection and
cannot replace the collective over the whole supported range.

### Which folds can be parallel

An ordered [fold](../reference/iteration.md) may mutate its consumer,
finish with a different type, stop early or raise at a particular input.
None of those properties provides a way to combine two partial states.

- For a sum paired with a count, folding 1 through 4 gives `(10, 4)`.
  Combining the two halves `(3, 2)` and `(7, 2)` with the existing
  `ProductMonoid` gives the same answer. Each component still needs
  independent permission for regrouping, including its arithmetic bounds.
- In `sum().take(1) & count()`, restarting each half would count the
  first element of both halves in the sum. The sequential answer is
  `(1, 4)`. Each child owns its own stopping rule.
- A step that appends a decimal digit computes 1234. Applying that same
  step to partial results 12 and 34 yields 154. A lawful merge would
  need more information than either accumulator contains.

The existing `ParallelMonoid` witness and an independent projection are
enough for a single scalar result. Product consumers can use native
pairs locally within a kernel. Their partial states need multiple fields
across groups, outside the scalar tensor storage contract. Keep arbitrary
`Fold` ordered and preserve its exact effects. No second parallel fold
hierarchy or tuple buffer format is introduced.

## Verification

The [NuMax examples](../tutorial/numax.md) and the shared checks in
`experiments/numax/producers.mojo` compare typed jobs with scalar
answers and host jobs. The device driver also checks that mixed
placements fail before writing. With Mojo 1.3.0 and NuMax 0.5.0, the
source and precompiled clients passed at `-O0` and `-O3` on Linux CPU,
NVIDIA T4 and Apple A18 Pro. The low-optimization Metal checks include
the [expected refusals](../reference/numax.md) for affected operations.

### Cost of collecting matches before a sum

For the guarded division above, repeat the `Int32` values `[0, 1, 2, 3]`
16,384 times in a resident vector. Both calls must give 3,604,480.

- **Direct** runs the guarded sum on all 65,536 positions. Rejected
  positions contribute zero to the ordered reduction.
- **Collect first** runs the guarded projection, then calls
  `indexed().sum().run(matches)` on the 49,152 accepted values.
  This also builds a mask, packs positions and writes an `Int64` vector.

| GPU at `-O3` | Direct | Collect first |
|---|---:|---:|
| NVIDIA T4 | 55 µs | 219 µs |
| Apple A18 Pro | 497 µs | 2,575 µs |

These are median host elapsed times per call for this input, including
allocations, completion and the scalar read. The initial upload was
outside the timed region. After one warm-up batch per path, eight batches
of eight calls alternated which path ran first. The median uses each
batch's mean time per call. The comparison applies when only the total
is needed. A caller that also needs the matches can reuse them.

## Composition and device compatibility

**A composed operation is device-compatible when its executed components are device-compatible and its representation preserves their native guarantees.**

Apply the rule at the point of use. A count can skip the last projection.
A later filter on its result needs that projection. A pair passed between
two functions in one thread has different storage requirements from a pair
stored in a tensor. Keep the original order, ownership, origins, scalar
types and error behavior in all three cases.

FP describes the job and decides what the answer means. NuMax owns tensors
and compatible numerical collectives. MAX owns device submission. Keep
the same CPU and GPU expressions, with Python-free execution and no
implicit copy, retry or host fallback.

### Implementation plan for passes 302–314

| Pass | Work | Acceptance check |
|---|---|---|
| 302 | Separate logical result selection from the host scan seed borrow. Trace every consumer of the natural job result. | Precompile the independent core. Keep the original seed origin and terminal result types. |
| 303 | Resolve tensor and host requests from the same job. Keep storage allocation and execution with each target. | Compare dense, length, filtered, empty and ordered results. Type-check skipped projections without encoding them. |
| 304 | Exercise local composite values between typed maps. | Test optional, result, pair and differentiable values with scalar inputs and outputs. No intermediate tensor or custom encoding. |
| 305 | Propagate the field encoder through callable adapters when the stored fields qualify. Audit partial application and composition. | Verify operand order, captures, nested adapters, unchanged receiver modes and rejection of used host state. |
| 306 | Share validation and the NuMax contribution interface for mapped floating totals. | Keep the existing arithmetic, empty identity, completion and Metal checks. |
| 307 | Extend floating totals to a zip and a bound right scalar, including following maps. | Compare with explicit scalar answers on both sides of the two-pass boundary. Exercise an uneven tail, distinct inputs and a nontrivial scalar. Avoid a mapped vector. |
| 308 | Investigate the other NuMax reduction monoids. | Check identities, ordering, exceptional floating values and the public arithmetic contract before choosing an interface. |
| 309 | Let a typed dense job fill a reusable tensor destination. | Share the allocating traversal. Check dtype, capacity, placement and disjointness before writing. Preserve any suffix. |
| 310 | Test dynamic shapes and borrowed strided views. | Compare logical indexing with tile access. Distinguish contiguous storage requirements of collectives from independent reads. |
| 311 | Investigate shape-preserving multidimensional maps. | Test static and dynamic matrices, zero extents and layout. Preserve the meaning of positional slices and zips. |
| 312 | Run an ordinary fold independently for each row. | Construct fresh state per row. Check empty rows, early stopping before the next read, local pairs and scalar results. Preserve sequential effects within a row. |
| 313 | Investigate resident scalar destinations and separate scalar outputs. | Account for readback, overlap with every operand, scratch lifetime and completion. Retain the scalar storage contract. |
| 314 | Qualify the shared API, update examples, review duplication and measure completed calls. | Test Linux, one available Apple silicon GPU and a High-RAM T4. Exercise source and precompiled clients at both optimization levels, including expected refusals. |

Investigations may establish a narrower useful boundary. Record the
evidence before committing to new public operations. Keep arbitrary folds
sequential within a row and require an explicit algebraic law for parallel
regrouping.

### Numerical contributions and other monoids

A generic zip can use the coordinate NuMax passes to the contribution
function. The left operand arrives as a SIMD tile. The function loads
the right tile at that coordinate and applies the composed numerical
operation. NuMax supplies global positions even in the tail of a two-pass
sum. A bound scalar travels as one value and expands to the width of the
current tile. Neither call needs a vector of transformed values.

NuMax 0.5.0 also accepts product, minimum and maximum. A Linux CPU probe
at `-O3` returned 24 for the product of 1 through 4 and NaN for infinity
times zero. Product would require a documented reassociation policy,
including intermediate overflow, underflow and the empty identity of one.

The same probe reduced two `Float32` NaNs to the largest finite value for
minimum and its negative for maximum. With one NaN and 4, both operations
returned 4 in either order. Both retained the first sign when comparing
positive and negative zero. These outcomes need an explicit policy for
missing values, ties and empty input before exposing a general extrema
operation. Keep the existing ordered consumers and numerical sum separate.

### Logical positions and physical layout

A tile knows its physical stride. The typed reader asks for a logical
position exactly once. A six-element owner containing `[3, 99, 7, 99, 5, 99]`
with a stride-two view gives `[3, 7, 5]`. Taking every second position in
that view and summing gives 8. The output overlap check includes the last
physical element even if the job drops some positions. Numerical
collectives retain their stronger contiguous input requirement.

Generic numerical zip and broadcast jobs use NuMax's numerical map for
static owners. For a runtime vector length they can bind the inferred
scalar type and use the typed traversal. Check equal lengths before this
conversion. Otherwise the positional zip would truncate the longer input.

A matrix probe used scoped flat views of contiguous input and output tiles
inside one call. Mapping `2 * Int64(x) + 1` over six successive integers
preserved the row-major positions of static and dynamic 2 by 3 owners.
An empty 3 by 0 output kept both extents. The checks passed on Linux and
the A18 Pro, including Metal at both optimization levels. A general plan
can change the length or combine differently shaped inputs. Equal total
length alone cannot determine a unique result shape. Pass 328 added the
[coordinate preservation rule](#preserving-coordinates-and-destinations)
for the subset of typed jobs that leave every position intact.

### Reusing a scalar and writing two outputs

Pass 313 tested the [storage boundary](#where-a-result-can-stay-on-the-device)
with two private probes. Both ran on Linux and the A18 Pro at `-O3`.

- A NuMax sum of squares over `[1, 2, 3, 4]` wrote 30 into a caller-owned
  one-element `Float32` tensor. An ordinary typed map on the same context
  added one. The only host read returned `[31]`. NuMax owns the temporary
  partials in its two-pass sum. The destination and all inputs must outlive
  their use. The map completed before the host read.
- A single traversal read each position once and wrote `[1, 4, 9, 16]`
  and `[1, 2, 3, 4]` to separate `Float32` and `Int32` vectors. Both
  allocations stayed live through completion. The existing destination
  check can compare each output against every input and the other output
  before either write.

The later scalar destination follows the same identity and completion
rules as the allocating job. The separate fork question remains open. The host
`fork[expensive=True]` promises storage for the shared producer. Two stores
from a single local value prove that separate scalar outputs are possible,
but they do not exercise that storage policy. Neither probe requires a
tensor of records or a new device encoding.

### What changes when an operation is composed

The job now selects its result once. A host call supplies host actions
and a tensor call supplies tensor actions. Only a seeded scan needs a
borrow of the seed vector. Only a fork needs a target with two outputs.
A count checks the predicate and projection types, then discards its
unused final projection before device preparation. Earlier projections
needed by later predicates remain in the job.

`Flipped` and `MappedPair` use the same conditional field encoder as
`Tupled`. The shared pair call borrows its stored callback directly.
On the A18 Pro at `-O0`, passing that borrow through a pointer in a
consuming adapter lost a captured 4. The composed subtraction returned
`[7, 1, -9]`. The direct borrow gave the expected `[3, -3, -13]` at
both optimization levels. The once, mutable and shared calls still
split and reassemble the same native tuple. A runtime function address
inside `partial` still cannot travel in a device argument. Use a static
stage for the operation and pass only its device-compatible data.

A typed dense write uses one traversal whether the job allocates its
output or receives it through `run_into`. A map may produce a local
pair, optional, result or dual number that the next map consumes before
writing a scalar. For example, mapping an integer to a dual number with
tangent one, squaring and extracting the tangent gave `[-6, 0, 10]` for
`[-3, 0, 5]`. This requires no tensor storage for dual numbers.

### Row folds and the Metal optimization check

By default `fold_rows` uses the ordinary lazy map and fold over the positions of each
row. Each factory call creates fresh state. A consumer that takes one
item from each row of `[5, 0, 6, 0]` after the map `120 // x` gives
`[24, 20]`. Neither zero reaches the division. Pairing that consumer
with a count would demand the remaining items, making the same division
unsafe. Parallelism between rows requires no law about regrouping
items within a row.

On the A18 Pro, two implementations returned `[0, 0]` for row totals
of `[1, 2, 3, 4, 5, 6]` at `-O0`. Both returned `[6, 15]` at `-O3`.
The indexed cursor version also failed to link at `-O1` and `-O2`.
On Metal the job validates the row shape, then requires `-O3` before
allocating or launching. Empty rows also need a working kernel because
each consumer must start and finish. CPU and CUDA have no such restriction.

### Completed calls in pass 314

The source and precompiled clients passed on the Linux CPU and the A18 Pro
GPU at `-O0` and `-O3`. The ARM CPU client passed at `-O3`. On Metal,
the low-optimization checks include the expected refusals. Separate
`-O1` and `-O2` clients verified that the row fold now reports the
optimization requirement. A host call in each of those clients still
produced `[6, 15]`. On Linux, 28 host clients also ran in isolated roots
containing just the native executables and their linked libraries.

The same tensor clients compiled and linked on Linux for the NVIDIA T4
from source and the precompiled package at both optimization levels.
Colab returned HTTP 503 on four High-RAM T4 requests. CUDA execution and
timings for passes 302–314 remain unverified.

For the timing comparison, take two resident `Float32` vectors of length
65,536. At position `i`, set `x` to `i % 7` and `y` to `i % 5`. Define
`squared_error(x, y)` as `(x - y) * (x - y)` and build
`paired = indexed().zip_with[squared_error](indexed[1]())`.
Both paths returned 458,755 on every call.

- **Direct** calls `paired.sum().run(x, y)`.
- **Store first** calls `paired.run(x, y)` and performs a floating
  sum with an identity map on the resulting vector.

| Target at `-O3` | Direct | Store first |
|---|---:|---:|
| Linux CPU (Ryzen 9 9950X3D) | 5.3 µs | 49.4 µs |
| Apple A18 Pro GPU | 386 µs | 558 µs |

Each number is the median of eight batch means after one warm-up
batch per path. Each batch made eight calls. The two paths alternated
which one ran first. Timings include allocations, synchronization and
the scalar read, with uploads excluded. This measures the cost of
obtaining just the total on these inputs. Storing the vector can still
be useful when another job will read the individual errors.

## Compatibility through composition

**A composed operation inherits device compatibility from its executed
primitives, provided their representation, ownership, evaluation order
and demand semantics are preserved.**

For example, subtracting two inputs and then adding four should work
whether the addition is a separate map or part of the binary operation.
Test both against independently computed values. A runtime choice of
branch requires both possible bodies to compile. A projection that a
count discards altogether needs no device argument.

### Implementation plan for passes 315–330

| Pass | Work | Evidence and limits |
|---|---|---|
| 315 | Trace operations through invocation, products, selection and iteration. Identify what crosses the launch boundary. | Separate stage captures from local values and destination elements. Record each existing owner. |
| 316 | Check preservation of a stopped first-present accumulator. | Test a present item followed by absence and replacement, including move-only payloads and the always-live last policy. Retain pull counts. |
| 317 | Compare composition laws on native inputs and tensors. | Use asymmetric arithmetic, empty inputs, independently stopped consumers and explicit expected results. |
| 318 | Try the borrowed dispatcher for the four native Result branch combinations. | Require unchanged receiver and payload origins, selected calls, typed errors, cleanup and device-local branch behavior. |
| 319 | Share execution-order access to stored stages. | Respect reverse chains and receiver lifetimes. Keep the native call and device submission paths distinct. |
| 320 | Admit stateless pairing and duplication for local products. | Preserve the left copy and right original. Never infer purity from an empty receiver. |
| 321 | Prepare a binary head followed by unary stages at the pair boundary. | Compare nested and consecutive jobs, including unequal lengths. Preserve the original operand order. |
| 322 | Prepare transformed products recursively. | Cover first, second, split, merge, flip and untupled, including captures and rejection of used host state. |
| 323 | Bind one native parameter value to a static operation. | Preserve scalar proofs and reusable calls. Check distinct parameter values, types, and rejection of unsuitable GPU arguments. |
| 324 | Trace producer demand through guards, counts and row folds. | Skip only provably unnecessary work. Test that a stopped child receives no more projections while its sibling keeps reading. |
| 325 | Investigate which fold transformations preserve parallel laws. | Require an explicit regrouping witness. Classify changes to inputs, finalization, stops and failure. |
| 326 | Test product reduction with existing monoids. | Check unequal result types and adjacent regrouping, including counterexamples. Keep scalar tensor storage. |
| 327 | Reuse caller-owned destinations for reductions, row folds and selection. | Validate context, dtype, capacity, layout and overlap before writing. Preserve suffixes, empty identities, rejection rules and completion. |
| 328 | Bind equal-shape multidimensional inputs for typed pointwise work. | Retain all extents, including zero extents. Reject ambiguous positional operations and equal products with unequal shapes. |
| 329 | Compare the resulting paths with the pinned NuMax and MAX primitives. | Delegate matching contracts. Check origins, strides, reassociation, device placement and order before replacing any traversal. |
| 330 | Qualify and document the public calls. | Verify source and package clients on Linux, one Apple silicon GPU and a High-RAM T4. Compare completed calls, validate diagnostics and record unavailable checks. |

### Execution owners

| Decision | Owner | What must survive composition |
|---|---|---|
| Which stage runs next | `Composition` and the existing pipeline runner | Arity, order and access to the stored receiver |
| How a pair is made or changed | `_Pair`, `_Duplicate`, `MappedPair` and `Tupled` | Transfer, explicit duplication and left-before-right calls |
| Which branch executes | Result's borrowed or owned dispatcher and the guard in a selection | Only the selected payload or matched position reaches its callback |
| Whether to read again | The ordinary fold driver and each paired component | Stop before the next read and leave completed children alone |
| Which values travel | Tensor operand and view preparation | Encode only retained arguments. Local products can disappear before storage. |
| Where to store results | The terminal, using NuMax storage on the input context | Keep every borrow and scratch owner alive until completion. No implicit transfer or retry. |

Use the [shared mechanisms](overview.md#shared-mechanisms) for the core
contracts. A new tensor composition should first try to express the
operation through these owners. Keep FP independent of Python and
accelerator libraries until the optional tensor integration is imported.

### Preparing only the operations that execute

`Composition.Ordered` and `_stage` supply execution order to both forward
and reverse chains. A zip provides a local pair. Prepare a binary head
through `Tupled`, account for any flips, then append the unary tail in
that order. A mapped pair prepares only the changed side and forwards
the other value. The operation still owns the decision to copy, move
or borrow. An intermediate pair never needs a tensor of pairs.

A bound stage now stores one copyable native value. Integer bounds for
the existing quotient stage stay attached to that operation. No proof
is inferred from a new parameter's type. On device the stage can encode
the parameter only when it preserves its native representation. An
unused projection disappears before that check. A retained host list
still prevents submission.

A borrowed native `Result.fold` wraps the two receivers at their actual
origins and delegates branch selection to `fold_once`. A paired fold
can keep reading for one child after the other has stopped. The
first-present policy must preserve a completed answer even if another
contribution arrives. The regression test follows a move-only answer
through an absent contribution and a later replacement and checks
that each payload is destroyed once.

### Preserving coordinates and destinations

Inputs preserve coordinates. A map inherits this property, a zip
requires it on both sides, and a slice loses it even when its result
happens to have the original length. At the tensor boundary, check
every axis and validate row-major strides before borrowing linear
tiles. The same traversal can then write a vector or a matrix. A
`2 × 0 × 3` input keeps all three extents, and a `2 × 3` input cannot
zip with a `3 × 2` input.

The existing terminal determines both allocating and caller-owned
writes. A reduction requires one slot. A row fold needs one per row.
A guarded write checks the whole candidate length before evaluating
the predicate, writes the matched prefix in order and returns its
length. This keeps a short buffer unchanged even if only a few items
would have matched. The allocating form still uses the exact number
of matches. See the [destination table](../reference/numax.md#writing-into-an-existing-tensor).

### Regrouping transformed folds

The [parallel row fold](../reference/numax.md#parallel-row-folds)
implements these laws for a scalar monoid and state-preserving
transformations. See the [composition audit](composition-audit.md#2-derive-reductions-from-eligible-folds)
for admission, execution and counterexamples.

An input transformation can run independently on each position only
when it is pure, total and independent of previous visits. A filter can
omit an input under the same condition. Neither permits dividing a
stateful consumer into chunks. Require its own `ParallelMonoid` witness
before regrouping, including bounds on every partial result. Apply a
final transformation once after combining all partial states.

The regrouping test sums the squares of even numbers from 0 through 6
and adds one at the end. Every split, including an empty side, gives
57. Finalizing both sides first would give 58. Taking only the first of
1 through 4 gives 1, while restarting the consumer at 3 would give 4.
A generic `Fold` exposes no merge law and may have private mutable
state. Keep its ordered execution within each row.

Pairing two full consumers can use the existing `ProductMonoid` when
both component combinations admit the same adjacent regrouping. The law
test compares all six splits of `[3, -5, 2, 8, 1]` with an ordinary
`Int32` sum paired with a native `Int` count. Every split gives `(9, 5)`.
This verifies the arithmetic in that domain. The product still needs
storage for both components across parallel groups. Keep paired row
consumers local and project their answer to a scalar. Deriving a general
parallel implementation from the presence of `&` would also admit the
stopping counterexample above.

### Reusing NuMax and MAX

NuMax 0.5.0 already provides `TensorLike.tile_as`. After proving equal
dtypes, use it for the right operand of a floating sum and for both
floating and ordered reduction destinations. The returned tile keeps
the origin and mutability of the borrow. No extra buffer or conversion
is needed. NuMax `reduce_all` still owns the floating reduction and
`nonzero` still owns stable position packing.

The typed map accepts a borrowed input, a result of a different dtype
and a composed operation with runtime fields. The static NuMax
`functional.map_to` and `zip_to` walks require compatible static layouts
and thin lane functions for device launches. Their dynamic forms run on
the host. Neither is a general replacement for that typed job. NuMax's
private flattening helpers assume an owning destination or a separate
layout proof. A caller can also supply a padded view here. Check each
nontrivial stride before borrowing a linear tile, keep vector strides
intact and use the same MAX traversal for every rank.

A row consumer can stop after one element, keep two different local
states and finish with a new scalar type. NuMax's row reduction cannot
infer that contract. MAX schedules independent rows while the ordinary
fold driver owns the order and stopping rule inside each one.

### Comparing completed sums

The same numerical zip computed the sum of squared differences between
two 65,536-element `Float32` vectors. Each input at position `i` was
`i % 7` or `i % 5`. Both calls completed. The first returned a host
scalar. The second wrote a previously allocated one-element tensor.
Each path had a warm-up batch, followed by eight batches of eight calls
with alternating order. The table gives the median per-call time across
those batches at `-O3`.

| Target | `sum().run(left, right)` | `sum().run_into(out, left, right)` |
|---|---:|---:|
| Linux CPU | 5.40 µs | 2.90 µs |
| Apple A18 Pro, Metal | 380 µs | 195 µs |
| NVIDIA Tesla T4, High-RAM Colab | 28.6 µs | 16.3 µs |

Both results were checked against the same independently accumulated
answer. Reading the resident result for verification happened after
each timed batch. That column measures the case where the next job
can consume the tensor directly. It excludes the host read and initial
output allocation. Other builds or checks were running concurrently. These
observations are diagnostic and do not define a placement policy.

### Qualification for passes 315–330

The Linux core package passed 1,189 program checks, 2,984 rejection
fixtures and 127 tooling tests. The API inventory was current. The
targeted documentation checks ran 36 core and eight NuMax example
configurations. With the CUDA target selected, all 52 device
rejection checks produced the expected diagnostic, including nested
slices, retained host parameters and same-width destination mismatches.

The clean Linux host run passed all 20 source and package checks with
unchanged inputs. The same binaries, the eight NuMax example builds and
the core executor also passed in a sandbox containing only their native
dependencies, with no Python installation.

On a High-RAM Colab Tesla T4, the Linux-built source and package clients
both ran at `-O0` and `-O3` with fallback disabled. Each checked the actual
device context. The native binaries ran with an empty executable search
path. The worker used the pinned NuMax environment, and the session was
released after verification.

On the Apple A18 Pro with Xcode 27.3, the Metal source and package clients
passed at `-O0` and `-O3`. The ARM host package passed at `-O3`. The
low-optimization checks exercised the documented refusals for affected
operations. The optimized runs checked the computed values.

## Composing jobs with resident results

**A device-compatible result should be usable by another compatible job
on that device without an intermediate host representation.** A caller
can choose an explicit read. A completed write still waits for the result.
The next job borrows that storage through its own completion. No plan
captures a tensor owner or silently transfers data.

### Plan for passes 331–344

| Pass | Implementation | Acceptance criteria |
|---|---|---|
| 331 | Trace shared producers, selection rules, numerical contributions and terminal storage through the current bindings. | Record which layer owns validation, execution and completion. Identify which upstream calls can preserve those contracts. |
| 332 | Use the existing membership proof for a guarded job at the point where its input view is known. | Check integer bounds, unknown facts, empty input and a second guard that depends on the first projection. Do not sample the data. |
| 333 | Bypass unnecessary packing for uniform membership. Examine the identity case for reductions. | An empty selection never evaluates a partial projection. An all-match result preserves order. Unknown membership still uses NuMax. Check capacity before skipping work and preserve unused slots. |
| 334 | Share numerical reduction dispatch across unary, zipped and scalar-bound contributions. | Retain the native lane function and the original coordinate of the right operand, including tails. Both scalar and resident results must go through the same NuMax reduction. |
| 335 | Extend numerical maps, zips and broadcasts to runtime shapes and writable destinations via typed specialization. | Keep static NuMax kernels, equal shapes for numerical zips, the existing queued unary call, and completed disjoint writes. Test mismatches and zero extents. |
| 336 | Treat an explicitly broadcast singleton as a borrowed right operand. | Run the same logical job on host and tensor inputs. Require exactly one element even if the left input is empty. No host read, repeated buffer or change to ordinary zip lengths. |
| 337 | Define the axes of a contiguous matrix and the dimension retained by a reduction. | Distinguish zero rows from zero columns. Reject mismatched extents, invalid axes and shape-changing input plans before execution. |
| 338 | Check NuMax rowwise axis sums on both devices and the host. | Compare both directions against independently computed answers. Preserve identity, dtype, placement and the numerical reassociation contract. Accept only verified configurations. |
| 339 | Reuse the row consumers for shaped folds, prefixes and scans. | Infer rows from the input matrix. Keep row order, early stops, reverse positions, seeds, outputs and Metal checks. Reuse vector execution without copying the input. |
| 340 | Supply the existing pair target for tensor forks. | Give each branch its own scalar output. Honor explicit storage of an expensive producer. Check mixed result dtypes, order, empty inputs and lifetimes. |
| 341 | Investigate a paired reduction with the existing product monoid. | Check partial-state storage and stopping laws. Do not implicitly reassociate an arbitrary fold or invent a record layout. |
| 342 | Express a pure optional projection through existing guarded selection machinery where feasible. | Check absence, full membership, repeated reads, count, chaining and type changes. Keep non-scalar values local to a position. |
| 343 | Measure compilation cost and identify redundant launch specializations. | Compare equivalent source and package clients at the same optimization level. Preserve diagnostics, device admission and operation coverage. |
| 344 | Publish examples, contracts, measured limits and qualification results. | Run Linux host and Python-free checks, expected compiler rejections and the documentation gates. Run Metal on one Apple device and CUDA on a High-RAM T4. Distinguish device execution from compilation. |

### Owners and boundaries

- A plan binds positions through `_Node` and native indexed views. Its
  consumer decides which values it needs. Membership belongs to
  `_Membership` and the rule supplying its predicate. An exact count
  between zero and the full length gives no information about positions.
- The tensor target owns shape, context and disjointness checks. Its
  operand preparation keeps the original lifetime of each tile. A scalar
  stored in a tensor remains a borrow, unlike a copied runtime parameter.
- NuMax 0.5.0 provides `reduce_all`, `sum_axis` and stable `nonzero`.
  `broadcast_to` materializes a tensor. `broadcast_op_axis` combines an
  input with values missing one axis, using a thin scalar function. Its
  GPU form requires static layouts. Check those restrictions before
  choosing it for a composed operation.
- The existing `_PairTargets` contract separates two independent outputs
  from an intermediate pair. The host fork's explicit storage policy
  applies even when the final branches could use a local pair.
- A terminal returns after its scratch and borrowed inputs are safe to
  release, except for the already documented queued numerical unary map.
  None of these changes allows implicit CPU fallback, a new scheduler or
  a dependency on Python at execution time.

### Decisions at binding time

A selection asks the same membership rule as a host selection about
the current source. For example, with `Int32` input, `AtLeast(Int32.min)`
retains the whole input and `Above(Int32.max)` rejects it. The first case
writes directly from the input. The second skips all projections. A
count can also use a proven intermediate cardinality. Otherwise NuMax
reduces flags or packs positions with `nonzero`. Destination validation
precedes all of these choices, including for zero-sized tensors.

A guarded sum can use the identity when every position is rejected.
The proof belongs to that contribution and its own monoid. A subsequent
map or a different algebra might turn those same values into nonidentity
terms, so neither inherits the shortcut.

Floating sums share one consumer for unary, zipped and scalar-bound
producers. Each producer supplies a native lane function. The zipped
case uses NuMax's global coordinate to read the matching lanes of the
second tensor even in the last partial tile. Both scalar answers and
one-element tensor writes use the same reduction.

### Local product state and tensor storage

A row consumer can use `combine_all[ProductMonoid[A, B]]()` with
`contramap` to form contributions and `map` to finish each answer once.
The ordered tensor test accumulates an `Int32` sum and an `Int` count
this way. Both fields stay local to the fold. A scalar answer crosses
the tensor boundary. The [regrouping rules](#which-folds-can-be-parallel)
still apply to any proposed parallel implementation.

### Cost of an unreachable projection

A predicate with no integer test cannot prove full membership for a
nonempty input. The lane adapter now shares this fact with the tensor
target. The match descriptor carries the possibility of a proof as a
compile-time Boolean. Only those jobs need a device kernel for projecting
directly from the original input. Empty results always return early.

For a small `Int32` client with a user-defined positive predicate and
a guarded division, Mojo 1.3 at `-O0` targeting `sm_75` emitted 18 PTX
entry points instead of 19. GNU `size` reported 73,232 fewer text bytes
for both the source and precompiled clients. Cold builds used a fresh
`MODULAR_CACHE_DIR` for each client, one compiler worker and the same
`x86-64-v3` host target.

| Client | PTX entries before → after | Text bytes before → after | One cold build before → after |
|---|---|---|---|
| Source | 19 → 18 | 1,782,394 → 1,709,162 | 24.57 s → 25.07 s |
| Precompiled | 19 → 18 | 1,782,420 → 1,709,188 | 28.14 s → 27.09 s |

Both binaries lost the same unreachable kernel. The builds ran under
concurrent load and their times moved in opposite directions. These
measurements establish a code size reduction for this client. They do
not establish a compile time improvement.

### Borrowed operands and matrix axes

A numerical job with a runtime extent specializes its operation at the
actual scalar type before a completed write. A numerical zip validates
equal extents first, since an ordinary typed vector zip ends with its
shorter input. NuMax still owns the static numerical kernels and the
queued generic unary map. The destination checks compare even zero
extents before deciding whether any addresses need an overlap check.

In a typed zip, `indexed[1]().broadcast()` requests a single right value.
Binding validates its length and reuses the ordinary indexed position
view with a zero step. This is an internal repeated read of position
zero. The public slice step stays positive. An empty left side cannot
hide an invalid right side. The input remains borrowed through completion.

Matrix jobs require a position-preserving plan. All inputs must have the
same row and column counts. The two axes have distinct roles.

- A numerical axis sum retains the dimension other than the one requested.
  NuMax's `sum_axis` reads a tile. A bare input supplies that tile directly.
  A preceding typed projection or zip completes a temporary matrix on
  the same context. No result has to move to the host.
- A row consumer retains matrix coordinates for each emission and writes
  one total per row. The existing vector implementations of ordered
  prefixes, seeded transitions and short-circuit folds receive the same
  borrowed linear view. The dimensions come from the input, including
  when a `0 × n` matrix has no elements from which to infer its width.

On the A18 Pro, a direct NuMax axis reduction of two rows of three
`Float32` values at `-O0` left zeros in place of 6 and 15. The small
case and a matrix with 65,539 columns passed at `-O1`, `-O2` and `-O3`.
FP checks the optimization level before launching a nonempty Metal
axis sum. This is separate from the Metal checks for a vector sum,
scan or fold.

### Local intermediate values

The `fork` tensor target uses the ordinary `merge` operation to compute
a local pair and writes its fields into separate typed tensors. The
explicit `fork[True]` policy first completes one shared tensor. A direct
fork has no shared allocation. Both forms keep the inputs alive until
the writes complete.

An indexed `filter_map` composes an optional stage with the presence
test and payload extraction. The existing selection consumer performs
the guard before extraction. A count needs only the test. Producing
values can recompute the optional at a retained position, so this
operation relies on the same purity and repeatability rule as other
indexed stages. Iterator callbacks with effects keep their own
single-pass traversal.

### Qualification for passes 331–344

The reference [array job](../reference/arrays.md) exercises singleton
operands and optional results on lists. The [NuMax tutorial](../tutorial/numax.md)
uses a one-element tensor as the right operand of a second job. The
new `experiments/numax/resident.mojo` client also checks matching shapes,
empty dimensions, invalid seeds and axes, local optionals, both fork
policies and mixed output dtypes. The device inventory runs this
client separately from the larger vector suite.

- **Linux CPU.** Mojo 1.3 passed 1,189 core cases, 2,984 expected
  compiler rejections, 127 tooling tests and 64 device rejection checks.
  The native clients and the updated example programs ran from source
  and precompiled packages at `-O0` and `-O3`. Bubblewrap checks ran
  the executables with their native dependencies and no Python runtime.
- **Apple silicon.** The A18 Pro ran the new Metal client from source
  and precompiled bytecode at `-O3`. The M2 Max ran it from both at
  `-O0` and from bytecode at `-O1` and `-O2`. These runs include the
  expected errors for operations below their safe optimization level.
  The M2 Max also passed the full Metal vector suite from source and
  bytecode at `-O0`, the bytecode suite at `-O3` and the ARM CPU client
  at `-O3`.
- **NVIDIA.** Linux cross-compiled with `--target-accelerator=nvidia:sm_75`
  and `--target-cpu=x86-64-v3`. A High-RAM Tesla T4 executed ten native
  binaries. Both tensor clients passed from source and bytecode at
  `-O0` and `-O3`. The other two runs checked a 65,539-column axis
  reduction and a guarded division with an opaque predicate.

## Composing producers and consumers, passes 345–360

A new operation needs a new execution implementation only when composing
the existing operations cannot preserve its semantics. Check the meaning
of the composition first, then decide where to bind storage. A composed
operation is device-compatible when its executed components are
device-compatible and its representation preserves their native guarantees.

### Equivalences and boundaries

For ordered consumption, feeding a map into a fold has the same effect
as adapting the consumer with `contramap`. Filtering before a fold
corresponds to the consumer's `filter`, and returning an optional
corresponds to `filter_map`. The consumer decides when it is done.
Taking two **after** filtering therefore takes the first two matches
in each original row. A paired consumer reads a position once while
either branch needs it and finishes each branch once. A partition
routes the borrowed item to one branch. These transformations do not
authorize regrouping an arbitrary fold.

An ordered monoid can instead lift each miss to its identity. The
existing prefix then retains every position, even in reverse or exclusive
order. A compacted selection changes positions and cannot replace that
operation. A count can discard its final projection. A dot product or
sum of squared differences is a numerical zip followed by a sum.
Numerical reassociation requires a separate contract from an ordered
fold, including empty inputs and floating-point edge cases.

### Implementation and acceptance plan

| Pass | Existing owner and proposed change | Required checks |
|---|---|---|
| 345 | Trace the equivalences above through indexed plans, folds and tensor targets. | Identify the owner of traversal, result storage, short-circuiting and validation before editing. |
| 346 | Share row dimensions between explicit vector requests and inferred matrices. | Reject invalid vector partitions and preserve both dimensions of empty matrices. |
| 347 | Bind numerical producers through their existing typed specialization when a downstream operation supplies the type. | Compare inferred and explicit forms, including a zip. Preserve queued unary calls. |
| 348 | Feed guarded reads to the ordinary row fold through its optional input adapter. | Check empty rows, independent stopping and a partial projection. |
| 349 | Retain the original optional-producing operation through selection. | Avoid recomputing the optional within a read. Keep count independent of the final projection. |
| 350 | Expose the verified guarded fold on vectors and matrices. | Compare host and tensor results for sparse, empty and all-matching rows. |
| 351 | Reuse the guarded contribution for prefixes. | Check nonzero identities, order, reverse and exclusive outputs. |
| 352 | Share scalar and product writes with the existing fork target. | Preserve disjoint scalar buffers, completion, mixed dtypes and explicit shared storage. |
| 353 | Write paired row results with that machinery. | Verify independent demand, distinct output types and one result per row. |
| 354 | Probe nested products and partitions. | Preserve native host types. Require a storage representation for every tensor leaf. |
| 355 | Express axis broadcast as a right-hand coordinate transform. | Check both axes on rectangular matrices, wrong lengths, empty dimensions and context mismatches. |
| 356 | Describe numerical reductions once and use NuMax operations where their contracts match. | Check empty inputs, NaNs, infinities, types and explicit outputs. |
| 357 | Infer numerical axis specialization from the tensor. | Compare bare, mapped and zipped matrices with explicitly typed jobs. |
| 358 | Investigate mean and paired statistics as compositions. | Check rounding, denominator, empty slices and absence of extra host transfers. |
| 359 | Audit allocations, repeated work and specialization cost. | Trace the reads and launches for each new form. Remove superseded paths and check negative cases. |
| 360 | Qualify the retained surface and publish examples and limits. | Test source and package clients on Linux CPU, Apple Metal and NVIDIA CUDA, check Python-free execution, exports and site. |

The target example is row normalization. Reduce axis 1, then use those
resident totals as the right operand of a matrix zip. The right index is
the row for axis 1 and the column for axis 0. Preserve existing singleton
broadcast and ordinary zip length rules. Never divide a linear index by
a zero width. Any unsupported composition must fail before a device
write, without copying data back to retry it on the CPU.

### Where the composition happens

**Rows and guards.** `_RowShape` keeps both extents of a matrix,
including a zero dimension. A vector has a row count and gets its
width from the bound view after slicing and zipping. This is the same
description for a prefix, a seeded scan and a row fold.

The fold visits a range of positions inside each original row. A dense
read supplies `map` and a guarded read supplies `filter_map`. Both
iterators feed the ordinary `fold` with a fresh consumer. If the
consumer accepts the optional itself, the dense read preserves it.
Demand stays with the consumer, so a stopped branch can skip a partial
projection and a live sibling can continue. An empty row still starts
and finishes its consumer.

The selection rule is itself a unary operation returning an optional.
For a direct `filter_map`, the query recognizes the exact presence and
payload stages it created and reuses their original operation once per
read. A subsequent predicate or projection retains its guard. Stable
compaction can still repeat a read. A count can discard the final
projection. For an ordered sum, `combine_all` or prefix, the same
`_Contribution` replaces a miss with the monoid's identity. This
keeps the prefix at the original coordinate without allocating a mask.

**Product results.** The fold owns demand, routing and finalization.
It describes result structure with two operations, a leaf and a pair.
A limit or input adapter forwards that description. Pairing and
partitioning build a tree. An output transformation describes its new
result as a leaf. Arbitrary tuple-returning callbacks therefore need
a different storage contract and remain outside tensor row folds.

The host interprets a pair as a native tuple. NuMax interprets each
leaf as a separate vector and each pair as a pair of those results.
Scoped allocation keeps every mutable tile borrow live through the
same submission. A device-passable pair of writers distributes local
values to the leaves without depending on a tuple's memory layout.
A two-way fork shares this writer. An explicit `fork[True]` still
stores its shared producer once. A caller-supplied row destination
still describes one scalar vector.

**Coordinates.** A typed matrix zip can reindex the right vector by
row or column. The plan checks for a single input slot on each side
through any unary maps. It validates both contexts, the axis and the
retained dimension before writing. The ordinary indexed zip reads
the reindexed view. The empty view uses a safe divisor and performs
no reads. The [row normalization example](../reference/numax.md#reuse-an-axis-result)
needs space for the totals and the destination, with no expanded
copy of the totals.

### Numerical execution and limits

A numerical branch binds its scalar type from the tensor or from a
following typed map. NuMax owns the arithmetic. FP chooses the
contribution, shape, destination and completion boundary.

| Composition | Work and storage |
|---|---|
| Generic vector map, zip or scalar broadcast followed by sum or product | Pass the contribution to NuMax `reduce_all`. A scalar return reads one completed value. A tensor destination keeps the value resident. |
| Bare matrix sum or floating statistic | Read the original tensor. An axis result stays on its input context. |
| Projected axis reduction, extrema or mean | Complete a temporary projection on that context and keep it alive through the NuMax call. |
| Guarded paired row fold | Pull matching values once for both consumers. Allocate one vector per scalar leaf. |

NuMax's statistics layer handles slices containing only positive infinity
for minimum or only negative infinity for maximum. A finite initial
extremum would give the wrong result there. Use NaN-free extrema and
finite inputs to the Welford mean. Products of empty slices are one.
Mean and extrema require a nonempty slice. Zero output slices always
give an empty vector. See the [statistics table](../reference/numax.md#floating-statistics).

On the M2 Max, a direct NuMax probe on `[[1, 2, 3], [4, 5, 6]]`
returned row means `[0, 0]` at `-O0` and `-O1`, and `[2, 5]` at
`-O2` and `-O3`. The product and extrema also returned zeros at
`-O0`. Nonempty floating statistics therefore require at least
`-O2` on Metal. On affected builds the existing length query checks
a typed vector's actual slot, slice and zip before running the
projection. Matrix sums still require `-O1` for nonempty input and
row folds require `-O3`. CPU and CUDA keep their existing rules.

### Cost of the additional compositions

To isolate the effect on existing jobs, compile the unchanged
`experiments/numax/resident.mojo` from `bd3d553` against both versions
of the assembled sources. With Mojo 1.3 at `-O3`, GNU `size` reported
the following text sections. The third column uses the original jobs
with the new library. The last column includes the additional jobs
and checks in the expanded client.

| Linux target | Original client and library | Original client, new library | Expanded client, new library |
|---|---|---|---|
| CPU | 358,250 B | 352,958 B | 818,342 B |
| CUDA `sm_75`, host `x86-64-v3` | 1,033,988 B | 1,029,888 B | 3,134,324 B |

The unchanged client compiled to slightly less code on both targets. Exercising
more combinations in one executable has a substantial cost, especially
with CUDA. These measurements describe one client and provide no
estimate of build time for a different mix of operations.

For a separate execution check, take two resident `Float32` vectors of
length 65,536 with entries `i % 7` and `i % 5`. Zip them with squared
difference and sum. Compare `paired.sum().run(x, y)` with `paired.run(x, y)`
followed by a numerical identity map and sum. Both return the same
checked scalar. Time eight calls per batch at `-O3`, alternating which
path runs first. Discard one warm-up batch for each path and take the
median of eight batch means. The elapsed time includes allocation,
completion and the scalar read. It excludes creating the inputs.

| Target | Contribution inside sum | Stored intermediate vector |
|---|---|---|
| Linux CPU | 6.64 µs | 140.34 µs |
| M2 Max Metal | 321.06 µs | 542.38 µs |
| Tesla T4 CUDA | 24.67 µs | 42.05 µs |

These times compare two ways to express the same operation in this
version of the library. They apply to this input, including the cost of
materializing and reading the intermediate vector. They provide no
before-and-after comparison of the library itself.

### Qualification for passes 345–360

The [host example](../reference/arrays.md) and
[NuMax tutorial](../tutorial/numax.md) pair two row consumers over
matching values. The tensor example also normalizes rows with a
resident sum. The resident tests compare filtered rows, independent
stopping, nested partition results, scalar dtypes, axis lengths,
empty dimensions and infinities. A separate probe checked rounding
on fractional means and rejected a host operand without modifying
the GPU destination. On all three targets, the row minima of
`[[NaN, 2, 5], [1, 2, NaN]]` were `[2, 1]`. The row maxima were
`[5, 2]`. Other reduction orders can handle NaNs differently, so
the public contract still requires NaN-free extrema.

- **Linux CPU.** Mojo 1.3 passed 1,189 core cases, 2,984 expected
  compiler rejections, 127 tooling tests and 76 device rejection
  checks. The updated examples and native tensor clients ran from
  source and precompiled packages at `-O0` and `-O3`. Twelve native
  executables also passed in isolation without a Python runtime.
- **Apple M2 Max.** The resident Metal client passed at `-O0` through
  `-O3`, including the checks for unsafe optimization levels. The
  larger vector client passed from source and bytecode at `-O0`
  and from bytecode at `-O3`. The ARM CPU client passed at `-O3`.
- **NVIDIA Tesla T4.** Linux cross-compiled both tensor clients for
  `sm_75` and `x86-64-v3`. A High-RAM T4 ran each from source and
  bytecode at `-O0` and `-O3`, plus the two execution probes above.

## Composing tensor jobs, passes 361–376

Every derived operation should have a canonical formulation in terms
of more fundamental operations. A specialized execution path must
preserve that formulation's semantics and justify its existence through
a native constraint or a measurable benefit.

### Owners and acceptance criteria

FP describes positions, independent reads, demand, state transitions
and lawful combinations. A binding validates native storage, contexts,
extents and destinations. NuMax and MAX own compatible arithmetic,
collectives and device work. Keep Python out of execution. Retain
origin information through every borrow and reject unsupported device
work before writing. No implicit transfers, fallback or changes to
queued calls are part of these passes.

| Pass | Implementation | Acceptance check |
|---|---|---|
| 361 | Trace how each composition moves from an indexed plan to an action and a writer. | Identify which consumers can discard work, which require every position and which may regroup inputs. |
| 362 | Use one indexed reindexing operation for changes of coordinates. | Validate the source domain before composing slices. Preserve singleton and empty cases without forming an unused stride. |
| 363 | Bind an axis broadcast as an ordinary zip over a transformed operand. | Keep the matrix shape, retained vector length and slot checks. Reject a wrong axis even for empty inputs. |
| 364 | Let matrix terminals consume those zips. | Compare mapped sums, guarded row folds, prefixes and seeded transitions with a materialized reference. Preserve overlap checks. |
| 365 | Keep the optional-producing stage through later maps and guards. | A missing value skips partial work. A direct read shares its accepted value through the chain. |
| 366 | Share the optional read with folds and contributions while keeping membership separate. | Count discards only unused projections. Stable compaction may repeat reads. Check a host-only final stage. |
| 367 | Derive Boolean queries from existing monoids for pure, total predicates. | Verify empty identities, mixed and uniform vectors and the distinction from short-circuiting iteration. |
| 368 | Derive guarded axis counts and exact sums from membership indicators and guarded contributions. | Check both axes, zero extents, partial projections, count range and exact arithmetic. |
| 369 | Share the position and transition logic for sequential scans. | Preserve host carry ownership, reverse indexing, different input and emission types, seeds and empty rows. |
| 370 | Request just the row totals from ordered reduction. | Check ordered noncommutative results, identity on empty slices and absence of a full prefix allocation. |
| 371 | Use one product writer for mapped pairs and forks. | Check mixed scalar leaves, empty vectors and the explicit shared-storage guarantee. |
| 372 | Investigate products of lawful parallel monoids. | Require independent evidence for each branch and native scratch storage. Keep arbitrary folds sequential. |
| 373 | Consolidate numerical specialization and reduction requests. | Compare typed and inferred calls and preserve shape, dtype, layout and completion rules. |
| 374 | Delegate joint mean and variance to NuMax's Welford operation. | Test both axes, degrees of freedom, empty slices, fractional means and unsafe Metal builds. |
| 375 | Inspect storage, repeated evaluation, specialization and obsolete adapters. | Compare like-for-like compiled clients and remove paths whose guarantees are already covered. |
| 376 | Qualify the retained operations and document examples and boundaries. | Check source and bytecode clients on CPU, Metal and CUDA, Python-free execution, negative fixtures, public declarations and site. |

### Reference computations

Use the sum of squared differences from each row's mean to test
composition across a reduction boundary. The mean stays resident.
Broadcast the result, subtract, square and sum along the same axis.
Only the mean requires a separate preceding reduction. A downstream
NuMax operation that needs a tile may still require a resident
projection. Check all operands before writing a caller's destination.

For a guarded read, check presence before applying any partial stage.
A count needs membership, a fold needs accepted values until its demand
ends and a prefix needs a contribution at every coordinate. The monoid
owns the identity for a miss. The existing ordered reduction owns
adjacent regrouping, including operand order. A product of two
arbitrary consumers supplies no evidence for regrouping either one.

### Product storage and regrouping

Vector maps returning a native pair and both kinds of fork use the
same field writer. Each scalar goes to its own vector. A fork marked
expensive still materializes the shared input once. A pair in a map
is local to one position. No tuple crosses a device argument boundary.

The parallel contract test pairs a Boolean conjunction with a segmented
conjunction. Both adjacent bracketings agree. Transposing the first two
segments changes the second result. The existing product of witnesses
is sufficient evidence for adjacent regrouping on the common domain.
Pairing arbitrary folds supplies no such evidence. Taking the first
item separately in two halves would accept two items.

The tensor reduction tree reads and writes native scalar scratch values.
An output writer alone cannot provide those reads. Keep product folds
ordered within each row and use the existing separate result columns.
No tuple scratch format or second reduction tree is introduced.

### Storage and specialization review

The matrix zip binds its right operand to a coordinate view and then
uses the ordinary zip. It retains the original tensor layout until
validation is complete. Slot 1 cannot simultaneously supply vector
and matrix coordinates. A column reduction changes the read index.
It allocates neither a transpose nor a prefix matrix.

For a chain starting with `filter_map`, the direct read carries one
optional value through subsequent maps and predicates. A missing value
skips them. The count keeps the last membership test, which can need
earlier projections. A test places a host-only projection with an empty
lookup table after that test. The count succeeds without submitting or
calling it. Stable compaction can still read a match again.

The axis count uses an `Int32` membership matrix. A guarded axis sum
uses a matrix of contributions in the projected dtype. Both feed the
existing NuMax axis sum. A projected statistic similarly needs a
resident tile. These intermediates live through completion. For
`mean_variance`, NuMax returns both vectors from one Welford traversal.
The result arity is a compile-time Boolean because Mojo resolves a
comparison of operation names too late for native tuple unpacking.

For a like-for-like size comparison, build the unchanged
`experiments/numax/resident.mojo` with Mojo 1.3 at `-O3` and read the
`text` column of GNU `size`. The source and bytecode builds of the
updated client agreed. The CUDA executable includes device code.

| Linux target | Before, at `e2b9739` | After, at `b0d0990` |
|---|---:|---:|
| Host CPU | 818,342 bytes | 825,818 bytes |
| T4, `sm_75` and `x86-64-v3` | 3,134,324 bytes | 3,146,308 bytes |

This measures the compiled client. It does not establish a runtime
speedup or account for the cost of new jobs absent from that client.

### Qualification for passes 361–376

- **Core.** The precompiled package passed 1,189 runtime programs
  and 2,984 expected compile failures, both with zero audit failures.
  The 127 tooling tests, generated API check, array docstring check
  and 24 array example runs passed. The example runs cover six
  programs from source and bytecode at `-O0` and `-O3`.
- **Linux.** Both source and bytecode builds passed the new coordinate
  client at `-O0` and `-O3`, plus the host and resident clients and
  both NuMax examples at `-O3`. All twelve clients ran in Bubblewrap
  without Python. All 84 device rejection checks passed against the
  CUDA target.
- **Apple M2 Max.** The coordinate client passed on Metal from
  source at `-O0` and `-O3` and from bytecode at all four optimization
  levels. It checks the low-optimization errors for joint statistics.
  The resident client passed from source and bytecode at `-O3`.
  The device and ARM CPU clients passed from bytecode at `-O3`.
- **NVIDIA Tesla T4.** The eight locally cross-compiled clients
  passed on a High-RAM worker. The coordinate client used source
  and bytecode at `-O0` and `-O3`. The device and resident clients
  used both forms at `-O3`. For future passes, follow the
  [machine selection guidance](../contributing/development.md#choosing-a-machine).
