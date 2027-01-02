# Composing tensor producers and consumers

A view of a tensor should support the same consumers as an ordinary
plan with that logical shape. A result should be usable by a second
job wherever its type, order, storage and effects meet that job's
contract. This work starts at `3e934a8` and follows the
[view plan](composable-views.md) and [composition audit](composition-audit.md).

The four examples that drive this plan are a transposed matrix filtered
before a row sum, an optional projection consumed after selection, a
segmented scan whose state has two fields and a caller reusing the
output of a paired fold. Each is an interaction between existing
operations. A pass is complete when the shared implementation is tested
or the record explains a precise limitation and a supported alternative.

## Rules for every pass

1. Preserve native ownership, origins, branch tags and failure modes.
   Read through the actual input borrow. Retain every owner through
   completion. A projection after a predicate can be partial on misses.
   Never call it to discover the type, extent or capacity of a result.
2. FP owns logical simplification, order and algebra. NuMax owns
   allocations and supported numerical primitives. MAX owns independent
   execution. Reuse the current indexed traversal, fold and scan.
   No Python runtime, new GPU kernels, CPU retry or implicit transfer.
3. A physical tensor, a logical item and a sequence of items have
   different shapes. Validate every input, including zero-size shapes.
   Use the order of the logical view for axis numbering, early stopping
   and stable ties. Keep the ordinary shortest-vector zip, the exact
   matrix zip and explicit singleton expansion distinct.
4. Validate an entire destination before writing its first field. Check
   context, dtype, rank, shape or capacity, layout and pairwise physical
   disjointness. Include seed and sibling fields. A failed validation
   leaves all caller storage unchanged. Preserve unused suffixes.
5. Require the existing explicit parallel witness for regrouping. A
   segmented scan runs its steps in order within each segment. Reverse
   visits retain the original emission coordinates. Empty ranges have
   independent seeds, identities or absent answers.
6. Keep existing calls valid. Extend existing spellings only where
   verified. Prefer a small signature adapter at a native tuple or
   variadic boundary. Delete the old owner once its users move.
   Explain any remaining extra allocation or synchronization.

## A. One logical plan for coordinate operations

| Pass | Implementation and acceptance test |
|---|---|
| 506 | Trace binding from an input slot through mapping, numbering and zip to allocation, scan, fold and statistic. Separate physical layout from logical extents. Compare a nonsquare transpose and a rank-three permutation. |
| 507 | Represent coordinate changes as ordinary plan producers. Keep host edits out of device arguments. Coalesce adjacent edits and preserve the observed index around numbered maps. Check inverse edits, a strict empty interval and invalid axes. |
| 508 | Derive the output layout from the bound logical dimensions. Keep dense static output types for ordinary calls. Use the actual selected length for a sliced vector. Retain padded inputs through any gather. |
| 509 | Route allocating maps, positional zips and forks through the normal result writer. Match logical shapes, including two zero-size inputs with differing dimensions. Reject a broadcast slot used as a positional source. |
| 510 | Reuse the existing guard chain, including chained filters, filter-map, projection and the membership-only count. Use a partial division to detect any evaluation of a miss. |
| 511 | Derive first, last, any and all along a transformed axis from the existing endpoint and truth consumers. Cover absence, first-position zero, ties and vacuous truth. |
| 512 | Send sums, products, extrema, mean and joint variance through the existing numerical and guarded reductions. Check the divisor and empty axes against the transformed dimensions. Retain the dense operand required by NuMax. |
| 513 | Make seeded scans use the transformed shape for seed validation, visit order and emission layout. Exercise a reverse column scan and a guarded scan, including an empty retained slice. |
| 514 | Use the same logical order for stable axis compaction. Compare boundaries and values with an explicitly rendered matrix. Reuse the result in a segment fold. |
| 515 | Check flattening, permutations after numbering and chained maps. Remove the separate view method list and any redundant matrix traversal or execution adapters. Verify the original view and axis clients before proceeding. |

## B. Preserve a logical item across a storage boundary

| Pass | Implementation and acceptance test |
|---|---|
| 516 | Trace the associated item, storage and result types of a scalar, pair, Optional and Result. Distinguish a typed selected view from a single-column completed input. |
| 517 | Derive the continuation's first binding from the selected view itself. Retain other input slots. Test a nonzero slot, a shorter independent zip and a shape mismatch within an item. |
| 518 | Check structured `then` with a further map, filter, count and fold. Preserve the zero and all-match proofs. Include an empty opaque predicate and a partial projection. |
| 519 | Share the first-item reader and optional winner projection across scalar and structured searches. Keep absence distinct from an absent payload. Check a first-position zero and earliest equal key. |
| 520 | Exercise resident optional answers with multiple payload fields. Preserve scalar answer types. Avoid reading a winning index on the host in the resident route. |
| 521 | Derive structured storage from known product evidence. Probe native tuple field reflection for opaque nested maps, products containing conditional leaves and ordered monoid state. Keep valid native results even where arbitrary reflection fails. |
| 522 | Reuse the existing input decoder and writer for completed continuations where their input contract is representable. Check tag and payload dtypes independently. Preserve the exact single-slot behavior of scalar chains. |
| 523 | Compare a completed result read via `columns` with the corresponding direct continuation. Recheck ordinary list and span consumers and result inference. Document the exact limits of nested products. |

## C. Share uniform and packed range operations

| Pass | Implementation and acceptance test |
|---|---|
| 524 | Replace dtype-only packed value access with a logical item and its column storage where supported. A segment count comes from the ends. A value count comes from the logical length. Test zero rows and repeated ends. |
| 525 | Reuse the selected gather for scalar and structured packing. Keep the same mask for cumulative ends and positions. A rejected item must never reach a projection. |
| 526 | Let segment mapping and zipping read native items. Preserve the original ends independently of the owner. Check a partition mismatch with equal total lengths. |
| 527 | Feed the same typed read into a segment fold and stopping search. Test a consumer with a structured input and independent early stopping. Preserve the distinction between missing and present zero. |
| 528 | Share one seed decoder between uniform, selected and packed scans. Check pair and tagged state, reverse visits, empty segments and reusing final columns as the next seeds. Reject a short or mistyped field. |
| 529 | Use the existing monoid transition for segment prefixes. Test the identity, reverse order and exclusive emission. Verify supported product state against a sequential reference. |
| 530 | Generalize grouping over projected values while preserving numeric key order and stable first-seen grouping. Keep the existing sorting primitive. Check product input with a scalar key, a repeated key and a stopping consumer. |
| 531 | Review run-length and sized expansion boundaries. Reuse existing field encodings where possible. Do not introduce host iteration for unsized outputs or dynamic grouping state. |
| 532 | Verify boundary mutation, zero widths, ownership and low optimization errors. Consolidate any duplicate unpacking, seed checks and per-range execution. |

## D. Share allocated and borrowed destinations

| Pass | Implementation and acceptance test |
|---|---|
| 533 | Trace validation and field construction for maps, forks, selection, row folds, reductions, prefixes and scans. Separate destination capacity from a producer's shape. |
| 534 | Bind native tensor columns as one typed destination. Share the existing writer. Validate every component before launch. Test short final columns, wrong dtypes, aliased fields and overlapping input views. |
| 535 | Reuse the stable selected view for multi-column `run_into`. Reserve worst-case capacity, return the accepted count and leave every unused suffix alone. Check empty, partial and uniform matches. |
| 536 | Let a fork use the same borrowed pair as a mapped pair. Preserve the explicit expensive-producer storage guarantee. Verify scalar branches and unequal result dtypes. |
| 537 | Supply the ordinary fold finisher and ordered reduction with compatible caller columns. Check a paired fold and a product total. Preserve exact one-element total capacity and row-count rules. |
| 538 | Share final and emission destinations with seeded scans and prefixes where the complete alias checks fit the native signature. Check an empty row, a reverse scan and a late failure with sentinel values. |
| 539 | Review axis output shapes, nested fields and selected views. Preserve disjoint, contiguous writes. Do not claim allocation-free execution if the reduction needs scratch or a producer needs materialization. |

## E. Qualification and retirement

| Pass | Gate |
|---|---|
| 540 | Compare the code against the previous execution owners. Delete redundant machinery, count net library changes separately from fixtures and documentation, and refresh the [audit](composition-audit.md). |
| 541 | Compile focused clients from the assembled source tree and precompiled package. Check scalar results against hand-calculated examples, and compare composite calls with explicit intermediate jobs. Run without Python in the native execution environment. |
| 542 | Run the core package, runtime suite, diagnostic fixtures, tooling and export inventory. Test device-specific rejections from source and package at both optimization levels. Require immutable verification inputs. |
| 543 | Run ARM and Metal checks on one available Apple GPU. Test low optimization refusals and optimized results. Cross-compile CUDA clients on Linux. Report execution separately from cross-compilation. |
| 544 | Update reference examples, storage and synchronization rules, supported shapes and troubleshooting. Check docstrings, build the site strictly and check links. |
| 545 | Record evidence and any remaining limits. Inspect the complete diff. Fetch and integrate remote main, push the reviewed commits and verify the remote revision. |

The supported API ends at native, tested representations. An arbitrary
heap-owning value, an effectful producer or a demand-driven iterator
with an unknown length still needs the host. A supported pure job may
need a resident temporary or a scalar read for exact allocation. The
results below distinguish those cases from a missing operation.

## Results

The implementation through `7a49dc6` keeps the existing job spellings.
The [tensor reference](../reference/numax.md) gives the public contracts.
These four clients exercise the interactions that motivated the plan.

| Passes | Executable client | Result |
|---|---|---|
| 506–515 | `experiments/numax/composable_jobs.mojo` | A nonsquare transpose changes the dimensions seen by zips, guard chains, forks, axis queries, statistics, compaction and scans. A padded matrix needs a gather when it is read. Inspecting the dimensions does not gather it. |
| 516–523 | `experiments/numax/column_jobs.mojo` | A selected pair, Optional or Result stays a native item through a direct continuation. A search stores its own presence bit independently of the payload's tag. |
| 524–532 | `experiments/numax/range_jobs.mojo` | Packing retains empty slices. Grouping, zip, stopping search and scans use the same item types. Reverse visits preserve positions, and completed seed columns can be reused. A seeded continuation reads selected positions directly. |
| 533–539 | `experiments/numax/write_jobs.mojo` | Caller buffers serve selections, forks, folds, product totals, scalar vector prefixes and scalar vector or axis scans. Tests cover late capacity errors, overlap, unchanged suffixes and empty sequences. |

### Decisions and limits

- A positional zip matches the **logical** dimensions. A `2 × 3` matrix
  transposed before a zip needs a `3 × 2` partner. Numbering observes
  the order at its position in the plan. Axis changes precede flattening.
  The existing explicit axis broadcast still binds to ordinary inputs.
- Packing stores one end vector shared by the value columns. A packed
  map or zip copies those ends. The result owns its boundaries even if
  the input is a temporary. A zip validates the full partition. A scan
  validates the ends again because another tensor view could have
  changed them. A size or validation count can reach the host.
- Numeric grouping keys keep the existing stable order, including
  first-seen order between groups. A key function and a group fold
  can consume a pair. Run lengths still require a scalar equality
  column. Expansion keeps the explicit size and local emitter. There
  is no new host iterator, dynamic record layout or hidden transfer.
- Direct maps and searches can use two native scalar fields or a
  supported tagged value. Known fork branches and consumer products
  retain their own trees. A probe using an associated storage type on
  a native Tuple extension failed to provide that associated type on
  Mojo 1.3. For deeper products, keep the branches visible with a
  fork or pair the consumers. An expensive fork requires a scalar
  shared input and retains its single evaluation guarantee.
- The input to a completed nested terminal is still one scalar vector.
  Its resident answer is a flag or an optional scalar. Applying general
  storage inference to the recursive answer made even a minimal
  precompiled import exceed 125 seconds on Linux. Two Apple builds
  were stopped after more than twelve minutes. With answer types
  resolved at concrete searches the Linux probe completed in 31
  seconds, and both Apple clients passed on retry. The timings describe
  this particular diagnostic run.
- For a structured selection, supply every leaf with worst-case
  capacity. Ordered scalar and pair reductions require exactly one
  slot per leaf. A prefix or scan writes two different lengths.
  Caller-supplied scan storage currently takes a scalar state and
  emission, with a separate scalar seed vector. Use allocating calls
  for structured scans, nested trees, packed ranges and matrix prefixes.
  Ordered reductions still need scratch. Totals no longer allocate a
  dummy prefix output.

The [composition audit](composition-audit.md#results-of-passes-506545)
maps these calls to the underlying implementations and separates
library size from tests.

### Qualification for passes 540–545

The checks used Mojo 1.3.0. The four focused clients above cover both
allocated results and caller storage. For example, the writer client
checks an Optional minimum with a present zero and checks that a
second filter can inspect a selected pair before a count.

| Check | Result |
|---|---|
| Linux core package | Precompilation and the native client passed. All 1,189 runtime tests and 127 tooling tests passed. All 2,988 rejection fixtures failed as declared, with no audit failures. The API inventory was current. |
| Linux tensor package | All 15 optimized clients and the four focused clients at `-O0` ran with only the native executable and libraries available. |
| Apple M2 Max with Xcode 27.3 | The ARM host client and optimized Metal device client passed. The four focused clients passed at `-O3` and ran the supported subset at `-O0`. Separate tests in `view_jobs` and `structured_jobs` check that packed prefixes and folds refuse `-O0`. |
| CUDA | All 15 optimized clients cross-compiled for `sm_75` on Linux. This run did not execute them on an NVIDIA GPU. |
| Device diagnostics | All 34 rejection fixtures produced the expected diagnostics from source and package at `-O0` and `-O3`, for 136 checks. |
| Documentation | The strict site build, link checks and style checks passed. The inventory covers 66 pages, 593 exports and 162 examples. |

The NuMax docstring check passed. Across the whole source tree the
docstring checker reported the same 54 argument-name findings as at
`3e934a8`. Those existing findings remain open.
