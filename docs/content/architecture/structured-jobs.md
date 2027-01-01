# Structured results and segmented jobs

Suppose each sensor reports readings at different times. A query can
return the first acceptable reading per sensor, keep all the accepted
values for later, or feed them directly to a fold. The device, ordering,
missing values and original coordinates should agree across these choices.

This plan starts at `aa07696`. It builds on [the previous qualification](composing-results.md)
and the [composition audit](composition-audit.md). Each row below names
a contract to investigate and an acceptance test. The results section
distinguishes the verified interfaces from the candidates.

## Constraints and completion

- Keep calls on lists, spans and ordinary tensors valid. A device job
  uses the original context and the same logical stages as a host job.
  No implicit input transfer, CPU retry, Python runtime or graph compiler.
- Prefer the existing native operator, FP consumer or NuMax collective.
  When a surface spelling adds no behavior, document its composition.
  Count new traversals separately from new declarations.
- Keep optional payloads local until a storage boundary. Use native
  typed columns and an explicit tag for storage. A missing payload never
  supplies input to a callback. An inactive column has no semantic value.
- Keep algebraic order separate from scheduling. An ordinary fold must
  honor demand. An explicitly parallel reduction may regroup adjacent
  summaries that satisfy the witness. It cannot permute them.
- Validate shapes, contexts, capacities, origins, dtype and disjointness
  before writing to caller storage. Protect every live borrow through
  completion. Failure must leave a destination untouched on validation
  errors. Do not reinterpret bytes or erase ownership to satisfy inference.
- Use source and package clients, empty and negative cases, host
  references, native-only execution, CUDA compilation and one available
  Apple GPU. Keep only forms that work for generic callers. Report
  unsupported specializations and actual optimization levels.

## Result forms

| Pass | Implementation decision | Acceptance test |
|---|---|---|
| 448 | Trace the fold result tree, map and fork writers, ordered scratch, scan state and compacted projection to their storage owners. Keep a single allocation and field-write protocol. | Inventory scalar, pair, nested, conditional and borrowed results. Check pre-existing generic consumers before changing type inference. |
| 449 | Derive a layout for an optional scalar. Use the existing pair writer with an Int32 presence flag and a payload of the original dtype. | Distinguish zero, absent, negative and all-present values. Check empty vector and matrix output. |
| 450 | Derive success and failure columns from a local Result. Inspect only the active alternative. | Mixed leaf types, a zero error, all successes, all errors and the empty shape. |
| 451 | Investigate native nested products at a callback and at a known producer boundary. Test explicit field evidence if a recursive native alias fails. | Existing two-column callers must still unpack their results. Refuse strings, host references and arbitrary tuple serialization. |
| 452 | Reuse the layout for fresh and supplied destinations. Adapt only native argument boundaries. | Wrong dtype, a short last column, mutual overlap and overlap with a source. Verify no earlier column changed. |
| 453 | Carry the same representation across a consumer boundary, including folded optional results and a scan emission where supported. | Validate scalar and pair regressions, mixed result leaves and unused optional payloads. Do not infer that write-only storage also supports a seed or scratch read. |

## Segmented sequences

| Pass | Implementation decision | Acceptance test |
|---|---|---|
| 454 | Give every variable range an unambiguous start and exclusive end. Reuse the run and expansion coordinate calculation. | Zero segments, empty first and last segments, adjacent repeated ends and a final empty segment. |
| 455 | Convert a guarded axis to a sequence-major view with the existing axis order, then compute membership and compact through the current selection and NuMax primitives. | Compare packed values against a direct guarded fold for both matrix axes and a nontrailing rank-three axis. A miss must not reach the final projection. |
| 456 | Build resident segment boundaries from per-sequence counts or a cumulative mask. Preserve original order within every sequence. | Check boundaries for full and empty membership and zero extents. Check the size domain before reading input or narrowing offsets. |
| 457 | Return an owned segment value that keeps both columns alive. Expose an ordinary range fold over it. | Compare two different consumers on one packed result. Check independent stopping, product leaves and every empty identity. |
| 458 | Share the range consumer between groups, runs and packed rows wherever the source contract fits. | Compare first-seen grouping and signed-zero ties with the previous clients. Keep repeated keys in original order. |
| 459 | Evaluate ragged flatten, partition and expansion as compositions over these boundaries. | Keep explicit sizing for expansion. Refuse a mutable or unsized one-shot iterator. Record which operations need a host size and where one output can feed another. |

## Consumers and search

| Pass | Implementation decision | Acceptance test |
|---|---|---|
| 460 | Treat a whole vector as one sequence. Derive a reusable fold terminal from the existing consumer factory and one-row implementation. | Compare with host folds using empty input, a noncommutative step, a paired result and a stopped consumer. |
| 461 | Express fold-left, mapped reduction, early termination and map-accumulation through consumers, maps or scans. | Compare lifecycle and seed rules. Avoid names that duplicate a complete existing operation. |
| 462 | Reuse existing optional consumers for first, last, find and find-map along a selected axis. | Distinguish empty rows and a first match of zero. Preserve row order for nontrailing axes and skip any projection beyond demand. |
| 463 | Compare integer extrema with floating statistics and optional fold semantics. Preserve the current floating empty and NaN contracts. | Exact minima, maxima, ties, first-key order, empty slices and mixed signs. Prefer a typed consumer over special cases for individual integer dtypes. |
| 464 | Resolve zip, enumeration, alignment and unzip through indexed position, optional lookup and product writers. | Exercise unequal lengths and independent native scalar outputs. Separate missing public spellings from missing computation. |

## Placement of answers

| Pass | Implementation decision | Acceptance test |
|---|---|---|
| 465 | Trace every scalar host read to the collective or final projection that produced it. Factor allocation, execution and readback. | A resident answer is complete, owns one element per field and remains on the original context. Preserve direct host scalar paths. |
| 466 | Route supported floating statistics through an existing reduction that writes a tensor. Preserve divisor, infinity, empty and Metal contracts. | Compare vector and single-slice results, including nontrivial projections. No reading an answer to upload it again. |
| 467 | Offer a resident policy after a selection or continuation where its consumer supports one. | Compare nested and explicit two-step calls, second input slots, empty matches and a subsequent broadcast. |
| 468 | Review collective size discovery and validation. | Identify reads needed for allocation or a host error. Never advertise a fully asynchronous chain when one stage waits. |

## Coordinates

| Pass | Implementation decision | Acceptance test |
|---|---|---|
| 469 | Use a reindexed read to express reversal of one axis. Preserve the coordinate visible to an earlier indexed map. | Compare with an explicit reversed sequence, apply the operation twice and check empty extents, singleton dimensions and invalid axes. |
| 470 | Probe explicit broadcasts using a contiguous tensor of retained dimensions in addition to a flat vector. | Keep vector behavior and ordinary zip rules. Reject swapped dimensions even when size agrees. |
| 471 | Separate logical positions from physical storage. Assess strided tensor reads through a native layout, including a positive-stride vector. | Verify offsets, gaps and owners. Never take a linear pointer across a noncontiguous physical range. Preserve contiguous requirements where a native primitive needs them. |
| 472 | Check interactions with slice, permute, flatten and row consumers. | Compare rank-three examples with original flat coordinates. Check every rejected domain before materializing the projection. |

## Integration gates

| Pass | Implementation decision | Acceptance test |
|---|---|---|
| 473 | Remove duplicate logic and dead probes. Audit which owner now supplies every operation. | Check the public inventory, docstrings and API examples. Keep probes out of the installed package. |
| 474 | Qualify the integrated revision on Linux and Metal. | Use a frozen source snapshot for the package, runtime, diagnostics and tools. Split source and package runs by client. Check Python-free binaries and cross-compile for CUDA. |
| 475 | Publish the verified contracts, costs, evidence and remaining limits in the site. | Strict site build, links, current API, clean diff and synchronized main branch. |

## Results

The implementation record follows the contracts above.
