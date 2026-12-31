# Iteration

`fp.iteration` implements folds, lazy adapters and terminal operations using
Mojo's iterator protocol. Every adapter is a native `Iterator`, whose
advancement raises only `StopIteration`. The package adds operations and
ownership forms that are missing from the standard library.

## Native first

| Capability | Source | Why |
|---|---|---|
| `Iterator`, `Iterable`, `IterableOwned`, `iter`, `next` | `std.iter` | The protocol itself |
| `chain`, `zip`, `enumerate`, `empty`, `once`, `peekable` | `std.iter` | Standard adapters, imported directly |
| `take`, `drop`, `take_while`, `drop_while`, `cycle`, `product` | `std.itertools` | Standard adapters with their own copy constraints |
| Truth-value `any`/`all` over borrowed iterables and SIMD lanes | `std` | Kept canonical; not reimplemented |
| `List(iterable)` | `std.collections` | Collection from copyable elements |
| `map` | `fp.iteration` | `std.iter.map` takes a compile-time thin function and requires a copyable output; the library adds move-only outputs, captured callbacks and library callables |
| `filter`, `filter_map`, `flatten`, `flat_map`, `scan_left` | `fp.iteration` | No lazy standard equivalent |
| `find`, predicate `any`/`all` | `fp.iteration` | Standard forms take no predicate and do not consume a move-only iterator |
| `collect_list` | `fp.iteration` | `List(iterable)` requires copyable elements and does not consume a single-pass iterator |
| `fold_left`, `reduce`, `reduce_optional`, `fold_until` | `fp.iteration` | No standard fold |
| `collect_results` | `fp.data` | The library `Result` has no standard aggregation |

A source is a native iterator or an owned collection. `_advance._Source[S]`
selects the iterator at its current position, even for a value that also
implements `IterableOwned`. Other collections supply their owning iterator.
`flatten` applies the same rule to inner values. Lazy adapters use `_source`
to store a movable cursor. A terminal can also use an owning Array cursor
in place for the duration of a call.

## Lookahead and independent reads

A run ends at the first different value or at exhaustion. For a stream
of readings `[2, 2, 1, 2]`, there is no way to return the exact first
count after reading only the two 2s. The next reading might be another 2.
[`run_lengths`](../reference/iteration.md#count-consecutive-runs) takes
the 1 and saves it. That extra read is observable on a live source.

| Capability | What the consumer may do | What the source may do |
|---|---|---|
| Native `Iterator` | Take the next owned item once. The consumer may retain it. | Read a stream, mutate a capture or wait for input. |
| Native `peekable` adapter | Inspect the next item repeatedly, then take it. | The first peek can pull upstream. Subsequent peeks reuse the buffered item. |
| Private `_ContiguousCursor` | Inspect the unread suffix and advance by a checked prefix length. | Expose stable storage in pull order without running callbacks. |
| Independent indexed view | Read a valid position without advancing a cursor. | Recompute a value only when repeated reads preserve semantics and origins. |

Keep `Iterator` as the baseline. A separate `Stream` trait would add
no operation. A `peek` method alone cannot authorize speculative work.
For example, applying a stateful mapper to an array makes repeated
evaluations observable. A filtered cursor might need many upstream
pulls to obtain a single additional value. An exact remaining count
also gives no permission to read ahead.

The capability belongs to the **current cursor**. An adapter must
preserve it explicitly. For example, filtering a contiguous input still
produces an ordinary stream. The public adapter always uses ordered
traversal. The [contiguous experiment](#searching-a-contiguous-suffix)
measures when inspecting several integers at once helps.

### Ownership at a run boundary

The [shared transition](array-fusion.md#adjacent-pairs-and-consecutive-runs)
keeps the first key of a run and an `Int` count. It saves the first item
of the next run before delivering a pair. Resuming after a stop or error
uses that saved item. Exhaustion retires the final run before delivery,
so the last pair cannot be emitted twice. The cursor uses constant
additional storage beyond its source and the retained key. The existing
[Array storage rules](array-fusion.md#first-end-to-end-experiment)
still apply when converting an owned source to a movable iterator.

### Borrowed contiguous windows

The private `_SpanView` in `fp.iteration._sources` accepts a
borrowed `List`, `Array` or `Span` through Mojo's native conversion to
`Span[T, o]`. It supports indexed reads and implements `IterableOwned`.
Both `iter(view^)` and the generic `view^._cursor()` move that view
into a `_SpanCursor`. The cursor shortens the view as it advances,
so there is only one unread interval and it keeps the element origin `o`.
The caller must keep both the storage and the values stable throughout
traversal. A read-only span alone cannot prevent writes through the
owner. Borrowing an array this way leaves its inline storage with the
caller, even when the cursor moves.

The [indexed Array reader](array-fusion.md#first-end-to-end-experiment)
and the span cursor use the same element constraint. Copying an element
and destroying the copy must both be trivial. A pointer retains its
pointee origin. A `String` fails the constraint. The ordinary ordered
path remains available for owned and move-only values.

Each adapter consumes the current cursor and returns the same type.
For example, start with `var cursor = _SpanCursor(data)` for the array
`[9, 8, 7, 2, 3, 5, 6]` and pull the first item. The expression
`cursor^._drop(1)._take(4)._slice(1, 3)` borrows the two slots containing
`[2, 3]`. No intermediate list or chain of index calculations is needed.
Store that cursor in `part`. Moving it into `_remaining_view(part^)`
returns a view of those same two slots. Its first indexed read gives
`2`, and consuming the view with `iter` resumes at that same `2`.

| Operation | Interval retained within the unread suffix of length `n` |
|---|---|
| `_take(k)` | The first `k` items, clamping the count to `0…n`. |
| `_drop(k)` | Everything after the first `k` items, with the same clamping. |
| `_slice(start, stop)` | The half-open interval `[start, stop)`. The shared indexed check requires `0 ≤ start ≤ stop ≤ n`. |

`_suffix()` gives the entire unread span. Its length is the exact
remaining count. Inspect the span before calling `_advance(n)`, which
consumes exactly `n` items. Zero and the whole remaining length are
valid. An invalid count returns `False` and leaves the cursor unchanged.

Only a forward slice with unit stride preserves this layout. A reversed,
gathered or strided view keeps indexed reads and loses the contiguous
guarantee. A filter may leave gaps, and a map may execute user code.
The public `Iter` methods continue to use their native ordered adapters.

The run benchmarks below predate the generic element type. On the same
High-RAM AMD EPYC host, the integer loops compiled with Mojo 1.3.0
at `-O3` retained the same instructions across all seven benchmark
paths. The differences in the assembly were source locations used by
error reporting. This comparison covers integer traversal only.

### Queries on a borrowed window

The private expression `_select(_remaining_view(cursor^), rule^)` in
`fp.iteration._views` builds a [selection](array-fusion.md#selection-by-input-position)
over the unread positions. Call `compact(positions^._cursor())` to
consume the matches in order. For [repeated queries](array-fusion.md#choosing-what-to-compute),
the experiments use `_cpu(positions^)` from `tests/support/selection.mojo`
for [per-query traversal selection](array-fusion.md#choosing-a-cpu-traversal).
The same module supplies `_scalar(positions^)` and `_packed[8](positions^)`
for fixed-width checks. All three retain the original storage
origin and use the same [query interface](array-fusion.md#selection-execution-strategies).
Only `total` and `scan` check the [exact addition limit](array-fusion.md#why-these-operations-can-run-in-parallel).
Each query uses current operands and allocates no output buffer.
The list owner can still write through an alias, so the span never
caches observations. On other indexed sources, [proven bounds](array-fusion.md#how-consumers-use-the-evidence)
can answer `count`, `any` and `all` without reading a single value.
An unresolved count goes to the selected strategy. The built-in strategies
share [indexed count eligibility and execution](array-fusion.md#how-consumers-use-the-evidence)
with the direct equality consumer and GPU frequency experiment. The query
adapter itself performs no search.

For the window `[2, 3]` above, choose `_matching(_Less(Int32(3)))`
as the rule. This keeps the original values below three.
`find()` returns `Optional(Int32(2))`, `any()` returns `True` and
`all()` returns `False`. The view's `count()` gives one match and
`total()` gives the widened sum `Int64(2)`. The ordinary iterator
`count` would consume both inputs and return two.

All three searches use the same first-position test. Both `find` and
`any` look for the first accepted lane. A successful `find` projects
the value already loaded for the test exactly once. Membership queries
skip projection entirely. For `all`, the CPU strategy inverts the
comparison before clearing the missing lanes of a short tail. Padding can
neither satisfy `any` nor make `all` fail. No search loads the next pack
after a decision.
The empty window yields `None`, `False` and `True` respectively.

The independent predicate must also accept padding. A projection that
requires a match can run on a full pack when every lane passes.
Passing a predicate to the ordinary iterator still visits values in
order. It can update captures, stop early or raise a typed error.
Even `StopIteration` raised by the predicate propagates to the caller.

### When a wider comparison helps

These measurements describe the original upper-bound search.
See the [refactoring comparison](array-fusion-refactor.md#timing-follow-up)
for the version with composable operations and a separate tail.

On one Intel Xeon core, a 16-lane search took 0.168 ms to rule out
a match in 1,048,576 values. The native loop took 0.402 ms. The same
comparison at width four took 0.595 ms. If the first value matched,
the native loop took 35 ns and the 16-lane search took 64 ns. At that
scale the timer and call overhead matter. Keep the choice explicit
when the first match can be near the start.

The table gives source medians in milliseconds over 36 trials per
cell at `-O3`. The ordered column uses the public terminal with a
captured bound on the same span cursor. The other columns compare a
direct Mojo loop and the private view at three pack widths. The mixed
input selects the 524,282 negative values.

| Query and input | Native | Ordered | 4 lanes | 8 lanes | 16 lanes |
|---|---:|---:|---:|---:|---:|
| `find`, no match | 0.402 | 1.019 | 0.595 | 0.234 | 0.168 |
| `find`, last item matches | 0.400 | 1.022 | 0.596 | 0.238 | 0.170 |
| `any`, no match | 0.555 | 0.977 | 0.352 | 0.278 | 0.168 |
| `all`, every item matches | 0.554 | 0.972 | 0.346 | 0.283 | 0.169 |
| `all`, last item fails | 0.549 | 0.976 | 0.352 | 0.279 | 0.179 |
| Match count, mixed | 0.797 | 0.769 | 0.627 | 0.257 | 0.252 |
| Widened sum, mixed | 0.848 | 0.864 | 0.412 | 0.351 | 0.222 |

The [individual trials](terminal-measurements.json) include width one,
early exits and package results. Source and package produced identical
assembly. Mojo reported eight native `Int32` lanes on this host. A pack
width describes how many inputs the algorithm groups together, without
requiring a single instruction of that width.

To reproduce the source run on High-RAM Linux x86-64 Colab, use
the locked Mojo 1.3.0 environment.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src \
  -I tests/benchmarks -I experiments/iterator-fusion \
  -I tests experiments/iterator-fusion/bench_contiguous_terminals.mojo -o /tmp/queries
pixi run --locked taskset -c 3 /tmp/queries 1048576 12
```

For the package run, replace `-I src` with the directory containing
`fp.mojoc` via `-I`. Run three pairs of processes, starting with the
package in the second pair. Each process rotates the six implementations
over 12 rounds and checks each result against the direct loop. The
timed region includes view construction and excludes input generation,
validation of the result and printing.

### Searching a contiguous suffix

The run search accepts only `Int` and binds its reader where the span
origin is known. The [masked operations](array-fusion.md#choosing-an-execution-path)
have their own arithmetic and storage requirements. Storage alone
cannot authorize a comparison or a change in reduction order.

The experiment feeds weighted keys into the same run reducer as
`run_lengths`. For input `[4, 4, 4, 9, 9]`, the fixed search sends
`(4, 1)`, `(4, 2)` and `(9, 1)` before it emits `(4, 3)`. Only
continuations can be batched. Consuming both 9s at once would advance
too far if the consumer stopped or raised after the first output.

The vector search tests complete packs of four or eight integers,
then scans from the first mixed pack or the short tail one item at a
time. It can inspect values past a boundary without consuming them.
Native integer comparisons have no observable effects. User-defined
equality, ownership transfers and destructors require separate guarantees
before a consumer can do this safely.

### When batching helps

The initial experiment at `4638396` used a fixed search on every run.
On the measured CPU, the eight-lane
search took about half a millisecond for runs of 4,096 integers, a
3.73× speedup over ordered traversal. For pairs it took 1.97× as long.
The four-lane search won at length 16. Contiguous storage makes these
searches possible, but says little about the distribution of run lengths.

Each cell is the median time in milliseconds across 25 source runs at
`-O3` on one Intel Xeon core. All consumers borrowed the same 1,048,576
integers. Timings include the checksum reduction and exclude allocation
and input generation. The stream column uses public `run_lengths`.
The scalar and SIMD columns batch continuations. The irregular input
uses lengths from 1 to 128 in powers of two, with adjacent equal keys
merging into a single run.

| Run length | Native loop | Stream | Scalar | SIMD 4 | SIMD 8 |
|---|---:|---:|---:|---:|---:|
| 1 | 2.198 | 2.163 | 3.284 | 3.314 | 2.926 |
| 2 | 2.163 | 1.969 | 3.680 | 4.690 | 3.880 |
| 7 | 2.127 | 1.808 | 1.579 | 1.700 | 2.005 |
| 16 | 2.090 | 1.732 | 1.227 | 1.030 | 1.122 |
| 64 | 2.086 | 1.712 | 0.896 | 0.724 | 0.662 |
| 257 | 2.072 | 1.766 | 0.889 | 0.609 | 0.566 |
| 4,096 | 2.118 | 1.740 | 0.822 | 0.607 | 0.467 |
| 1,048,576 | 2.056 | 1.706 | 0.798 | 0.568 | 0.466 |
| Irregular | 2.090 | 2.103 | 1.420 | 1.311 | 1.315 |

The packaged build showed the same tradeoff. For length 257, the
eight-lane search was 3.00× as fast as the stream with a precompiled
package and 3.12× with source imports. Both builds used two 256-bit
loads and one combined test for each complete eight-integer pack.

The [original measurements](contiguous-measurements.json) include the samples,
checksums and input hashes for source and precompiled imports.

### Adaptive run search

The private driver starts by taking one key. It checks the unread
suffix for a continuation of that key. Only a matching first integer
allows the SIMD search to begin. The driver then schedules the next
check based on how many additional keys matched.

| Continuation length | Scalar pulls before the next check |
|---|---|
| At least one vector width | One, to get the next run's first key. |
| Fewer than one vector width, including zero | Four vector widths plus one, or 17 pulls for four lanes and 33 for eight. |

The longer interval spreads the cost of a failed check over several
pulls. Its odd length changes the check position within repeated
power-of-two runs. For example, a check every 32 items could land
between runs of length 16 indefinitely. A stride of 33 moves it one
position farther into the run on each miss. The interval is a tuning
choice. Correctness depends only on consuming a verified prefix.

Both policies use the same prefix search and run reducer. The fixed
policy always schedules one scalar pull. The driver records the key
and number of pulls left before calling the consumer, so a stop or
typed error can leave a check due immediately. Resuming performs that
check even when the countdown is zero.

### Choosing a search policy

Keep the adaptive policy private. On pairs, the adaptive eight-lane
search beat the native loop but took 13% longer than the stream.
For runs of 4,096 it matched fixed SIMD closely. Its clearest benefit
came when the input changed character. Switching between pairs and
long runs every 1,024 items took 0.600 ms with adaptive eight-lane
search, 0.742 ms with fixed eight-lane search and 0.921 ms with the stream.

The table gives source medians in milliseconds for 1,048,576 integers
on one AMD EPYC 7B12 core. Each median covers 35 trials. The two
half-and-half inputs switch once between pairs and runs of 257.
The alternating input switches every 1,024 items, starting with pairs.
All seven consumers use the same input and checksum.

| Run length or pattern | Native | Stream | Fixed 4 | Adaptive 4 | Fixed 8 | Adaptive 8 |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 1.190 | 0.977 | 1.344 | 1.160 | 1.330 | 1.145 |
| 2 | 1.183 | 0.824 | 1.322 | 0.978 | 1.319 | 0.934 |
| 7 | 1.189 | 0.941 | 0.524 | 0.709 | 0.737 | 0.790 |
| 9 | 1.182 | 0.951 | 0.517 | 0.661 | 0.682 | 0.849 |
| 16 | 1.183 | 1.028 | 0.306 | 0.412 | 0.399 | 0.495 |
| 33 | 1.184 | 1.006 | 0.242 | 0.264 | 0.264 | 0.288 |
| 64 | 1.191 | 1.088 | 0.203 | 0.218 | 0.210 | 0.208 |
| 257 | 1.181 | 1.010 | 0.215 | 0.228 | 0.180 | 0.193 |
| 4,096 | 1.180 | 0.986 | 0.189 | 0.187 | 0.183 | 0.177 |
| Irregular | 1.186 | 1.168 | 0.476 | 0.549 | 0.499 | 0.607 |
| Pairs then 257 | 1.180 | 0.916 | 0.766 | 0.599 | 0.759 | 0.606 |
| 257 then pairs | 1.184 | 0.915 | 0.768 | 0.600 | 0.751 | 0.569 |
| Alternating blocks | 1.183 | 0.921 | 0.769 | 0.627 | 0.742 | 0.600 |

The [adaptive measurements](adaptive-measurements.json) include raw
times, package results, the scalar batching control and a rerun of
`4638396` on the same CPU. Use the columns within the table to compare
policies. The fixed and adaptive searches share a new resumable driver.
For pairs, the original fixed eight-lane implementation took 2.488 ms.
The new fixed driver took 1.319 ms before adaptation reduced that to
0.934 ms.

Absolute times can also change with the benchmark executable. For
runs of 4,096 the original stream control took 0.661 ms on this host,
compared with 0.986 ms in the expanded benchmark. Its optimized loop
had the same instructions in both builds. These measurements support
explicit selection for a known workload. They do not establish a
portable threshold for automatic dispatch.

### Reproducing the run benchmarks

On a High-RAM Linux x86-64 Colab CPU, use the locked Mojo 1.3.0
environment and run the source comparison with the following commands.

```sh
pixi run --locked mojo build --Werror -j 2 -O3 -I src \
  -I tests/benchmarks -I experiments/iterator-fusion \
  -I tests experiments/iterator-fusion/bench_contiguous.mojo -o /tmp/bench_contiguous
pixi run --locked taskset -c 3 /tmp/bench_contiguous 1048576 7
```

For the package comparison, replace `-I src` with the include directory
containing `fp.mojoc`. Run each executable five times, alternating
which runs first. Each process rotates seven consumers and checks
every result against the native loop. Widths `-4` and `-8` select
adaptive search. To repeat the original five-consumer comparison,
use the source and benchmark at `4638396` with five rounds per process.

## Method chains

`iterated(source)` applies the same source rule and stores the resulting native
iterator in `Iter[I]`. The wrapper has one field and no independent traversal
state. Its `__next__` and `bounds` methods delegate to that field.
Its consuming `__iter__` returns itself, preserving its current position even
when the underlying type's own `__iter__` would restart.

Transforming methods consume the wrapper, pass its field to the existing free
factory, and wrap the resulting adapter. Terminal methods pass the field to the
existing terminal. The source conversion, callback dispatch, iteration loops,
error handling and cleanup therefore have the same owners as free-function
calls. `to_list()` and the free `collect_list(source)` share one consuming loop.

For a chain such as `items = iterated(xs).map(f).scan_left(add, 0)`,
`sum(items^)` and `items^.sum()` can use the same scan loop. Both
start at the current position. If you already pulled the initial
snapshot, neither sum includes it again.

`Iter` conforms to both native `Iterator` and `IterableOwned`. It can enter
standard consuming adapters such as `enumerate`, `zip` and `chain`; their
results can enter `iterated` to regain method syntax. The wrapper introduces
no implicit copying or borrowed `Iterable` conformance. Standard operations
that require those capabilities retain their native requirements.

The stored iterator type keeps its embedded origins. The wrapper's native
`Iterator` boundary yields values, as the existing iteration adapters do;
borrowing sources retain their native copy requirements. The methods' `where`
clauses preserve input, result and origin equality before delegation. Thin
functions, native closures and library callables retain separate admission
signatures, and raising terminal methods forward `E=E` explicitly for generic
precompiled callers.

Wrapping does not fuse an arbitrary source or add a new exhaustion flag.
Lazy transformation adapters retain their existing fused behavior.
Collection methods require deinitializable elements, just as the free
`collect_list` does; this requirement belongs to those methods rather than the
native iterator wrapper.

Each library operation replaces itself with the standard one when Mojo provides
the same ownership, pull order and error contract. Standard adapters keep their
own semantics: `zip` may pull an earlier input before noticing a later one is
exhausted, `take(…, 0)` does not pull, and `take_while` consumes the first
rejected element.

Lazy `filter_map` uses the same guarded native Optional projection as eager
`find_map`. `_OptionalElement` only inspects an element after native carrier
recognition; each consumer still requires the exact Optional shape. Owned
library callables can infer their payload without changing existing explicit
payload bindings. Shared views retain the callback origin through
`_FilterMap`. Both a single pull and a terminal use the same rule to skip
absent outputs. Generic forwarders with symbolic `F.Out == Optional[U]`
retain the explicit `[U]` route because that equality does not prove a
computed projection on Mojo 1.2.

Lazy `map`, `filter_map` and `flat_map` admit library callbacks through
`UnaryContract` plus `RepeatableUnary`, matching the capabilities their existing
execution driver requires. The same `F` moves into the existing Optional cell;
`_unary_repeated_as` selects mutable access when available and shared access
otherwise. On Mojo 1.3, the same unary callback helper used by `map`
accepts `Optional[U]` as the complete result type for `filter_map`. The
factory still requires that exact signature. The adapter matches
`.some(var item)` to transfer the payload to the next stage, including
when the payload is move-only.

Shared view overloads still retain the original callback origin and supply a
shared-only view to the driver. Generic owned forwarders use
`F: UnaryContract & Movable & Deinitable` and require `RepeatableUnary[F]`, exact
source/input equality and `F.Error == Never`. Existing explicit `F` and Optional
payload bindings retain their parameter positions. The canonical source and
flatten owners continue to preserve lazy pull order, exhaustion and cleanup.

`scan_left` uses the corresponding `BinaryContract` and `RepeatableBinary`
admission. `_apply_lazy_step` refines that contract and delegates to the same
`_binary_repeated_as` dispatcher already used for shared steps. The existing
snapshot transition and `_ScanDriver` own accumulator copies, the initial
snapshot, source pulls and exhaustion. Mutable state stays in the existing
callback cell. No callback is copied or invoked to produce the initial
snapshot, and no new storage or loop is needed. Shared-view admission keeps
its original borrow and receiver selection.
Native exclusive-access rules still apply to mutable callbacks. A mutable
origin carried by both the callback's type and an argument can alias even when
that origin appears only in the callback's associated types. Such calls reject;
the library does not erase origins to admit them. Read-only Span origins remain
preserved through mutable callbacks and their returned snapshots.

## Folds

```text
fold_left(iterator, initial, step) -> A       step: (A, T) -> A
fold_until(iterator, initial, step) -> ControlFlow[B, A]
reduce(iterator, step[, initial=]) -> A or T
reduce_optional(iterator, step) -> Optional[T]
```

- Evaluation is sequential, left to right, one `step` call per consumed
  element. The algorithm never reassociates, parallelizes, vector-reduces or
  tree-reduces.
- `A` and `T` may differ. Nothing requires arithmetic, a numeric zero,
  associativity or a scalar element. Move-only accumulators are supported.
- `fold_until` returns `Break(result)` immediately, without pulling another
  element. Normal exhaustion returns `Continue(final_accumulator)`.

Reduction without an initial value follows Python's model:

| Input | Initial value | Result and calls |
|---|---|---|
| Empty | Given | The initial value; no calls |
| `n` elements | Given | `n` calls |
| Empty | Omitted | `EmptyReductionError` (`reduce`) or absence (`reduce_optional`) |
| One element | Omitted | That element; no calls |
| `n > 1` elements | Omitted | The first element seeds the fold; `n − 1` calls |

The omitted initial value is a separate overload, never a sentinel such as
`None`. Without an initial value the accumulator type is the element type; a
type-changing reduction supplies an initial value.

A raising uninitialized `reduce` needs to report two different failures, so it
raises `ReductionError[E]`, a `Variant` of `EmptyReductionError` and
`ReductionStepError[E]`. A step that itself raises `EmptyReductionError` still
lands in the step alternative. `reduce_optional` turns only empty input into
absence; a failing step still raises.

## Lazy adapters

| Adapter | Callback | Pulls per output |
|---|---|---|
| `map` | owned element → value | One |
| `filter` | borrowed element → `Bool` | As many as needed to find a match |
| `filter_map` | owned element → `Optional[U]` | As many as needed to find a present value |
| `flatten` | none | Exhausts each inner source before the next outer element |
| `flat_map` | owned element → iterator or owned iterable | `map` followed by `flatten` |
| `scan_left` | owned accumulator and element → accumulator | The initial snapshot first, then one per element |

The pull rules:

1. **Construction stores the source and callback.** Creating an adapter moves
   them in without pulling a value or calling the callback.
2. **No speculative pulls.** Each output pulls only what it needs to produce
   that output or detect exhaustion.
3. **Fused exhaustion.** Once a source reports exhaustion, the adapter never
   pulls it again. Stopping after one accepted value leaves the source live.
4. **No caching.** Laziness does not add replay, multiple traversal or safety
   on infinite input; an adapter has the traversal capability of its source.
5. **Origins stay attached.** An adapter over a borrowed collection carries the
   collection's origin, and a flattened iterator cannot outlive the inner owner
   it yields from.

Abandoning an adapter destroys its owned state without evaluating the rest.

`scan_left` is the one operation that copies: after yielding a snapshot it must
keep the accumulator, so it requires `Copyable` and yields `n + 1` independent
snapshots for `n` inputs. The initial snapshot is yielded before the first pull.
This copy requirement belongs to the scan and is not imposed on folds.

`filter` borrows each candidate and yields the original value, so the predicate
cannot consume a value that must then be yielded. `filter_map` consumes each
candidate and skips only `None`; a present `Result.Err` is an ordinary output.
`flat_map` keeps the returned inner iterator or iterable until it is exhausted or
abandoned.

### Callbacks in lazy adapters

Mojo's `Iterator.__next__` can raise only `StopIteration`, so a lazy callback
cannot raise anything else without ambiguity. Lazy callbacks are therefore
non-raising. To carry a domain failure through a lazy pipeline, yield `Result`
elements and aggregate them with `collect_results`, which stops at the first
`Err`.

An adapter stores the caller's concrete callback value, with its captures and
origins, under ordinary value constraints, and checks callable conformance when
it applies the callback. On Mojo 1.2, constraining a struct parameter to a
function-type trait directly made its methods capturing, which conflicted with
the iterator protocol's effects. Mojo 1.3 removes that effect; the native closure
integration test now checks this encoding by invoking an owned closure twice.
The library retains its existing adapter representation.

The adapter calls a stored native callback through mutable access to itself.
On Mojo 1.1, calling a closure with owned mutable state through a read borrow
can lose updates at O3; mutable access avoids that shape. A separate native
closure lowering defect also affects some combinations of move-only inputs,
move-only output and owned mutable captures, even on direct calls. Mark such
callbacks `@always_inline` on Mojo 1.1, or put mutable state in a library
callable. Iterator ownership tests cover the annotated native form at O0/O3;
see [known compiler defects](native-boundaries.md#known-compiler-defects).
On Mojo 1.2, mark every native callback that mutates an owned capture
`@always_inline`, including borrowing predicates. Mutable access alone does not
avoid the stored-predicate failure. Explicit mutable library callable storage
remains an alternative.

Accepted callbacks are plain functions, capturing closures (move them in with
`callback^` when they own non-trivial state) and, for the owned-argument
adapters, library callable values such as `Partial`. Lazy `map`, `filter_map`
and `flat_map` also admit mutable unary receivers; each operation keeps its
own documented receiver requirements.

### Generic return types

Generic helpers that return an adapter name its type with `MapIterator[T, U, I, F]`,
`ScanIterator[A, T, I, F]`, `FilterIterator[T, I, F]`,
`FilterMapIterator[T, U, I, F]` or `FlatMapIterator[T, U, I, F]`. These are
aliases of the implementation types, adding no storage. `I` is the source's
native iterator type: the iterator itself, or the owned iterator of a consumed
collection. Their `F` defaults to the exact thin callback signature. The working spelling is:
`I: Iterator`, the native callback signature for `F`, and `where I.Element == T`.
Advancement asserts `I.Element == T` nominally before transferring an element,
so two element structs with identical layouts are never confused.

For captured `flat_map`, the check that the callback returns a native iterator
or iterable is a compile-time assertion inside the factory rather than a `where`
clause. The `where` form relies on callback metadata (`F.T`, `F.U`) that Mojo 1.1
does not expose through a precompiled package.

## Terminal driver

The terminal driver in `iteration._terminal._consume` checks whether the
accumulator needs input before the first pull and after each accepted item.
`_pull` owns the loop that advances a native iterator.

- `fold_left`, `reduce`, `reduce_optional` and `collect_list` stay live until
  exhaustion or failure.
- `fold_until` uses `ControlFlow` to distinguish a break from a continuation.
  Predicate search shares the first-present and Boolean demand policies
  of effectful search. A decisive result prevents the next pull.
- Algebra's `_map_accumulate` supplies its own liveness test and a single
  mapping and combining step. For example, `find_map` stops at the first
  present result.
- List bind and dictionary value extraction use the same transformation
  step with different accumulators. List bind concatenates each produced
  chunk. Value extraction appends each moved value to reserved storage.
- A dependent fold passes both the live carrier and its demand flag to
  `_pull`. The effect family controls whether the next position is needed.
  See [dependent folds](algebra.md#dependent-folds-and-conditions).

Only the call to `__next__` can end the loop through `StopIteration`. The
driver reads a native element directly, so an absent Optional is an ordinary
payload. A callback runs outside the exhaustion handler and propagates its
exact error, including `StopIteration`. Native ownership cleans up the
unconsumed tail, the current accumulator and the pulled value on every exit.

For example, in `iterated(xs).filter(p).map(f).sum()`, the sum supplies a
consumer to the map, which passes a consumer to the filter. Each input reaches
`p` once. Rejection advances the source again. Acceptance calls `f` and
forwards the result to the sum. A consumer that returns false stops the
whole chain immediately. The private `_Push` protocol also handles
`filter_not` and `filter_map`. It preserves an adapter's current position,
including exhaustion recorded by an earlier `next`.

The terminal keeps its accumulator in one Optional while a chain forwards
items. This lets the captured consumer transfer ownership into a raising
step. If the step fails, the slot is already empty. A map can forward
directly to the consumer even when its source supplies only `__next__`.
The driver borrows the stored callback once for that traversal. A search
after a manual `next` resumes with the same callback and source position.

The nested `step` in `_drive_stage` forwards one item at a time. Mojo
can inline the enclosing driver and still share this function across
source types. Inlining `step` lets the source loop see which functions
it calls. The [shared and isolated benchmarks](array-fusion-refactor.md#phase-13)
show the gains and the cost for loops that already inlined their calls.
The [borrowed callback](#consuming-arrays-and-borrowed-callbacks) still
has a separate boundary around the whole traversal.

For `flatten` and `flat_map`, exhaustion of an inner source allows the
outer traversal to continue. A consumer that stops while processing an
inner item also stops the outer traversal. A partially consumed adapter
finishes its current inner source first. Subsequent inner sources can
feed the same consumer directly, without storing each new cursor in the
adapter between calls.

### Passing an Iter to a free function

A terminal method passes the stored iterator to the driver. A free
function receives the whole `Iter[I]`. The wrapper forwards the
traversal request to the same driver with the stored iterator, preserving
the consumer's error type and whether it needs to resume later.

The two conditional conformances on `Iter` reflect what `I` supports.

| Stored iterator | What the driver can do through `Iter` |
|---|---|
| Native iterator with neither private trait | Pull with `__next__` at its current position |
| `_Push` only, such as `flatten` | Feed a consuming terminal directly, but use `__next__` when a search can pause inside an inner source |
| `_Resumable`, such as a scan | Forward both consuming and resumable requests |

For example, `filter(flat^, odd)` may pause after the first match in
a list. The next search must still see the rest of that list. Preserving
the distinction between the two traits lets a later terminal drain the
remaining items without losing that position. A native `for` loop
continues to call `__next__`.

### Manual loops sharing a cursor type { #manual-loops-over-scans }

Two loops can use different callbacks but share the same `Iter` type.
For example, two thin functions that take a pair of integers and return
an integer have the same type. If both loops call a shared copy of
`Iter.__next__`, that function must load the callback from the iterator
on each step.

The private `_InlineNext` trait lets an adapter ask Mojo to inline
`Iter.__next__` so that each loop can see its own callback. The choice
applies at the wrapper boundary, including when another adapter pulls
a wrapped input. A callback supplied at runtime can still require an
indirect call.

The marker declares no traversal capabilities. Map, filter and scan declare
`_Resumable` separately, so changing their inlining policy cannot remove
resumption or push traversal. An ordinary native iterator can also request
inlining while keeping its own exhaustion behavior.

| Adapter | Operations that share the decision |
|---|---|
| `_Map` | `map`, `map_with_index` and `zip_with` |
| `_Filter` | `filter` and `filter_not` |
| `_ScanDriver` | `scan_left` and `scan_map` |

Other cursors keep automatic inlining through `Iter`. For example,
`filter_map` can resume but forcing its wrapper inline slowed dense
pulls in the [projection experiment](array-fusion-refactor.md#phase-16).
The same stage still owns its callback, position and exhaustion state
under either policy. See also the
[measurements for shared scan types](performance.md#manual-scans).

If you handle the initial value of a fresh `scan_left` separately,
take it with `next(items)` and then loop over `items^`. That first
pull returns a copy of the initial carry even for an empty source.
It also lets Mojo remove the initial-value check from the rest of the
loop. On a partially consumed scan, `next` would take the next remaining
snapshot and could signal exhaustion.

When you need every output, `items^.for_each(visit)` lets the scan
call your function as it produces each value. A manual loop over a
filtered input instead asks for the next match each time. That search
can pay off when the filter rejects most inputs. See the
[comparison across filter densities](performance.md#scan-controls).

### Resuming after a match

Suppose you filter a flattened list of lists and call `next` twice. If the
first match occurs halfway through a list, the second call must start with
the next item in that same list. Switching to a terminal after either call
must also preserve that position.

On a manual pull, `filter`, `filter_not` and `filter_map` ask the driver
for one output. Rejected inputs stay in the source loop. The consumer in
`_resume_next` moves the first match into a local Optional and returns
`False` to pause. The driver reports exhaustion separately, so even a
`StopIteration` value or an empty Optional can be a match. A paused pull
uses `Optional.take()` to move that match to the caller.

Each stage borrows its stored callback once for the search. It remembers
exhaustion when its source ends. Only the source pull is inside the
driver's exhaustion handler. If a consumer raises a typed error, the
error escapes and the cursor remains after the item it received.

In `filter_not(skip).filter_map(outer).filter_map(inner)`, an input
rejected by `skip` reaches neither projection. If `outer` returns
`Optional[Optional[Int]]`, only absence in the outer layer skips
`inner`. A present value containing `None` reaches `inner` once. Both
a manual pull and a consuming terminal use this rule, even when you
switch from one to the other partway through the input.

The compiler chooses how to advance each stage. Maps, selections, prefixes
and scans implement the private `_Resumable` refinement of `_Push`. They forward the
request through the same transformation used for full consumption. At
`flatten`, the driver calls the adapter's native `__next__` so that the
unfinished inner cursor stays in the adapter. This also covers `flat_map`.

### Advancing an ordered cursor

For `range(stop)` and `range(start, stop)`, the native lower bound is
zero exactly when the cursor is empty. This remains true when the
remaining length exceeds `Int.max`. A user iterator can report a lower
bound of zero while it still has elements. The private `_range_exhausted`
test only queries the two native range types. Other cursors signal
exhaustion through `__next__`.

The driver checks a range before advancing it during a resumable search
or when the stage reading it can skip inputs and continue. For example,
in `range → filter → map → sum` the filter can reject a candidate and
immediately request another. In `range → map → filter → sum` the map
consumes the range directly and forwards each item. Only the need to
resume travels through the whole chain. This distinction lets Mojo
simplify the increment on rejection while keeping a simple counted loop
available to one-to-one maps.

The same decision sets where `_pull` checks whether the consumer wants
more input. A search checks once on entry and immediately after each
step. An ordinary fold checks at the top of its loop. Both forms stop
before another pull. This lets the compiler optimize the rejected
candidates in a [resumable search](array-fusion-refactor.md#phase-15)
without changing how a consuming map traverses its input.

`zip_with` checks each cursor in pull order. A successful left pull
produces an owned local that stays live throughout the right search.
If the right side ends, native cleanup drops that unmatched left value.
Even an exact remaining count of zero cannot justify skipping the left
pull. See the [cursor measurements](array-fusion-refactor.md#phase-14)
and [filtered zip comparisons](performance.md#filtered-zip-boundaries).

### Resuming prefixes and scans

Consider `iterated(xs).drop_while(early).take_while(inside).scan_left(add, 0)`.
The first `next` returns zero without reading `xs`. The next call skips
items while `early` holds. The first item it rejects goes straight to
`inside`, and later pulls never call `early` again. If you now call
`.sum()`, it adds only the snapshots still to come.

A consumer can stop a traversal after receiving a value. A failed
`take_while` test also stops the source, but ends the prefix permanently.
The prefix records that distinction so subsequent calls cannot pull past
the rejected item. A scan stores its updated carry before handing over
the output, even when the consumer stops or raises.

`_drive_stateful_stage` borrows the prefix flag or scan carry separately
from the callback and source. Capturing the whole adapter would also
borrow those fields. The helper passes the state to each step and leaves
traversal to the same `_drive_stage` used by maps and selections. See the
[prefix and scan measurements](performance.md#stateful-traversal).

### Consuming arrays and borrowed callbacks

For a raw Array, `_consume` opens the owning iterator and lends it to
`_pull`. This avoids the temporary List for folds, `first`, predicate
searches, collection and linear accumulation. A reduction without an
initial value takes its seed inside that loop. A movable cursor can take
its seed before the loop, saving a presence check per item. Array sources
that need a movable cursor still use a buffer on Mojo 1.3.0, including
Arrays wrapped in `iterated` before the terminal is selected.

The driver reaches the callback through a typed `Pointer` that carries the
owner's origin. For a zero-size callback, `_consume_borrowed` lets the
compiler inline the entire chain. For any other callback it keeps one
non-inlined call around the loop. This boundary matters on Mojo 1.3.0
at O3. Inlining through pointer construction lost writes to an owned
capture when the same predicate passed from `find` to `any` and `all`.
`tests/ownership/test_terminal_repeated_state.mojo` checks that the next
call sees the updated state and that each capture is destroyed once.
The final native bridge keeps the read convention because passing a `ref`
instead corrupted some captured layouts at O0.

On Mojo 1.2, native `fold_until` infers the callback's break payload as `Q`
independently of the requested `B`, then requires `Q == B` in the public
signature. `B` defaults to `Q`, so ordinary calls still infer the type; explicit
`B=` and positional callback type bindings keep working. The fluent method
checks the same relationship and forwards `B`. The shared driver uses `Q`
throughout, with the final result rebound only after the signature constraint
has established equality. This rejects a callback returning a view from a
different origin, including local storage, without changing iteration or
cleanup semantics.

Native terminal folds now infer both callback inputs and its result independently
of the requested accumulator and element types, then require exact equality.
Result origins therefore reach a constraint diagnostic instead of being forced
during overload inference. The existing shared invocation bridges adapt only
equal types; native errors, element moves and cleanup stay unchanged.

Lazy observers store the recovered borrowing signature in the existing optional
cell to retain its destruction witness, including callbacks that return borrowed
views. Their native invocation still has mutable access to owned captures, with
literal no-value signatures handled separately from generic value results.

Plain raising search predicates keep their thin representation, including
explicit `Never`; thin and closure entry points share terminal execution.

Selected Pipeline folds consume a `BinaryContract` admitted by
`RepeatableBinary`, then transfer that same owner into the standalone fold;
named shared steps are borrowed. The facades add no callback reference type, traversal,
receiver selection or cleanup policy. Their generated signatures use the
existing binary contract metadata, including exact native errors and origins.

## Errors

Non-raising and raising callbacks have separate overloads, and a raising terminal
propagates the callback's exact error type. Inside a generic wrapper, pass
`E=E` explicitly at every call, including calls to another wrapper; do not read
`F.E` from the callback type, because Mojo 1.1 does not reliably expose that
attribute through a precompiled package.

An error or early stop consumes the prefix already read. Source position and
callback side effects are not rolled back.

## Deliberate exclusions

- No right fold over forward-only streams, since it would need an unstated
  buffering contract.
- No reassociated, parallel, horizontally vectorized or tree reduction. SIMD
  accumulators are folded lane-wise as values; lanes are never reduced
  implicitly.
- No raising lazy callbacks (see above).

## Iterator expansion

I1 through I6 are implemented. These additions precede fallible-stream work. The source review compares the pinned
Mojo 1.1.0 library with Mojo 1.2.0 and Cats' current source. The reviewed Mojo
1.2.0 iterator modules retain the relevant operations and constraints; this
expansion does not require a compiler upgrade.

Transforming combinators are lazy and return iterators, including combinators
that split one source into several branches. Materialization happens at an
explicit collector such as `to_list`. Folds, searches and effectful terminals
keep their terminal contracts. Buffering needed by multiple consumers is an
explicit policy, not a reason to materialize the source during construction.

The references are Mojo's [iterator protocol and adapters][mojo-iter],
[itertools][mojo-itertools], and the corresponding
[1.2 iterator][mojo-next-iter] and [1.2 itertools][mojo-next-itertools] sources;
Cats' [Foldable][cats-foldable], [Functor][cats-functor],
[Traverse][cats-traverse], [TraverseFilter][cats-traverse-filter] and
[Align][cats-align]. These links pin the reviewed revisions.

### Existing coverage and naming

Cats describes operations over collection families. Its collection instances
include List and LazyList; a consuming Mojo iterator has a different ownership
and replay contract. Use the operation contracts as references without adding a
blanket Monad or Traverse instance for every native iterator.

| Cats operation | Existing iterator spelling |
|---|---|
| `map`, `mapFilter`, `flattenOption` | `map`, `filter_map`, `compact` |
| `filter`, `filterNot`, `flatMap`, `flatten` | `filter`, `filter_not`, `flat_map`, `flatten` |
| `as`, `void`, `tupleLeft`, `tupleRight`, `fproduct` | `fill`, `void`, `tuple_left`, `tuple_right`, `pair_with` |
| `flatTap`, `productL`, `productR` | `flat_tap`, `before`, `followed_by` with the documented iterator branching semantics |
| `collectFirstSome`, `exists`, `forall` | `find_map`, `any`, `all` |
| `foldLeft`, `reduceLeftOption`, `foldMap`, `combineAll` | `fold_left`, `reduce_optional`, `fold_map`, `combine_all` |
| `minimumByOption`, `maximumByOption` | `min_by`, `max_by` |
| `traverse`, `sequence`, `traverseVoid`, `traverseTap` | `traverse`, `sequence`, `traverse_void`, `traverse_tap` |
| `flatTraverse`, `flatSequence`, `traverseFilter`, `filterA` | `flat_traverse`, `flat_sequence`, `traverse_filter`, `filter_effect` |
| `foldM`, `existsM`, `forallM` | `fold_effect`, `any_effect`, `all_effect` |
| `parTraverse`, `parSequence`, `parTraverse_` | `par_traverse`, `par_sequence`, `par_traverse_void`: concurrent child fibers for `IO` callbacks through `AsyncPar[E]`; error accumulation, without concurrent execution, for `Result` callbacks |
| `parTraverseN`, `parSequenceN`, `parTraverseN_` | `fp.algebra.par_traverse_n`, `par_sequence_n`, `par_traverse_void_n`: at most `limit` live children |

Keep the existing Mojo names. Scala's `collect` means partial-function
filtering; here `filter_map` expresses that behavior with native Optional, while
`collect_list` is materialization. Use Mojo's `enumerate` order `(index, value)`
instead of adding Cats' reversed `zipWithIndex` tuple convention. Existing
`Iterator.nth` already consumes the iterator and returns an Optional; it needs
coverage and documentation, not another implementation named `get`.

### Implementation passes

| Pass | Additions | Execution owner |
|---|---|---|
| I1 (implemented) | Fluent `take`, `drop`, `enumerate`, `zip`, `chain`; compile-time `take_while[predicate]` and `drop_while[predicate]`; derived `zip_with` and `map_with_index` | Native adapters and lazy map, with an inline pair iterator for `zip_with` |
| I2 (implemented) | Captured-predicate `take_while`/`drop_while`; consuming `first`, `last`, `is_empty`, `count`, `count_where`, `contains`, `for_each`; terminal `to_non_empty_list`, `combine_all_optional`, `collect_fold` | Shared prefix state and existing callback bridges; existing terminal accumulation, NonEmptyList constructor and Semigroup |
| I3 (implemented) | Lazy `partition`, `partition_map`, `unzip` with required `Unbounded` or `BoundedFail` buffering policy | One shared source owner, branch routing and queue engine; existing Result and tuple extraction |
| I4 (implemented) | `align`, `align_with`, `pad_zip` | One two-source alignment iterator producing the existing Ior carrier |
| I5 (implemented) | Lazy `scan_map` with separate carry and output | Shared carry/output transition with existing scan mechanisms, below control and algebra |
| I6 (implemented) | `find_effect`, `find_map_effect`, `sequence_filter`, `fold_map_effect` | Existing algebra traversal, retention and dependent-fold mechanisms |

All six passes are complete. The effectful terminals reuse existing family
mechanisms; fallible streams remain a separate contract.

### Native adapter forwarding

Fluent native methods consume `Iter` and return another `Iter`. Preserve the
source's current position: `_OwnedSource` calls the canonical `_source` exactly
once, so native factories receive an owned iterable without restarting an
existing iterator. Passing the raw source through `std.iter` could restart an
iterator whose `__iter__` resets its position.

`zip` and `chain` use native parameter packs without an arity cap. Mojo 1.1
cannot map an owned pack into wrapper values or expand a Tuple into a pack.
The private `_native` boundary normalizes each input once, then initializes
the native adapter's tuple fields. This depends on the pinned standard
library's `_ZipIterator` and `_ChainedIterator` layouts. It adds no advancement
loop: native code still owns pull order, bounds, incomplete tuple cleanup and
exhaustion. Every slot is initialized once, construction cannot raise, and
type equality is checked before moving storage. Borrowed origins remain in
the element iterator types. Recheck this boundary when upgrading Mojo.

Native delegation preserves native behavior, including non-positive `take` and
`drop` counts, left-to-right zip pulls and cleanup of an incomplete tuple. It
does not promise fused exhaustion that a standard adapter does not provide.
`take(0)` must not pull. A failed `take_while` predicate consumes that candidate;
`drop_while` yields the first rejected candidate and stops calling the predicate.

For `zip_with`, the private `_Pairs` iterator owns both normalized cursors.
The cursors retain any borrowed origins. Each call pulls the left value
first and holds it in an Optional while the right cursor searches.
If the left ends, the right stays untouched. If the right ends, the slot
drops the unmatched left value. A left value of `None` still forms a pair.

Each filtered input uses [resumable selection](#resuming-after-a-match).
In the [measured sums](performance.md#binary-traversal) the compiler
inlined both pulls and predicates even when several pipelines shared
the same iterator type. A terminal drives the
pair iterator through the ordinary map loop, so an early exit after a
pair prevents the next pull on either input. The variadic `zip` method
continues to use the native adapter.

`zip_with` and `map_with_index` share the pair policy in `_Map`. The latter
uses native enumerate in `(index, value)` order. For library callbacks,
the policy calls `callables.products._call_pair_as`. For native callbacks,
it destructures the pair and forwards both values to the native receiver.
Both public aliases retain the concrete callback and iterator types,
including origins. Use `ZipWithIterator` in generic signatures. Its private
map source changed from `_ZipIterator` to `_Pairs`.

Native `take_while` and `drop_while` take a compile-time thin predicate.
The `Iter` methods route both that form and runtime predicates through
[`_Prefix`](#resuming-prefixes-and-scans). A runtime predicate can be a
concrete closure or a library borrowing callable. Each predicate borrows
its candidate and must be non-raising.

`peekable` remains a direct standard operation initially: wrapping it in Iter
would hide its `peek` method, whose pointer is tied to the adapter's buffered
element. Do not add a superficial wrapper that loses that interface. `cycle`
and Cartesian `product` retain the standard iterator-copy constraints; they do
not gain replay by buffering a consumed source. `empty`, `once`, `count` and
`repeat` remain native source constructors. The terminal `Iter.count()` is
distinct from the standard infinite counting source.

### Consuming searches and materialization

All I2 terminals consume the remaining source. `first` delegates to native
`nth(0)`; `is_empty` consumes at most one candidate and destroys it when present.
Neither is a reusable collection query. `last` consumes to exhaustion and
returns Optional; `count` and `count_where` return Int and visit every element.
Do not use a length bound to skip pulls and their observable work. `contains`
borrows each candidate for native equality and stops at the first match.
`for_each` moves each element into its callback and returns NoneType. Predicates
borrow their candidates. Terminal callbacks retain their exact raised error
types and stop before the next pull on failure.

`to_non_empty_list` delegates to collection and the existing checked
`NonEmptyList.from_list`, returning Optional for empty input. It does not expose
an unchecked constructor. `combine_all_optional` uses Semigroup without needing
an empty value: the first element seeds the reduction, empty input gives None,
and later elements combine left to right. `collect_fold` consumes a callback's
Optional monoid values, skips absent values and combines present values through
the existing accumulation policy. Identity runs before the first pull, including
on empty input. An identity, callback or combination failure stops immediately.
A non-raising callback keeps `M.Error`; a raising callback and raising Monoid
must have the same exact error type (either side may be non-raising). A generic
raising native wrapper forwards `E=E`. The implementation uses terminal
accumulation, so callback `StopIteration` remains a failure rather than source
exhaustion. No intermediate collection is built.

### Lazy branching with explicit buffering

I3 returns a native tuple of independently consumed, move-only iterator handles:

```text
source.partition(predicate, buffer=Unbounded())
    -> (accepted_iterator, rejected_iterator)
source.partition_map(classify, buffer=Unbounded())
    -> (ok_iterator, err_iterator)
source.unzip(buffer=Unbounded())
    -> (left_iterator, right_iterator)
```

There is no implicit buffering default. Construction moves the source and
callback into shared state and creates the branch handles, but pulls nothing
and calls no callback. It may allocate the shared state and queue storage. A
pull first drains that branch's queued values. If its queue is empty, it advances
the shared source only until it can yield a value, reach exhaustion, or encounter
the selected policy's failure condition. Values for another live branch enter
that branch's queue in source order. Source exhaustion is recorded once; each
branch finishes only after its own queue drains.

`partition` borrows each candidate for its non-raising predicate and moves the
original into exactly one branch. `partition_map` consumes each candidate into
a non-raising classifier returning `Result[Accepted, Rejected]`; Ok and Err
route their payloads to the first and second branches respectively. This
explicitly treats the classifier's Result as a routing decision. `unzip` moves
each tuple field into its corresponding branch. All three support move-only
payloads, evaluate each source item once, and preserve order within each branch.
Consumers may interleave pulls in either order, and that demand determines when
source and callback side effects occur.

| Explicit policy | Branch element | When another branch falls behind |
|---|---|---|
| `Unbounded()` | `T` | Retain every pending value for each live branch; storage grows with the undelivered backlog |
| `BoundedFail(capacity)` | `Result[T, BufferLimitExceeded]` | Retain at most `capacity` queued values per branch; terminate the shared computation on overflow and report failure to each live branch |

The policy type determines the branch element type at compile time; the capacity
may be a runtime value. Require a positive capacity and validate it when
constructing the policy, before binding that policy to a source. A limit counts queued
elements, not bytes allocated by those elements. There can additionally be one
in-flight source item and its routed outputs while deciding where to send them;
the implementation must not hide a second unbounded staging queue. Values
already handed to consumers are outside the buffer budget.

For bounded failure, drain an existing requested queue before pulling upstream.
An upstream item is pulled and classified once before its destination is known.
If a routed output cannot enter a live sibling's full queue, the entire split
fails: stop and release upstream, discard the in-flight outputs and queued
backlog, and give each still-live branch one terminal Err followed by permanent
exhaustion. For unzip, check admission for both destinations before publishing
either field of the current tuple. Already yielded values remain yielded, and
callback side effects are not rolled back. Each branch gets an equivalent
buffer error describing the blocked branch and capacity; this metadata can be
copied without copying payloads. The error is a buffer failure, not a rejected
partition value or iterator exhaustion.

For example, partitioning `0, 1, 2, 3, 4` by evenness and pulling only the
accepted branch under `BoundedFail(1)` first yields `Ok(0)` and `Ok(2)`, retaining
`1` for the rejected branch. Encountering `3` while seeking the next accepted
value overflows that queue. Both live branches report the terminal buffer error,
the queued `1` is released, and `4` is never pulled. Under `Unbounded`, that same
consumption schedule retains `1` and `3` and yields `4` normally.

Bounded failure fits the native iterator protocol by yielding Result values;
`__next__` still raises only StopIteration. Consumers can use the existing
Result aggregation for failure-aware terminals. This reuses the carrier and
does not introduce a new general fallible-stream protocol. Stored Results in
the input remain ordinary payloads unless the chosen routing operation
explicitly interprets them.

Lossless bounded backpressure needs cooperation from the consumers. Returning
StopIteration when the queue is full would permanently truncate a branch;
blocking inside synchronous `next` can prevent the same thread from ever
advancing its sibling. A future backpressure policy therefore needs a separate
polling or asynchronous interface with distinct item, pending and done states,
plus a way to schedule the branch that can release capacity. It must not be
silently exposed as a native Iterator. Dropping the oldest or newest queued
value would be a lossy policy and is outside the initial two policies.

#### Branch lifetime and shared ownership

Each branch is a move-only handle. Dropping it or explicitly closing it releases
its queued values and tells the shared owner to discard future outputs destined
for that branch. Closing does not drain upstream. The remaining branch can
continue without buffering for its closed sibling; classification still runs
when needed to decide whether an input belongs to the remaining branch. Dropping
both branches releases the source, callback and queues without further pulls.
A live but idle branch still counts as a consumer. A wrapper such as `take`
does not signal abandonment until it releases its underlying branch handle.

Named partial predicates and shared unary classifiers use the canonical
origin-indexed callback views. The shared state owns the view, and both branch
handles carry its origin. Moving one handle independently does not release the
other handle's callback borrow. Releasing a view never destroys the borrowed
callback; explicit callback moves and temporaries retain the owned route.
Admission reuses the callback descriptor, and `_Partition` and `_Classify`
still own routing. No second queue or branching engine is introduced.

Both handles retain the source's and callback's origins. Shared allocation must
not extend borrowed lifetimes, add Copyable to payloads, or create references
into another movable handle. Use native shared ownership where suitable, with
one private mutable state containing the source, queues, branch-liveness flags,
exhaustion/failure state and policy. The existing immutable Node is not a mutable
iterator broker. Reference counting alone also does not make shared mutation
safe: the storage design must enforce exclusive access for each pull or close,
release that access before yielding, and handle reentrant access explicitly.
The initial contract is synchronous, sequential consumption; concurrent pulling
and callback reentry are not supported. Verify this boundary before publishing
independently movable handles rather than relying on unchecked aliasing.

The implementation uses native `ArcPointer` for ownership and `Deque` for FIFO
storage. A private atomic gate guards every mutable broker access. Overlapping
or reentrant pull/close aborts before a second payload borrow; it never blocks
waiting for a consumer on the same thread. The move-only lease releases the
gate on return or StopIteration unwinding, and native origins keep payload
borrows within the lease lifetime. This is a misuse check, not a promise of
concurrent iteration. `close()` is idempotent; a closed handle remains exhausted.
Its small shared allocation stays alive until both handles are destroyed, while
the source and callback are released on exhaustion, failure or the last close.
`BoundedFail` rejects non-positive capacity with typed `BufferCapacityError`.

Routing, queue admission, failure and close behavior have one implementation
shared by partition, partition_map and unzip. They reuse `_source` and the
existing advancement and callback bridges. Partition-map consumes the active
Result branch. Unzip moves both elements out of the native tuple.
Queue storage must move elements, provide amortized constant-time
FIFO operations, and release consumed slots; repeatedly removing the first
element of a List would make draining quadratic. Native collection storage and
shared-owner facilities should remain canonical wherever their contracts fit.

There is no general guarantee that a pull completes on infinite input: a
requested partition may never receive a matching value. Unbounded buffering
can grow without limit while searching; bounded failure limits queued element
count but is not a timeout or a bound on callback work.

### Alignment without truncation

`align` pairs positions until both inputs end, producing `Ior[A, B]`. For
`[1, 2]` and `[10]` it yields `Both(1, 10)`, then `Left(2)`. In this operation
Left and Right designate source sides, not diagnostics or failure. It uses the
existing structural carrier without selecting an Ior algebra policy.

One state machine owns both sources and one exhaustion bit per side. Each
output pulls each live side at most once, left before right. Once a side ends,
it is never polled again. Construction pulls nothing; yielded values move into
Ior, and abandonment releases the remaining owners. State is O(1), and there is
no replay or materialization. `align_with` derives through map; `pad_zip`
derives by converting each Ior to `(Optional[A], Optional[B])`, never emitting
an absent/absent pair. These derived operations must reuse Ior's existing owned
field extraction. Defer default-padding `zip_all` until its repeated-default
copy or factory contract is useful enough to add.

`align_with` retains shared library callbacks through the common origin-indexed
Unary view. Free and Iter admission use the same callback descriptor and keep
the existing source-side type bindings. The view is stored by `_Map` over
`_Align`; it introduces no alignment state or invocation loop. Named callbacks
stay borrowed through lazy consumption, while explicit moves retain the owned
overload. Receiver origins and independent output origins remain distinct.

### State and effect follow-ups

Cats' `mapAccumulate` returns the final state and a complete output collection.
The lazy operation is named `scan_map`: a non-raising step consumes
`(state, element)` and returns `(new_state, output)`, yielding exactly one output
per input, with no initial output and no accumulator-copy requirement. State
remains owned by the iterator and is destroyed on abandonment. It does not
promise access to a final state from an unfinished or consumed chain.

`scan_left` and `scan_map` share `_ScanDriver`, with a compile-time initial
snapshot policy and a callback invocation policy. The snapshot policy turns
`scan_left`'s updated accumulator into `(carry, copy)`; its initial output still
precedes the first pull. Both use `callables._scan._Carry` to move a carry into
the callback. Its `replace` method destructures the returned pair, stores
the next carry and returns the output. The same carry owner serves
`fp.control.scan`, below both iteration and control. An empty
Optional slot represents the interval where the callback owns the carry, so
native error unwinding never destroys a moved value twice.

Shared `scan_map` admission uses the same binary callback descriptor and
`_SharedBinaryRef` as indexed mapping. The view enters `_ScanDriver` without
another carry slot, invocation policy or scheduling loop. Native tuple equality
already infers the output type from the callback's pair, so this boundary needs
no output projection. Existing explicit bindings and generic forwarding remain
available. Callback receiver lifetime stays distinct from carry and output
ownership, including on empty input and abandonment.

`scan_left` has a handwritten shared admission overload that constructs the
same `_SharedBinaryRef` and delegates to its original owned overload. This
keeps its `Copyable` accumulator constraint and `_snapshot_step` policy:
construction pulls nothing, the initial snapshot invokes no callback, and
each yielded snapshot copies the accumulator exactly once. An explicit move
still transfers the callback through owned admission.

`fori_loop_mut` shares `fp._internal.loops._indexed` with `fori_loop`,
control scans and indexed monoid reductions. A thin step boundary retains a `Pointer[F, MutOrigin]` to the
caller's body and delegates to `_binary_repeated_as`. That existing receiver
policy chooses mutable invocation before shared invocation. Bounds, unrolling,
error propagation and carry ownership remain with the indexed kernel.

Owned `fori_loop` overloads take a repeatable binary value, then delegate to
`fori_loop_mut` with that local owner. Dynamic and static forms add no execution
or receiver policy. Moved and temporary bodies therefore use the same mutable
preference; named shared bodies retain their original borrowed overload.
`mut_ref(body)` supplies the existing exclusive reference adapter when the caller
needs to inspect state afterward. Both the carry and callback are destroyed
exactly once on failure, and an empty loop still consumes the owned callback.

`while_loop_mut` likewise delegates scheduling and cleanup to `_loops._while`.
Both library overloads enter `_while_mut_owned`, the sole validation and
receiver-storage boundary. Named shared predicates use the existing
`_SharedBorrowRef`; owned predicates retain their original type. The existing
`_predicate_repeated` bridge selects mutable invocation before shared, while
`_unary_repeated_as` owns body receiver selection. `mut_ref` keeps an original
predicate available after return or failure without copying its captures.
`_WhileBody` validates the body; `RepeatableBorrow` admits repeatable predicates.
The shared boundary validates metadata with compile-time assertions. This retains normal diagnostics without requiring generic callers
to prove a nested projection of two callbacks' error types during overload
selection. Error selection uses `_CommonError` and `_CommonErrorCompatible`;
invocation retains the existing `_ErrorCompatible` proofs.

The shared scheduler uses the borrowed `_forward` helper in the native
`while` condition. The local `advance` function moves the carry into
the body and propagates any error through `_propagate_error`. The separate
body call preserves the consuming argument convention and lets the
[optimized countdown](performance.md#control-loop-decision) test its
bound before doing any arithmetic.

The optional `E=` parameter defaults to the exact combined error. A generic
wrapper may select that same type explicitly when Mojo 1.2 cannot normalize
an associated error under its `where` constraints. The boundary asserts exact
equality with the combined error; selecting a broader type for two pure
callbacks is rejected. Native entry points forward this selection to the same
validation owner.

Native predicate overloads only adapt thin read signatures with explicit
register ABI evidence. Capturing predicates and pointer aliases enter through
`BorrowSignature[A, Bool, E].capture` and then the ordinary `BorrowCallable`
boundary. Inferring the function trait directly in the mutable-loop overload
set crashes Mojo 1.2 on invalid input or result conventions; selecting a full
signature first keeps ordinary rejection diagnostics and native origins.

The explicit receiver name follows `call_mut`. Combining shared and exclusively borrowed
library admissions under one `fori_loop` overload set is ambiguous for a body
that supports both modes on Mojo 1.2. Excluding shared bodies from the mutable
overload then prevents forwarding an arbitrary `MutableBinary`. Separate
borrowed receiver entry points preserve existing shared calls and let generic
mutable wrappers forward without negative capability constraints or explicit
casts. Owned admission is distinct and can share the ordinary operation name.

Native callback bridges remain signature-specific: lazy scans own and mutably
call their captures, while control scan borrows its native callback. Control
scan handles length validation, reversal, unrolling and error wrapping.
`scan_left` keeps exactly one copy per yielded snapshot. The eager iterator
terminal [`map_accumulate`](#collecting-a-stateful-map) returns
`(final_state, List[output])`.

Native scan admission on Mojo 1.2 infers the entire step result before checking
`R == Tuple[A, Y]`. Eager native invocation preserves `R` until the checked
transition into the shared carry/output driver. This keeps distinct external
origins visible and avoids tuple-pack inference inside a native signature.

`sequence_filter` is identity `traverse_filter`. `find_effect` and
`find_map_effect` use the dependent-fold continuation policy and stop on the
first selected success in each admitted branch. Retaining an original value
for `find_effect` uses the existing retention mechanism and its branch-copy
requirements. `fold_map_effect` combines mapped values with an explicit Monoid
inside the selected Monad; callback, monoid and deferred error admission must
be checked together. These terminal conveniences keep the current family
restrictions, deferred timing and distinction between stored and raised errors.
They do not introduce a fallible `Iterator.__next__`.

`_FirstPresent` and `_Combine` now live in `algebra._accumulation`, shared with
pure reductions. `_SearchStep` only invokes the callback; the existing family
fold controls which branches remain live, when to pull, and how to bind.
`_FoldMappedStep` maps the existing `_BindFirst[_AccumulatePair[_Combine[M]]]`
over each produced effect. This moves the accumulator for single-use families
and requires copying only when the family repeats branches.

The monoid identity is constructed before source binding, including for Reader
and State. Callback invocation and combination follow the family's fold timing.
A fallible identity therefore raises at construction; a deferred combination
raises when run. Callback, monoid and family native errors must admit one exact
native type where they share a boundary. Stored errors stay inside the carrier.
Generic native forwarding can provide `E=` and `X=` as exact error evidence;
the admission signature accepts the callback error or the family's construction
error, and the shared invocation boundaries check the actual raised type.
Borrowed errors and stored-error origins remain part of those comparisons.

### Candidates requiring separate storage contracts

Bounded `chunks(size)` is a useful next step toward stream batching: own each
batch in a native List, admit move-only items, reject non-positive sizes before
pulling, and yield a final partial batch. Its implementation pass must settle
runtime size-error handling and whether output guarantees non-emptiness in the
type. Overlapping windows additionally need a copying or lending contract.

Stable `distinct_by` can retain owned keys in a native Set and yield the original
values, using O(number of distinct keys) storage. A key must not borrow from a
candidate that is about to move or be destroyed. Adjacent deduplication needs
only one retained key and is a different operation. [Keyed folds](composable-folds.md#bounding-and-routing-consumers)
keep one consumer and accumulator per distinct key until exhaustion.
Collecting entire groups would additionally retain every item.
Consecutive grouping may encounter an unbounded run.
These operations should state storage growth explicitly before entering the API.

The private [adjacent projections and general run reductions](array-fusion.md#adjacent-pairs-and-consecutive-runs)
share the traversal used by [run lengths](#ownership-at-a-run-boundary).
The projection borrows two neighbors. The reduction retains one key and
accumulator. Neither operation buffers a whole group.

The branching engine makes lazy `span` and `tee` follow-up candidates with the
same explicit buffering policies. Span changes routing after the first rejected
predicate and retains that boundary value in the suffix. Tee duplicates values,
so it additionally needs Copyable elements or explicitly shared payloads;
partition and unzip do not. Replay and memoization require their own retention
and replay-lifetime contracts. Forward-only right folds retain their exclusion.
Scala PartialFunction, Eval and new higher-kinded capability families are not
required to add the proposed iterator conveniences.

### Acceptance checks

Each pass needs source and precompiled-package coverage at O0 and O3, including
generic wrappers. Verify no pulls during construction, exact prefix and zip
pull traces, already-advanced and restarting sources, empty inputs, early drop,
infinite inputs bounded by take, native bounds, and native versus library
exhaustion behavior. Check callback order and counts, nominal types, borrowed
origins, move-only values and captures, drop-once cleanup, and rejection of
raising lazy callbacks. Terminal callback StopIteration must still propagate
as failure. Alignment also needs unequal lengths and exhausted sides that would
produce more values if incorrectly polled again.

Branching checks additionally cover alternating and uneven consumers, pulling
either branch first, callback-once routing, independent moves, borrowed-origin
escape rejection, queue drain after upstream exhaustion, early close, and both
branches being abandoned. Check exact capacity and overflow, atomic admission
of unzip outputs, the per-branch terminal error, cleanup on shared failure,
and that closing one branch releases its buffer budget. Verify no source work
after exhaustion, failure or final close, and no mutable access surviving a
yield. Buffered move-only values must be destroyed exactly once on every path.

Methods delegate to free factories or existing native implementations. New
terminals use the shared consuming loop directly or through the algebra
accumulator. Core adapters use leaf data modules, including
`data.ior`, rather than package imports that pull in algebra integration. Run
the DAG and leaf-boundary checks alongside targeted tests, then update public
inventory, API documentation and maintained examples for each implemented pass.

[mojo-iter]: https://github.com/modular/modular/blob/c6fa49f712fe15c99d0461ad2baaf2a15cbc58ce/Mojo/stdlib/std/iter/__init__.mojo
[mojo-itertools]: https://github.com/modular/modular/blob/c6fa49f712fe15c99d0461ad2baaf2a15cbc58ce/Mojo/stdlib/std/itertools/itertools.mojo
[mojo-next-iter]: https://github.com/modular/modular/blob/527d069ee11a41ac5320af1f9402db0a66b2b868/Mojo/stdlib/std/iter/__init__.mojo
[mojo-next-itertools]: https://github.com/modular/modular/blob/527d069ee11a41ac5320af1f9402db0a66b2b868/Mojo/stdlib/std/itertools/itertools.mojo

[cats-foldable]: https://github.com/typelevel/cats/blob/813f1bc8e357991caa587149f1a0ff97cd292d08/core/src/main/scala/cats/Foldable.scala
[cats-functor]: https://github.com/typelevel/cats/blob/813f1bc8e357991caa587149f1a0ff97cd292d08/core/src/main/scala/cats/Functor.scala
[cats-traverse]: https://github.com/typelevel/cats/blob/813f1bc8e357991caa587149f1a0ff97cd292d08/core/src/main/scala/cats/Traverse.scala
[cats-traverse-filter]: https://github.com/typelevel/cats/blob/813f1bc8e357991caa587149f1a0ff97cd292d08/core/src/main/scala/cats/TraverseFilter.scala
[cats-align]: https://github.com/typelevel/cats/blob/813f1bc8e357991caa587149f1a0ff97cd292d08/core/src/main/scala/cats/Align.scala

## Reductions with a non-empty source

`reduce_non_empty` uses the guaranteed first element of a consumed
`NonEmptyList` as the accumulator and invokes a shared or mutable binary step
exactly `n - 1` times. It delegates to the ordinary reduction driver and returns
the final value directly, with no `EmptyReductionError` or Optional to handle.
The receiver is retained through an exclusive native pointer during the call;
this avoids copying mutable callback state or converting it to a closure.

`reduce_map[S]` projects every element and combines the results with a
Semigroup. It shares the optional accumulation policy used by ordinary
Semigroup reduction: the first mapped result seeds the accumulator, so no
identity is needed. `combine_non_empty[S]` uses the same operation with identity
mapping. Mapping runs `n` times, combination `n - 1` times, in source order.
No intermediate collection is allocated. Native callback and combination errors
must match or be Never, and the first error stops before another source pull.

`minimum_by_non_empty` and `maximum_by_non_empty` use the ordinary extremum
kernel. They borrow each element for its key, compute each key once, move the
selected element and retain the earliest element on ties. Their result is a
value rather than an Optional. All these operations accept move-only payloads;
remaining elements, temporary keys and partial accumulators are destroyed on
failure. Non-emptiness is established by the source type, never assumed for a
plain List or an arbitrary iterator.

## Collecting a stateful map

`map_accumulate` follows the state/output contract of
[Cats Traverse.mapAccumulate](https://github.com/typelevel/cats/blob/b055e31caf3b4922432f5423585094c3b3116eb8/core/src/main/scala/cats/Traverse.scala).
Its source is a native iterator or owned collection, and its collected shape is
a `List`; it does not emulate a higher-kinded Traverse implementation.

`callables._scan._ScanOutputs` owns the carry and outputs for both eager
`control.scan` and `iteration.map_accumulate`. Its existing `_Carry` slot is
empty while the callback owns the carry, so failure cleanup cannot destroy it
twice. Pair movement and list append live in that shared owner. The indexed
control scan retains its existing scheduling, reverse and length contracts.
The iterator terminal delegates advancement to `_terminal._fold_left`, which
keeps callback errors outside the source's exhaustion handler.

Generated native signatures only admit and adapt callbacks to `NativeBinary`.
They infer the complete return type before constraining it to a carry/output
pair, avoiding tuple-pack inference in native function signatures. Aliased
pointers use selected output/error types and the canonical owned argument
projection, retaining explicit, disjoint result ABI witnesses. Their read
admission avoids an ambiguity with the all-memory native ref boundary; the
pointer is copied into its owner and no admission borrow escapes. Library
callbacks use the existing repeatable binary dispatch, including its receiver
priority. Free functions and fluent methods enter the same private driver.

## Owned steps in terminal folds

Ordinary folds and reductions retain their borrowed `Binary` overloads and
add owned repeatable callback admission. A named shared receiver therefore
keeps its borrowed behavior, while a moved value or temporary uses the existing
repeatable dispatch: mutable when available, otherwise shared. No callback
state is copied by the driver, and consuming-only receivers are rejected.

`_binary_repeated` supplies the same exclusive receiver context to non-empty
reductions, ordinary folds, and early-exit folds. Its result parameter defaults
to the accumulator; `fold_until` selects `ControlFlow[B,A]` explicitly. This
shares the invocation bridge without conflating a break, source exhaustion,
or a callback error. `_fold_left`, `_fold_until`, `_reduce_optional`, and
`_reduce_value` continue to own traversal and error handling. Generated public
admission forwards to these owners, and fluent methods forward to the public
free operation with the callback type retained.


## Owned steps in eager control scans

`control.scan` accepts owned repeatable binary callbacks for List, finite
iterator and no-input scans. The thin admissions delegate to `_scan_owned`,
which retains the local owner through a native pointer and passes the existing
`_binary_repeated` bridge to `_scan`. Receiver priority remains in the canonical
callable dispatcher. The scan driver still owns length checks, input order,
indexed scheduling, error wrapping and the shared `_ScanOutputs` carry/output
owner. No callback state is copied and no second traversal is introduced.

After checking the length, `_scan` passes the exact step count to
`_output_list`, including for scans without an input. The shared helper
reserves that many outputs when the step's error type is `Never`. A
potentially raising step starts with an empty List so an early failure
can release just the prefix produced. Mojo 1.3 can
[inline the step](performance.md#scan-output-allocation-and-inlining)
without changing how the driver transfers the carry or handles failure.

Forward scans consume the validated List through its owning iterator
when the step cannot raise or the input type has a trivial destructor.
For a raising step with nontrivial input destruction, the driver keeps
reverse-then-pop to preserve the [cleanup order on failure](performance.md#forward-scan-inputs).
Reverse scans pop from the original List and reverse the outputs.
Both input paths use the same indexed scheduler and carry transitions.
The owning iterator is internal. A caller's finite iterator still runs
to exhaustion before length validation and the first step.

Named shared callbacks keep their borrowed overloads. `mut_ref` retains an
original mutable receiver after success or failure. The same exact pair
constraint infers output types on Mojo 1.2 for both borrowed and owned library
callbacks; existing positional and named output selection remain available.
The iterator admission uses `F.Second` after proving equality with `I.Element`,
retaining the deinitialization evidence needed to collect move-only inputs.

The contract intentionally differs from iterator `map_accumulate`: control scans
collect an iterator before stepping, support reverse and static unrolling, and
wrap step errors separately from length errors. Both continue to share owned
carry/output movement through `_ScanOutputs`.


## Owned bodies in while loops

Ordinary `while_loop` owns moved or temporary repeatable bodies, while existing
named shared predicate/body calls remain borrowed. Two library admissions retain
the predicate's ownership choice and delegate to `while_loop_mut` with the local
body owner. Four thin native predicate signatures make the same delegation;
they retain the existing register/memory and exact-error admission rules.
Capturing predicates enter through `BorrowSignature.capture`.

`_while_mut_owned` remains the sole validation and receiver-storage boundary;
`_predicate_repeated`, `_while_repeated` and `_loops._while` retain invocation,
scheduling and carry cleanup. The shared assertions use the neutral prefix
`while loop:` because both public names reach that boundary. The optional `E=`
selection is checked against the exact common error, including borrowed origins.
No callback is copied, and `mut_ref` retains either original owner after failure.

Legacy function-trait inference still crashes Mojo 1.2 for invalid raw native
predicates with owned or mutable carry arguments. This reproduces before the
owned-body overloads, including when the body is a valid temporary. Reordering
native type parameters did not change it. These probes are recorded separately
from passing library-callable rejections; they do not justify weakening the
predicate's required read-only carry convention.
