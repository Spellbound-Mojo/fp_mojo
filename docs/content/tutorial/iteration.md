# 2. Folds and lazy iteration

When you want to filter, transform, or scan a sequence without allocating an
intermediate `List` after every step, use lazy iteration. `map`, `filter`, and
`scan_left` on `iterated(...)` do zero work up front—elements flow through one
at a time only when a terminal like `fold_left`, `to_list()`, or a `for` loop
pulls them.

Because lazy adapters run inside iterator pulls, their callbacks can't raise
native exceptions. When a lazy step can fail, return `Result[T, E]` elements
and handle errors at the terminal (for example with `collect_results` or
`traverse`).

You can also bind reusable predicates once with `partial(predicate, threshold)`
and pass them by name across multiple filters or prefixes. See
[Reuse callbacks by name](../start/ownership.md#reuse-callbacks-by-name) for
sharing callbacks across eager and lazy calls or transferring them with `^`.

## Chain operations with methods

Start a lazy chain with `iterated(source)`, add transformations, and end with a
terminal. Below, the first chain keeps `3` and `4`, squares them, and sums
`9 + 16 = 25` (starting from `0`, so empty input yields `0`).

<!-- example: docs/examples/iteration_chaining.mojo -->

The predicate borrows each `Int` and returns `Bool` (both inferred). The mapper
declares `-> Int` because `map` can change types, while `fold_left` infers its
types because the accumulator and elements are both `Int`.

The second chain consumes `words`, expands each word into its codepoints, and
collects all ten values—matching `collect_list(flat_map(words^, codepoints_of))`.
Each word's codepoint list is built only when that word is pulled. (The helper
still returns an owned inner list; yielding a borrowing codepoint iterator from
a temporary owned `String` would require a different ownership model.)

`Iter` also gives you `.take(n)`, `.drop(n)`, `.enumerate(start=0)`, variadic
`.zip(...)`, and `.chain(...)`. Prefix predicates and consuming searches are
covered in the
[iterator reference](../reference/iteration.md#prefixes-indexed-mapping-and-consuming-terminals).

Because `Iter` implements Mojo's native `Iterator` and `IterableOwned`, you can
plug it straight into `enumerate`, `for` loops, `next`, `zip`, `chain`, and
compatible `std.itertools` adapters—and wrap standard adapters right back in
`iterated(numbered^)` to keep chaining. Each standard operation keeps its own
type and ownership rules.

Pass `iterated(values^)` to consume a collection, or `iterated(iter(values))`
to borrow it (keeping the owner alive and unmoved until the chain finishes;
borrowed iterators follow native element-copy rules and can't yield owned
move-only items).

Every `Iter` step consumes its receiver, so move named streams with
`stream^.map(f)` or `stream^.to_list()`. Partially consumed iterators resume
right where they left off. Wrapping in `Iter` adds no buffer or heap
allocation, and nothing runs until a value is pulled.

A few handy details when chaining:

- `.filter_map(project)` infers the output type from your callback's `Optional`
  result. Returning `Result.Err` inside `Some` counts as a normal element, not
  an iteration failure.
- Named `partial`s and shared unary adapters can be reused across chains—keep
  them alive while the iterator runs, or transfer them with `project^`.
- Method names match the free functions in `fp.iteration`, taking the source as
  the receiver. `scan_left` yields the initial snapshot before pulling any
  input. Both `stream^.to_list()` and `collect_list(source)` collect all
  remaining elements in order.
- Move closures that own state into lazy methods with `callback^`. Generic
  raising terminal wrappers pass the error explicitly:
  `stream^.fold_left[E=E](initial^, step)`.
- Named unary partials also work directly in `.count_where(predicate)`,
  `.for_each(sink)`, and `.collect_fold[M=Monoid](project)` and stay reusable
  right after the call returns (`for_each` returns `None`; `collect_fold` skips
  `None` and combines present values).

## Build a lazy chain and collect it

This example keeps positive values from `[-1, 1, 3]`, doubles them, and tracks
running totals while captured counters show exactly when each callback fires.
A second chain filters `Optional`s and expands each match into a `List`, and
the end contrasts an order-sensitive fold with an empty reduction.

<!-- example: docs/examples/iteration.mojo -->

`filter(values^, positive)` consumes the list; `range(1, 4)` is already an
iterator, and `iter(values)` borrows without consuming.

Building `filter`, `map`, and `scan_left` pulls nothing—all three counters stay
at `0`. Then `collect_list` drives the chain:

1. First, `scan_left` yields a copy of the initial `0` before pulling any input.
2. Next, it skips `-1`, doubles `1`, and yields `2`.
3. Finally, it doubles `3` to `6` and yields `8`.

In total, the first chain makes 3 predicate calls, 2 map calls, and 2 scan
steps, printing `0`, `2`, and `8`. If you stop pulling early and drop the
iterator, Mojo cleans up the adapter and remaining source without ever running
callbacks on the tail.

The second chain runs `odd` three times on `range(1, 4)` and `pair` twice,
yielding `[1, 11, 3, 13]`.

The final scans reuse `step = partial(weighted, 2)` across different seeds to
produce `[0, 2, 6, 12]` and `[10, 12, 16]`, then move `step^` into an empty
scan that yields just its initial `[5]`. Shared binary compositions and binary
`flip` wrappers reuse the same way.

Similarly, a projection like `partial(price, unit_price)` works by name in
`.sum_by(cost)`, `.max_by(cost)`, and eager `Pipeline` reductions (see the
[reusable projection example](../reference/iteration.md#reuse-projections-in-reductions)).

## Choose the terminal operation

| What you need | Operation | On empty input |
|---|---|---|
| Known starting accumulator | `fold_left` | Returns the seed |
| Same input/output type, no seed | `reduce` | Raises an empty-reduction error |
| Same without raising on empty | `reduce_optional` | Returns `None` |
| Explicit early stop | `fold_until` | Returns `Continue(initial)` |

`fold_left(range(1, 4), 10, subtract)` evaluates `((10 - 1) - 2) - 3 = 4`.
Folds always run strictly left to right—they never reassociate operations,
assume numeric types, or collapse SIMD lanes. `reduce_optional(range(0), add)`
returns `None`.

Stateful library callbacks plug straight in: `.fold_left(0, IncreasingWeight(1))`
returns `14` with no adapter needed. Moving or passing a temporary step gives
the fold ownership so it can call a mutable receiver; named shared callbacks
stay borrowed and reusable. `reduce_optional`, `reduce`, and `fold_until` work
the same way (one-shot callbacks aren't accepted since folds run repeatedly).

`find`, `any`, and `all` stop as soon as the answer is known, and `fold_until`
stops on `Break` without pulling another element. Lazy `flatten` skips empty
inner iterators and drains each inner iterator before pulling the next outer
item.

## Get several answers from one stream

Pass multiple consumers to `fold` to compute several answers in a single pass,
returned as a flat tuple. Below, the first example reads four integers once and
returns their sum, count, and min/max bounds. Combine two consumers with `&`
when you want to treat them as one unit (for example, to filter both together);
a pair passed as one argument stays nested as a pair in the result.

<!-- example: docs/examples/composable_folds.mojo -->

In the second example, the negative check stops at `-4` and the even check
stops at `5`; once both consumers are done, `8` is never pulled. On each item,
the left consumer runs before the right, and any error aborts the whole fold
immediately. `fold(source, consumer)` is the free-function equivalent.

The orders example computes two answers over move-only records:
`count[Order]()` counts every order, while its sibling looks only at paid
orders. Read consumer adapters from the outside in:

1. [`filter(is_paid)`](../reference/iteration.md#Fold.filter) borrows each order to test it.
2. [`contramap(amount)`](../reference/iteration.md#Fold.contramap) extracts the amount once and shares it with both `sum()` and `count()`.
3. [`map(summarize)`](../reference/iteration.md#Fold.map) turns the finished `(sum, count)` pair into a `String` once (receiving `(0, 0)` if no orders matched).

On standalone consumers, annotate lambda parameter and return types explicitly—
Mojo 1.3 needs them here even when iterator chains can infer them. For example,
`sum().filter(lambda (x: Int) -> Bool: x > 1)` borrows each value, while a final
`.map(lambda (var n: Int) -> Int: 2 * n)` consumes the finished answer.

Put a `.filter` on the *iterator* when you want to filter every consumer, or on
a *consumer* when you want to restrict just one branch. Keep shared projections
outside a pair so they run once per item instead of twice. Any raised error
propagates and stops the fold immediately; combined consumers must share one
error type (or be `Never` on one side).

Inside a pipeline, call `pipeline(xs^).fold(consumer^).get()` (or
`pipeline(table^).values().fold(consumer^)` for dictionary values in insertion
order—note that `.values()` moves all values out up front even for early-exit
folds).

### Limit one answer or route each item

Where you place `.take(n)` changes what it counts. On `1..7`:

- `sum().take(2).filter(even)` takes the first two *even* numbers (`2 + 4 = 6`).
- `sum().filter(even).take(2)` takes the first two *inputs* (`1` and `2`),
  filters them, and returns `2`.

A nonpositive limit initializes and finishes the inner consumer with zero steps.

Use [`partition(even, sum().take(2), count())`](../reference/iteration.md#partition)
to route items into two separate consumers without buffering: each number is
classified once, the even sum stops at `6` after `2` and `4`, and the odd count
continues to `4`. (If you instead need to pull two separate streams at their
own pace, use `partition(source, predicate, buffer=...)`.)

When a projection might skip an item, use
[`filter_map`](../reference/iteration.md#Fold.filter_map). The halves example
skips odd inputs and feeds each present result into both `sum` and `count`;
`None` skips the step, and a raised error stops the fold.

### Compute a result per key

[`group_by(remainder, totals)`](../reference/iteration.md#group_by) calls your
zero-argument `totals()` factory once per distinct key so each group owns its
own state. For key `1`, inputs `1, 4, 7` give `(12, 3)`. Groups initialize on
first sight and finish in first-seen order; empty input produces an empty
dictionary.

A factory returning `sum().take(2)` sums the first two items *per group* (while
the key function still checks every input in case a new key arrives). To bound
the whole stream instead, put `.take(n)` on the grouped fold or its source.
Because the dictionary keeps one consumer per distinct key, bound or limit
unbounded key streams. On Mojo 1.3, annotate standalone factory lambdas like
`lambda () -> type_of(count()): count()`.

One Mojo 1.3 workaround at `-O3`: a factory returning a fold with a native
result mapper can fail to compile; wrap the named function with `as_unary` from
`fp.callables`—for example, `sum().map(as_unary(inc)).filter(even)`.

### Choose a consumer

Extrema consumers return `None` on empty input, copy only when a new winner
beats the current one, and keep the earlier item on ties. Zero-argument forms
default to `Int`; pass types explicitly for others, like `count[String]()` or
`sum[DType.float32, 1]()`. Any `Copyable` monoid works via `combine_all[M]()`
(copying each item for the right side of `combine`).

For custom stateful logic, start with
[`accumulating(seed, step)`](../reference/iteration.md#accumulating). Above,
the decimal-digit fold consumes the running total (`var`) and borrows each
digit, returning `seed` unchanged on empty input and propagating any error
immediately. `seed` can be move-only; move named consumers with `^` when
composing or running them.

For complete control—like custom early-exit stopping—implement
[`Fold`](../reference/iteration.md#Fold). Pick your input and accumulator types,
initialize in `start`, and borrow each element in `step` (use `fold_left` or
`fold_until` if you need to *consume* elements). Add a pure `live` check when
you want early stopping, and override `Out` and `finish` when the final answer
has a different type from the accumulator (`finish` runs once on success, even
on empty input).

## Know what snapshots and errors cost

For `n` inputs, a complete `scan_left` yields `n + 1` snapshots, copying the
accumulator each time with its native `Copyable` implementation. Scanning a
growing `List` costs much more than a terminal `fold_left`. Only the
accumulator needs to be `Copyable`; elements themselves can move.

Lazy adapter callbacks can't raise. To signal errors mid-stream, yield `Result`
values and finish with `collect_results`. Terminal folds and searches provide
separate raising overloads, and a callback error is never confused with
iterator exhaustion.

## Return adapters from generic functions

When returning a lazy iterator from a generic helper, name `MapIterator` or
`ScanIterator` in the return type and build it with `map` or `scan_left`.
Keeping the iterator parameter `I` preserves source origins, and keeping the
exact callback type `F` preserves captured state and origins.

<!-- example: docs/examples/iteration_generic.mojo -->

`mapped` and `scanned` declare their element, result, and source types while
call sites infer everything at compile time. Neither counter moves on
construction. The first `next` returns the initial `0` without pulling the
source; the next two return `2` and `6` (2 map calls, 2 scan steps). Dropping
the iterator skips the third element completely and leaves the borrowed list at
`[1, 2, 3]`. Always keep borrowed sources and captured owners alive and unmoved
while the iterator lives.

On Mojo 1.3, keep the `T`/`U` and `A`/`T` callback parameter names and minimal
constraints shown above. Separate generic wrappers compose cleanly at concrete
call sites, whereas a single generic factory combining `map` and `scan_left`
loses callback metadata in the compiler—keep them in separate wrappers (see
[Support and limitations](../guides/status.md)).

## Return filtering adapters

This generic chain keeps positive numbers from `[0, 1, 2, 3, 4, 5]`, turns even
ones into `String` labels, and expands each label into two outputs. Each helper
returns a standard lazy adapter with exact native types and origins; the
`flat_map` factory checks the inner iterator's conformance at compile time
after inference without inspecting callback metadata.

<!-- example: docs/examples/iteration_filtering_generic.mojo -->

Construction calls zero callbacks. Pulling `"2"` and `"2!"` advances the source
just through `2` (3 predicate calls, 2 label calls, 1 expansion). Pulling `"4"`
advances through `4` and leaves both `"4!"` and `5` untouched. Dropping the
adapter frees its active inner state without evaluating the rest, and the
borrowed source stays intact.

- `FilterIterator` yields each accepted element untouched.
- `FilterMapIterator` skips only `None` (a present `Result.Err` is still
  yielded).
- `FlatMapIterator` preserves the inner iterator's origins and ownership until
  it finishes or is dropped.

See [Support and limitations](../guides/status.md) and the
[Generic wrappers guide](../guides/generic-wrappers.md) for generic forwarding
patterns.

## Generic terminal calls

A generic terminal wrapper consumes an iterator, borrows the callback, names
its error parameter `E`, and forwards `[E=E]` while letting Mojo infer element
and accumulator types—keeping exact error types across precompiled imports with
no casts or callable wrappers.

<!-- example: docs/examples/terminal_generic.mojo -->

`forwarded(append, String("entries:"), range(3))` builds `"entries:012"` in 3
calls. On `[4, -7, 9]`, `append` raises `InvalidEntry(-7)` on the second item;
that exact error crosses both wrappers and `9` is never pulled (5 calls total).
`find(range(3, 8), even)` returns `4`.

Use the non-raising overload when your callback doesn't raise. The exact same
`[E=E]` forwarding pattern applies to `reduce_optional`, both `reduce` forms,
`fold_until`, `find`, `any`, and `all`.

## Reuse an independent computation

An iterator consumes its source once. When you want to run the same
position-independent transform across multiple lists—say, filtering positive
readings and adding `5` on today's data and again on tomorrow's—build a
reusable job with `indexed()` from `fp.arrays` and pass each list to `job.run`:

<!-- example: docs/examples/array_job.mojo -->

For a quick single-index read, `indexed(xs).map[transform]().at(i)` borrows the
list and returns an `Optional` using the exact same static function.

Calling `job^.count().run(xs)` returns `2` and skips adding `5` (counting still
runs earlier maps only if a later filter depends on them). See
[`fp.arrays`](../reference/arrays.md) to zip lists and inspect host execution,
or [`fp.numax`](../reference/numax.md) to run supported jobs on CPU and GPU
NuMax tensors. Stick with `iterated` whenever call order or stopping at the
first match matters.

Next, model explicit failures as values in [Results and recovery](results.md).
For every iterator and fold signature, see [fp.iteration](../reference/iteration.md)
and [`ControlFlow`](../reference/data.md#ControlFlow).
