# Array fusion refactoring plan

**December 25, 2026.** The goal is to define an operation once and
compose it with different sources, consumers and execution strategies.
Keep this work private until the same design works across several
independent workloads. All sixteen phases are complete. The
[performance review](#phase-12) led to changes in how the ordered
driver [passes callbacks](#phase-13), [advances cursors](#phase-14)
and [stops a search](#phase-15). [Manual pulls](#phase-16) now expose
more callbacks to the consuming loop. Release qualification remains
separate.

The [architecture consolidation plan](architecture-consolidation.md) organizes
the December 26 audits into the next implementation sequence. It covers
capability boundaries, counting, selection types, reusable device execution
and reproducible verification.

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
threshold constructors are gone. This phase consolidated the exact
addition check and the calculation of ranks and widened summands.
The same calculation runs on a scalar, a CPU pack and a device lane.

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

The audit identified three gaps in how the two backends share a query.

1. Device selection imported a benchmark's capacity, guard size
   and operation enumeration. Move reusable device traversal behind a
   private, parameterized library interface. Keep sample generation,
   sentinel checks and timing in the experiment. A shared host launch
   layout belongs in the library because both product reduction and
   selection use it. Its responsibility ends at scratch rows and levels.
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

The first change after the audit placed the shared warp layout in
`iteration._warp_plan` and applied the proven empty-membership decision
to all seven CPU selection queries.

For this first slice, the new empty-selection test passed at `-O0` and
`-O3` on a 51 GiB High-RAM Colab T4 runtime. The T4 selection client
passed at both levels, and the host selection and device product clients
passed at `-O3`. The full package precompiled, its native example ran,
and the packaged property test passed. The strict documentation check
passed. Of 83 Python tooling tests, 82 passed and one Linux process
accounting test was skipped on macOS.

### Phase 8. Independent GPU backend

The optional `_fp_gpu.selection` package now owns the kernels and
[workspace](array-fusion.md#sizing-device-scratch-space). It depends on
the shared query and element rules, the warp layout and MAX. The host
package can be built alone. The benchmark supplies its own sizes and
guard regions and checks results against a direct loop.

For a scan of 33 positions, the workspace needs 35 scratch slots, 33
output slots and one scalar answer. A client can reserve more storage
and reuse it for shorter inputs. The active length determines which
positions the backend reads and writes. Each enqueue validates the
length and every required buffer before submitting work. Only the
caller copies inputs, chooses a device and waits for the results.

**Phase 8 complete.** On High-RAM Colab with Mojo 1.3.0, the CPU and
T4 produced byte-identical host packages. The device package compiled
against the precompiled host package without benchmark imports. Each
client passed with source and package imports at `-O0` and `-O3`,
with warnings treated as errors and a 1 MiB execution stack.

| Focused check | Result |
|---|---|
| CPU selection benchmark, consumer tests and property tests | 12 of 12 runs passed |
| T4 selection benchmark with guarded buffers and independent references | 4 of 4 runs passed |
| Standalone T4 workspace test with signed and unsigned 8-, 16- and 32-bit elements | 4 of 4 runs passed |
| Linux tooling tests, including the package dependency checks | 84 of 84 passed |

The standalone test reuses capacities of 1, 32, 33 and 1,025. It also
checks that invalid lengths and short buffers leave the answer, scratch
and output unchanged. These checks cover the backend extraction.
Release qualification remains separate.

### Phase 9. Shared logical planning

The [selection plan](array-fusion.md#selection-execution-strategies)
answers two questions before traversal. Must the consumer read any
inputs? Which output positions must it write? A scalar query, a packed
query and a GPU submission use the same rules. CPU loads, warp levels
and scratch storage stay in their respective backends.

For example, consider 33 inputs and the predicate `min(x, cap) > 7`.
With a cap of seven, the predicate fails for every possible input.
The result still depends on which operation the caller requested.

| Request | Scalar answer | Vector capacity required | Vector writes |
|---|---:|---:|---|
| Total | 0 | 0 | None |
| Inclusive scan | 0 | 33 | Zero the first 33 slots |
| Stable compaction | 0 | 33 | None |

With a cap of eight the rule alone leaves the answer open. A CPU query
may have tighter bounds from an owned profile. A mutable device buffer
can change between submissions, so the host rebuilds the rule from the
current operands and uses only the element type's bounds. The device
still checks the input, answer, scratch and vector extents before any
write. The caller handles zero-length inputs outside the device launch.

[Parrot's properties](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L103-L143)
describe guarantees supplied by an expression. Its
[sum](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L2216-L2245)
uses a known zero domain to avoid a reduction.
[JAX tracing](https://docs.jax.dev/en/latest/aot.html) separates static
values from dynamic arguments described by shape and dtype. Here the
rule type specializes the code while changing a scalar operand can
change the plan at submission time. This keeps the decision local to
the typed operation without building another expression graph.

**Phase 9 complete.** High-RAM Colab checks used Mojo 1.3.0, source
and package imports, `-O0` and `-O3`, warnings as errors and a 1 MiB
execution stack. All 20 CPU and eight T4 runs passed. All 36 negative
compilations produced the expected diagnostics. The two environments
produced byte-identical host packages. All 85 Linux tooling tests passed,
including the checks that keep storage and traversal out of planning.

The five-element CPU test recorded zero reads when the cap proved a
miss and five reads per reduction when the cap left the answer open.
The T4 test reused the same workspace for a proven miss, a miss that
required traversal, a hit and another proven miss. Only the two proven
misses left every scratch slot intact. The test checked both exact
and oversized buffers. These checks establish correctness. Timing
comparisons and release qualification remain separate.

### Phase 10. Simplifying typed operations

A direct frequency query and a selection count now ask the same
indexed consumer to count an [integer interval or its complement](array-fusion.md#simplifying-integer-tests).
The logical plan carries the test and the current source guarantees.
The indexed consumer owns the search, including its read budget.
When it declines, each caller retains its existing linear traversal.

The operation that knows a transformation's laws also knows how to
move a test back across it. For example, counting `min(x, 7) == 7`
means counting all original values at least seven. A unique source
can contain many such values. Counting `min(x, 7) == 4` means counting
one key, so the same uniqueness evidence permits stopping on a hit.
Neither rewrite changes which values a later projection receives.
The device workspace continues to use only facts available on the
current submission. A mutable buffer supplies no ordering guarantee.

The read-count tests compare both query forms on 1,024 inputs with
each combination of ordering, uniqueness and bounds enabled or erased.

| Available evidence | Reads to count a key |
|---|---:|
| Bounds exclude the key | 0 |
| Ascending order, including runs of four duplicates | At most 23 |
| Only uniqueness, with the hit at position 50 | 51 |
| No usable evidence | 1,024 |

The tests also cover descending runs, keys at both integer limits,
both groupings of a three-operation composition, and a test-defined
`Between` predicate. A partial projection checks that the scan preserves
input positions while compaction assigns dense ranks. Neither count
nor planning invokes that projection.

**Phase 10 complete.** On High-RAM Colab with Mojo 1.3.0 all 32 CPU
runs and 12 T4 runs passed, covering source and package imports at
`-O0` and `-O3` with warnings as errors and a 1 MiB execution stack.
The host packages were byte-identical. All 48 selection and profile
rejections matched their expected diagnostics and all 85 Linux tooling
tests passed.

The Phase 5 allocation probe also counted a capped equality on an
owned, sorted profile of 4,097 elements. It changed the cap and key
on each of 30 rounds. The Mojo heap counter recorded zero allocations
in the measured loop in all four configurations. The read counts and
allocation checks establish how much work the planner can avoid.
[Phase 12](#phase-12) compares the cost of preparing and using that evidence.

### Phase 11. Selecting a CPU traversal

The private [CPU policy](array-fusion.md#choosing-a-cpu-traversal) runs
after logical simplification. The same query can use an indexed search
for a count, a packed reduction for a total and a scalar carry for a
scan. All three borrow the same source. The policy owns the choice.
The existing traversal code owns the loops, padding and projection
guards. Explicit scalar, packed and device calls remain available.

The calibration used the Phase 10 package on one pinned AMD EPYC 7B12
core at `-O3` with stable Mojo 1.3.0. These are median nanoseconds for
`any` on an `Int32` window with no match. Each row covers 51 trials per
width, rotating the order of the methods. Short timings are close to
the clock's resolution.

| Inputs | One lane | Four lanes | Eight lanes | Automatic choice |
|---:|---:|---:|---:|---:|
| 64 | 51 | 40 | 40 | 1 |
| 128 | 70 | 50 | 40 | 8 |
| 129 | 70 | 80 | 100 | 1 |
| 257 | 110 | 91 | 110 | 8 |
| 512 | 190 | 90 | 80 | 8 |
| 513 | 200 | 140 | 130 | 8 |

The extra input at 129 requires a padded pack. At 257 the eight-lane
time was level with scalar search. A follow-up run of the integrated
client compared a 256-input cutoff for short tails against the initial
512-input cutoff. For 511 inputs the automatic sum fell from 351 to
160 ns. The policy now uses eight lanes from 256 inputs, or from 128
when there is no tail. Four lanes can still win at intermediate lengths.
Input density and the position of a first hit remain unknown until
execution.

On 1,048,576 mixed inputs, counting took 123.3 µs with four lanes and
146.3 µs with eight. Summing took 166.6 µs with four and 144.6 µs
with eight. The sparse scan took 675.2 µs with one lane and 755.2 µs
with eight. These measurements informed the initial choices. Both
`bench_contiguous_terminals` and `bench_masked` now include width code
`-2` for automatic execution alongside every earlier control.

The count result changed in the integrated client. Over six rounds
of 11 samples at 1,048,576 inputs, the median of the round medians was
172.1 µs for four lanes and 148.2 µs for eight. A second build using
eight lanes for both search and count reduced the automatic count
from 169.5 to 149.3 µs. At 1,048,575 inputs it fell from 178.6 to
147.4 µs. These comparisons motivate sharing the width for membership
queries. They do not establish an optimal width for every machine.

The first version of the shared loader routed one-lane compaction
through an indexed element read. On sparse input this changed the
one-lane time from about 0.43 to 1.35 ms. Using the same contiguous
load for every complete pack, including width one, restored it to
0.41 ms. Only the incomplete tail needs individual checked reads.

The final package repeated the comparison on the same pinned core.
These medians in microseconds cover six rounds of 11 samples on
1,048,576 inputs. The first three rows require visiting the entire
window. Searches that stop immediately have different costs.

| Query | Direct loop | One lane | Eight lanes | Automatic |
|---|---:|---:|---:|---:|
| Find, no match | 336.8 | 341.3 | 101.1 | 101.4 |
| Any, no match | 364.1 | 369.3 | 97.5 | 91.0 |
| All, every item passes | 367.8 | 388.7 | 96.4 | 91.6 |
| Count, mixed | 537.2 | 537.7 | 151.1 | 151.0 |
| Sum, mixed | 658.1 | 662.0 | 150.4 | 152.9 |

**Phase 11 complete.** On High-RAM Colab with Mojo 1.3.0, all 64 CPU
and 12 T4 runs passed with source and package imports at `-O0` and
`-O3`, warnings as errors and a 1 MiB execution stack. The CPU and
device environments produced identical host packages. The two CPU
timing clients produced identical optimized executables in both import
modes. All 80 expected rejections and 86 Linux tooling tests passed.
The allocation probe recorded zero allocations in the measured loop
in all four configurations, including automatic queries over a borrowed
window and repeated counts over an owned profile.

The tests record actual load widths on both sides of the cutoffs.
They check scalar fallback on reversed storage, partial projections
and uncalibrated types. They also check ordered callback errors and
reject attempts to pass a cursor directly to the selector or let a
borrowed query outlive its storage.

### Phase 12. Performance after consolidation { #phase-12 }

**The largest gap in this review was in the ordered iterator driver.**
When two source types share the same compiled callback, collecting a
mapped scan of zipped ranges took 11.01 ms. Compiling the same pipeline
alone took 1.67 ms. Both reserved exactly one result buffer. This
behavior predates the planner changes in Phases 8–11.

The [measurements](array-fusion-review-measurements.json) compare
`006ce92` with the working tree after Phase 11. They include per-process
times, build records, file hashes and controls. All timings used Mojo
1.3.0 (`421b1046`), Linux x86-64, `--Werror -j 2 -O3` on High-RAM
Colab. CPU processes ran one at a time on core 0 of an AMD EPYC 7B12,
with no concurrent builds. Each of nine shuffled rounds ran 23 clients
or build variants. Each [paired benchmark](../contributing/benchmarks.md#runtime-benchmarks)
checked the answer at warmup and in nine alternating pairs. Tables
report medians of process medians. The middle half runs from the third
through the seventh sorted value. Ratios divide the library median by
the corresponding direct loop median.

#### The original four workloads

Times are in microseconds. The last column uses the precompiled host
package. The List control forces a real search over 1,048,576 values.

| Workload | Direct | Source | Source middle half | Ratio | Package ratio |
|---|---:|---:|---:|---:|---:|
| `map_find`, range | 122.27 | 0.03 | 0.03–0.03 | Loop eliminated | Loop eliminated |
| `map_find`, last List element | 1,651.41 | 1,974.60 | 1,970.31–1,986.18 | 1.20× | 1.20× |
| `filtered_zip_sum` | 431.64 | 428.04 | 426.85–432.54 | 0.99× | 0.99× |
| `array_map` | 815.84 | 916.06 | 910.59–924.09 | 1.12× | 1.19× |
| `map_collect` | 213.62 | 254.57 | 253.08–259.53 | 1.19× | 1.18× |

The linked range search has no backward jump on the library side.
The [List control](performance.md#mapping-and-filtered-zip-on-december-23-2026)
keeps a loop and one call to the same non-inlined predicate on both
sides. The filtered zip has no calls in either function. This result
depends on the inputs. In the [zip experiment](../contributing/benchmarks.md#isolate-the-cost-of-filtered-zip),
the same dense and sparse predicates over Lists took 1,471 µs with
`zip_with(...).sum()` and 816 µs directly. Switching to manual
`zip_with` iteration took 2,097 µs.

Both Array functions use vector multiplies on batches of 128 integers.
The library function occupies 1,464 bytes versus 539 and contains 40
`vmovdqu` instructions versus 16. These are static counts. The List
collector has an extra capacity check in its append loop. Reversing
the order of the 14 benchmark cases in a separate build left the
Array and List ratios at 1.12× and 1.19× over ten alternating rounds.

Moving an owning Array cursor is a separate cost. With 128-element
batches in `bench_array_cursor`, asking for the first value took 549 µs
through the buffered cursor and 58 µs through the direct terminal.
The private indexed reader took 57 µs on the same trivial integers.
The [Array ownership constraints](array-fusion.md#first-end-to-end-experiment)
still apply to elements that require destruction.

#### List growth and callback dispatch

The [remaining length benchmark](../contributing/benchmarks.md#separate-list-growth-from-callback-costs)
zips unequal ranges, maps each pair, takes a running XOR and collects
the initial value and all subsequent snapshots. One source reports its
length. The other hides that fact while preserving its pulls. Each
measurement includes the checksum. The final experiment shuffled six
executables per round, covering three builds in both import modes.
Times are in milliseconds.

| Length | Source types in binary | Direct | Source | Source middle half | Package |
|---|---|---:|---:|---:|---:|
| Exact | Both | 1.269 | 11.012 | 11.001–11.036 | 11.016 |
| Exact | Exact only | 1.265 | 1.667 | 1.664–1.670 | 1.667 |
| Hidden | Both | 1.351 | 14.223 | 14.079–14.441 | 14.195 |
| Hidden | Hidden only | 1.328 | 5.304 | 5.211–5.420 | 5.232 |

In the shared executable both pair loops call the same closure from
`_drive_stage`. Disassembly shows three indirect calls inside that
closure, for combining, mapping and updating the carry. In each
isolated build the loop contains the arithmetic directly. The checks
for List growth remain. The benchmark switch changes which clients
Mojo compiles. It leaves traversal, callbacks and allocation policy
alone. The experiment establishes sensitivity to sharing. It cannot
assign the entire difference to the cost of three calls.

The [heap probe](../contributing/benchmarks.md#separate-list-growth-from-callback-costs)
measured one invocation per case at seed 17. All four combinations of
optimization level and import mode gave the same counts and checksums.
All allocations were freed within the measured call.

| Workload | Mojo allocations | Bytes requested |
|---|---:|---:|
| Range search, filtered zip and Array map, each side | 0 | 0 |
| Map and collect 262,144 integers, each side | 1 | 2,097,152 |
| Collect 1,048,577 snapshots, direct or exact | 1 | 8,388,616 |
| Collect the same snapshots with length hidden | 22 | 33,554,424 |

The Phase 11 selection probe again counted zero allocations across
30 rounds with preallocated outputs. Exact lengths are useful for
reservation even when the driver retains indirect calls.

#### Choosing the traversal

The remaining comparisons give three reasons to keep planning separate
from execution.

* **Callback representation matters.** The original `filter_map_sum`
  took 978 µs versus 489 µs for a direct predicate and projection.
  With [the same Optional callback](performance.md#selection-callbacks),
  both paths took 884 µs. For `scan_left`, the method and free sum took
  647 and 651 µs, close to the direct 654 µs. Manual iteration took
  834 µs. Taking the initial snapshot separately brought it to 649 µs.
* **Independent reads can repeat work.** Summing paired ranges with
  indexed reads took 489 µs versus 654 µs directly. For runs of
  seven items the ordered reduction took 2.52 ms, the direct loop
  3.06 ms and the indexed head calculation 7.30 ms. Each candidate
  head checks the previous key. Each actual head also walks its run.
  Generating these keys involves integer division. Keep the ordered
  reduction available even for sources with independent reads.
* **Evidence has a preparation cost.** Profiling an owned ordered List
  took 1.35 ms, plus 0.67 ms if a copy was needed. One direct equality
  count took 0.57 ms. For 32 queries the direct loop took 17.28 ms
  and the profiled queries took 0.018 ms after preparation. A single
  query gives little reason to build the profile.

The private CPU selector used a borrowed window of 1,048,576 signed
32-bit values. Seven rotating trials per process compared the same
threshold on the same storage. Times are in microseconds.

| Operation | Direct | Ordered callback | Automatic | Automatic middle half |
|---|---:|---:|---:|---:|
| Find, no match | 330.6 | 1,477.9 | 106.1 | 94.3–115.4 |
| Any, no match | 332.0 | 1,581.1 | 95.1 | 93.3–98.5 |
| All, every item passes | 340.4 | 1,582.6 | 101.5 | 94.5–107.6 |
| Count, mixed | 536.0 | 1,310.5 | 150.2 | 147.8–150.7 |
| Sum, mixed | 660.9 | 1,314.5 | 148.9 | 147.7–153.4 |

The automatic sum compares, masks, widens and adds each complete
eight-lane pack. Mask conversion remains in the tail. These gains
require a typed rule and eligible storage. An arbitrary callback may
have effects and an iterator may stop on the first match.

**One explicit width regressed.** Compacting 1,015,808 matches at
width one took 538 µs on `006ce92` and 701 µs on the current tree.
Nine extra rounds reproduced the difference at 547 and 699 µs.
Omitting the automatic route from the current benchmark still gave
700 µs. Both inner loops have the same instruction sequence with
different register assignments. The cause remains open. In that
second comparison width eight took 285 and 283 µs respectively,
and automatic selection took 274 µs. Keep the one-lane control for
inputs that lack a wider implementation.

#### Cost of device transfers

On a High-RAM Colab Tesla T4 the optimized source and package clients
were byte-identical. Eight rounds alternated which ran first. These
are medians in microseconds across 16 processes. The CPU column uses
the automatic strategy in `bench_masked` with five trials per process.
The two machines have different hardware. The comparison describes
the measured paths on those hosts.

| Operation | Matches | CPU | Upload | Device | Map | GPU round trip |
|---|---:|---:|---:|---:|---:|---:|
| Sum | 32,766 | 185 | 358 | 68 | 11 | 439 |
| Sum | 1,015,808 | 180 | 357 | 68 | 11 | 437 |
| Compact | 32,766 | 210 | 362 | 148 | 340 | 850 |
| Compact | 1,015,808 | 295 | 362 | 163 | 341 | 865 |
| Scan | 32,766 | 686 | 360 | 158 | 660 | 1,178 |
| Scan | 1,015,808 | 688 | 360 | 157 | 661 | 1,177 |

The [transfer measurements](array-fusion.md#t4-timing-with-transfers)
exclude allocation and verification. They include synchronization
and mapping the full output buffer. Each round trip sums the three
intervals before taking the median. Device computation won all six
comparisons with resident data. Uploading and reading back the result
cost more than the CPU operation in every case. Keep transfers explicit.

#### Cold builds and verification

Each cell for build time is the median of three serial builds with a
fresh compiler cache. The [compilation tool](../contributing/benchmarks.md#measuring-compile-time)
enforced a 180-second timeout and 4 GiB process-tree budget. The order
rotated between baseline source, current source and current package.
Package times exclude precompilation. Sizes are bytes in the linked
ELF `.text` section, measured with `objcopy`.

| Client | Baseline | Source | Package | Baseline bytes | Source bytes |
|---|---:|---:|---:|---:|---:|
| `bench_fusion` | 6.90 s | 6.90 s | 5.81 s | 62,341 | 62,341 |
| `bench_contiguous_terminals` | 5.57 s | 5.92 s | 5.47 s | 53,249 | 57,857 |
| `bench_masked` | 5.12 s | 5.36 s | 5.29 s | 59,930 | 66,080 |

The last two clients gained the automatic route. These figures include
the cost of compiling and retaining another strategy alongside the
explicit widths. The largest native timer peak was 360.3 MiB. Of 13
unchanged clients, 11 had byte-identical `.text` between baseline
and current source, including `bench_fusion` and the original
`bench_remaining`. The other two were the view and property benchmarks.
In nine extra rounds, gather took 7.49 and 7.48 ms respectively on the
two revisions. Profiling took 1.35 ms on each.

All 27 cold builds and the 69 focused CPU checks passed, including
source and package imports at `-O0` and `-O3`. All four T4 configurations
passed. The new benchmark switch passed 48 more checks at lengths
0, 1, 7 and 4,097, plus nine optimized rounds at full size. The heap
probe passed again in all four configurations. This review leaves
public contracts and qualification limits unchanged. Full release
qualification remains separate.

### Phase 13. Specializing ordered traversal callbacks { #phase-13 }

**Compiling a second source type no longer leaves three indirect calls
per pair in the measured collector.** Both versions of the pipeline
now contain the arithmetic in the source loop. This helps the shared
executable substantially. It also makes some previously efficient
loops slower.

The [ordered driver](iteration.md#resuming-prefixes-and-scans) borrows
the callback and passes a nested function, `step`, to the source.
Inlining `_drive_stage` alone left that function available for sharing
between loops. Marking `step` itself with `@inline(.always)` lets each
loop see the callbacks it forwards to. Maps, filters, prefixes and scans
all use this boundary. User functions keep their own inlining policy.
The [borrowed callback boundary](iteration.md#consuming-arrays-and-borrowed-callbacks)
that protects writes to captures stays in place.

#### Shared and isolated collectors

The [measurements](ordered-stage-measurements.json) compare the Phase 12
working tree with the change to `adapters.mojo` on the same High-RAM
Colab CPU. Both builds used the same clients, Mojo 1.3.0 (`421b1046`)
and `--Werror -O3 -j 2`. Each of nine shuffled rounds ran 24 executables
serially on core 0 of an AMD EPYC 7B12. The
[collector](../contributing/benchmarks.md#separate-list-growth-from-callback-costs)
checked all 1,048,577 snapshots before timing nine alternating pairs
with checksums. Times are medians of process medians in milliseconds.
The middle half spans the third to seventh sorted result. Direct and
package times come from the Phase 13 builds.

| Length | Source types in binary | Before | After | After middle half | Direct | Package |
|---|---|---:|---:|---:|---:|---:|
| Exact | Both | 12.061 | 2.510 | 2.472–2.663 | 1.420 | 2.542 |
| Exact | Exact only | 1.797 | 2.778 | 2.520–2.918 | 1.714 | 2.493 |
| Hidden | Both | 17.036 | 7.606 | 7.049–8.095 | 1.889 | 7.849 |
| Hidden | Hidden only | 6.805 | 7.344 | 6.924–7.404 | 1.858 | 6.973 |

The shared loops used to call the same function at `0x9910` in the
baseline executable. It called the combine, map and scan functions
indirectly. In the new source and package builds neither loop calls
that function or dispatches indirectly. The heap probe gave identical
results throughout. Exact reservation allocated once and requested
8,388,616 bytes. With the length hidden, List growth still required
22 allocations and 33,554,424 bytes.

**The isolated exact case regressed by 55%.** Its original loop already
inlined the arithmetic. The new shared and isolated exact loops both
compute two conditional increments for the source cursors. The earlier
isolated loop could increment one cursor unconditionally and keep both
limits in registers. The new loop reads one limit from the stack.
These differences identify where to investigate the remaining cost.

#### Other ordered pipelines

The same rounds exercised prefixes, scans, filters and zip. These
selected process medians are in microseconds. The
[full results](ordered-stage-measurements.json) include all 21 stateful
cases and all five traversal routes for each of 16 zip inputs.

| Pipeline | Before | After | Package | Direct |
|---|---:|---:|---:|---:|
| Filter, take while, map and sum | 384 | 501 | 523 | 563 |
| Dense filter, map and sum scan outputs | 853 | 934 | 934 | 805 |
| Sparse filter, map and sum scan outputs | 787 | 845 | 849 | 981 |
| Sparse filter, map and pull scan outputs | 735 | 574 | 573 | 988 |
| Map and visit each scan snapshot | 792 | 655 | 656 | 710 |
| Map, filter-map and sum scan outputs | 1,096 | 1,091 | 1,101 | 1,050 |

The filtered `take_while` loop now multiplies inside the loop. Previously
it multiplied once and advanced by addition. The last row is a separate
control with no zip or List. Its linked `.text` was identical across
all three builds. The source builds of `bench_fusion` and
`bench_selection` also retained identical `.text` across the change.
Small timing differences in these controls do not establish a speedup.

#### Build cost and checks

For the shared collector, linked `.text` shrank from 35,749 to 34,549
bytes. The entire executable shrank from 103,016 to 78,512 bytes.
Three fresh-cache builds per mode took a median of 6.02 s before,
5.92 s after and 5.96 s with the precompiled package. The highest
peak was 329.8 MiB under the same 4 GiB and 180-second limits.

The new regression test exercises two right sources, different pair
functions and a mutable projection. A consumer raises a typed error
after the first updated carry. Resuming delivers the remaining snapshots
once and keeps the unmatched final left pull out of the projection.
All 96 positive checks and 48 expected rejections passed with source
and package imports at `-O0` and `-O3`. The 86 tooling tests passed.
This CPU change leaves the planner, device implementation, public
contracts and qualification limits unchanged.

### Phase 14. Advancing ordered cursors { #phase-14 }

**The exact-length collector now takes 1.41 ms with both source types
in the executable and 1.44 ms in isolation.** Each is within 6% of its
direct loop. A filtered `take_while` pipeline also recovered its earlier
speed. Filtering just the left side of a zip became slower.

The [ordered cursor](iteration.md#advancing-an-ordered-cursor) has two
independent questions to answer before a pull.

- **Can the source prove it is empty without running user code?**
  `_range_exhausted` recognizes the two native unit-step range cursors.
  A length hint from an arbitrary stream cannot answer this question.
- **Does this loop benefit from checking before it advances?**
  A resumable request needs the cursor positioned for the next call.
  A filter, filter-map or dropping prefix can skip candidates and continue.
  These loops check a native range at the top. The selection flag describes
  the stage immediately reading the cursor. It does not change how upstream
  adapters handle a pause. A one-to-one consuming map keeps its ordinary
  pull loop.

Checking every loop in a trial prevented Mojo from eliminating the
range search in `map_find` and slowed `map_collect`. The selected rule
preserves that optimization. The independent last-element List search
retained identical machine code and took 2.00 ms before and after.

`_Pairs` asks `_next_owned` for each item in order. The helper recovers
the element's `Deinitable` guarantee before the next pull can fail.
Mojo can now drop an unmatched left value directly. This removes the
temporary Optional and its unchecked extraction. A short right input
still consumes the final unmatched left item. The loop never uses the
pair count to skip an observable pull.

#### Collection and allocation

The [measurements](cursor-advancement-measurements.json) compare the
Phase 13 working tree and Phase 14 on one High-RAM Colab AMD EPYC 7B12
running Linux x86-64 and Mojo 1.3.0 (`421b1046`). Nine shuffled rounds
each ran 27 executables on core 0 with no concurrent builds. All used
`--Werror -O3 -j 2`. Times below are medians of process medians in
milliseconds. The middle half spans the third through seventh sorted
results. Direct and package columns use the Phase 14 builds.

| Length | Source types in binary | Before | After | After middle half | Direct | Package |
|---|---|---:|---:|---:|---:|---:|
| Exact | Both | 2.404 | 1.411 | 1.393–1.417 | 1.340 | 1.435 |
| Exact | Exact only | 2.474 | 1.445 | 1.390–1.493 | 1.391 | 1.416 |
| Hidden | Both | 7.081 | 6.853 | 6.552–7.056 | 1.704 | 6.459 |
| Hidden | Hidden only | 6.809 | 6.446 | 6.230–7.056 | 1.703 | 6.675 |

In the shared exact loop a single increment now advances the pair
index. The compiler derives the left value from the initial offset
and that index. The function shrank from 529 to 421 bytes. No indirect
callback calls returned. The [heap probe](../contributing/benchmarks.md#separate-list-growth-from-callback-costs)
still counted one allocation for 1,048,577 snapshots with the count
available and 22 with the count hidden.

#### Distinguishing loop changes from code placement

The filtered `take_while` function shrank from 101 to 80 bytes.
It now multiplies once before the loop and increments by addition.
Several scan functions also moved by 32 bytes without changing any of
their instructions. To check the effect, a separate build placed the
prefix declaration after the other kernels and its four benchmark
calls last. All 21 cases still ran. Nine shuffled rounds compared all
four source builds. Times are in microseconds.

| Stateful case | Before | After | Before, prefixes last | After, prefixes last |
|---|---:|---:|---:|---:|
| Filter, take while, map and sum | 493 | 324 | 487 | 320 |
| Sum dense scan outputs | 932 | 854 | 935 | 944 |
| Free sum of dense scan outputs | 852 | 933 | 856 | 850 |
| Pull unfiltered scan outputs | 493 | 657 | 493 | 491 |
| Pull sparse scan outputs | 576 | 732 | 571 | 578 |

The new order put each listed scan function at the same address in both
revisions. For example, both sparse loops started at `0x1720` and all
103 bytes matched. Only the prefix improvement persisted across orders.
The original scan timing differences matter in those binaries, but the
data do not support a change to the scan algorithm.

#### Zip with uneven inputs

The [zip experiment](../contributing/benchmarks.md#isolate-the-cost-of-filtered-zip)
rotated five routes for ten trials per process. A second comparison
compiled each listed case with only the direct loop and
`zip_with(...).sum()`. Times are in microseconds.

| Filters | Before | After | Before, isolated | After, isolated |
|---|---:|---:|---:|---:|
| Sparse left, unfiltered right | 467 | 1,230 | 498 | 1,249 |
| Unfiltered left, sparse right | 438 | 464 | 523 | 493 |
| Dense left, dense right | 2,347 | 1,831 | 2,290 | 1,995 |
| Dense left, sparse right | 463 | 530 | 553 | 582 |
| Sparse left, dense right | 821 | 539 | 765 | 486 |

**The left-only regression persists in isolation.** Both isolated
functions start at `0x13e0`. The older rejection loop advanced by
addition. The new one multiplies and conditionally advances on each
candidate. Variants that retained the Optional improved this case
but gave up part of the collector gain or slowed other zip inputs.
The [next phase](#phase-15) keeps the general owned pull and changes
where the shared loop checks whether a search should continue.
The manual `zip_with` route also regressed on two sparse inputs in
isolation, from 917 to 1,127 µs.

#### Verification and cost

All 144 positive checks and 64 expected rejections passed at `-O0`
and `-O3` with source and package imports. They cover move-only cleanup,
typed failures, resumption, observable bounds queries, wide ranges and
pulls at `Int.max`. All 86 tooling tests, 50 benchmark checks and 48
additional collector runs at lengths 0, 1, 7 and 4,097 passed.

The shared collector's linked `.text` fell from 34,549 to 34,357 bytes.
Three cold builds per mode took a median of 5.61 s before, 5.51 s after
and 5.33 s with the precompiled package. Peak compiler memory stayed
below 322 MiB under the existing 4 GiB and 180-second limits. This phase
changes only the ordered CPU path. Full release qualification remains open.

### Phase 15. Stopping a resumable search { #phase-15 }

**Filtering only the left input of `zip_with(...).sum()` took 423 µs,
down from 1,233 µs.** Filtering only the right took 446 µs, up from
433 µs. The general collector retained the gains from Phase 14.

Consider a sparse filter on the left and an unfiltered range on the
right. The left cursor may have to reject dozens of candidates before
it produces a value. Only then can the right cursor advance. After
emitting a pair, the next search starts at the unread left suffix.

The [ordered driver](iteration.md#advancing-an-ordered-cursor) already
knows when it is searching. An adapter can ask to resume, or the stage
reading a source can skip inputs. That same compile-time decision now
places the check for another input. Both forms share the source pull,
ownership transfer and callback invocation in `_pull`.

| When to check | Before the first input | After applying a step |
|---|---|---|
| Search or resume | Check on entry | Stop immediately if the consumer is done. Otherwise return to the source exhaustion test. |
| Ordinary consumption | Check at the loop head | Return to the same loop head. |

A rejection continues the search. For one requested output, the first
match fills the consumer's Optional and pauses the traversal. A normal
end raises `StopIteration` at the iterator boundary. The checked
`Optional.take()` moves the match out once. For instance, a stream can
yield a `StopIteration` value. A consumer can also raise a typed error
and leave the cursor ready to resume at the following item.

Two alternatives exposed costs elsewhere. Delivering a match via a
local typed error sped up the left-only sum but slowed manual pulls
through `filter_map` and prefixes. Moving the stop test to the end of
**every** loop also slowed `map_collect` and prevented Mojo from
simplifying the range search in `map_find`. The final change is local
to the ordered CPU driver. Pairing, selection planning and the GPU
backend are unchanged.

#### Zip direction and loop placement

The [measurements](resumable-pull-measurements.json) compare Phase 14
(`bd5baa2`) and Phase 15 on a High-RAM Colab CPU with an AMD EPYC 7B12
and Mojo 1.3.0 (`421b1046`) on Linux x86-64. Nine shuffled rounds each
ran 27 optimized executables on core 0. Each full
[zip experiment](../contributing/benchmarks.md#isolate-the-cost-of-filtered-zip)
rotated five routes over ten trials with 1,048,576 inputs and offset 23.
Times are medians of process medians in microseconds. The middle half
spans the third through seventh sorted results.

| Inputs to `zip_with(...).sum()` | Before | After | After middle half | Direct | Package |
|---|---:|---:|---:|---:|---:|
| Sparse left, unfiltered right | 1,233 | 423 | 420–426 | 895 | 420 |
| Unfiltered left, sparse right | 433 | 446 | 433–454 | 426 | 444 |
| Dense left, sparse right | 504 | 482 | 444–509 | 440 | 485 |
| Sparse left, dense right | 529 | 500 | 489–527 | 748 | 573 |
| Dense on both sides | 1,837 | 1,816 | 1,816–1,825 | 1,664 | 1,822 |
| Sparse on both sides | 1,001 | 922 | 917–938 | 1,122 | 943 |
| Two Lists | 1,485 | 1,478 | 1,473–1,481 | 1,012 | 1,481 |

In both source builds the left-only function starts at `0x4f20`.
The old loop jumped back to `0x4f60` on rejection and repeated a
multiply at `0x4f75` and a conditional cursor update. The new loop
multiplies at `0x4f48`, before that jump target. Each retry advances
by addition. The function shrank from 141 to 115 bytes. The right-only
function moved by 16 bytes and retained all 194 instruction bytes.

To separate this effect from code layout, ten additional builds per
revision each included the direct loop and a single library route.
The isolated left-only sum fell from 1,233 to 422 µs. Its new function
has the same bytes as the one in the full benchmark. The other nine
pairs of builds retained identical `.text` sections, including the
right-only sum and both one-sided manual pulls.

Manual iteration still has a substantial cost when multiple pipelines
share an executable. Pulling `zip_with` on two dense filters took
10.37 ms alongside the other cases. Calling `.sum()` took 1.82 ms.
For two sparse filters, the manual route improved from 4.59 to 3.58 ms
in the shared build but stayed at 1.12 ms in isolation. The improvement
in the left-only sum does not extend to every way of consuming a zip.
[Phase 16](#phase-16) addresses the cost of sharing those manual loops.

#### Controls and costs

The optimized source builds retained identical `.text` sections for
the selection, collection and general fusion benchmarks. The combined
exact-length collector took 1.40 ms before and 1.41 ms after. Dense
manual `filter_map` took 1.30 and 1.29 ms, and sparse pulls took
0.72 ms in both builds. Manual `take_while` improved from 948 to
818 µs. Manual `drop_while` took 1.16 ms in both builds.
All allocation counts and checksums matched across the five builds
of the allocation probe.

The full zip client's linked `.text` shrank from 75,909 to 75,893
bytes. Three cold builds per mode took a median of 6.77 s before,
6.84 s after and 6.58 s with the precompiled package. Peak memory
stayed below 349 MiB under the 4 GiB and 180-second limits.

All **260 positive checks and 88 expected rejections** passed using
source and package imports at `-O0` and `-O3` with warnings treated as
errors. Both High-RAM Colab hosts produced identical host packages.
New cases check exact pull order across a typed failure, delivery of
`StopIteration` as data and destruction of move-only matches held
across later pulls. All 86 tooling tests, 50 benchmark checks and
48 runs at lengths 0, 1, 7 and 4,097 passed. This was a focused CPU
check. Full release qualification remains open.

### Phase 16. Specializing manual projections { #phase-16 }

**A manual loop over two dense filters and `zip_with` took 1.615 ms,
down from 10.421 ms.** Calling `.sum()` on the same pipeline took
1.610 ms. Both are close to the direct loop at 1.661 ms.

Consider two loops that call `filter(odd).map(transform)` and
`filter(positive).map(transform)`. If both predicates are thin functions
with the same signature, the loops can use exactly the same cursor type.
Sharing one compiled copy of `Iter.__next__` then hides which predicate
each loop calls. With two filtered inputs and `zip_with`, the shared
method can load both predicates and the combiner indirectly.

The [scan inlining policy](iteration.md#manual-loops-over-scans) already
lets the adapter expose its pull through `Iter`. Two more adapters now
use that policy.

- `_Map` covers a unary projection, a projection with an index and a
  projection over a pair. The same pull still moves the input into the
  callback and remembers exhaustion.
- `_Filter` covers both senses of a predicate. This also matters when a
  wrapped filter supplies another adapter, as on the right of a zip.

These decisions affect the wrapper around a native cursor. The logical
plan, pairing order and callback storage are unchanged. The code never
inspects the predicate, input density or benchmark route to choose
whether to inline. A callback chosen at runtime may still require an
indirect call.

#### Choosing the inlining policy

Three preliminary rounds on each of two High-RAM Colab CPUs compared
the existing policy, adding maps, inlining every resumable cursor and
inlining every wrapper. A second group tested the combined map and
filter policy and alternatives that left more decisions to the compiler.
All used source imports. On the AMD host, adding maps alone cut the
dense manual zip from 10.45 to 1.91 ms. Adding filters brought it to
1.61 ms and cut the List case from 1.51 to 0.64 ms.

Resumption and inlining answer different questions. Inlining every
resumable cursor increased dense manual `filter_map` from 1.23 to
1.47 ms on AMD and from 2.10 to 2.46 ms on Intel. The selected policy
kept this control at 1.21 and 2.12 ms respectively. New adapters keep
automatic inlining until shared and isolated clients justify a change.

#### Manual loops and consuming terminals

The [measurements](manual-projection-measurements.json) compare
`4f1324e` with the updated source and precompiled package. Nine shuffled
rounds each ran 30 optimized executables on core 0 of an AMD EPYC 7B12
High-RAM Colab CPU with Mojo 1.3.0 (`421b1046`) on Linux x86-64. Builds
used `-O3 --Werror -j 2` and runs used a 1 MiB stack. The table reports
medians of process medians in microseconds for 1,048,576 inputs. The
[zip client](../contributing/benchmarks.md#isolate-the-cost-of-filtered-zip)
used offset 23. The last three columns use the updated builds.

| Operation | Manual before | Manual after | Package manual | Method sum | Direct |
|---|---:|---:|---:|---:|---:|
| Two dense filters | 10,421 | 1,615 | 1,614 | 1,610 | 1,661 |
| Two sparse filters | 3,586 | 783 | 787 | 801 | 1,107 |
| Dense left, sparse right | 1,866 | 413 | 420 | 414 | 416 |
| Sparse left, dense right | 1,865 | 503 | 562 | 448 | 746 |
| Sparse left only | 412 | 404 | 402 | 404 | 773 |
| Sparse right only | 421 | 403 | 400 | 404 | 407 |
| Captured predicates | 747 | 414 | 421 | 417 | 428 |
| Two Lists | 2,268 | 639 | 645 | 626 | 812 |
| Scrambled Lists with captures | 1,689 | 982 | 974 | 976 | 959 |

In the full build, eight of thirteen distinct manual `zip_with`
functions called one of two shared pulls. Each pull contained three
indirect calls. All thirteen now compile without calls in source and
package builds. With just the dense case and the manual route present,
the cost fell from 2,362 to 1,624 µs. This smaller gain explains why
the full build is important for measuring callback sharing.

The [projection client](../contributing/benchmarks.md#compare-manual-projections-with-shared-callback-types)
uses neither pairing nor a scan. It previously called two shared pulls
with two indirect calls each. All six manual loops now compile without
calls. The indexed callback receives the rank among accepted items.

| Manual projection | Before | After | Package | Direct |
|---|---:|---:|---:|---:|
| Dense filter, map | 5,931 | 919 | 918 | 503 |
| Dense filter, map with index | 7,313 | 1,414 | 1,422 | 661 |
| Even filter, map | 3,959 | 708 | 702 | 655 |
| Even filter, map with index | 4,757 | 988 | 985 | 655 |
| Sparse filter, map | 1,777 | 724 | 725 | 654 |
| Sparse filter, map with index | 1,803 | 415 | 418 | 818 |

#### Controls and remaining costs

All sixteen manual `zip_with` rows improved in the full build. Other
ways of consuming the same inputs had mixed results. The separate
pulls and the native `zip` route each have their own loop. The isolated
columns compare each of those loops with only the direct control in
the executable. Times are in microseconds.

| Route and inputs | Before | After | Before, isolated | After, isolated |
|---|---:|---:|---:|---:|
| Separate pulls, sparse left only | 419 | 715 | 420 | 414 |
| Native zip, dense filters | 8,417 | 8,134 | 2,144 | 1,925 |
| Native zip, sparse left and dense right | 1,820 | 2,135 | 442 | 434 |
| Native zip, short left | 683 | 1,038 | 165 | 164 |
| Native zip, scrambled Lists with captures | 1,486 | 1,699 | 1,486 | 1,727 |

**The captured List regression in native zip persists in isolation.**
On those inputs, inlining only maps and scans in the AMD pilot kept
native zip near 1.51 ms, but manual `zip_with` and its method sum took
1.52 and 1.63 ms. Exposing the wrapped filter improved separate pulls,
manual `zip_with` and the method sum. Native `zip` still delegates to
the standard iterator, with its original type and pull order.

The sparse scan sum rose from 785 to 980 µs. Its 70 instruction bytes
were identical but moved from `0x1bf0` to `0x1ac0`. Moving the prefix
benchmarks to the end put both copies at `0x1850`, where they took
843 and 846 µs. Manual `take_while` improved in both orders. It fell
from 808 to 349 µs in the main run and from 850 to 357 µs with the
prefixes last. The collection and selection controls retained identical
optimized source `.text` sections.

The full zip benchmark's `.text` shrank from 75,893 to 70,437 bytes.
The executable shrank from 160,944 to 144,792 bytes. Three cold builds
per mode took a median of 6.55 s before, 6.68 s after and 6.36 s with
the package. Peak memory stayed below 338 MiB under the 4 GiB and
180-second limits.

#### Verification

Both High-RAM Colab hosts produced identical precompiled packages.
The focused checks passed for 65 runtime, ownership and integration
clients and 22 diagnostic fixtures using source and package imports at
`-O0` and `-O3` with warnings treated as errors. The new test interleaves
two cursors of the same type with different predicates and combiners,
then consumes the remaining items through different terminals.

All 86 tooling tests, 55 benchmark checks and 64 runs at lengths
0, 1, 7 and 4,097 passed. Allocation counts and checksums matched the
baseline across all five probe builds. These results cover the focused
CPU work. The full release matrix remains open.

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
| Logical planning | Combine a consumer's requirements with current guarantees to decide which reads and writes remain necessary. |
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
| 8. Isolate the GPU backend | Move device selection out of the benchmark and parameterize storage, workspace and typed kernel operands. | Compile the host without MAX and the device package without experiment imports. Check reuse, guards, short buffers and multiple capacities. |
| 9. Share logical planning | Decide the requested result, preconditions and work that a proof can eliminate before binding a traversal. | Compare scalar, packed and device decisions with and without evidence. Preserve required writes and validation order. |
| 10. Simplify typed operations | Reuse evidence across equivalent expressions and simplify compositions where their laws permit. | Check equivalent results, access counts, partial projections and input positions versus match ranks. |
| 11. Select eligible strategies | Use source capabilities, result laws and measured costs to select among eligible traversals. Keep transfers explicit. | Demonstrate conservative fallback for streams, effects and unknown properties. |
| 12. Review performance | Compare against native loops after consolidation. | Record timing distributions, generated code, allocations and build costs before release qualification. |
| 13. Specialize ordered callbacks | Inline the shared forwarding step at the source loop. | Compare shared and isolated clients, capture writes, typed failures, resumption, allocations and generated code. |
| 14. Advance ordered cursors | Share the native range emptiness test and preserve direct ownership across paired pulls. | Check streams, unmatched items, range limits, isolated zip cases and loop placement alongside timing and build costs. |
| 15. Stop a resumable search | Check the consumer immediately after a search step in the shared driver. | Compare both zip directions and manual pulls. Preserve ordinary map and collector loops, typed errors and move-only cleanup. |
| 16. Specialize manual projections | Apply the existing wrapper inlining policy to maps and filters. | Check shared and isolated loops, generated calls, runtime and build costs across unary, indexed and paired projections. |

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
These tradeoffs support keeping explicit width controls alongside
the [automatic CPU policy](#phase-11-selecting-a-cpu-traversal).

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
