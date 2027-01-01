# Composing array jobs on tensors

A job such as `indexed().filter(Above(Int32(0))).map[ratio]().sum()`
works unchanged on a list, a span and a NuMax vector. If
`ratio(x)` computes `120 // Int64(x)`, the input `[0, 3, 5, 10]` gives
an `Int64` total of 76. The guard keeps zero out of the division.
The reduction reads contributions directly, without packing the matches.

## Design contract

- Build one logical job. Binding validates the requested positions without
  evaluating callbacks. Use the existing indexed views for independent
  reads, including the shorter length of a positional zip. Preserve the
  separate equal-shape contract of generic NuMax numerical zips.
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
  New typed vector calls complete. Generic unary numerical maps stay queued.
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

A caller-owned scalar destination is feasible for a single row. To add it
safely we would have to check its extent, dtype, writable layout, context
and overlap with **every** input before writing. The lifetime of ordered
scratch must extend through completion. Keeping a scalar resident saves
the readback, but by itself gives no guarantee of asynchronous execution.
This investigation leaves scalar calls and their completion contract intact.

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
