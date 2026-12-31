# Array fusion and GPU compatibility plan

**December 24, 2026.** The seven experiments are complete.
[Review the decisions](#decisions-after-the-seven-experiments) before
choosing an implementation. The [refactoring plan](array-fusion-refactor.md)
tracks the implementation and the subsequent architecture review.
Public iterators retain their ordered behavior.

Pass 129 moved experimental views and lane operations to
`tests/support/views.mojo` and `tests/support/lanes.mojo`. The
experiments below use those fixtures through `-I tests`.

The target is to write an element operation once and use it in an
ordered iterator, a counted CPU loop or an explicit GPU kernel when
its contract permits. Existing code keeps its evaluation order,
ownership, errors and short-circuit behavior. This page
tracks development separately from [release qualification](../guides/status.md).

Consider two ranges, a pointwise combination and a sum. The ranges can
supply both values at index `i`. An ordered loop can visit those pairs
in sequence. A GPU kernel can evaluate independent pairs concurrently.
Combining their results in a tree requires a separate reduction contract.
Each of these decisions needs different information.

## Decisions after the seven experiments

Keep ordered traversal as the default. A remaining count can help size
a list. It says nothing about whether a read can be repeated, skipped
or moved to a different thread. The public iterator module and its
dependencies do not import the experimental modules. The module layer test checks this
[dependency boundary](overview.md#layers-and-dependency-direction) transitively.

| Capability | Decision | Reason |
|---|---|---|
| Exact remaining counts, counted loops and trivial Array reads | Share the implementation internally. | Existing native types already express the required ownership and effects. |
| Multiple summaries and stable extrema | Use `fold_map` with `ProductMonoid` and the shared keyed comparison. | One traversal suffices when both summaries consume the same inputs. Keep partial orders on the ordered path. |
| [Run lengths](#adjacent-pairs-and-consecutive-runs) | Expose `run_lengths` and `Iter.run_lengths`. | A single pending entry handles consecutive groups on a stream. The contract specifies the extra read. |
| Adjacent projections and run reduction | Keep private. | The projection borrows two overlapping inputs. A public design still needs to specify callback receivers, inference and error handling. |
| Independent views, inline Array cursors and integer profiles | Keep private. | Purity, stack cost, aliasing and the cost of inspection depend on the source and workload. |
| Sparse run heads, masked SIMD and GPU launches | Keep explicit in experiments. | Density, longest run, arithmetic guarantees and transfer costs can change which implementation wins. |

### From an experiment to a public adapter

[`run_lengths(source)`](../reference/iteration.md#count-consecutive-runs)
and `Iter.run_lengths()` share the ordered reduction. For input
`[2, 2, 1, 2]`, requesting the first pair `(2, 2)` consumes the first
`1`. The cursor owns that key until it resumes or is dropped. A caller
can stop early without asking the source for another item.

The [lookahead decision](iteration.md#lookahead-and-independent-reads)
explains why this works with a forward-only stream. The ordered cursor
has no dependency on the indexed experiments.

### Checks across the seven phases

The [combined check record](array-review-checks.json) lists the inputs,
programs and results before the public run adapter was added. The phase
measurements below describe their respective snapshots. Repeat the
commands in each section with source and precompiled imports, at O0
and O3. Use stable Mojo 1.3.0 (`421b1046`) with `--Werror -j 2` on
High RAM Colab Linux x86-64 hosts.

| Scope | Result across four builds per program |
|---|---|
| 64 host tests, 31 expected rejections and 7 runnable examples | 408 checks passed with the original diagnostic, output and timeout requirements. |
| 9 CPU benchmark clients and the host device control | 40 executions matched their references. The [scan controls](performance.md#scan-controls) used both compile-time flags. |
| 5 GPU experiment clients and the device control | 24 executions passed on a Tesla T4. The CPU and device environments produced identical precompiled packages. |

The 14 O3 source kernels used at most 41 registers per thread. CUDA
13.0 `ptxas` reported zero stack and spill bytes for every kernel on
`sm_75`. These are focused development checks. They do not cover the
full release matrix.

One test starts with owned values `[10, 20, 20, 30]`, repeats each
index twice, gathers, reverses and pulls one item. The seven remaining
items sum to 130. Searching the suffix finds four 20s. Converting it
back to a cursor yields runs `[(30, 1), (20, 4), (10, 2)]`. This checks
that all three consumers see the same unread domain.

The Array cursor and view clients also passed all eight runs at
length 4,096 with a 1 MiB stack limit. This bounds the tested cases
only. The [inline Array experiment](#first-end-to-end-experiment)
remains private.

## What to borrow from Parrot

[Parrot](https://nvlabs.github.io/parrot/) separates the producer,
selection and compile-time properties of an array. A consumer can use
those facts to choose how much work to do. The references below use
revision `d2321da`.

| Design in Parrot | Application to FP Mojo |
|---|---|
| [Properties carried by the type](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L109-L225) | Carry only guarantees established by a source or preserved by an adapter. Forget a fact when an arbitrary callback can invalidate it. |
| [Index transformations](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/thrustx.hpp#L173-L194) | Compose index calculations for slices, reversal, repetition and later gathering. Keep the storage owner and borrowed origins visible. |
| [Masked sum](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L2216-L2245) | Let a reduction consume selected positions directly when its identity and evaluation rules allow that. |
| [Pointwise combination](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L1284-L1361) | Separate logical alignment from physical addressing. Keep the existing shortest-input rule for `zip_with`. Any broadcasting policy needs a distinct array contract. |
| [Segmented reduction](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/thrustx.hpp#L37-L92) | Specify group boundaries once. Let the host driver or a native device collective reduce each segment. |

## Separate the operation from traversal

Use ordinary Mojo values, native origins and compile-time dispatch. Keep
the function, its captures and its input owners in their existing typed
representations. A runtime expression graph would add storage and another
representation of each callback.

### Two representations with a shared element operation

An **ordered cursor** owns progress. It can consume a move-only value,
update a capture, stop or resume. An **indexed view** describes a finite
domain and how to evaluate a position. It can compose an index transform,
an element operation and an optional selection predicate. Concrete Mojo
types carry the composition. Store runtime lengths and offsets as values
so a new input length does not require a new specialization.

For example, a view over two compatible inputs can combine their values
at position `i` and pass the result to a projection. An ordered consumer
can walk the positions in sequence. A caller can also use the same
projection on disjoint positions inside a kernel when it is independent
and device-compatible. Keep the input tensors and layout in the native
MAX representation at that boundary. The shared projection needs neither
a device context nor a host-side iterator.

An indexed view can supply an ordered cursor. Going the other way
requires evidence that positions are independently available or an
explicit collection step. Crossing that boundary must preserve the
remaining domain after earlier pulls. A dense input with a pending
predicate has an exact number of **candidate** positions. Its number of
**selected** values may still be unknown.

### Ownership of shared code

| Responsibility | Implementation |
|---|---|
| Invocation and effects | Keep `fp.callables` and `iteration._callbacks` responsible for native signatures, captures and typed errors. Extract a common element operation when more than one traversal needs it. |
| Sources and storage | `iteration._advance` owns remaining counts and the shortest-input rule. `fp._internal.native_collections` owns trivial Array eligibility and reads. |
| Ordered traversal | Keep `iteration._terminal` responsible for pulling, forwarding, resumption and stopping. Keep `iteration.chaining` a forwarding layer. |
| Indexed traversal | `iteration._sources` owns source capabilities, spans, inline arrays and native cursors. `_views` owns generic pointwise and positional composition; `_selection_views` binds typed rules to it. `_view_facts` shares conservative facts, `tests/support/profile.mojo` owns the experimental inspected storage, `_indexed_count` owns ordered searches, and `_view_terminals` owns indexed monoid folds. Counted loops share `fp._internal.loops._indexed`, keeping the [dependency graph](overview.md#layers-and-dependency-direction) acyclic. |
| Host strategy selection | `iteration._packs` determines legal loads, `iteration._pack_policy` estimates their cost and `iteration._cpu_selection` binds each query. `iteration._rank` counts matches and `iteration._masked` handles search, projection and ordered output. |
| Accumulation | Reuse the accumulator and monoid owners in `fp.algebra`. Keep each operation's identity, update, completion and error rules together. |
| Device execution | Optional `_fp_gpu` bindings construct existing independent views; the shared reducer owns row transport and reduction launches. `_fp_gpu.selection` owns its workspace and prefix execution. Clients control transfers and synchronization. Host imports and precompilation stay independent of MAX. |

Dense writes and predicate counts delegate full packs and scalar
remainders to Mojo's `std.algorithm.vectorize`. Counts reduce independent
lane totals once. A strided view that cannot supply a pack stays scalar.
Ordered reductions consume lanes in order and hand the tail to
`_indexed`. A masked positional scan or compaction can require a padded
batch with explicit validity bits.

Host prefixes and scans use a single counted row traversal. Each row
receives its own carry slot. For an exclusive prefix the transition emits
the incoming carry. For an inclusive prefix it emits the updated total.
A reverse prefix prepends the new operand. General scans can emit an
unrelated move-only type. Device scheduling remains with MAX.

The [existing iterator driver](iteration.md#terminal-driver) remains the
reference for sequential behavior. A pull may pause after one output.
A consuming terminal can accept a stream of outputs. An indexed operation
can compute a value at a chosen position. An adapter may support several
of these forms. Avoid reconstructing a movable iterator from its beginning
or evaluating an upstream callback twice to obtain an index.

## Track independent guarantees

### Remaining length

After the first pull from a `scan_left` over nine items, nine outputs
remain. If you take another snapshot and then collect the rest, the
collector can reserve eight slots. A filter before that scan can reject
any number of the nine items, so its input length alone cannot determine
the size of the result.

The private `_Remaining` trait in `iteration._advance` reports an
`Optional[Int]`. Absence means unknown. A present zero means exactly
zero outputs. Each adapter reads its current state and delegates to
its stored sources. No cursor stores a second position or calls a user
callback to measure a stream. Public `bounds()` methods keep their
native semantics.

| Source or operation | Exact remaining outputs when the needed counts are known |
|---|---|
| Recognized unit range, native List or Array | Remaining positions |
| `Iter`, `map`, `scan_map` | Input count |
| `scan_left` | Input count plus one only while the initial snapshot is pending |
| `zip_with` | Smaller input count. Either empty side proves zero even when the other length is unknown. |
| `align`, `align_with`, `pad_zip` | Larger input count, counting exhausted sides as zero |
| `filter`, `filter_not`, `filter_map`, `take_while`, `drop_while` | Unknown until empty or exhausted. Once `drop_while` stops testing, the entire suffix passes through. |
| `flatten`, `flat_map` | Unknown while more outer values are possible. With an empty outer source, only the current inner cursor can still yield values. |

An adapter that has recorded exhaustion reports zero. Shared branches,
arbitrary iterators and opaque standard adapters such as the native
`enumerate` inside `map_with_index` stay unknown. Only the two unit
range cursors and the native owning List cursor supply trusted upper
bounds. For example, `range(-1, Int.max)` reports a lower bound of
`Int.max` and no upper bound. After one pull its length fits in an `Int`.

The [allocation policy](performance.md#allocation-policy) uses an exact count
only for non-raising collection when the byte size fits. An initial
snapshot that would overflow the count makes the length unknown.
Neither fact authorizes skipping work. `count()` still visits every item.
Even with zero pairs left, zip may need a final unmatched left pull
when the right side ends.

### What exact reservation saves

In `experiments/iterator-fusion/bench_remaining.mojo`, two unequal
ranges feed `zip_with`, `map`, `scan_left` and the free `collect_list`
terminal. The initial snapshot brings the output length to 1,048,577.
Hiding the right range behind a plain iterator preserves every value
and pull while withholding the length. The program checks every element
against a direct loop before timing collection and a checksum.

With the count available, the List held **1,048,577 slots**. Without
it, the List grew to **2,097,152 slots**. That saves just under 8 MiB
of unused final capacity for 64-bit integers. The test does not measure
peak memory.

| Build | Length visible (ms) | Length hidden (ms) | Direct loop, visible comparison (ms) |
|---|---:|---:|---:|
| `e276010`, source | 15.661 | 14.871 | 1.460 |
| Updated source | 11.065 | 15.090 | 1.401 |
| Updated package | 13.493 | 17.157 | 1.368 |

On `e276010`, neither pipeline reserved the result up front. With the
change, the visible case beat the hidden case in all 14 runs. The
updated source and package produced byte-identical executables, so their
timing difference illustrates run variability. The large gap to the
direct loop motivated the [indexed experiment](#first-end-to-end-experiment).
The [follow-up comparison](array-fusion-refactor.md#list-growth-and-callback-dispatch)
isolates the cost of compiling both source types into one executable.
The [ordered driver change](array-fusion-refactor.md#phase-13) removes
the shared callback calls in this example while preserving both allocation
counts.

The [recorded measurements](remaining-measurements.json) use one pinned
AMD EPYC 7B12 core on High RAM Colab, Linux x86-64 and Mojo 1.3.0
(`421b1046`). Each cell is the median of seven shuffled rounds of nine
alternating pairs at O3. Source build time went from 5.33 to 5.40 seconds
over three serial builds with fresh compiler caches. The executable
grew from 102,968 to 103,072 bytes. The same program also checked input
lengths 0, 1, 7 and 4,097 with source and package imports at O0 and O3.

Run this comparison on the current tree with the existing benchmark helpers.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  experiments/iterator-fusion/bench_remaining.mojo -o /tmp/fp-remaining
pixi run --locked /tmp/fp-remaining 1048576
```

### Access, effects and scheduling

An exact length does not grant random access. A scan has a known number
of outputs but each step needs the preceding carry. An indexed source
does not grant permission to duplicate, skip or reorder an element
operation. A non-raising callback can mutate a capture or observe a
borrowed value. In particular, `RepeatableUnary` admits `MutableUnary`.
It establishes that the receiver can be called again, without promising
that concurrent calls are independent.

Start with recognized storage and library operations whose behavior is
known. Require separate evidence for independent evaluation, repeated
reads and device compilation. Restrict the first device calculations to
non-allocating, non-raising operations. Preserve sequential execution for ordinary
callbacks. A device-only request with unsupported operations should fail
clearly at its boundary. Never silently copy the workload back to the CPU.

For a parallel reduction, distinguish reassociation from permutation.
An associative operation can combine ordered segments. An unordered
combination also needs commutativity. Specify the identity, empty case,
overflow and floating-point reproducibility before admitting a reduction.
Keep `fold_left`, `fold_until`, arbitrary carry scans and typed failures
ordered. A sequential fold inside one GPU thread is a separate use case.

### Selection and materialization

In `filter(p).map(f).sum()`, test `p` before calling `f`. A streaming
consumer can skip rejected items. An independent indexed consumer can
test the same condition at each position. Neither needs a packed array.
In `map(f).filter(p)`, the predicate consumes the mapped value. Preserve
that dependency and the original number of calls.

Pairing two filtered streams illustrates the limit. If the left accepts
positions 0 and 3 and the right accepts 1 and 2, zip must produce
`(left[0], right[1])` and `(left[3], right[2])`. Intersecting their masks
would produce no pairs. The CPU can resume each search independently.
An indexed implementation needs a way to locate the k-th accepted item
on each side, such as stable compaction or a stored index. Measure that
cost against streaming. Make any storage or reuse visible to the owner.

## First end-to-end experiment

### Range pairs on the CPU

The private `_RangePairs` view pairs two unit strides. The `_range_pairs`
constructor checks both native unit ranges with the same
shorter-length rule as `zip_with`. It rejects unknown lengths and invalid
positions. For a suffix, the caller supplies the number of pairs already
consumed. Construction advances the offsets once. Reading position
`i` applies a compile-time projection to the two offsets plus `i`.
No intermediate arrays are needed.

An `_IndexedCursor` owns such a view and its next position. It can
move into an ordered pipeline and report its remaining length.
The other direction still requires a source with known indexing
semantics. In particular, a length alone cannot recover an arbitrary
partially consumed iterator.

The experiment uses the XOR projection from the existing zip benchmark.
The experiment uses `fp.control.fori_loop` to collect the outputs and
its counted driver to sum them. It checks all outputs and the ordered
sum against a handwritten loop. The
`zip_with` control actually pulls each skipped pair before collecting
the rest. The cases cover both empty sides, a singleton, unequal lengths,
negative offsets, complete and partial consumption, and tails around warp
and block boundaries.

In Phase 2, for 1,048,576 pairs, the O3 inner loop used the same six
x86-64 instructions in both the counted and direct paths. The counted path
checks the domain once before the loop. The ordered zip path still
checks both cursors as it goes.

| CPU sum, milliseconds | Handwritten | Ordered `zip_with` | Indexed |
|---|---:|---:|---:|
| Source imports | 0.655 | 1.314 | 0.655 |
| Precompiled imports | 0.658 | 1.315 | 0.655 |

The direct column uses the reference paired with the indexed path.
In a separate run of the existing `bench_zip` controls, the plain pair
sum took 1.310 ms against 0.662 ms. With dense left and sparse right
filters, the ordered sum took 0.439 ms against 0.417 ms. Keep that
second workload on ordered cursors. The accepted positions in its two
inputs need not coincide.

### The same projection on a T4

The GPU client passes two 64-bit starts and a 32-bit count to the
kernel. Each in-range thread calls the same element operation as the CPU
view and writes one value. Empty inputs skip all launches. After reading
back the results, the client checks every element and 128 sentinel slots
past the logical end. The largest case produces 1,048,576 outputs.

Only after those checks does the client launch two reductions. Each
warp sums strided input values with zero for inactive lanes. One lane
writes its warp's subtotal to a separate buffer. The second launch uses
one warp to combine at most 1,024 subtotals. The experiment bounds both
the starting offsets and the lengths by 2²⁰ in magnitude. Every partial
sum fits in a signed 64-bit integer in any evaluation order. The largest
case returned **305,135,616** on both devices. This argument applies to
the chosen integer workload. It gives no permission to reassociate an
arbitrary fold or floating-point sum.

| T4 operation, 1,048,576 outputs | Median µs |
|---|---:|
| Project the pairs and synchronize | 50.7 |
| Map the output buffer for host verification | 667.2 |
| Reduce in two launches and synchronize | 62.9 |
| Map the scalar result | 11.2 |

These are host wall times from seven O3 runs, each with smaller cases
first. They exclude buffer creation and host assertions. Mapping measures
entry into the host mapping context for the allocated buffer. The two
ranges are implicit, so there is no bulk input transfer. Reading back
all outputs cost more than the projection and reductions together.
A future sum-only kernel should keep intermediate values on the device.

The projection's PTX contains one guarded global store and no input
loads from global memory. The reductions use warp shuffles. Assembling
the emitted PTX with `ptxas` 13.0.88 for `sm_75` reported 12 registers
per projection thread and 16 per reduction thread. All three kernels
had zero stack and spill bytes. These resource counts describe the
offline assembly of the compiler's PTX.

### Array storage

Use an inline Array owner only when copying and destroying a slot have
no observable effect. The Array functor and the experimental cursor
share this check and the indexed read in `fp._internal.native_collections`.
The cursor owns the Array and stores a position. It holds no pointer
into its own storage. Pointer elements retain their original borrowed
origins. The compiler rejects substituting a cursor that borrows a local
for one that borrows the caller's value.

The table compares sums over batches containing 524,288 integers in
total. Each batch constructs its Array before passing it to a
non-inlined consumer. The raw terminal borrows an owning iterator in
place. The existing lazy path buffers the Array in a List. The native
control moves the owning iterator directly and is restricted to `Int`.
The last column uses the indexed cursor.

| Width | Raw terminal (ms) | Buffered (ms) | Native cursor (ms) | Indexed cursor (ms) |
|---:|---:|---:|---:|---:|
| 8 | 0.654 | 2.474 | 3.994 | 0.962 |
| 128 | 0.290 | 0.758 | 0.435 | 0.289 |
| 1,024 | 0.286 | 0.639 | 0.290 | 0.287 |
| 4,096 | 0.489 | 0.691 | 0.332 | 0.328 |

Each raw time is the reference paired with the indexed cursor. At width
4,096 the raw and indexed sum consumers had identical instructions.
The timing difference alone cannot establish that the indexed sum is
faster than the raw terminal.

The compiler emitted one allocation for the buffered path and none for
the indexed path at every tested width. At width 4,096 the buffer helper
copies 32,768 bytes to the stack and writes another 32,768 bytes into
the reserved List. The indexed sum copies 32,768 bytes to the stack.
Its consumer reserves 32,776 bytes in addition to the caller's Array.
At width 8 it repeatedly spills the small Array to the stack inside
the loop. These counts come from the generated code.

When only the first item is needed, the indexed consumer compiles to
a load or register move and a return. The buffered path still fills
the whole List. At width 128 the indexed batches took 0.057 ms against
0.550 ms buffered. All four builds passed a separate run with a 1 MiB
stack limit through width 4,096.

**Storage decision.** Keep the inline owner private. Its cheap early
exit and lower allocation traffic justify further work, but large
inline values increase the size of every enclosing cursor. Preserve
the [existing buffer](iteration.md#consuming-arrays-and-borrowed-callbacks)
for the public lazy path and the in-place raw terminal. The native
owning Array iterator still has [cleanup failures](performance.md#decisions)
for nontrivial owners on the pinned compiler.

## Index transformations

A view owns its inputs and describes how to read one position. For
example, start with the five values `[10, 11, 12, 13, 14]`. Take every
second position, reverse the result and repeat the sequence twice. The
logical result is `[14, 12, 10, 14, 12, 10]`. Gathering positions
`[0, 0, 4]` requests only `[14, 14, 12]`. The two reads of position
zero each produce a fresh value. No stage needs to store the six values.

### Which operations qualify

`iteration._sources._IndexedView` provides a stable length, an element
type and a read within that length. Use `at(i)` for a dynamic index that
might be invalid. It returns an empty `Optional` without reading the
source. Subscripting requires a valid index. The internal `_read` path
relies on the enclosing loop or view to establish that precondition.

The private `_MapView` and `_ZipView` accept compile-time, non-raising
thin functions that take ownership of their inputs. A map and a
[selection](#selection-by-input-position) use the same `_Pointwise` view.
It moves the input into the operation and lends it the stored operands.
A plain map carries no operands. The caller must also
know that reads are independent and repeatable. Mojo cannot establish
that from the signature. A function may create a fresh move-only result
for each read. Reusing a stored move-only element would consume it twice.
Keep arbitrary callbacks, typed failures and stateful scans on the ordered
path. Check device eligibility separately.

| View | Logical domain and validation |
|---|---|
| Map and zip | Map retains the source length. Zip reads left then right at the same index up to the shorter length. |
| Slice | Require `0 <= start <= stop <= n` and `step > 0`. The stop is exclusive. Reject invalid bounds before reading. |
| Reverse | Position `i` reads `n - 1 - i`. An empty input has no valid reads. |
| Repeat | Reject a negative count or a length product above `Int.max`. Repeat each value with integer division or the whole sequence with remainder. A zero factor gives an empty view. |
| Gather | Validate the entire borrowed index span before evaluating any source value. Reject negative and out-of-range positions. Preserve order and duplicates. |

`iteration._views._Reindexed` implements all position changes with one
read of the position followed by one read of the source. Slicing, reversal
and the remaining suffix use the same stride representation. The checked
constructors validate dynamic input. A kernel can construct the same view
without raising when the host has established its bounds.

### Aliasing, consumption and lifetime

Two reads may share immutable storage. A gather keeps the exact borrowed
span it validated, including its origin. A view cannot outlive that
storage. Keep borrowed values and positions stable throughout traversal.
The read-only span alone cannot exclude an element write through its
list owner. Use [owned storage](#when-to-inspect-a-list) to retain
facts across queries.

For example, the index list `[1]` is valid for a two-element source.
If its owner replaces 1 with 4, a subsequent `gather.at(0)` returns
an empty `Optional` before reading the source. Checked reads through
reindexing, map, zip and selection propagate that result. Subscripting
and cursor pulls require stable indices. They abort on an invalid gather position before
passing it to an unchecked source read. This check cannot detect a
change to a different valid position or keep invalidated storage alive.
Generated strides and repetitions need no extra per-read check.

The default `_IndexedCursor` owns the whole view and tracks a position.
Moving it into `_remaining_view` returns a reindexed suffix. A view
that implements `IterableOwned` can supply its own consuming iterator.
The [borrowed span](iteration.md#borrowed-contiguous-windows) uses this
to keep a contiguous suffix. In both cases position zero of the suffix
names the next unread item, even after earlier slices or pulls.
Dropping the cursor releases the owner once.

The device experiment validates indices on the host and copies them
into a separate device buffer. A read-only MAX tensor supplies positions
to the same `_Reindexed` implementation. The host retains the input and
disjoint output buffers through synchronization and readback. The kernel
uses the same bounded range pair, pointwise projection, stride, reversal
and repetition as the CPU.

### CPU and T4 results

The [Phase 3 measurements](view-measurements.json) use the same hardware models
and timing method as Phase 2. `bench_views` starts with 1,048,576 range
pairs, applies XOR and the existing integer `mix` function, then visits
even positions in reverse. The first two rows sum 524,288 outputs. The
last two sum 1,048,576. The repeat reference computes the source position
for each output. Both gather timings include building and validating
the index list. The Phase 3 timings predate the per-read check for
borrowed indices. These are medians in milliseconds.

| CPU workload | Native loop | View | View / native |
|---|---:|---:|---:|
| Reversed stride, counted | 0.393 | 0.392 | 1.00× |
| Reversed stride, cursor | 0.396 | 0.394 | 0.99× |
| Repeat sequence twice | 2.023 | 2.286 | 1.13× |
| Gather with repeated indices | 5.385 | 7.464 | 1.39× |

**After consolidation.** On a single Intel Xeon core, the O3 source
gather took 15.147 ms with the new check, up 3.1% from 14.697 ms
before consolidation. The respective native loops took 13.085 and
13.132 ms. These [nine alternating rounds](array-review-checks.json)
include index construction and validation. The comparison covers the
whole refactor, so it cannot isolate the cost of one bounds check.

The counted sum passes the view directly to the shared `_indexed` loop.
An earlier version captured it in a `fori_loop` callback. For the
composed gather, O3 left a callback call per element. Passing the view
as the loop context removes that call. The counted loop
still receives the strides as runtime values. The generated gather loop
multiplies by those strides and computes a remainder. Test whether
combining adjacent strides before traversal reduces this overhead.
For a sequential consumer, compare a nested loop over cycles to computing
a remainder per output. Keep the current views private.

The range-pair control now uses the generic zip. Its O3 loop advances
two positions by their respective strides and takes seven instructions.
The sum took 0.490 ms against 0.654 ms for the six-instruction direct loop
on this CPU. The older six-instruction match describes Phase 2 only.

Across three serial O3 builds with fresh caches, `bench_views` took
a median 5.60 seconds and produced a 104,144-byte executable, including
the reference loops and checks. The simpler `bench_indexed` control
took 5.31 seconds and produced 82,288 bytes. Source and package imports
produced identical O3 binaries for both programs.

On the T4 the kernel reads one 64-bit index and writes one 64-bit result
per active thread. Its PTX has one global load and one global store.
`ptxas` reported 26 registers per thread and zero stack or spill bytes.
The program compares every result with the host reference and checks
128 untouched positions after the output. It skips empty launches.

| T4 gather, 1,048,576 outputs | Median µs |
|---|---:|
| Map the index buffer, fill it from host indices and synchronize | 2,918 |
| Launch the composed kernel and synchronize | 77.6 |
| Map the output buffer for host access | 651 |

The preparation time starts after host validation. The output time
excludes comparing the values. For this workload, reusing device-resident
indices and consuming results on the device would avoid more work than
optimizing the projection alone. The kernel uses implicit range inputs.
Real device arrays would also incur value loads.

### Reproducing the indexed experiments

The [Phase 2 measurements and build details](indexed-measurements.json) cover
Linux x86-64 on separate High RAM Colab instances with Mojo 1.3.0
(`421b1046`). The CPU was an AMD EPYC 7B12. The GPU was a Tesla T4 with
driver 580.82.07 and MAX 26.8.0. Both environments precompiled the
same package bytes. The three new programs ran with source and package
imports at O0 and O3. Each CPU program's two O3 import modes produced
identical executables.

CPU timings use seven shuffled rounds on one pinned core. Each new
benchmark alternates the reference and library calls for nine paired
samples per round. The original zip control rotates the order of its
five routes over ten samples. The tables report medians of the round
medians. Times include the work to produce and consume the inputs.

Three serial O3 builds with fresh compiler caches gave median source
build times of 5.18 seconds for `bench_indexed` and 7.99 seconds for
`bench_array_cursor`. Their executable sizes were 81,992 and 164,824
bytes respectively. Each program includes its reference loops and
verification code.

Run the following on the CPU instance from the repository root.

```sh
for client in bench_indexed bench_array_cursor bench_zip bench_views
do
  pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
    -I experiments/iterator-fusion "experiments/iterator-fusion/$client.mojo" -o "/tmp/$client"
  pixi run --locked "/tmp/$client"
done
```

On the T4, use the same source tree and the device environment.

```sh
pixi run --locked -e device mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I experiments/iterator-fusion experiments/iterator-fusion/indexed_gpu.mojo -o /tmp/indexed_gpu
pixi run --locked -e device /tmp/indexed_gpu
```

Add `--emit asm` to a separate build with a fresh output path to
inspect the host loops or the GPU kernel PTX files. The GPU program
checks every result before it prints `indexed device: ok`.

## Composing consumers

For `[8, 2, 8, 2]`, one traversal can return a sum of 20, a count of
four, a minimum of 2 at position 1 and a maximum of 8 at position 0.
On empty input the totals are zero and both extrema are absent.

Use `fold_map` with `ProductMonoid[IntSumMonoid, IntSumMonoid]` to
accumulate a sum and count. The projection produces `(value, 1)`.
A second product holds the extrema. Each present candidate carries its
position and key. Nest the products to compute all four quantities from
a single observation per input. Positions start at zero in the remaining
input. The same rule applies after earlier pulls.

### What the two paths share

- **Ordered cursor.** The existing `fold_map` owns callback invocation,
  including captures and typed failures. The product evaluates the left
  component first. A failing identity prevents any read. A failing
  projection or combination stops before the next pull.
- **Indexed view.** The private `_indexed_combine` borrows a view,
  initializes the monoid once and combines one fresh value per position
  in order. A mapped view supplies the projection. A zip with a position
  range supplies the index for extrema. This path uses the same counted
  loop as `fori_loop` and control scans.
- **Extrema.** `_KeyedExtremum` compares cached keys strictly. The
  earlier payload wins on equality. `min_by` and `max_by` use the
  same comparison through the optional accumulator and retain their
  left-to-right behavior. `OptionalMonoid` supplies the empty result
  for each component of the product.

These reductions all start from identities, visit the same items and
return their final accumulators. Keep the existing product and fold.
Revisit a broader interface if a consumer needs independent stopping
or a distinct finalization step. A product consumes separate owned
contributions. A projection cannot move one stored value into two outputs.
The extrema experiment retains integer positions and keys.

### CPU comparison

The [Phase 4 measurements](consumer-measurements.json) cover 1,048,576
pairs of implicit ranges on a High RAM Colab Intel Xeon at 2.20 GHz with
Mojo 1.3.0 (`421b1046`). Each observation uses the same integer XOR.
The full summary returns both totals and the position and value of
each extremum. Each row has its own paired native loop. Times are
medians of seven rounds on one core, with nine alternating samples per
round and shuffled executable order.

| CPU workload | Native ms | Product ms | Product / native |
|---|---:|---:|---:|
| Sum and count, cursor | 0.825 | 0.725 | 0.88× |
| Sum and count, indexed | 0.820 | 0.761 | 0.93× |
| Full summary, cursor | 2.880 | 2.615 | 0.91× |
| Full summary, indexed | 2.835 | 3.170 | 1.12× |

The O3 assembly has no calls inside any of the six measured functions.
For sum and count, the cursor and the native loop have the same six
inner-loop operations. The indexed version also increments a count.
Treat the small timing differences as specific to this machine and
workload. Prefer the existing ordered `fold_map` for a host iterator.
An indexed view remains useful for direct access and device execution.

Three fresh-cache O3 source builds took a median 8.42 seconds for
`bench_consumers` and 8.11 seconds for the single-sum `bench_indexed`
control. Their executables occupied 132,672 and 82,288 bytes respectively,
including reference functions and tests. For both programs the O3
source and package builds produced identical executables.

### Keeping ties stable on a T4

A left-biased choice is associative on totally ordered keys. Swapping
equal candidates can change the winner. For example, merging positions
0 and 2 before 1 and 3 can let position 2 beat an equally good position 1.
The T4 kernel combines adjacent segments in order, doubling their width
at each step. Every lane participates in all five shuffle stages of a warp's
reduction, and an absent tail contributes the product identity. Successive
launches read partial results in the same order. Keep arbitrary callbacks
and partially ordered keys sequential. Prove that each partial sum fits
its type before regrouping integer addition.

The optional device backend owns this ordered lane tree in
`_fp_gpu._reduction`. `_fp_gpu._indexed_reduction` owns native row transport,
physical capacity checks and the successive launches described by `WarpPlan`.
Selection totals and both indexed reduction experiments delegate to this
executor. It receives a codec and an explicit `ParallelMonoid`
witness, which names the existing algebra without implementing identity or
combination again. A codec transports native values as fixed words; it does
not decide how to combine them. A scalar codec checks exact type equality,
and the product codec preserves its optional extrema through the count.

Admission is deliberately separate from `Monoid` conformance. The witness
requires pure, repeatable, non-raising operations and representable
intermediates on the caller's validated domain. It permits adjacent ordered
regrouping, not permutation. The executor checks the native error type;
purity, associativity and the codec's round-trip law remain explicit author
obligations. It does not infer eligibility from an integer type or permit
floating-point reassociation. Ordinary indexed folds retain their original
order and typed errors. Padding contributes the identity, including when an
entire warp is inactive. Existing selection workspaces still require a
nonempty active domain.

### Binding independent sources on the device

`_fp_gpu._binding` separates launch operands from the owners that keep their
storage alive. A private `_DeviceBinding` validates its active domain on the
host and constructs an existing `_IndexedView` from native device operands.
Contiguous tensors use `_TensorBinding`; generated sources need no dummy
buffer. Composition remains in `_Pointwise` and `_Reindexed`. The product
experiment constructs the same observation view on the host and device.

The binding's native `Args` may encode to a different `DeviceArgs` type.
MAX performs that conversion, including tensor origins. Mojo 1.3 tuples do
not implement `DevicePassable`, so `_LaunchPair` delegates field encoding
to the native `DeviceTypeEncoder`. Its native field types retain their own
copy, move and destruction capabilities; a device representation need not
be a copyable host descriptor. These distinctions follow the native
[`DevicePassable` contract](https://github.com/modular/modular/blob/mojo/v1.3.0/Mojo/stdlib/std/builtin/device_passable.mojo).
`_LaunchRef` borrows an operand only while
MAX synchronously encodes it. Its host pointer never reaches the device.
Grouping launch arguments therefore adds no copies or destruction events
to an existing callback or storage owner.

Callers retain all owners until completion. Input storage stays read-only
and disjoint from scratch, answer and output, which are also distinct.
Transfers and synchronization remain explicit. A generated gather can
validate immutable positions with `_gather_view` before constructing its
device view. A mutable device index buffer cannot be trusted from its
length or a potentially stale host mirror; the indexed gather experiment
validates positions before copying them and keeps that buffer unchanged
through completion.

`Workspace.enqueue` retains its existing buffer signature. Its private
binding path shares validation and execution with generated and composed
sources. Every submission checks size, source domain and physical capacity
before any launch, even if a rule proves that no input needs reading.
Numerical admission remains the consumer's responsibility, separate from
source-domain validation. Prefix scans and compaction share the binding
boundary but retain their positional prefix algorithm.

The indexed single-sum experiment now uses the same adjacent row schedule
as the product reduction. Its former capped, strided sum used fewer scratch
rows and launches for large inputs. The shared schedule preserves the more
general ordered contract; Phase 8 measures that storage and launch-cost
tradeoff before making a performance claim.

The measurements below predate the shared executor. They remain historical
evidence; the consolidation plan schedules a fresh comparison after the
architectural changes are complete.

The experiment uses the same `Summary.combine` on the CPU and GPU.
Each intermediate row contains six 64-bit integers. A count of zero
identifies an empty row. The bounded inputs keep all sums representable.
The first launch reduces 1,048,576 inputs to 32,768 rows. Three more
launches reduce those rows to 1,024, then 32, then one. The last launch writes a separate output buffer. The program
checks a guard row after both the result and the partials.

| T4 workload, 1,048,576 inputs | Reduction µs | Map result µs |
|---|---:|---:|
| Mixed values | 188.7 | 10.2 |
| Every value tied | 189.6 | 10.8 |

Times are medians of seven O3 runs on a High RAM Colab Tesla T4 with
MAX 26.8.0. Reduction includes launch and synchronization. Mapping covers
the result and guard, 96 bytes in total. Verification of the scratch
buffer runs separately. Inputs are implicit ranges, so the experiment
measures no host-to-device input transfer.

Checking each optional candidate for presence before reading it let the
compiler remove an error path that survived a count check. For `sm_75`,
`ptxas` reported 36 registers per thread with no stack or spill traffic.

### Reproducing the product experiments

Run the first pair of commands on the CPU instance and the second on
the T4. Both programs check all six fields against a direct loop before
reporting success.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I experiments/iterator-fusion experiments/iterator-fusion/bench_consumers.mojo -o /tmp/bench_consumers
pixi run --locked /tmp/bench_consumers

pixi run --locked -e device mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I experiments/iterator-fusion experiments/iterator-fusion/consumers_gpu.mojo -o /tmp/consumers_gpu
pixi run --locked -e device /tmp/consumers_gpu
```

## Adjacent pairs and consecutive runs

For keys `[2, 2, 1, 2]`, an adjacent projection sees `(2, 2)`, `(2, 1)`
and `(1, 2)`. Run-length encoding produces `[(2, 2), (1, 1), (2, 1)]`.
The last 2 starts a new run. Global grouping would have to remember
the earlier 2s.

### What the cursor keeps

`_Neighbors` in `fp.iteration.runs` uses the existing iterator
driver and an initially empty scan carry. Construction pulls nothing.
Each step takes the pending item and the next input, saves one item
and optionally emits a result.

- `_adjacent` lends the two inputs to a non-raising projection and
  retains the later one for the next pair. Even a move-only value can
  participate twice. The projection cannot return a borrow that would
  outlive its owner. A source of length `n` yields `max(0, n - 1)` results.
- `_reduce_runs` seeds each run with its first key and value. Equal keys
  keep the first key and combine the values from left to right with a
  non-raising `Semigroup`. A different key starts the next run and
  releases the finished one. Exhaustion emits the final run once.
- `run_lengths` attaches an `Int` of one to each key with `tuple_right`
  and passes the result to `_reduce_runs` with `IntSumMonoid`. Each
  count must fit in `Int`.

The cursor saves the new neighbor before a consumer can stop or raise.
At a run boundary it has already pulled the first item of the next group.
Resuming uses that item without pulling it again. The cursor
marks itself exhausted before delivering the last run, even when the
consumer raises a typed error during delivery.

The state occupies one pending entry between steps, plus any storage
owned by the accumulator. An empty input yields nothing. A singleton
yields one run and no pairs. Input length alone generally cannot
predict the number of runs. An infinite run never yields its result.

### Independent reads and sparse output

`_AdjacentView` reads both positions of a pair. Interior inputs can be
read twice. `_RunHeads` preserves the input length and returns an
`Optional` at each position. Index zero and positions whose key differs
from the preceding key each own a run. Its owner folds forward with
the same `_merge_run` as the cursor. Other positions return `None`.
For the example above, the run lengths occupy positions 0, 2 and 3.

Use an indexed view only when independent repeated reads, comparisons
and combinations have no observable side effects and all origins remain
valid. Equality must be an equivalence relation. The cursor compares
with the first key, while the head test compares with the previous key.
Evaluating all positions takes linear work, including repeated reads.
The longest run determines the longest sequential chain.

### CPU results for adjacent pairs and runs

The [Phase 5 measurements](segment-measurements.json) use Mojo
1.3.0 (`421b1046`) and one core of a High RAM Colab Intel Xeon at
2.20 GHz. Each loop consumes 1,048,576 generated keys. The key at
position `i` is `((start + i) // width) & 7`, so a key repeats after
eight runs. Each O3 source result is the median of seven rounds.
Each round alternates nine pairs of calls with offsets 17 through 25
and checks that each result matches its native loop.

| CPU workload | Run width | Native ms | Library ms | Library / native |
|---|---:|---:|---:|---:|
| Adjacent, cursor | 7 | 3.215 | 5.109 | 1.59× |
| Adjacent, indexed | 7 | 3.224 | 5.061 | 1.57× |
| Run lengths | 7 | 3.023 | 3.663 | 1.21× |
| Sum and count, cursor | 1 | 2.963 | 5.481 | 1.85× |
| Sum and count, indexed | 1 | 2.971 | 14.932 | 5.03× |
| Sum and count, cursor | 7 | 4.062 | 4.868 | 1.20× |
| Sum and count, indexed | 7 | 4.059 | 14.442 | 3.56× |
| Sum and count, cursor | 257 | 3.888 | 4.864 | 1.25× |
| Sum and count, indexed | 257 | 3.897 | 14.628 | 3.75× |

The generated input makes division part of this benchmark. In the O3
assembly the native loops and the indexed adjacent projection specialize
the divisor. The cursor loops and indexed run reduction still contain
integer division instructions. The compiler inlined the operation that
attaches a count to each key and the indexed test for a run head.
Each position after the first still reads its predecessor. Every head
also walks forward through its run. These ratios include key generation.
Grouping keys already stored in memory could give different results.

Prefer the ordered cursor for host reductions over runs. On this
workload the indexed path takes about three times as long. For adjacent
pairs the two versions have similar costs. The indexed version computes
each interior key twice, while the cursor retains it between steps.

Three fresh-cache O3 source builds took a median 8.12 seconds for
`bench_segments` and 7.20 seconds for the `bench_indexed` control.
The executables occupied 141,360 and 82,288 bytes respectively, including
the reference loops and tests. For each program, the O3 source and
package builds produced identical executables.

### T4 results for consecutive runs

One thread per input computes an adjacent projection and tests for a
run head. The kernel writes four disjoint `Int32` planes for the
projection, key, sum and count. The final projection is zero. A zero
count identifies a position without a run. The kernel needs neither
atomics nor a separate compaction pass. The host skips empty inputs,
checks every output against the known run boundaries and checks 128
untouched guard elements after each plane's active region.

| Run width | Runs | Launch and synchronize µs | Map output µs |
|---:|---:|---:|---:|
| 1 | 1,048,576 | 91.6 | 1,301.9 |
| 7 | 149,797 | 169.7 | 1,300.4 |
| 257 | 4,081 | 711.3 | 1,299.3 |

These are medians of seven O3 runs on a High RAM Colab Tesla T4 with
MAX 26.8.0. Each launch processes 1,048,576 generated inputs starting
at offset 17. There is no input transfer. Mapping the full output
(16 MiB plus guards) costs more than the kernel at every width.
The timer stops before host verification. For `sm_75`, `ptxas` reported
34 registers per thread, zero stack bytes and no spills.

Longer runs leave fewer threads combining values. Keep this sparse
representation for experiments where the next device consumer can use
it directly. Compact output or cooperative reduction within a long run
would need separate measurements and an explicit ordering contract.

### Reproducing the segment experiments

Run the first pair on a High RAM CPU instance and the second on a
High RAM T4. Both programs check partial runs at either end of the
input, recurring keys, a single long run and partial blocks.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I tests -I experiments/iterator-fusion experiments/iterator-fusion/bench_segments.mojo -o /tmp/bench_segments
pixi run --locked /tmp/bench_segments

pixi run --locked -e device mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I tests -I experiments/iterator-fusion experiments/iterator-fusion/segments_gpu.mojo -o /tmp/segments_gpu
pixi run --locked -e device /tmp/segments_gpu
```

## Choosing an execution path

Consider `[3, -2, 4, 1]` and the predicate `x < 4`. The output you
need determines how much of the selection you have to compute.

| Operation | Result | Output storage |
|---|---|---|
| First match | `3` | One `Optional[Int32]` |
| Any match | `True` | One `Bool` |
| All match | `False` | One `Bool` |
| Match count | `3` | One `Int` |
| Stable compaction | `[3, -2, 1]` | The selected prefix of an `Int32` buffer, plus its length |
| Masked sum | `2` | One `Int64` |
| Inclusive masked scan | `[3, 1, 1, 2]` | One `Int64` per input, plus the final sum |

The scan preserves input positions. A rejected item adds zero and
repeats the previous sum. An empty input writes nothing and returns
zero. If only the sum matters, reduce contributions directly and avoid
allocating a packed copy or a prefix array.

### Comparing and projecting in one pass

Suppose you want the nonnegative readings from `[-2, 0, 3, 12, -1]`,
capped at seven. The private rule `_Rule(AtLeast(Int32(0)), _Minimum(Int32(7)))`
compares each original reading with zero and computes its minimum
with seven. Stable compaction gives `[0, 3, 7]`, the inclusive scan
gives `[0, 0, 3, 10, 10]` and the sum is ten. The first match is
`Optional(Int32(0))`. The match count is three, including that zero.

The rule in `fp.iteration._selection` keeps a separate Boolean mask
and projected values. A projection can turn a match into zero or
move it across the comparison bound without changing its membership.
For example, selecting values above seven and then capping at five
keeps the original eights. Each becomes five in the output.

| Choice | Supported values |
|---|---|
| Predicate with identity projection | Native scalar lanes supported by the predicate and execution target |
| Paired integer predicate and projection | Signed and unsigned 8-, 16- and 32-bit inputs |
| Projected element | Native scalar lane types supported by the operation and execution target |
| Exact sum and scan | Projected signed/unsigned 8-, 16- or 32-bit integers, widened to `Int64` before addition |
| Built-in predicates | `_Less`, `_AtMost`, `_Equal`, `_Unequal`, `AtLeast`, `Above` |
| Built-in projections | `_Keep` returns the input, `_Minimum` caps, `_Maximum` sets a floor and `_BitAnd` keeps the specified bits |

Use `_matching(predicate^)` to keep the original values. It derives the
identity projection from the predicate's input type. For example,
`_matching(_Less(Int32(3)))` keeps each reading below three. The
threshold benchmarks bind this rule in `masked_inputs.mojo`, so CPU and
device code receive the same comparison and runtime bound. An input
without integer facts can still use its own comparisons. For example,
`_matching(Above(Float32(0)))` compares floating-point values directly.

Use `_Then(_Minimum(Int32(7)), _BitAnd(Int32(5)))` to cap a reading
before keeping the specified bits. For 12 the result is 5. Applying
the mask first would give 4. A rule tests and projects the original
reading separately. To compare a transformed reading instead, compose
the transformation into the predicate.

Each private `_LaneOp` declares input and output element types and owns
its runtime operands. `_Then` requires the first output type to match
the second input. A `_Rule` requires a Boolean predicate result and a
projection taking the same input type. Its output type is independent.
Width belongs to each call.
An active GPU thread uses one lane. A CPU query can test a pack and
project a single value with the same stored operations. Neither path
builds an intermediate list.

A custom `Int32`-to-`Float32` operation can therefore be used with count,
any, all, find, positional iteration and compaction. Membership queries do
not invoke it. Find projects the first match once; compaction preserves order
and keeps output guards untouched. Boolean and wide-integer projections have
the same selection behavior. They cannot call the integer-specific `total`
or `scan`: these reject unsupported output types at compilation, even when a
predicate would reject every input. Input type admission remains unchanged.

### Selection by input position

The private `_select(view^, rule^)` in `fp.iteration._selection_views` accepts
any independently readable view whose element type matches the rule.
It keeps the source and the rule together. Construction reads nothing.
Each scalar read tests one input and projects it only if it matches.
The same code works on a borrowed window, a generated sequence, a
reversed gather with duplicate indices or a mapped zip.

For the five readings above, the selection has length five. Reading
the positions in order gives `[None, 0, 3, 7, None]`. Checked access
adds an outer `Optional` that describes whether the position itself
was readable.

| Read | Outer result | Payload |
|---|---|---|
| `positions.at(-1)` or a stale, out-of-bounds gather index | Absent | No source value |
| `positions.at(0)` | Present | Absent because −2 was rejected |
| `positions.at(1)` | Present | The selected zero |

Use `compact(positions^._cursor())` to pull just the matches. This
ordered iterator yields `[0, 3, 7]` without an intermediate list.
The position cursor knows its exact remaining input length. The compact
iterator cannot infer how many of those inputs will pass.
Taking two **inputs** before compaction gives `[0]`. Taking two
**matches** after compaction gives `[0, 3]`. To pair matches by
rank, compact each selection before zipping. Intersecting masks pairs
only values that passed at the same original position.

### Choosing what to compute

Use `_scalar(positions^)` to query any compatible indexed source one
position at a time. For a span-backed selection, `_packed[4](positions^)`
groups the five positions into two physical packs. Both use the same
consumers. A reversed or gathered view retains the scalar option.
Each query starts at the beginning of the selection. Move the source
back into ordered iteration with `query^._into_positions()._cursor()`.

| Query | Result for the five readings | Projection work |
|---|---|---|
| `count()` | `3` | None |
| `any()` | `True` | None |
| `all()` | `False` | None |
| `find()` | `Optional(Int32(0))` | Project the first matching input once, without reading it again. |
| `total()` | `10` | Add the widened value of each match. |
| `scan(prefix)` | Writes `[0, 0, 3, 10, 10]` and returns `10`. | Carry the sum across rejected positions. |
| `compact(output)` | Writes `[0, 3, 7]` and returns `3`. | Write each match in input order. |

A projection can have a precondition. For example, test `x > 0` before
computing `60 // x`. In a mixed pack the default path projects individual
matches, so neither rejected zeroes nor padding reach the division.
When every lane passes, the projection can process the entire pack.
The built-in projections declare `Total = True` because they accept
every input. That permits evaluating a full pack before masking its
result. A composition keeps this permission only if both stages have it.

### Why these operations can run in parallel

The selection owns its source, which must keep values and storage stable.
Each comparison and projection is independent and has no observable side
effects. Selection and compaction preserve the projected native type.
Only the exact integer sum and scan consumers widen accepted values
to `Int64` before addition. Their shared admission and widening policy is
`_ExactAddition`; it does not own a traversal.

Only `total` and `scan` check the exact addition limit before reading.
A count fits in the input length, and search and compaction need no
sum of projected values. For projected `UInt32` values
the limit is 2³¹ inputs because 2³¹ copies of 2³² − 1 sum to
2⁶³ − 2³¹. For every other admitted integer output the limit is 2³² inputs.
Even 2³² copies of −2³¹ sum to exactly −2⁶³. Every subset sum
therefore fits, including partial results after regrouping.

Keep arbitrary predicates, typed errors, floating-point sums and general
carry scans on their existing ordered paths. Neither an exact length
nor a non-raising callback gives permission to change evaluation order.
The predicate must accept every lane, including padding. The type
checks cannot prove independence or totality. The caller chooses the
device explicitly and can request a fixed CPU width.

### Selection execution strategies

Keep the same predicate and projection when switching between automatic
host execution, the explicit CPU controls and the device workspace.

| Input and result | Execution | Who manages storage |
|---|---|---|
| Any eligible indexed source | `_cpu(positions^)` chooses a traversal for each query after simplification. | The query retains the original owner. It borrows caller outputs. |
| Any eligible indexed source | `_scalar(positions^)` reads one input per step. | The selection retains the original owner. |
| A borrowed contiguous span | `_packed[8](positions^)` reads up to eight inputs per step. | The span keeps its borrow. The caller supplies scan and compaction outputs. |
| A contiguous device buffer matching the rule's input type | `Workspace[op, input_dtype, output_dtype].enqueue` launches the kernels for a total, scan or compaction. | The workspace owns scratch and results. The caller controls input transfers and synchronization. |

The private module `fp.iteration._selection_plan` decides what a query
requires from its length, typed rule and current input guarantees.
`_Membership` gives an exact count when every position passes or every
position fails. It can also supply an [integer test](#simplifying-integer-tests)
that the indexed count can use to locate the matching range.
For a total, scan or compaction, `_SelectionPlan` checks arithmetic,
reports the required output capacity and determines whether execution
needs any input values. The plan holds no storage or execution strategy.

On the CPU, a borrowed `Selection` calls the strategy's checked count and
compaction operations. A reusable host job binds its inputs and prepares
the same checks once per invocation. A count keeps its `_Membership`
with the bound selection so that an unresolved rank can still use ordered
or unique search. Compaction validates destination capacity before an
empty result can skip the writes. Other terminals carry no membership
proof.

Forcing SIMD still checks availability even when the count is known.
The report leaves `known_count` empty in that mode. Once the backend is
validated, execution can use the proof and skip input reads. Neither
`explain` nor a previous run supplies facts for the next invocation.

The experimental `_Query` in `tests/support/selection.mojo` keeps an owner for repeated
queries. Its strategy can count matches, find a decisive input,
reduce contributions, write prefixes and compact matches. The `_Batches`
implementation binds either an indexed scalar read or a span load at
compile time. Only the strategy and its temporary reduction view count
physical packs.

Both CPU and device traversals use `_contribution` in `fp.iteration._exact_addition`
to convert membership into unit weights or projected values into widened
summands. A selected zero contributes one to a rank and zero to a sum.
A new predicate or projection needs no new output kind.

The device path has a separate launch interface because queued device work
requires a context, device storage and an explicit synchronization
point. The private package `src/_fp_gpu` imports `fp` and MAX. A normal
build of `src/fp` excludes that package. The public iterator continues
to evaluate arbitrary callbacks in order.

### Choosing a CPU traversal

The experimental `_cpu` entry point in `support.selection` accepts
an indexed selection with a typed rule. It leaves validation, empty
results and [interval counts](#how-consumers-use-the-evidence) to the
shared strategy. Only a request that still needs traversal reaches
the CPU policy. The policy borrows the same selection for each call.

An indexed view can implement `_ContiguousView` when a complete pack
can be read in order without evaluating an element callback or staging
data. The borrowed span and the owned integer profile both implement
this contract. Their shared loader returns values. The span retains
its original borrow, and the profile lends its list only for the load.
A reverse, gather or computed view uses independent scalar reads.
Ordering and an exact length alone establish no physical layout.

The native input lane count, capped at 16, gives the candidate width
for contiguous storage. A projection also respects the native output
width. The [cost policy](architecture-consolidation.md#pass-4-cost-policy)
considers input length, partial packs, vector size and widening. The
[first calibration](array-fusion-refactor.md#phase-11-selecting-a-cpu-traversal)
measured eight-lane `Int32` packs.

| Request | Candidate width | Reason |
|---|---:|---|
| Find, any, all | Input width | Search tests membership. Only find projects the first accepted value. |
| Count | Input width | A rank contributes zero or one without projecting. |
| Total and stable compaction | Smaller of input and output widths for a total projection, otherwise 1 | Mixed packs with partial projections need individual guarded calls. |
| Inclusive scan | 1 | The measured scalar carry loop was faster at both tested densities. |

For example, take a 513-element contiguous `Int32` selection on a host
with 32-byte vectors. Its projection
divides by a positive input. The count can use eight-lane comparisons.
The total uses one lane so the division runs only for accepted inputs.
No choice samples values to estimate
density, consumes an iterator to inspect its length, or moves data to
a device. An ordered stream or ordinary callback keeps the
[iterator driver](iteration.md#terminal-driver) and its native effects.

### CPU storage and lane order

The pack adapter groups inputs in batches of 1, 2, 4, 8 or 16.
For 19 inputs at width eight, `_Batches._indices` gives the first
two packs to the main loop and just the third to the tail. The pack
count is independent of how many items match. A scalar traversal
has one pass with no tail.

Each complete pack uses a single load. For the last three inputs in
this example, the adapter reads exactly three items and initializes the
other five lanes to zero. It runs the same comparison, inverts the
result for a rejection search and then clears the five missing lanes.
This order handles predicates that either accept or reject zero.
Separating the two ranges lets the compiler omit all padding work
from the main loop. See the [timing comparison](array-fusion-refactor.md#timing-follow-up).

- The [contiguous queries](iteration.md#queries-on-a-borrowed-window)
  stop at the first pack that decides the answer. The rule can inspect
  later lanes within that pack.
- The exact sum folds complete packs with `_indexed_combine` and adds
  the tail with the same `SIMDSumMonoid`. A temporary `_Weights` view
  borrows the positions, so even a move-only source can supply the
  contributions.
- The match count accumulates unit contributions across complete packs,
  reduces the lanes once and counts the remaining inputs individually.
  An accepted zero contributes one to the count and zero to the sum.
- The scan doubles the distance between lanes at each step. Each lane
  reads the previous step's sums. Adding the preceding pack's total
  produces global prefixes. Zero padding preserves the final carry.
- Compaction skips empty packs and stores fully selected packs together.
  Mixed packs visit selected lanes in order. The returned count identifies
  the written prefix.

The caller supplies distinct, initialized output storage for at least
one element per input. The functions reject short buffers before reading
the first input or writing any output.
An unaligned full-vector load requires a complete pack inside the borrowed
span. A full scan store covers those same positions. For compaction the
write position cannot exceed the first input position of the current
pack, and a padded pack cannot pass the all-selected test. These bounds
justify the native pointer operations. The pointers stay inside the
operation, and tails use checked scalar accesses.

### CPU timing by width

These measurements cover the original threshold experiment. See the
[refactoring comparison](array-fusion-refactor.md#timing-follow-up)
for the later traversal with a separate tail.

The CPU and T4 use the same 1,048,576 signed values. Cutoffs of −120
and 120 select 32,766 items (3.1%) and 1,015,808 items (96.9%).
The CPU compares a direct native loop with the scalar specialization
and two explicit SIMD widths. Each method checks its results outside
the timer and uses preallocated storage.

| Operation | Selection | Direct ms | Scalar ms | 4 lanes ms | 8 lanes ms |
|---|---|---:|---:|---:|---:|
| Compact | Sparse | 0.729 | 0.438 | 0.428 | 0.337 |
| Compact | Dense | 0.950 | 0.548 | 0.456 | 0.340 |
| Sum | Sparse | 0.678 | 0.671 | 0.308 | 0.257 |
| Sum | Dense | 0.671 | 0.673 | 0.319 | 0.270 |
| Scan | Sparse | 0.806 | 0.700 | 1.441 | 0.769 |
| Scan | Dense | 0.804 | 0.695 | 1.442 | 0.765 |

These are O3 source medians from seven rounds on one pinned core
of a High RAM Colab AMD EPYC 7B12 with Mojo 1.3.0 (`421b1046`).
Each round takes nine samples and rotates which method runs first.
The compiler reports four native `Int64` lanes. Eight lanes gave the
fastest compaction and sum. The scalar scan won at both densities.
The SIMD scan has to combine lanes and propagate a carry between
packs. Choosing a single width for every operation would miss this
difference.

The [Phase 6 measurements](masked-measurements.json) include round
medians, input digests and instruction counts. The O3 assembly uses
packed 64-bit adds for the four- and eight-lane sums and scans.
Three fresh-cache builds took a median 5.09 seconds for `bench_masked`
and 5.21 seconds for the `bench_indexed` control. The executables,
including test and reference code, occupied 106,312 and 82,288 bytes.
For each program, source and package imports gave identical O3 binaries.

### How the T4 preserves positions

The device client uses `Int32` storage. It checks the strict upper bound,
nonnegative readings capped at seven, and the same cap followed by a bit
mask against independent scalar results. Kernel arguments carry one
scalar or a fixed-size `Array` of operands. The private `bind(args)`
function builds the same rule on the host for planning and inside the
kernel for execution. It must be pure, available on both targets and
independent of thread position and device contents.
The T4 timings below cover the original upper-bound experiment.

The client in `masked_gpu.mojo` checks the same operands on scalar CPU,
eight-lane CPU and GPU paths against independent ordered results.
`_fp_gpu.selection` owns the kernels, workspace and launch order.
The client handles the empty identity before device allocation.
The device entry point requires a positive length. Its read-only input
tensor, scratch, answer and optional vector use the actual buffer lengths.
Only the active positions participate in the result.

Each submission starts with the element type's bounds and the current
operands. The workspace can serve different buffers or a buffer changed
by earlier queued work. A profile of a host list cannot establish what
that buffer contains. When the rule alone excludes all matches, the
backend skips the input and scratch passes. It queues a zero for the
answer and, for a scan, clears the active output prefix. A whole-buffer
fill is valid only when the active range fills the allocation. A bounded
kernel preserves the suffix in larger allocations.

Each warp receives 32 adjacent positions. Every lane participates,
with zero contributions beyond the active tail. A sum uses the shared
ordered reduction and recursively reduces one total per warp.

For a scan, five shuffle stages compute local inclusive prefixes.
The next level reads each group's last valid prefix. Once the top
level fits in one warp, successive launches add each previous group's
global total to all positions in the next group. Each level has a
separate scratch range. Ordered launches keep the parent complete
before any child reads it.

Compaction applies the same scan to zeroes and ones. This first pass
only tests membership. The final pass repeats the test and projects
each match once. An accepted item with inclusive count `k` writes
to `k - 1`. Each destination
has one writer, so the last pass preserves input order without atomics.
This also gives a way to align independently filtered streams by
accepted position. Each stream would need its own compaction.

### Sizing device scratch space

The selection and product reductions use the same `WarpPlan`. It records
the input count, number of groups and scratch offsets at each level in
a fixed-size host array. A scan also uses these levels in reverse when
distributing prefixes. Only the row contents depend on the reduction.

At the experiment's capacity of 1,048,576 inputs, the first level has
32,768 groups. The following levels have 1,024, 32 and one. A sum writes
the final answer directly, so its scratch holds 32,768 + 1,024 + 32
rows. Scan and compaction also keep a prefix for each original input.

| Operation | Scratch rows before guards | Full-length output |
|---|---:|---|
| Sum | 33,824 | None |
| Inclusive scan | 1,082,400 | One `Int64` per input |
| Stable compaction | 1,082,400 | Space for one `Int32` per input |

Use `Workspace[op, input_dtype, output_dtype].allocate(ctx, capacity)`
to reserve a workspace once. The output parameter defaults to the input
type, preserving `Workspace[op, dtype]` calls. Compaction owns output
storage of the projected type; scan output, scratch and scalar answers
remain `Int64`. For example, `Workspace[.compact, .int32, .float32]`
selects integer inputs and writes floating-point projections. The capacity and each active input length are runtime values.
For a single-warp sum, the kernel takes a valid one-slot scratch buffer
and leaves it untouched. Larger sums reserve only the intermediate rows.
The scalar answer occupies one slot. A sum has no vector allocation.

The client can request larger allocations using `min_scratch`,
`min_answer` and `min_output`, in elements. The benchmark uses these
minimums for its guard regions. Only the benchmark knows the sentinel
or the number of guard slots. The logical capacity stays fixed even
when the buffers have extra room.

The caller can also move existing buffers into a workspace. Use distinct
allocations from the same context. Keep them and the input alive until
queued work completes. `Workspace.schedule(n)` describes the physical
warp levels for a given length. Each enqueue checks the logical capacity
and physical extents, including scratch, even when the selection plan
can skip every level. The schedule supports up to 2³⁰ positions so
its offsets fit in `Int32`. Reuse the workspace after consuming its
previous results. No synchronization or host transfer occurs in enqueue.

In generic Mojo 1.3 code, access the vector inside
`comptime if op != .total`, as in `masked_gpu.mojo`. A concrete
`Workspace[.compact, .int32]` can still have an unresolved conditional field
type during method lookup. Use
`ref output = rebind[DeviceBuffer[DType.int32]](work.output)` to
borrow its buffer. For `Workspace[.scan, .int32]` use `DType.int64`.
`rebind` checks type equality without copying or converting the data.

### T4 timing with transfers

| Operation | Selection | Upload µs | Device µs | Map µs | Round trip µs |
|---|---|---:|---:|---:|---:|
| Compact | Sparse | 363.1 | 149.5 | 342.7 | 854.2 |
| Compact | Dense | 363.4 | 165.4 | 344.0 | 873.2 |
| Sum | Sparse | 356.0 | 72.1 | 13.9 | 445.1 |
| Sum | Dense | 358.0 | 73.0 | 14.5 | 445.2 |
| Scan | Sparse | 358.9 | 161.3 | 662.4 | 1,183.7 |
| Scan | Dense | 359.5 | 161.2 | 662.1 | 1,182.2 |

Each column is a median over seven O3 runs on a High RAM Colab Tesla T4
with MAX 26.8.0. The round trip measures each run from the start of
the input copy through host access to the last result. It includes
synchronization after upload and computation. Allocation, input staging,
guard fills and verification are outside the timer.

The upload covers 4 MiB plus a guard. Each operation maps a scalar
and guard. Compaction also maps the entire 4 MiB output capacity plus
its guard, even for sparse selections. A scan maps 8 MiB plus its guard.
For a chain of device consumers, keep intermediate values on the device
when possible. For a host result, include the output cost in the decision.
The five `sm_75` kernels used 12–16 registers per thread, zero stack bytes
and no spills.

For these inputs the T4 finished each computation faster than the
best CPU path when the data stayed on the device. The CPU finished
all six cases sooner when the comparison included the round trip.
Keep the execution choice explicit. A pipeline that already owns
device buffers has different costs from one starting with a host list.

### Reproducing the masked experiments

Use the CPU instance for the first pair of commands and the T4 for the
second. The CPU argument selects nine timing samples per large case.
Both programs compare every output against a separate scalar reference.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I tests -I experiments/iterator-fusion experiments/iterator-fusion/bench_masked.mojo -o /tmp/bench_masked
pixi run --locked /tmp/bench_masked 9

pixi run --locked -e device mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I tests -I experiments/iterator-fusion experiments/iterator-fusion/masked_gpu.mojo -o /tmp/masked_gpu
pixi run --locked -e device /tmp/masked_gpu
```

To check the optional backend independently, use a fresh directory
for the two packages. The standalone workspace test needs only those
packages and the device environment. It checks signed and unsigned
8-, 16- and 32-bit inputs, changing cutoffs, workspace reuse and
rejection before any writes.

```sh
mkdir -p .cache/device-check
pixi run --locked mojo precompile --Werror -I src src/fp -o .cache/device-check/fp.mojoc
pixi run --locked -e device mojo precompile --Werror -I .cache/device-check \
  src/_fp_gpu -o .cache/device-check/_fp_gpu.mojoc
pixi run --locked -e device mojo build --Werror -j 2 -O3 -I .cache/device-check \
  tests/device/test_selection_workspace.mojo -o /tmp/selection_workspace
pixi run --locked -e device /tmp/selection_workspace
```

Use `-I src` alone for the source test. Repeat each client at `-O0`.
The host package can also be precompiled in the device environment.

## Ordering, uniqueness and bounds

Suppose the view yields `[9, 9, 5, 5, 1, 1]`. A query for 12 can
return zero using just the bounds. Finding both edges of the run of 5s
gives a count of two. Taking every second position yields `[9, 5, 1]`.
It still has descending order. The general slice rule cannot prove that
the duplicates are gone, so a count must allow for multiple hits.

### Which facts survive a transformation

`fp.iteration._properties` tracks weak ordering, whether every value is
distinct and an inclusive interval enclosing all values. Unknown order
permits any sequence. Absence of a uniqueness guarantee permits either
distinct or repeated values. Full native integer bounds are always safe.
On a 64-bit host or device, views of native `Int` and signed or unsigned
8-, 16- and 32-bit integers can provide these facts. Comparisons use
lossless `Int` values. The view keeps its original element type.

| Source or transformation | Guarantees available without inspecting the result |
|---|---|
| Stride | The step gives direction. A nonzero step makes values unique. The endpoints bound the values. If the endpoint arithmetic could overflow, decline the shortcut. |
| Slice or remaining suffix | Keep order and uniqueness. Tighten the interval when the source is strictly ordered. |
| Reverse | Swap ascending and descending. Retain uniqueness and bounds. |
| Repeat each item | Retain order and bounds. Repeated positions lose uniqueness. |
| Repeat the whole sequence | Keep bounds. Multiple passes over a sequence of length greater than one lose both ordering and uniqueness. |
| Gather | Compose the directions of data and positions. Uniqueness needs distinct values and distinct positions. Position bounds can narrow the data interval. |
| Typed identity | Preserve all three facts. |
| Typed floor or cap | Preserve order and clamp the interval. Retain uniqueness when the entire input interval is unchanged. |
| Bit mask | Forget order and uniqueness. A nonnegative mask bounds every result between zero and the mask. |
| Arbitrary map or zip | Forget all three facts, even if the callback happens to be the identity. |

All position transforms use the same rule on `_Reindexed`. The rule
combines facts from the source and the position view. Asking for facts
does not invoke an element callback. Ordinary borrowed spans carry no
cached value facts.

In a strictly ordered integer sequence, skipping one position advances
the value by at least one. For example, take positions 1 and 2 of
`[21, 12, 9, 5, 0]`. Skipping the first position lowers the upper bound
to 20. Skipping the last two raises the lower bound to 2. The actual
values are 12 and 9. These conservative bounds need no reads. The rule
avoids subtracting the value endpoints, which could overflow. Repeated
positions can still narrow the interval even when they lose uniqueness.

Use `_map_independent(view^, _AtWidth(op^))` for an integer operation
that accepts every input. A total operation can still scramble the order or collapse two
values. Its default rule forgets every fact. A typed composition passes
the first stage's guarantees to the second. For example, capping
`[1, 4, 8]` at four gives `[1, 4, 4]`. The result remains sorted, so a
search can use both edges of the equal run. Assuming uniqueness would
give the wrong count. A noninteger intermediate ends the integer proof.

### Simplifying integer tests

An operation can supply two kinds of evidence. Its `_transfer` method
propagates conservative bounds from inputs to outputs. Its `_preimage`
method works backwards, giving the exact input test equivalent to a
test on its output. A predicate describes its accepted values through
`_test`. Each method can decline independently.

For example, the predicate `min(x, 7) == k` has three cases.

| Key | Equivalent test on the original value | Implication for a count |
|---|---|---|
| 8 | Always false | No reads |
| 7 | `x >= 7` | A single boundary on an ordered source |
| 4 | `x == 4` | At most one hit if the source is unique |

The cap merges values at seven. Even if every original value is
distinct, many positions can match the second case. A later projection
still receives each original `x`. For inputs `[6, 7, 8]` and projection
`60 // x`, the last two positions contribute eight and seven, respectively.
The scan yields `[0, 8, 15]` and compaction writes `[8, 7]`.

`_IntTest` describes a closed interval or its complement. For instance,
`x < k` excludes `[k, Int.max]`. This representation supports all six
comparisons without adjusting a key by one. A composition passes bounds
forward, then carries the test back through the operations in reverse
order. The identity, floor and cap support that step. A bit mask can
still prove that `(x & 3) == 4` is impossible. For `(x & 3) == 2`, hits
can be scattered throughout a sorted input, so the original predicate
runs. A noninteger intermediate also ends the proof.

### How consumers use the evidence

`_Membership.count()` resolves uniform and empty domains without reading
values. Both queries and equality counts delegate this step to
`_count_known_or` in `_count_dispatch`. An unresolved positional count calls
`_SelectionStrategy.count`, so an explicit strategy retains its choice of
algorithm. `_count_equal` and the built-in strategies use `_count_indexed_or`
in `_indexed_count`. It combines eligibility from `_count_plan`, preference
from `_count_policy`, indexed execution and the caller's typed fallback.
Ordered search requires proven order. Unique search requires proven uniqueness
and a single-key test. Those eligibility decisions
do not read values and are separate from the estimated preference.

For ordered inputs, binary searches locate the edges of the interval in either direction.
A unique equality hit needs no second search. A complement uses the
input length minus the interval count, even when the accepted positions
form two separate runs.

The shared preference uses a conservative read budget. It selects ordered search
only when two binary searches plus one candidate check cost fewer
worst-case reads than a linear pass. For positive length `n`, the budget
is `2 * (floor(log2(n)) + 1) + 1`. This is a bound on reads, independent
of timing. With only a uniqueness guarantee, the first occurrence of
a single key settles both equality and inequality counts. Otherwise
each consumer keeps its original traversal, including SIMD on eligible
spans. The count shortcut never runs a projection or renumbers positions.

`_selection_count` binds that policy to the strategy's rank reduction.
Direct frequency queries and the built-in strategies share
[`_count_matches`](architecture-consolidation.md#pass-3-shared-membership-counts)
for linear work. A different strategy can choose linear execution even
with eligible order evidence. The GPU frequency client uses the same
indexed searches and scalar fallback without importing the host query adapter.
Ordered monoid folds remain independently reusable in `_view_terminals`.
The [consolidation record](architecture-consolidation.md#phase-2-separate-counting-decisions-and-execution)
describes the ownership and verification of these boundaries.

`_gather_view` can skip the initial scan of positions when the entire
known interval lies within the source. A wider interval does not prove
that an invalid position occurs. For example, slicing `[-2, 0, 2, 4, 6]`
down to `[0, 2, 4]` leaves bounds of −1 and 5. All three positions
are valid for five inputs. The fallback checks every actual position
before any source value is read. The span-based gather delegates to
this same validation. The [read-time check](#aliasing-consumption-and-lifetime)
protects the source independently of this construction step.

For a positional selection, intersect the element type's range with
the facts guaranteed by the current view. An unprofiled `UInt32` source
already rules out `x < 0`. A rule can narrow this range further.
For example, `min(x, 7) > 7` always fails. Changing the cap to eight
requires reading an unprofiled source even if it happens to contain
only values below seven.

The queries `count`, `any` and `all` can skip traversal
when the predicate has a single answer for the entire interval.
Testing `x >= 0` on values bounded by 0 and 7 proves every input passes.
Testing `x == 3` on that interval needs a traversal, even though both
endpoints fail. Equality can rule out a key outside the interval or
accept every value in a matching singleton interval. The projection
after selection plays no part in this decision. On empty inputs the
answers remain zero, false and true respectively. When the CPU query
proves that no input qualifies, find returns no value, the total and
compaction count are zero and the scan writes a zero per input.
Output size and arithmetic checks still run first.

### When to inspect a list

For repeated queries, `_IntegerProfile[dtype]` in `tests/support/profile.mojo` takes
ownership of a list and inspects it once. Its inspection loop lives with
the storage owner; the logical `_properties` module only describes and
transforms facts. Use `_IntegerProfile[.int](items^)` for a list
of native `Int` values.
The pass computes bounds, tests both orderings and
checks adjacent equality. Only a monotone sequence with no equal
neighbors proves uniqueness this way. An unsorted list keeps its bounds
without allocating a set. Inspection takes linear time and constant
additional space when the caller transfers the list.

The owner matters. On Mojo 1.3.0, a list element could change from 2
to 0 while a read-only span still observed the list. A bound cached
before that write incorrectly ruled out 0. The profile now moves the
list and exposes no mutating operation. Move an explicit copy if the
original list must remain available. That choice adds linear storage.

The [original Phase 7 measurements](property-measurements.json) predate
the extension to typed maps and narrower integers. They compare frequency
queries over 1,048,576 integers in descending runs of eight. The direct
loop and plain span read the entire input for each key. The last three
columns query the same profile with different setup costs.

| Queries | Direct µs | Plain span µs | Reuse profile µs | Inspect and query µs | Copy, inspect and query µs |
|---:|---:|---:|---:|---:|---:|
| 1 | 588.56 | 576.21 | 0.54 | 1,344.15 | 1,916.39 |
| 32 | 17,416.60 | 17,443.86 | 19.44 | 1,356.65 | 1,932.89 |

Scan directly for a single lookup on this input. At 32 queries, moving
and inspecting the list was about 12.8 times faster than scanning it
for each key. Even including a copy, the batch was about nine times
faster. Expect smaller savings on unordered data where most keys fall
inside the observed interval.

These O3 source results use one pinned core of a High RAM Colab AMD
EPYC 7B12 with Mojo 1.3.0 (`421b1046`). Each of seven rounds takes
nine samples, rotating the first query method. Each sample adds its
own setup costs before computing the medians. The inspection alone
took a median 1,342.78 µs. Copying took 566.45 µs. The smallest times
include timer and dispatch overhead.

Three fresh-cache builds took a median 4.27 seconds for
`bench_properties` and 5.06 seconds for the `bench_indexed` control.
Their executables occupied 70,168 and 82,288 bytes including tests.
For each program the O3 source and precompiled imports produced
identical executables.

### Frequency queries on a T4

One thread answers one query over 32,768 generated values. Keys include
hits, interior gaps and misses beyond both endpoints. An identity map
drops the facts for the full-scan control. Both paths compute the same
answers and check the 128 untouched slots following the output.

The host and device clients also clamp each input to the interval
from −2 to 2. They compare counts for seven keys against a separate
histogram, with and without the derived facts. The timings below cover
the original unclamped workload.

| 1,025 queries | Full scan µs | With facts µs | With facts and readback µs |
|---|---:|---:|---:|
| Ascending, runs of four | 7,083.2 | 23.4 | 33.3 |
| Descending, unique | 7,082.8 | 19.6 | 28.8 |

Times are medians of seven O3 runs on a High RAM Colab Tesla T4 with
MAX 26.8.0. The first two columns include launch and synchronization.
The last includes mapping 4,612 bytes of results and guard space.
The two kernels used 30 and 41 registers per thread, no stack and
no spills. No input upload or profiling was necessary. These figures
compare a full scan per query with binary search on an implicit view.
They do not estimate the cost of profiling or transferring a host list.

### Reproducing the property experiments

Run the first pair of commands on the CPU instance and the second on
the T4. The host control accepts a sample count from one through nine.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I tests -I experiments/iterator-fusion experiments/iterator-fusion/bench_properties.mojo -o /tmp/bench_properties
pixi run --locked /tmp/bench_properties 9

pixi run --locked -e device mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I tests -I experiments/iterator-fusion experiments/iterator-fusion/properties_gpu.mojo -o /tmp/properties_gpu
pixi run --locked -e device /tmp/properties_gpu
```

## Device qualification

On December 24, 2026, both controls in `docs/examples/device/` passed
on separate High RAM Colab machines running Linux x86-64 and Mojo 1.3.0
(`421b1046`). Each used both source and precompiled imports at O0 and O3
with `--Werror`. Both environments produced the same `fp.mojoc` bytes.

| Control | Target | Result per build |
|---|---|---|
| `host.mojo` | AMD EPYC 7B12, default environment | 65 vectors matched the reference |
| `run.mojo` | Tesla T4, CUDA driver 580.82.07, MAX 26.8.0 | Kernel compiled for the GPU, ran and matched all 1,040 lanes |

The [expanded device example](max-integration.md#7-ordinary-operations-inside-kernels)
now checks 32 outputs per input. The counts above describe the earlier run.
Both controls compare the calculation in `core.mojo` with an independent
reference for inputs from −32 to 32. The GPU control launches two
blocks of 64 threads for 65 inputs and checks the result after mapping
the output to the host. The kernel asserts its target at compile time.
The program also rejects a CPU context. This exercises kernel-local
operations including a sequential fold. The [indexed kernel and cross-thread reduction](#the-same-projection-on-a-t4)
exercise a separate workload.

To repeat the source checks with the [locked environments](../contributing/development.md),
run the first pair of commands on a host and the second on a CUDA machine.

```sh
pixi run --locked mojo build -j 2 --Werror -O3 -I src -I docs/examples/device \
  docs/examples/device/host.mojo -o /tmp/fp-host
pixi run --locked /tmp/fp-host

pixi run --locked -e device mojo build -j 2 --Werror -O3 -I src -I docs/examples/device \
  docs/examples/device/run.mojo -o /tmp/fp-device
pixi run --locked -e device /tmp/fp-device
```

For O0, replace `-O3` with `-O0`. For precompiled imports, replace
`-I src` with `-I` followed by the directory containing `fp.mojoc`.

Record host execution, accelerator compilation and actual device execution
separately. A host pass cannot establish device compatibility. Keep the
kernel entry point small. Pass fixed-width dimensions and native device
views, validate sizes and aliasing before launch, handle empty inputs
without launching and guard the final partial block. Keep storage live
through completion. Follow the existing [asynchronous ownership rules](async-state-machines.md#external-and-heterogeneous-work)
if a future host adapter submits work on another task's behalf.

## Implementation sequence

| Phase | Deliverable | Decision before expanding |
|---|---|---|
| 1. Establish the contracts (complete) | Audit source and adapter capabilities. Establish host and device baselines. Propagate exact remaining counts through wrappers and one-to-one stages. | Compare known and unknown paths after partial consumption. Verify calls, errors, cleanup and unchanged short-circuiting. |
| 2. Share indexed operations (complete) | Run the range-pair experiment on CPU and GPU. Add the trivial Array storage experiment. | Require equal results and preserve origins. Check generated loops, allocation traffic, stack size and kernel resource use. |
| 3. Extend index transformations (complete) | Add eligible pointwise maps, zip and slicing. Evaluate reversal, repetition and gathering as views. | Define bounds, duplicate reads, aliasing and storage lifetime before exposing a public view. |
| 4. Compose consumers (complete) | Start with `ProductMonoid` and `fold_map`. Test sum and count in one traversal, then extrema with stable ties. | Add a more general fold only for demonstrated gaps in initialization, independent stopping or finalization. |
| 5. Add adjacent and segmented operations (complete) | Derive adjacent projections, run-length encoding and consecutive reductions from shared state transitions. | Resolve overlap, final partial groups, empty inputs and move-only payloads before public APIs. |
| 6. Specialize execution (complete) | Compare scalar, CPU SIMD and GPU implementations of selection, reduction and eligible associative scans. | Measure dense and sparse data, tails, numerical behavior and end-to-end cost including transfers. |
| 7. Extend value properties (complete) | Propagate ordering, uniqueness and numeric bounds through indexed integer views. | Require a consumer that can legally use each fact and an equivalent test with the fact removed. |

For every phase, compare the specialized and generic forms with the
same inputs. Follow Parrot's [evaluation counters and property tests](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/tests/test_properties.cu#L39-L78).
Check zero, singleton, unequal and partially consumed inputs, observable
callbacks, first errors and exactly-once destruction. Measure compile time
and code size alongside throughput. Retire superseded implementations
once all their consumers and contracts are covered. Keep host release
[verification gates](../contributing/development.md#verification-gates)
intact and report device results separately by compiler, hardware and workload.

Phase 1 passed 124 focused checks across source and precompiled imports
at O0 and O3. Each configuration included 21 runtime, integration and
ownership programs, four example output checks and six expected compiler
rejections. The [measurement record](remaining-measurements.json) lists
the programs. The host and T4 controls ran separately.

Phase 2 passed 92 focused checks across the same four configurations.
Each included 16 runtime, integration and ownership clients, two examples
and five expected compiler rejections. The new cases check all valid
suffixes for paired lengths zero through four, invalid positions, length
overflow, partial traversal across moves and preservation of borrowed
origins. The CPU and GPU experiments ran separately.

Phase 3 passed 100 focused checks. Each of the four configurations
ran 17 runtime, integration and ownership clients, two examples and
six expected compiler rejections. These include repeated reads of
move-only outputs, partial traversal, invalid bounds, overflow, cleanup
on failure and early exit, and rejection of a gather that would outlive
its indices. CPU and GPU measurements ran separately.

Phase 4 passed 148 focused checks. Each configuration included 26
runtime, integration, ownership and law checks, three example outputs
and eight expected compiler rejections. The tests include initialization
and combination failures, move-only winners and rejected candidates,
and 125 three-key inputs under both adjacent groupings. Each experiment
also ran at O0 and O3 with source and package imports.

Phase 5 passed 132 focused checks. Each configuration included 24
runtime, ownership and integration programs, three example outputs
and six expected compiler rejections. The new tests compare all 255
binary sequences through length seven with direct loops. They also
cover order-sensitive concatenation, early stops, resumption after a
typed error, destruction of move-only keys and values, and rejection
of raising lazy reducers and mismatched origins. The CPU and T4
experiments ran separately in all four configurations. The CPU
segment program also passed each configuration with a 1 MiB stack
and a timing argument of 4,096.

Phase 6 passed 128 focused checks. Each configuration included 22
runtime, ownership and integration programs, three example outputs
and seven expected compiler rejections. The new runtime test covers
1,750 combinations of input length, cutoff and width. It checks
unaligned suffixes, extreme signed values, padding and short buffers.
The CPU and T4 experiments passed in all four configurations. The
CPU experiment also passed all four with a 1 MiB stack. Device tests
include signed totals beyond 32 bits in both directions, partial warps,
multiple levels and guards after each output and the scratch region.

Phase 7 passed 148 focused checks. Each configuration included 26
runtime, ownership and integration programs, three example outputs
and eight expected compiler rejections. Tests compare every combination
of retained facts with direct counts for five keys on all 1,093
sequences of length zero through six over three values. Read counters
check early stops and skipped validation. Other cases cover overflow,
loose bounds, transformations, partially consumed views and rejection
of aliases that would survive an ownership transfer. CPU and T4
experiments passed all four configurations. The host benchmark also
passed each with a 1 MiB stack.
