# Array fusion refactoring plan

**December 25, 2026.** The goal is to define an operation once and
compose it with different sources, consumers and execution strategies.
Keep this work private until the same design works across several
independent workloads. Revisit timing regressions after consolidation.

Start with the readings `[-2, 0, 3, 12, -1]`. Select nonnegative values
and cap each match at seven. The compact result is `[0, 3, 7]`, the first
match is zero, the count is three and the sum is ten. The inclusive scan
over the original positions gives `[0, 0, 3, 10, 10]`. We should be able
to ask any of those questions about a borrowed window, a generated
sequence or a computed view without first building a list.

This plan follows the [seven original experiments](array-fusion.md#implementation-sequence)
and the [contiguous traversal work](iteration.md#borrowed-contiguous-windows).
The starting point is `ec92abe` plus the local comparison and projection
prototype. The phase numbers below belong to this refactoring.

## Implementation progress

**Phase 1 complete.** The [borrowed view](iteration.md#borrowed-contiguous-windows)
owns a single span. Consuming it and recovering its unread suffix retain
the addresses and origins. Computed views still use an owner and an
index. The round-trip test covers all 45 subintervals of an eight-item
list, along with array, nested origin and layout checks. All 152 focused
source and package checks passed. Five device clients passed on a T4
at both optimization levels.

**Phase 2 complete.** The [typed operations](array-fusion.md#comparing-and-projecting-in-one-pass)
replace the comparison and projection switches. The same rule can operate
on a single value or a pack. A test module supplies a new projection
and combines it with two predicates. Three new compile-failure tests
reject an invalid predicate, a type-changing projection and an
incompatible pair of operations. Tail validity is independent of the
predicate, including when a match has a projected value of zero.

All 41 focused cases passed with source and package imports at both
`-O0` and `-O3` on High-RAM Colab. The 164 results cover 76 runtime
checks, 84 expected rejections and four example runs. The T4 client
verified compaction, sum and scan in all four configurations, including
a cap followed by a bit mask. The 128 CPU benchmark runs checked
correctness only. Release qualification and timing comparisons remain
separate.

**Phase 3 complete.** The [positional selection](array-fusion.md#selection-by-input-position)
shares indexed reads with map. Compaction uses the existing ordered
iterator. The pack adapter accepts only selections backed by a span.
The four source families share a scalar reference test. The tests also
cover checked access through changed gather indices, partial consumption,
pairing by match number and early release of a move-only source.

All 46 focused cases passed across source and package imports at
`-O0` and `-O3`. These 184 results cover 84 runtime checks, 96 expected
rejections and four example runs. The 128 CPU benchmark runs checked
correctness only. All five existing T4 clients passed in the four
configurations. A separate local device check also passed in all four.
It selected from a reversed, mapped zip of unequal inputs and checked
257 results and 16 guard slots at each of five thresholds.

**Phase 4 complete.** The [seven consumers](array-fusion.md#choosing-what-to-compute)
share their evaluation rules across scalar indexed reads and packed
span loads. Count, any and all skip projection. Find keeps the value
that passed the test. Total and scan check the exact addition limit
before reading. Compaction on the T4 computes ranks from membership
and projects matches only when writing the output.

The tests trace individual reads and projections, including a division
that requires a positive input. A virtual source with 2³¹ + 1 unsigned
32-bit values exercises early searches beyond the exact addition limit.
Another test rejects a borrowed reduction view used with the wrong owner.

All 48 focused cases passed with source and package imports at `-O0`
and `-O3`. The 192 results include 88 runtime checks, 100 expected
rejections and four example runs. The 128 CPU benchmark runs checked
correctness only. The five T4 clients and the independent selection
check passed in all four configurations. A separate T4 probe counted
projections on 21 inputs with 15 matches. Each configuration made
zero calls while computing ranks and one per match when writing output.

**Phase 5 is next.** Separate execution strategies. Keep the conditions
for reading a pack, handling a short tail, launching a warp and allocating
scratch space local to the implementation that needs them.

## What to preserve

| Existing work | Design decision |
|---|---|
| Exact remaining lengths | Keep the count relative to the current position. Use it for safe allocation. Never infer purity or permission to skip callbacks from a length. |
| Counted traversal | Share the native counted loop across control loops, scans and indexed reductions. |
| Independent views | Keep the domain, storage owner and origins visible. An indexed view can yield an ordered cursor. A stream needs explicit collection before it can support arbitrary reads. |
| Index transformations | Compose slices, reversal, repetition and gathering through the same reindexing mechanism. Preserve bounds checks and the protection against changed gather indices. |
| Composable reductions | Start with `fold_map`, `ProductMonoid`, semigroups and the shared keyed comparison. Preserve earlier values on ties and ordered evaluation for partial orders. |
| Adjacent values and runs | Keep one pending owner in an ordered traversal. Reuse the same run boundary and merge logic for indexed heads and contiguous batches. Preserve the extra read needed to finish a run. |
| Properties | Keep conservative evidence of order, uniqueness and bounds. Current integer profiles own their data to prevent a mutable alias from invalidating the evidence. |
| Contiguous traversal | Keep stable unread storage as an extra capability. Native `Iterator` already covers a forward-only stream. Peeking alone cannot authorize speculative work. |
| CPU SIMD and GPU experiments | Retain the scalar controls, typed integer examples, tail checks, output guards and explicit device launches as references while replacing special cases. |

## Where we are drifting toward ad hoc solutions

### A closed list of operations

The original prototype's `_Rule` switched on six comparisons and four
projections. Both used the same integer type. Adding a projection meant
editing a central switch. Combining two projections risked introducing
more cases for individual combinations.

Represent comparisons and projections as separate, typed Mojo operations.
The operation owns its parameters and evaluation. Use ordinary typed
composition to express a comparison followed by a cap, or a cap followed
by a bit mask. Preserve order because comparing then projecting can
change which values survive compared with projecting first. Use existing
callable machinery where it provides the required guarantees. A thin or
non-raising function alone cannot certify independence or device support.

**Acceptance check.** Add a projection in a test module and compose it
with two existing predicates. No source, terminal, central operator list
or kernel should need a case for that projection.

### A single view owns too many decisions

The original `_Masked` owned the borrowed span, SIMD width, loads, tail
validity, predicate, projection, exact addition limits and seven queries.
Its indexed element was already a pack of `Int64` sum contributions.
Its length counted packs, while `count()` counted matches. Changing a pack
width should never change the meaning of a logical position.

Keep three quantities distinct throughout the implementation.

| Quantity | Example for five readings at width four |
|---|---|
| Logical input positions | Five, including rejected positions |
| Selected values in stable order | Three, including a selected zero |
| Physical packs | Two, including three invalid lanes in the second pack |

Put storage and borrowing in the source, membership in the selection,
and widening and reassociation checks in the consuming reduction.
The traversal strategy owns loading and tail validity. A mask must
exclude invalid lanes even when a comparison accepts the padding value.
Keep the existing exact sum bounds for the integer workloads. A search
should need only its own indexing and comparison guarantees.

**Acceptance check.** Vary the width through 1, 2, 4, 8 and 16. Verify
the same input domain, matches, projections, first result, sums and
prefixes. Include empty, all-rejected, all-accepted and partial packs.
Check signed extrema, unsigned widening and a projection that produces zero.

### Selection requires a particular storage layout

Before Phase 3, `_select` took a concrete `_SpanCursor`. A generated range,
gather, reversed view, zip or mapped view could not use it directly. Before
Phase 1 the integer-only `_IntSpan` and generic span cursor also represented
the same borrow in different ways.

Define selection over independently readable positions. Follow the
separation of [producer, mask and properties in Parrot](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L964-L990).
Preserve the logical positions until a consumer asks for dense output.
For example, taking the first two inputs and then filtering produces
`[0]` in the opening example. Taking the first two matches produces
`[0, 3]`. Zipping two filtered sequences by match number also needs
explicit alignment. Intersecting their masks would answer a different
question.

**Acceptance check.** Use one rule over a partly consumed window, a
generated sequence, a reversed gather with duplicate indices and a
mapped zip. Compare each result with an ordered reference. Prove that
the window preserves its original borrow and that a strided or gathered
view loses the contiguous guarantee.

### Consumers compute values they never request

Before Phase 4, `_SelectionRule.apply` computed both membership and projected
values, even for a consumer that only asked for membership. Skipping the
projection depended on the compiler removing unused work.
[Parrot's masked sum](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L2216-L2245)
illustrates why a rejected position may have no valid projected value.

| Consumer | Work required by its contract |
|---|---|
| Matching count | Test membership. No projection. |
| Any and all | Test membership through the first decisive position. Empty inputs yield false and true respectively. |
| Find | Locate the first match, then project that value once. No match yields `None`. |
| Sum | Combine selected contributions under the required arithmetic and ordering guarantees. |
| Inclusive scan | Carry the accumulator across input positions, preserving the previous result at a rejection. |
| Stable compaction | Find each accepted destination and write its projected value in input order. |

**Acceptance check.** Instrument reads and projections in tests. Count,
any and all must request no projected result. Find must avoid projecting
rejected values. Include a projection whose precondition holds only for
matches. Pure vector operations may evaluate additional lanes only when
that is safe and unobservable. Arbitrary callbacks remain ordered, with
the same captures, first error, short-circuit point and cleanup.

## Target architecture

| Layer | Responsibility |
|---|---|
| Sources | Native ranges, owned lists and arrays, borrowed spans, computed views and device storage retain their native types and lifetimes. |
| Traversal capabilities | An ordered cursor owns progress. Indexed reads require a stable domain. Contiguous reads additionally require an addressable window in pull order. |
| Operations | Compose map, zip, reindexing and selection as typed values. Store lengths, offsets, bounds and operands as runtime data. |
| Preserved properties | Carry only guarantees that follow from the source and each transformation. Forget evidence that cannot be justified. |
| Consumers | Define the result, empty case, evaluation requirements, error behavior, finalization and algebraic laws. |
| Execution strategies | Implement ordered CPU, indexed scalar, CPU SIMD and explicit GPU traversal where the contracts permit. Keep MAX tensors, launches and synchronization at the device boundary. |

Use native compile-time specialization. Avoid a runtime expression graph,
an alternate callback system, an automatic GPU transfer policy or a
second stream hierarchy. A source may support several capabilities.
Check the current view after each adapter. Device compatibility and
permission to reassociate a reduction are separate decisions.

## Implementation sequence

| Phase | Deliverable | Evidence required to finish |
|---|---|---|
| 1. Unify borrowed sources | Generalize the integer span view, share its reads with the contiguous cursor and preserve the unread domain across conversions. Migrate integer consumers. | Lists, arrays, spans, nested origins, empty and partial windows, moves, rejected lifetime escapes and nontrivial elements. Exercise real indexed and ordered consumers. |
| 2. Compose element operations | Replace the closed comparison and projection switches with typed operations. Keep the existing built-ins and migrate both CPU and device uses. | Add a projection without editing consumers. Compose operations and test scalar, SIMD and device evaluation where supported. |
| 3. Separate selection | Keep producer, membership and projected values independent of layout. Provide a scalar reference for eligible indexed views. | Run the same rule across the four source families above. Verify positional and compacted results separately. |
| 4. Generalize consumers | Share search, counting, reduction, scan and compaction semantics. Move arithmetic restrictions to the consumers that need them. | Check evaluation counts, early exits, typed errors, exact sums, stable order, short output rejection and untouched guards. |
| 5. Separate execution strategies | Feed common operation definitions to scalar, contiguous SIMD and GPU traversal. Keep width, batching, warp layout and scratch allocation local to the strategy. | Compare with an independent scalar reference. Check tails, warp boundaries, guard regions, device compilation and allocation behavior. |
| 6. Generalize property propagation | Extend facts only when an operation can prove them and a consumer can exploit them. | Compare the same query with and without evidence. Test aliases, empty inputs, overflow, duplicate indices and order reversal. |
| 7. Consolidate and verify | Migrate remaining callers and remove obsolete paths once their contracts are covered. Review the public boundary separately. | Recheck composition, ownership, origins, errors, code size and compile cost. Then revisit the timing regressions. |

## Completion criteria

- Adding a projection requires no change to existing consumers.
- Adding an indexed source requires no change to existing operations.
- Adding a reduction requires no change to existing sources.
- CPU and GPU share element semantics wherever their execution contracts permit.
- Public ownership, origins, effects, callback ordering, early termination
  and exactly-once destruction remain intact.

Run focused checks as each phase lands. Use locked Mojo 1.3.0 on High-RAM
Colab with at least 40 GiB of host memory. Check source and package
imports at `-O0` and `-O3` with warnings as errors. Use a High-RAM T4
for device work. Keep [verification limits](../contributing/development.md#verification-gates)
and rejection diagnostics intact. Record focused checks separately from
release qualification. Obtain approval before changing public contracts.

## Timing follow-up

Return to the original threshold searches and reductions after the
refactoring. In the prototype, merging masks across the full and partial
load paths introduced conversions in the full-pack loop. Comparing after
the load removed them. Four-lane find, eight-lane all and some sums still
showed timing differences even where the optimized loops matched.

Reproduce the controls on one idle CPU with interleaved builds and
rotated trial order. Include immediate and late decisions, misses,
sparse and dense matches, and short tails. Compare code layout,
generated instructions, compilation time, binary size and allocation
traffic alongside medians and variability. Report GPU computation and
transfers separately. Establish a repeatable cause before changing
dispatch policy.
