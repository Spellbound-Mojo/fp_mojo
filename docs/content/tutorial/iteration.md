# 2. Folds and lazy iteration

Lazy iteration provides memory-efficient, on-demand sequence processing. Transformations
such as `map`, `filter`, and `scan_left` compose without executing callbacks or allocating
intermediate buffers. Work occurs only when a consumer—such as `fold_left`, `to_list()`,
or a native `for` loop—pulls elements through the iterator pipeline.

Because lazy adapters execute during iteration pulls, their transformation callbacks
cannot raise native errors. To signal failures without interrupting stream consumption,
yield a `Result[T, E]` element and handle recovery at the terminal boundary.

Reusable predicates can be defined using `partial(predicate, threshold)` and passed
by name across multiple filter or prefix operations. The
[callback guide](../start/ownership.md#reuse-callbacks-by-name) details how to share
callbacks between eager and lazy operations, or transfer them explicitly with `^`.

## Chain operations with methods

Start with `iterated(source)`, add transformations and choose how to
consume the stream. The first chain below keeps `3` and `4`, squares
them and adds `9 + 16` to get `25`. The fold starts at zero, so an
empty input would give zero.

<!-- example: docs/examples/iteration_chaining.mojo -->

The predicate borrows each integer and returns `Bool`. Mojo infers both
types. The mapper declares `-> Int` because it could produce a different
type. The fold can omit the types because its accumulator and elements
are both `Int`.

The second chain consumes `words`, expands each word into codepoints, and
collects ten values. It has the same behavior as
`collect_list(flat_map(words^, codepoints_of))`: each word's codepoint list is
built only when that word is reached. The helper still materializes an inner
list. Returning a borrowing codepoint iterator from a temporary owned string
would require a different ownership contract.

`Iter` also offers `.take(n)`, `.drop(n)`, `.enumerate(start=0)`, variadic
`.zip(...)` and `.chain(...)`. Captured prefix predicates and consuming
searches are covered in the [iterator reference](../reference/iteration.md#prefixes-indexed-mapping-and-consuming-terminals).

`Iter` implements native `Iterator` and `IterableOwned`, so `enumerate`
consumes it directly. The returned standard adapter can pass through
`iterated(numbered^)` to resume chaining. Native `next`, consuming `for` loops,
`zip`, `chain` and compatible `std.itertools` adapters work the same way.
Each standard operation keeps its own type and ownership requirements.

Pass `iterated(values^)` to consume a collection, or `iterated(iter(values))`
to borrow it. Keep borrowed owners alive and unmoved for the duration of the
chain. Borrowed sources follow the native iterator's element-copy rules;
wrapping does not make them yield owned move-only elements.

Every transformation and terminal consumes its receiver. With a named stream,
write `stream^.map(f)` or `stream^.to_list()`. A partially consumed iterator
continues at its current position. The wrapper adds no buffering or allocation,
and lazy methods do not run callbacks until an element is requested.

A lazy `.filter_map(project)` infers the present value's type from the
callback's Optional result. Named partials and shared unary adapters can be
reused across chains; keep them alive until their iterators finish, or transfer
them with `project^`. A present Result error is an ordinary output, not a
failure of iteration.

The method names and callback arguments match the free functions, with the
source coming from the receiver. For example, `stream^.fold_left(step, initial)`
and `stream^.reduce(step, initial=initial)` preserve the existing fold contracts.
`scan_left` still yields the initial snapshot before reading the source.
Use `stream^.to_list()` to collect a chain or `collect_list(source)` to
collect a source directly. Both consume the remaining elements in order.

Plain functions, closures, and library callables keep their existing
constraints. Move a closure with owned state into a lazy method with
`callback^`. Generic raising terminal wrappers pass the error explicitly,
as in `stream^.fold_left[E=E](step, initial^)`.

Named unary partials can also be passed directly to `.count_where(predicate)`,
`.for_each(sink)` and `.collect_fold[M=Monoid](project)`. These terminals finish
using the callback before returning, so it can be reused immediately. The sink
returns None; the optional fold skips absent results and combines present ones.

## Build a lazy chain and collect it

This program keeps the positive values of `[-1, 1, 3]`, doubles them and
records running totals. Captured counters show when each callback runs. A
second chain filters `Optional` results and expands each remaining value into a
`List`, and the end of the program shows an order-sensitive fold and an empty
reduction.

<!-- example: docs/examples/iteration.mojo -->

`filter(values^, positive)` consumes the list as its source. A range such as
`range(1, 4)` is already an iterator, and `iter(values)` would borrow the list
instead.

Creating `filter`, `map` and `scan_left` pulls nothing, so all three counters
are still `0` afterwards. `collect_list` then pulls every snapshot:

1. The first snapshot is a copy of the initial `0`, before any input is pulled.
2. The next pull skips `-1`, doubles `1`, and yields `2`.
3. The last pull doubles `3` to `6` and yields the total `8`.

Collecting makes three predicate calls, two map calls and two scan steps, and
the first chain prints `0`, `2` and `8`. If a consumer abandons the chain early,
native cleanup destroys the current adapter state and the rest of the owned
source; the tail is never evaluated.

The second chain makes three `odd` calls on `range(1, 4)` and two `pair`
expansions, and yields `[1, 11, 3, 13]`.

The final scans reuse `step = partial(weighted, 2)` with different initial
totals, producing `[0, 2, 6, 12]` and `[10, 12, 16]`. Passing `step^` transfers
the callback to the empty scan, which yields just its initial snapshot `[5]`.
The same reuse works with shared binary compositions and binary `flip` wrappers.

A projection bound with `partial(price, unit_price)` can be reused by name in
`.sum_by(cost)` and `.max_by(cost)`, as well as eager Pipeline reductions.
The [reusable projection example](../reference/iteration.md#reuse-projections-in-reductions)
shows the same callback across these forms.

## Choose the terminal operation

| Need | Operation | Empty input |
|---|---|---|
| A known initial accumulator | `fold_left` or initialized `reduce` | Returns the initializer |
| Same input/accumulator type, no initializer | `reduce` | Raises a distinct empty-reduction error |
| Absence instead of an empty error | `reduce_optional` | Returns native Optional absence |
| Explicit early termination | `fold_until` | Returns `Continue(initial)` |

`fold_left(range(1, 4), 10, subtract)` computes `((10 - 1) - 2) - 3 = 4`. Folds
run in order: they do not reassociate operations, assume numeric types, or
reduce SIMD lanes for you. `reduce_optional(range(0), add)` returns an empty
`Optional`.

A stateful library callback can be passed directly: the example's
`.fold_left(IncreasingWeight(1), 0)` returns `14` without a separate callback
adapter. A moved or temporary step is owned by the fold and uses its mutable
receiver when available. Named shared callbacks remain borrowed and reusable.
The same ownership choice works with `reduce_optional`, `reduce`, and
`fold_until`; callbacks that can only be consumed once cannot serve a fold.

`find`, `any` and `all` stop at the first result that decides the answer.
`fold_until` stops on `Break`, with no extra pull from the source. Lazy
`flatten` handles empty inner iterators, and exhausts an inner source before it
pulls the next outer value.

## Get several answers from one stream

Write `sum()` to describe a consumer and `fold` to run it. Join two
consumers with `&` to get a pair. Parentheses control how the answers
are grouped. The first example reads four integers once and returns
their sum, count and bounds.

<!-- example: docs/examples/composable_folds.mojo -->

The second example stops testing for negative numbers at -4. The even
test continues until 5, where it fails. Both consumers are done, so
the stream never pulls 8. At each step, the left consumer runs first.
An error skips all later work, including the other consumer's unfinished
steps. `fold(source, consumer)` is the equivalent free function.

The orders example computes two answers from move-only records.
`count[Order]()` sees every order. Its sibling sees only paid orders.
Read the input transformations from the outside in.

1. [`filter(is_paid)`](../reference/iteration.md#Fold.filter) tests the borrowed order.
2. [`contramap(amount)`](../reference/iteration.md#Fold.contramap) projects an accepted order to an integer.
   Both `sum()` and `count()` see that same amount.
3. [`map(summarize)`](../reference/iteration.md#Fold.map) converts the finished pair to a string once.
   If no orders qualify it receives `(0, 0)`.

For a standalone consumer, give a lambda its parameter and return
types. For example, `sum().filter(lambda (x: Int) -> Bool: x > 1)`
borrows each value. A final mapper such as
`.map(lambda (var n: Int) -> Int: 2 * n)` takes the owned answer.
Mojo 1.3 needs these annotations here even when it can infer a
predicate in an iterator chain.

A filter on the iterator would restrict **both** branches. Put it on
the consumer to restrict just one. Keep a shared projection outside
the pair to run it once. Putting it on each side requests two calls
while both are live. A failed test, projection or finish propagates its
native error and stops the fold. Combined errors must be identical or
`Never` on one side.

Use `pipeline(xs^).fold(consumer^).get()` inside a pipeline.
`pipeline(table^).values().fold(consumer^)` applies the same consumer
to dictionary values in insertion order. Dictionary preparation moves
out all values before the first callback, even for a short search.

### Limit one answer or route each item

A limit applies where you put it. On the integers 1 through 7,
`sum().take(2).filter(even)` sums the first two even numbers, 2 and
4. Moving the limit outside, `sum().filter(even).take(2)`, tests
only 1 and 2 and returns 2. A nonpositive limit starts and finishes
the child with no steps.

Use [`partition(even, sum().take(2), count())`](../reference/iteration.md#partition)
to compute separate answers for even and odd inputs. Each number
is classified once. The even sum stops at 6 after seeing 2 and 4,
while the odd count keeps going and finishes at 4. Neither side
queues items. To **pull the two streams independently**, use
`partition(source, predicate, buffer=...)` instead.

When a projection can fail to produce a value, use
[`filter_map`](../reference/iteration.md#Fold.filter_map).
The halves example skips odd inputs and shares each present result
between the sum and count. A missing value skips a step. A raised
error ends the entire fold.

### Compute a result per key

[`group_by(remainder, totals)`](../reference/iteration.md#group_by)
calls `totals()` once for each distinct remainder. For key 1, the
inputs are 1, 4 and 7. The returned dictionary stores their sum
12 and count 3. Groups start on first use and finish in first-seen
order. Empty input creates no groups.

Pass a zero-argument factory so each group can own its state.
For instance, a factory returning `sum().take(2)` would sum the
first two inputs **of each group**. The key function still runs
on every input because new keys can appear. To limit the entire
stream, put `.take(n)` on the grouped fold or its source.

The table holds a consumer and its state for each distinct key.
Use a finite source or apply a limit when keys can grow without
bound. A standalone factory lambda needs a return type in Mojo 1.3,
as in `lambda () -> type_of(count()): count()`.

On Mojo 1.3 at O3, a factory that returns a fold with a native
result mapper can fail to compile. For a named function `inc`,
import `as_unary` from `fp.callables` and write
`sum().map(as_unary(inc)).filter(even)` inside the factory.
[The verification notes](../architecture/composable-folds.md#group-factories-that-map-a-final-answer)
cover the affected calls.

### Choose a consumer

On an empty stream, both extrema are absent. Each copies only a new
winner and keeps the earlier value on ties. The zero-argument forms
above default to `Int`. Use `count[String]()` to count strings or
`sum[DType.float32, 1]()` for an ordered Float32 sum. A custom monoid
can participate as `combine_all[M]()` when its value is copyable.
It consumes a copy for the right operand of each combination.

For a custom step, start with
[`accumulating(seed, step)`](../reference/iteration.md#accumulating).
The last example appends one decimal digit at a time. The step takes
the previous number with `var` and borrows the digit. The fold returns
the seed unchanged on empty input and propagates a step error immediately.
A seed can be move-only. Move a named consumer with `^` when composing
or running it.

Implement [`Fold`](../reference/iteration.md#Fold) to supply your own
consumer. Choose the input and accumulator types, initialize once in
`start` and return the next accumulator from `step`. Each step borrows
the item, even for move-only inputs. Use `fold_left` or `fold_until`
when a step needs to take ownership of the input itself. For independent
stopping, define a pure `live` test on the accumulator. Override `Out`
and `finish` to produce a different answer type. Finishing runs once
on success, including empty input.

## Know what snapshots and errors cost

For `n` input values, a fully consumed scan yields `n + 1` snapshots. Each one
is a copy of the accumulator, made with its native `Copyable` implementation,
so keeping every snapshot of a growing `List` can cost much more than a
terminal fold. Only the accumulator needs to be copyable; source elements can
move.

Callbacks in lazy adapters cannot raise. To report a failure from inside a lazy
chain, return `Result` elements and finish with `collect_results`. Terminal
folds and searches have separate raising overloads, and a callback's error is
never mistaken for the end of the iterator.

## Return adapters from generic functions

Use `MapIterator` and `ScanIterator` in return annotations, and build their
values with `map` and `scan_left`. The helper's `I` parameter is the native
iterator type, including any source origin. Keeping the exact callback type
`F` preserves its captured state and origins when the adapter is returned.

<!-- example: docs/examples/iteration_generic.mojo -->

`mapped` and `scanned` name their element, result and source types, and call
sites infer them; nothing is discovered at run time. After construction both
counters are `0`. The first `next` returns the initial snapshot `0` without
pulling from the source. The next two return `2` and `6`, after two map calls
and two scan steps. The program then drops the iterator, so the third value is
never mapped, and the borrowed list is still `[1, 2, 3]`. Keep borrowed sources
and the owners of captured state alive and unmoved while the iterator is in
use.

On the pinned compiler, keep the `T`/`U` and `A`/`T` callback parameter names
and the minimal constraints shown here. Separate wrappers compose at a concrete
call site, but a single generic factory that combines a map and a scan loses
callback metadata in Mojo, so keep them in separate wrappers. See
[native Mojo boundaries](../architecture/native-boundaries.md#generic-code).

## Return filtering adapters

This generic chain keeps the positive values of `[0, 1, 2, 3, 4, 5]`, turns the
even ones into `String` labels, and expands each label into two outputs. Each
helper returns an ordinary lazy adapter with its exact native type and origins.
The flat-map factory checks the inner iterator's conformance at compile time,
after type inference; the helpers do not inspect callback metadata.

<!-- example: docs/examples/iteration_filtering_generic.mojo -->

Construction calls none of the callbacks. Reading `"2"` and `"2!"` pulls the
source up to `2`: three predicate calls, two label calls and one expansion.
Reading `"4"` pulls up to `4` and leaves both the second output `"4!"` and the
source value `5` unevaluated. Dropping the adapter releases its current inner
state and remaining owned values without evaluating them, and the borrowed
source stays available.

- `FilterIterator` yields the original value it selected.
- `FilterMapIterator` skips only absent `Optional` results; a present
  `Result` holding `Err` is still an output.
- `FlatMapIterator` keeps the returned inner iterator's origins and ownership
  until that inner iterator is exhausted or abandoned.

See [native Mojo boundaries](../architecture/native-boundaries.md#generic-code)
for the constraints behind this spelling.

## Generic terminal calls

A terminal wrapper consumes an explicit iterator and borrows the callback. Its
raising signature names `E`, and each forwarding call passes `[E=E]`;
accumulator and element types are still inferred. These native signatures keep
the error type through precompiled imports, with no result cast or callable
promotion.

<!-- example: docs/examples/terminal_generic.mojo -->

`forwarded(append, String("entries:"), range(3))` returns `"entries:012"` after
three calls. Over `[4, -7, 9]`, `append` raises `InvalidEntry(-7)` on the
second value. That exact error crosses both wrappers, and `9` is never pulled,
so the call count ends at five. `find(range(3, 8), even)` returns `4`.

Use the non-raising overload when the callback does not raise. The same
forwarding rule applies to `reduce_optional`, both `reduce` forms, `fold_until`,
`find`, `any` and `all`.

## Reuse an independent computation

An iterator consumes its source. To repeat the same independent work on
several lists, start a job with `indexed()` from `fp.arrays`. For example, a job that keeps positive
readings and adds five can run on today’s readings and again on tomorrow’s.
Supply the current input when calling `job.run`.

<!-- example: docs/examples/array_job.mojo -->

For a single read, `indexed(xs).map[transform]().at(i)` borrows the
list and returns an optional result. The static function is the same one
you would pass to `indexed().map[transform]()`.

Try `job^.count().run(xs)` after reading the values.
It returns two and skips the addition. A count still
needs any earlier map that a later predicate depends on. Use the
[array reference](../reference/arrays.md) to see how to zip lists and
use the same job with a MAX executor. Keep a stream as an iterator when
the order of calls or stopping after the first match matters.

Next, keep success and failure as values with
[Result transformations](results.md). For every operation, see
[fp.iteration](../reference/iteration.md) and
[ControlFlow](../reference/data.md#ControlFlow).
