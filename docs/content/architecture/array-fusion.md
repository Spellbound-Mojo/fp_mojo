# Array fusion and GPU compatibility plan

**Phase 1, December 24, 2026.** A collector can now reserve a List for
the remaining outputs of a partially consumed pipeline. The
[host and GPU controls](#device-qualification) also run on the pinned
toolchain. Indexed execution and parallel reductions are still planned.

The target is to write an element operation once and use it in an
ordered iterator, a counted CPU loop or an explicit GPU kernel when
its contract permits. Existing code keeps its
evaluation order, ownership, errors and short-circuit behavior. This page
tracks development separately from [release qualification](../guides/status.md).

Consider two ranges, a pointwise combination and a sum. The ranges can
supply both values at index `i`. An ordered loop can visit those pairs
in sequence. A GPU kernel can evaluate independent pairs concurrently.
Combining their results in a tree requires a separate reduction contract.
Each of these decisions needs different information.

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

| Responsibility | Owner and proposed change |
|---|---|
| Invocation and effects | Keep `fp.callables` and `iteration._callbacks` responsible for native signatures, captures and typed errors. Extract a common element operation when more than one traversal needs it. |
| Sources and storage | Generalize `iteration._advance` to describe the remaining extent and available access. Share Array eligibility checks with `algebra.collections` in a lower-level module. |
| Ordered traversal | Keep `iteration._terminal` responsible for pulling, forwarding, resumption and stopping. Keep `iteration.chaining` a forwarding layer. |
| Indexed traversal | Let a finite view describe how to read a logical position. Share the counted loop with `control._loops._indexed` where the contracts match. If both layers need a common primitive, move it below both and keep the [dependency graph](overview.md#layers-and-dependency-direction) acyclic. |
| Accumulation | Reuse the accumulator and monoid owners in `fp.algebra`. Keep each operation's identity, update, completion and error rules together. |
| Device execution | Put MAX imports, layout adaptation, transfers, launches and synchronization in optional device clients. Keep host-only imports and precompilation independent of MAX. |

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
direct loop leaves room for the [indexed experiment](#first-end-to-end-experiment).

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

Use two finite ranges with different starting offsets, a pure integer
projection and one output per pair. Check the same projection with a
handwritten reference, the existing `zip_with` path, a counted CPU loop
and a caller-launched kernel. Write the individual outputs first. This
isolates indexing and invocation from parallel reduction order. Then
compare the ordered CPU sum and an explicitly associative device reduction
on bounded inputs. Keep launch and transfer costs separate.

The [saved zip measurements](manual-scan-measurements.json) on Linux
x86-64 with Mojo 1.3.0 at O3 motivate this choice. On 1,048,576 inputs
the plain range sum took 1.319 ms against 0.712 ms for the direct loop
with source imports. The dense-left, sparse-right case took 0.443 ms
against 0.416 ms. Use both as controls for any replacement.

For Arrays, measure the distinct paths separately. A raw consuming
terminal already borrows its owning iterator in place. A lazy cursor
currently [buffers the Array in a List](iteration.md#consuming-arrays-and-borrowed-callbacks).
Test an owner plus an index for trivial payloads. Measure stack use,
bytes moved, allocations, early abandonment and throughput as the width
grows. Retain the safe fallback for nontrivial owners. Moving the native
owning Array iterator has [failed cleanup checks](performance.md#decisions)
on the pinned compiler.

## Device qualification

On December 24, 2026, both controls in `docs/examples/device/` passed
on separate High RAM Colab machines running Linux x86-64 and Mojo 1.3.0
(`421b1046`). Each used both source and precompiled imports at O0 and O3
with `--Werror`. Both environments produced the same `fp.mojoc` bytes.

| Control | Target | Result per build |
|---|---|---|
| `host.mojo` | AMD EPYC 7B12, default environment | 65 vectors matched the reference |
| `run.mojo` | Tesla T4, CUDA driver 580.82.07, MAX 26.8.0 | Kernel compiled for the GPU, ran and matched all 1,040 lanes |

Both controls compare the calculation in `core.mojo` with an independent
reference for inputs from −32 to 32. The GPU control launches two
blocks of 64 threads for 65 inputs and checks the result after mapping
the output to the host. The kernel asserts its target at compile time.
The program also rejects a CPU context. This exercises kernel-local
operations including a sequential fold. The indexed range-pair kernel
and cross-thread reduction are separate experiments.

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
| 2. Share indexed operations | Run the range-pair experiment on CPU and GPU. Add the trivial Array storage experiment. | Require equal results and preserve origins. Check generated loops, allocation traffic, stack size and kernel resource use. |
| 3. Extend index transformations | Add eligible pointwise maps, zip and slicing. Evaluate reversal, repetition and gathering as views. | Define bounds, duplicate reads, aliasing and storage lifetime before exposing a public view. |
| 4. Compose consumers | Start with `ProductMonoid` and `fold_map`. Test sum and count in one traversal, then extrema with stable ties. | Add a more general fold only for demonstrated gaps in initialization, independent stopping or finalization. |
| 5. Add adjacent and segmented operations | Derive adjacent projections, run-length encoding and consecutive reductions from shared state transitions. | Resolve overlap, final partial groups, empty inputs and move-only payloads before public APIs. |
| 6. Specialize execution | Compare scalar, CPU SIMD and GPU implementations of selection, reduction and eligible associative scans. | Measure dense and sparse data, tails, numerical behavior and end-to-end cost including transfers. |
| 7. Extend value properties | Add ordering, uniqueness or numeric domain facts one at a time. | Require a consumer that can legally use each fact and an equivalent test with the fact removed. |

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
