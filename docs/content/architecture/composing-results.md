# Composing jobs and results

A user who groups the positive readings from a sensor should be able to
reuse the same grouping job on every reading or on the selected ones.
A user who asks for two summaries per group should be able to reuse the
same pair of folds on rows. The input still determines where each
operation runs. A composed operation is device-compatible when its
executed components are device-compatible and its representation
preserves their native guarantees.

This plan starts at `290f69d`. It follows the [sequence work](sequence-composition.md)
and [audit](composition-audit.md). The tables describe the proposed
contracts and the evidence needed to keep each extension. The results
section records what shipped.

## Invariants and acceptance criteria

- Use the existing job wherever the operation already has a meaning.
  Keep ordinary calls, native types, error behavior, origins and completion
  guarantees. Keep the dependency-free core usable without NuMax.
- Keep FP responsible for expressions, algebra and validation. Use native
  Mojo, NuMax and MAX for execution. Reuse the existing traversal, ordered
  tree, fold protocol, view binding and column allocator. Count independent
  loops and kernels as well as public overloads in the final review.
- A borrowed source, seed or column must outlive its last use. Check every
  physical destination, including cross-column overlap, before the first
  write. Never copy to another context or recover from a device error by
  rerunning on the CPU. Preserve Python-free execution.
- Distinguish a complete resident answer, a queued launch, a host scalar
  and a host size needed for allocation. A second launch can be cheaper
  than duplicating a collective. Document allocation and waits even when
  callers see one expression.
- Qualify the smallest reusable implementation first. A feature needs
  real callers, correct boundary cases and successful source and package
  tests. When the representation cannot preserve a contract, try an
  explicit native boundary and record the remaining restriction.

## Binding a selected sequence

| Pass | Decision and implementation | Evidence |
|---|---|---|
| 422 | Inventory the consumers of a bound view and of an owned tensor. Keep slot zero for matches and subsequent inputs in their original slots. | Compare the existing scoped position path with a completed selection. Check zero, full, partial and strided membership. |
| 423 | Keep natural array jobs on the scoped view. For a job needing its own input owner, bind once and delegate to its existing invocation. Infer the result from that invocation, including optional, Boolean and tuple results. | Exercise endpoints, membership, extrema, conditional search, optional reduction, cuts and partition. A protected projection must never see a miss. |
| 424 | Use the same boundary for nested selections, runs, grouping and expansion. Keep each temporary alive through completion. | Compare with explicit two-step execution. Check empty matches, second slots, invalid downstream domains and mixed contexts. |
| 425 | Give compacted seeded scans an explicit seed boundary. Keep the existing optional-input scan over original positions. | Compare seed validation, empty rows, reverse scans and emitted lengths. A scan of selected items must never emit for a miss. |
| 426 | Inspect specializations and remove redundant adapters. Document which paths allocate values, positions or neither. | In particular, an ordinary downstream slice must still be able to skip unused projections. |

## Product values and destinations

| Pass | Decision and implementation | Evidence |
|---|---|---|
| 427 | Reuse the existing fold result form and recursive field allocator for scalar leaves and pairs. Probe native tuple decomposition at a callback boundary and separately at a known branch boundary. | Generic callers unpack asymmetric nested results with different dtypes. Refuse non-scalar leaves and retain existing pair inference. |
| 428 | Use the same result form for grouped folds, expansions, maps and forks where it is available. | Exercise a nested fold, repeated keys and empty output. Preserve first-seen order and per-branch early stopping. |
| 429 | Lend disjoint destination columns to the existing writer, using independent origins. Start with typed dense results. | Test shape, dtype, context, input overlap and mutual overlap. A bad last column must leave earlier columns untouched. |
| 430 | Compare product scan state, emissions, reduction scratch and final results. Admit larger products only when all reads, writes and seed validations remain typed. | Check a reverse scan, an empty seed domain and multilevel prefix propagation. No untyped tuple serialization. |

## Segments

| Pass | Decision and implementation | Evidence |
|---|---|---|
| 431 | Derive consecutive runs and grouped intervals from the same checked boundary representation. Reuse the range fold for every group. | Compare first-seen keys, duplicate keys across sort blocks, stable ties, short-circuiting and zero groups. |
| 432 | Check which key values have a common total ordering and equality in the pinned host and GPU sort. Keep unsupported key contracts explicit. | Include duplicates and signed zero before widening a numeric key domain. Exclude unordered keys unless the API defines their equality. |
| 433 | Express sized expansion through the existing prefix, owner lookup and projection. Check the relationship between run boundaries, lengths and emitted positions. | Use zero-size segments at block boundaries, all-zero output, negative size and overflow. Compare a runs-to-values round trip. |
| 434 | Determine whether arbitrary ragged results have an owned native representation with a meaningful next consumer. | Keep allocation, unsized iteration, single-use callbacks and mutation outside parallel indexed jobs. Record any missing representation. |

## Coordinates and statistics

| Pass | Decision and implementation | Evidence |
|---|---|---|
| 435 | Factor a contiguous shape about the chosen axis into outer extent, width and inner stride. Use this to map sequence coordinates back to original flat positions. | Check a nonsquare matrix and all axes of a rank-three tensor. Distinguish zero width from zero sequences. Reject out-of-range axes before launch. |
| 436 | Reuse the coordinate order for folds and ordered totals. Carry the input layout separately for shape-preserving prefix and scan outputs. | Verify original indices, reverse order and empty identities. Compare reductions with explicit row-major reference values. |
| 437 | Derive explicit permutations from the native shape and validated order. Check upstream reshape and transpose support first. | Check an inverse permutation, repeated axes, equal dimensions, rank mismatch, empty extents and a mapped producer. |
| 438 | Share retained-coordinate indexing between axis broadcasts and axis consumers. Keep ordinary zips strict. | Check leading, middle and trailing axes, singleton extents and equal element counts with incompatible shapes. |
| 439 | Adapt higher-rank statistics to the existing NuMax row reduction when a checked reshaping suffices. Use neutral contributions for guarded sums and products. | Verify a missing value never reaches a partial projection. Test all-miss slices, infinities and the existing Metal restrictions. |
| 440 | Check guarded extrema, means and variance against native count, empty, correction and rounding semantics. | Never pad a mean with zeros or change its divisor. Require native stable statistics or preserve the restriction. |

## Resident results

| Pass | Decision and implementation | Evidence |
|---|---|---|
| 441 | Reuse the existing ordered destination for resident totals and Boolean flags. Keep ordinary scalar reads explicit at the original boundary. | Consume a one-element result with an ordinary singleton broadcast. Check empty identities and mixed placement. |
| 442 | Represent absence with a separate flag. Share winner selection, ordering and projection with ordinary queries. Do not reserve a payload as a sentinel. | Test missing values, present zero, first and last, ties, guarded projections and empty vectors. The new resident path must avoid reading the answer on the host. |
| 443 | Audit size discovery and queued work. Identify calls that require a completed answer or a read for exact allocation. | Keep existing lifetime and completion contracts. Check that host decisions do not depend on resident answer values. |

## Parallel folds and integration

| Pass | Decision and implementation | Evidence |
|---|---|---|
| 444 | Match the explicit parallel witness to the actual underlying consumer, through transformations and products. Reuse the existing product algebra. | Reject mismatched witnesses, early limits, arbitrary updates and raising stages. Never infer associativity from the result type. |
| 445 | Reuse the ordered tree with typed product scratch and one finalization per row. Preserve ordinary ordered folds by default. | Compare mixed native dtypes, noncommuting components, filtered terms, empty identities, final maps and multiple levels. |
| 446 | Review the combined implementation and remove duplicate control paths. Update the API inventory, reference, examples and audit. | Check host and tensor callers, compiler diagnostics, ownership, docstrings, strict site and tools. |
| 447 | Qualify one integrated revision. Build Linux packages, run native clients without Python, cross-compile for CUDA and run one available Apple GPU. | Record CPU, Metal optimization levels and CUDA compilation separately. Note any unavailable execution target. |

## Results

Implementation evidence follows the pass numbers above.
