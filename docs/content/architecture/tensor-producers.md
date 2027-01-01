# Composing array jobs on tensors

A job such as `indexed().filter(Above(Int32(0))).map[ratio]().sum()`
should work unchanged on a list, a span and a NuMax vector. If
`ratio(x)` computes `120 // Int64(x)`, the input `[0, 3, 5, 10]` gives
an `Int64` total of 76. The zero must never reach the division. A scalar
result should require no packed array of matches.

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
