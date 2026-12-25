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

**Phase 5 complete.** The [query interface](array-fusion.md#selection-execution-strategies)
separates the seven results from CPU loading, lane order and tail handling.
The T4 client binds the same rules and checks scalar, eight-lane and device
results against independent references. The selection and product kernels
share a [launch plan](array-fusion.md#sizing-device-scratch-space).
The sum needs 33,824 scratch rows for 1,048,576 inputs and allocates
neither a compaction buffer nor a prefix buffer.

A separate allocation probe ran all seven queries on 4,097 inputs with
preallocated outputs. Each of 30 rounds built scalar, four-lane and
eight-lane queries and a launch plan. The Mojo heap counter recorded zero
allocations in the measured loop in all four configurations. A T4 probe
reused one workspace across eight lengths, checking projection counts,
order and output guards each time.

All 192 focused CPU checks passed with source and package imports at
`-O0` and `-O3`. The 128 benchmark runs checked correctness only.
The five T4 clients and the independent selection check passed in all
four configurations. Separate probes also verified direct access to
compaction and scan buffers across a 32-lane warp boundary.

**Phase 6 complete.** An indexed view can now supply [order, uniqueness and
bounds](array-fusion.md#which-facts-survive-a-transformation) for native
`Int` and signed or unsigned 8-, 16- and 32-bit elements. Typed maps
compose the guarantees of their operations. For example, a cap keeps
sorted values in order but can introduce duplicates. Reindexing a
strictly ordered source can tighten the bounds using the number of
positions skipped at either end. Neither rule reads the source.

Frequency queries, gather validation and the selection queries `count`,
`any` and `all` use the [same evidence](array-fusion.md#how-consumers-use-the-evidence).
Read counters check when a query can skip work. The frequency tests
enumerate all 1,093 sequences of length zero through six over −1, 0 and 1.
For each sequence they check the original values, a reversed and clamped
`Int16` view and a bit mask. Five keys and all eight combinations of
retained guarantees must agree with a direct loop.

All 200 focused CPU checks passed across source and package imports at
`-O0` and `-O3`, including 108 expected rejections. The 128 benchmark
runs checked correctness only. A separate source probe checked 26,920
unread suffixes at each optimization level. It gathered up to four
positions from ascending and descending sequences, reversed and clamped
the values, then checked every possible cursor offset against a direct
loop. This included empty suffixes and repeated positions.

All 24 T4 checks passed in the same four configurations. The frequency
client compared clamped inputs with and without the derived guarantees
against an independent histogram. The CPU and device environments
produced identical precompiled packages. All 81 tooling checks passed.

**Phase 7 complete.** The CPU and GPU benchmarks now share their signed threshold
in `masked_inputs.mojo`. The library supplies `_matching(predicate^)`
for any supported predicate that keeps the original values. The two
threshold constructors are gone. The [query module](array-fusion.md#selection-execution-strategies)
owns the exact addition check and the calculation of ranks and widened
summands. The same code runs on a scalar, a CPU pack and a device lane.

Consumers import source types directly from `_sources`. In particular,
adjacent projections and run heads no longer depend on the module that
implements mapping and selection. Integer profiles use the same typed
constructor at every supported width. The tests for projection counts
and early exits now depend only on the query contract. They still
exercise both a move-only source that records reads and borrowed spans.

Keep this interface private. Supplying an independent read, speculating
on a projection and moving a buffer to a device are separate decisions.
The public iterator has no way to infer those permissions from an
ordinary callback. Its ownership, error and evaluation contracts stay
unchanged.

On High-RAM Colab, the 200 focused checks covered 88 runtime cases,
108 expected rejections and four example runs across both import modes
and optimization levels. All passed, including the original diagnostic
markers and time limits. Nine benchmark clients passed 180 correctness
runs with a 1 MiB stack. All 24 T4 checks and 82 tooling tests passed.
The CPU and device environments produced identical precompiled packages.
The Phase 5 allocation probe again measured zero allocations across the
seven queries with preallocated outputs in all four configurations.
These results cover the refactoring. Release qualification is separate.

## Architectural audit after Phase 7

The typed indexed views, operation composition and property proofs already
describe logical work without a CPU pack width or a GPU warp size. The
ordered iterator remains a separate contract because its callbacks may
have effects, consume values and stop early. Query methods in `_queries`
own validation and result semantics. `_masked` supplies scalar and packed
CPU traversal. The device experiment shares the rules and contribution
calculation, then binds device arguments and schedules kernels explicitly.

Three boundaries still need attention before treating the device path as a
general implementation of the same query.

1. Device selection currently imports a benchmark's capacity, guard size
   and operation enumeration. Move reusable device traversal behind a
   private, parameterized library interface. Keep sample generation,
   sentinel checks and timing in the experiment. A shared host launch
   layout belongs in the library because both product reduction and
   selection use it. It describes scratch rows and levels, not the logical
   result or a transfer policy.
2. A query can simplify work using proven membership without reading the
   source. The first implementation used this only for count, any and all.
   Apply the same proof to find, total, scan and compaction. Retain output
   size and exact addition checks before choosing an empty result. The
   proof must come from the current view and predicate, never from a
   mutable alias or an ordinary callback.
3. Equivalent logical requests can still reach different optimization
   paths. For example, the equality counter can use order and uniqueness
   while a positional selection's count uses only a uniform membership
   proof. Preserve the distinction between input positions and match
   ranks. Add local, typed rewrites only when a consumer's laws justify
   them. Do not introduce a central operation switch or a second graph.

The first slice of this follow-up places the shared warp layout in
`iteration._warp_plan` and applies the proven empty-membership decision to
all seven selection queries. A device traversal extracted from the
experiment needs parameterized native storage and typed kernel arguments.
It should reuse the existing rule and query semantics while leaving tensor
layouts, scratch allocation and launches in its device implementation.
Acceptance requires the same rule over scalar, packed and device inputs,
with empty and partial cases, output guards, ownership and origin checks,
and a host-only import graph that does not depend on MAX.

For this first slice, the new empty-selection test passed at `-O0` and
`-O3` on a 51 GiB High-RAM Colab T4 runtime. The T4 selection client
passed at both levels, and the host selection and device product clients
passed at `-O3`. The full package precompiled, its native example ran,
and the packaged property test passed. The strict documentation check
and 83 Python tooling tests passed. This is focused verification of the
new slice, not release qualification.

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

### Separating full packs from the tail

The first Phase 7 build took 292 µs to sum the negative values in
1,048,576 readings at width eight. The original threshold prototype
took 144 µs. The slower version carried a Boolean validity mask
through every iteration, even though this input had no partial pack.
Its inner loop packed comparison results with `vpackssdw`, widened
them with `vpmovzxwd` and shifted the bits before selecting values.
Changing the mask's storage type or clearing missing lanes in a single
loop left the conversions in the sum.

The [CPU traversal](array-fusion.md#cpu-storage-and-lane-order) now
visits two disjoint ranges. The first contains only complete packs.
The second is empty or contains the one short pack. The same code
tests and projects values in both. The compiler can remove all padding
logic from the complete range without knowing anything about the
predicate. This also works when zero passes the predicate, when a
projection is defined only for matches and when `all` needs the first
rejection.

### CPU results

On a High-RAM Colab AMD EPYC 7B12 with Mojo 1.3.0, separating the tail
restored the eight-lane sum to the original prototype's speed. Four-lane
`find` and eight-lane `all` both beat the prototype. The table gives
medians in microseconds for 1,048,576 inputs. The last column covers
the middle half of the 36 Phase 7 measurements.

| Operation | Lanes | Original µs | Phase 6 µs | Phase 7 µs | Phase 7 middle half µs |
|---|---:|---:|---:|---:|---:|
| `find`, no match | 4 | 247.8 | 287.5 | 98.2 | 90.2–105.6 |
| `find`, last input matches | 4 | 247.5 | 288.1 | 93.7 | 88.3–101.9 |
| `any`, no match | 1 | 504.7 | 330.0 | 495.4 | 491.0–508.7 |
| `any`, no match | 8 | 127.6 | 204.2 | 91.6 | 83.0–96.9 |
| `all`, every input passes | 8 | 128.1 | 207.0 | 87.5 | 83.1–95.1 |
| `all`, last input fails | 8 | 123.0 | 207.0 | 93.1 | 87.5–105.5 |
| Count, mixed | 8 | 147.6 | 190.1 | 145.7 | 144.3–151.6 |
| Sum, mixed | 4 | 247.4 | 276.7 | 165.6 | 162.3–168.8 |
| Sum, mixed | 8 | 145.2 | 293.3 | 146.1 | 144.8–150.9 |

An immediate four-lane `find` took 40 ns in all three versions, close
to timer overhead. With 1,048,575 inputs, the eight-lane sum took
145.9 µs. The same width took 160.1 µs for the sparse threshold and
157.1 µs for the dense threshold in `bench_masked`, down from 294.5
and 299.1 µs in Phase 6. For the scan, one lane still won at both
densities. The sparse scan took 674 µs with one lane and 759 µs with
eight.

There are two costs worth tracking. With only 33 inputs, four-lane
`find` on a miss went from 60 to 70 ns and eight-lane `all` on a
full match went from 60 to 91 ns. On a long miss the one-lane
`any` loop gained an extra index calculation and a register move.
That specialization lost its Phase 6 advantage over the prototype.
These tradeoffs support keeping width selection explicit.

### Build cost and code layout

| Client | Phase 6 build | Phase 7 build | Phase 6 executable | Phase 7 executable |
|---|---:|---:|---:|---:|
| `bench_contiguous_terminals` | 5.40 s | 5.35 s | 129,400 bytes | 133,496 bytes |
| `bench_masked` | 4.90 s | 4.94 s | 115,248 bytes | 115,248 bytes |

Each version produced identical binaries in its three fresh builds.
For Phase 7, source and package imports also produced identical
optimized executables for both clients. GNU `size` reported increases of 3,288 and 1,264
bytes in the text columns respectively. The eight-lane sum function in the
first client grew from 653 to 801 bytes. Its complete-pack loop now
compares, masks the original inputs and widens the selected values
directly. Mask conversions remain in the tail. A smaller executable
alone would have missed the difference in the loop that runs most often.

### How to compare the CPU paths

Use the [threshold queries](iteration.md#when-a-wider-comparison-helps)
and [preallocated outputs](array-fusion.md#cpu-timing-by-width) on an
otherwise idle High-RAM Colab CPU. The comparison uses the original
threshold implementation at `ec92abe`, the Phase 6 implementation
and the final traversal. All three run the same checks, including the
device workspace layout check added in Phase 5.

Build each client from source three times with `--Werror -j 2 -O3`
and a fresh `MODULAR_CACHE_DIR` each time. Rotate which version
builds first. Pin execution to one core and run all six permutations
of the three versions. In each process, rotate the starting route
across six trials of each query and four trials of each output
operation. The timer excludes initialization and verification.
Lengths 33, 1,048,575 and 1,048,576 cover short tails, nearly full
tails and exact multiples of every width.

### T4 computation and transfers

For a sparse sum, uploading the input took more than five times as
long as computing the result. Keep inputs on the device across a chain
of operations when possible. Include both transfers in the cost of an
isolated query on host data.

| Operation | Matches | Upload µs | Device µs | Map µs | Round trip µs |
|---|---|---:|---:|---:|---:|
| Sum | Sparse | 372.9 | 71.4 | 11.6 | 456.7 |
| Sum | Dense | 371.5 | 71.4 | 12.1 | 456.6 |
| Compact | Sparse | 377.0 | 150.5 | 359.9 | 887.5 |
| Compact | Dense | 377.8 | 166.2 | 359.2 | 905.7 |
| Scan | Sparse | 373.6 | 160.8 | 687.9 | 1,218.7 |
| Scan | Dense | 376.1 | 159.0 | 687.3 | 1,221.4 |

These are medians from seven additional `-O3` source runs of
`masked_gpu` on a High-RAM Colab Tesla T4. Of 1,048,576 signed
inputs, 32,766 passed the sparse threshold and 1,015,808 passed
the dense one. The [transfer boundaries](array-fusion.md#t4-timing-with-transfers)
include synchronization and mapping the full output buffer. Each
round trip uses the elapsed time for one run before taking the median.
