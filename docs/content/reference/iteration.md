# fp.iteration

`fp.iteration` provides zero-allocation lazy iterator pipelines (`iterated(...)`)
alongside eager consuming folds, reductions, scans, and searches over native
iterators and owned collections (`List`, `Array`, `Deque`, `range`, and custom
`Iterator`s).

```text
from fp.iteration import (
    iterated, Iter, Fold, fold, accumulating, group_by, fold_left, fold_until, reduce, reduce_optional,
    sum, sum_by, find, find_map, any, all, collect_list, run_lengths,
    Unbounded, BoundedFail,
)
```

Start with the [Folds and lazy iteration tutorial](../tutorial/iteration.md) for
a guided walkthrough, and see [Reuse callbacks by name](../start/ownership.md#reuse-callbacks-by-name)
for borrowing vs. moving callbacks.

## Quick lookup

| What you want to do | Use |
|---|---|
| Start a fluent lazy chain over an iterator or owned collection | [`iterated`](#iterated) (`Iter`) |
| Transform or flatten lazily (`map`, `flat_map`, `map_with_index`, `pair_with`) | [Transforming & mapping](#api-transforming-mapping) |
| Filter or slice lazily (`filter`, `filter_map`, `take_while`, `drop_while`) | [Filtering & slicing](#api-filtering-slicing) |
| Split, zip, or align multiple streams (`partition`, `unzip`, `zip_with`, `align`, `pad_zip`) | [Splitting, zipping & aligning](#api-splitting-zipping-aligning) |
| Summarize all inputs with the same key | [`group_by`](#group_by) with a [consumer factory](../tutorial/iteration.md#compute-a-result-per-key) |
| Count consecutive equal values | [Count consecutive runs](#count-consecutive-runs) with [`run_lengths`](#run_lengths) |
| Combine consumers in one pass, each with its own stopping condition | [`fold`](#fold), [`Iter.fold`](#Iter.fold) and [`Fold`](#Fold) with [`&`](../tutorial/iteration.md#get-several-answers-from-one-stream) |
| Fold, reduce, scan, or sum (`fold_left`, `fold_until`, `reduce`, `scan_map`, `map_accumulate`, `sum_by`) | [Folding, scanning & reducing](#api-folding-scanning-reducing) |
| Search, count, or find extrema (`find`, `find_map`, `any`, `all`, `min_by`, `max_by`, `first`, `last`) | [Searching & querying](#api-searching-querying) |
| Traverse or query into `Optional`, `Result`, `List`, `Reader`, `State`, or `IO` | [Effectful traversals & queries](#api-effectful-traversals-queries) |
| Guarantee non-empty reductions without `Optional` unwrapping | [Non-empty reductions](#use-a-non-empty-source-guarantee) |

## Essential rules

- **Lazy construction does no work:** `map`, `filter`, `filter_map`, `flat_map`,
  `take_while`, `drop_while`, `scan_left`, `scan_map`, `align`, `zip_with`, and
  `partition` pull nothing until a terminal (`collect_list`, `fold_left`, `find`,
  `for` loop) asks for elements.
- **Iterators resume; collections move:** Passing an existing iterator continues
  from its current position without restarting. Move an owned collection with
  `values^`, or `.copy()` if you still need the original.
- **Lazy callbacks cannot raise:** Return `Result[T, E]` elements from lazy
  stages to carry failures to a terminal. Consuming terminals (`fold_left`,
  `find`, `for_each`, `map_accumulate`, `traverse`) propagate exact raised errors
  immediately and stop before the next pull.
- **Stateful callbacks work directly:** Pass a `MutableUnary`, `MutableBinary`,
  or `BorrowMutableCallable` struct directly (`step^` to transfer ownership, or
  `mut_ref(step)` to keep and inspect its state afterward).

## Lambdas in an iterator chain

On Mojo 1.3, `iterated(xs^).filter(lambda x: x > 0)` infers the element
type from `xs`. A mapper can change that type, so write its result, as in
`.map(lambda (x) -> String: String(x))`. For a non-raising fold whose
accumulator has the element type, `.fold_left(lambda a, b: a + b, 0)`
works on integers and returns `0` for an empty iterator.

See the [sum of squares example](../architecture/mojo-13.md#how-to-choose-the-annotations)
for all three methods in one chain.

## Prefixes, indexed mapping, and consuming terminals { #prefixes-indexed-mapping-and-consuming-terminals }

Use `take_while`, `drop_while`, `take`, `drop`, `enumerate`, `map_with_index`,
`zip`, `zip_with`, and `chain` to slice and combine streams lazily, then finish
with `first`, `last`, `is_empty`, `count`, `count_where`, `contains`, `for_each`,
`to_non_empty_list`, `combine_all_optional`, or `collect_fold`:

<!-- example: docs/examples/iteration_expansion.mojo -->

## Count consecutive runs

Use `run_lengths(source)` or `iterated(source).run_lengths()` to get
one pair per run. For `[2, 2, 1, 2]`, the final `2` starts a new run.
Each pair owns the first value in its run and an `Int` count. The
values can be move-only. Equality must be an equivalence relation.

<!-- example: docs/examples/iteration_run_lengths.mojo -->

**Lookahead matters for streams.** The first `next` reads both 2s
and the following 1. The iterator saves that 1 for the next run.
Stopping after one pair can therefore trigger an extra read. A filter
upstream may examine several candidates to supply that item. Dropping
the iterator releases the saved value without pulling again.

An empty input yields no pairs. A run finishes only when a different
value arrives or the source ends. A live stream of identical readings
can therefore block the first pull indefinitely. Every completed count
must fit in `Int`.

## Reuse projections in reductions { #reuse-projections-in-reductions }

Named `partial`, `as_unary`, and shared `flow`/`compose` callables work directly
in `sum_by`, `fold_map`, `find_map`, `filter_map`, `min_by`, and `max_by` across
free functions, `Iter`, and `Pipeline`—without copying captures or building
intermediate lists:

<!-- example: docs/examples/reusable_projections.mojo -->

## Fold scalars, SIMD vectors, and documents with one function { #fold-scalars-simd-vectors-and-documents-with-one-function }

`fold_left` preserves whatever accumulator type your step returns—scalars,
lane-wise SIMD vectors, or move-only structs—with zero intermediate allocations:

<!-- example: docs/examples/generic_fold.mojo -->

## Use a non-empty source guarantee { #use-a-non-empty-source-guarantee }

When you have a `NonEmptyList`, `reduce_non_empty`, `reduce_map`,
`combine_non_empty`, `minimum_by_non_empty`, and `maximum_by_non_empty` return
the result directly without wrapping it in `Optional` or requiring a monoid
identity:

<!-- example: docs/examples/non_empty_reductions.mojo -->

## Lazy branches, alignment, and separate carry/output

- **Branching (`partition`, `partition_map`, `unzip`):** Splits one source into
  two independent lazy iterators. You always choose an explicit buffering policy:
  `Unbounded()` buffers arbitrarily, while `BoundedFail(capacity)` yields
  `Result[Value, BufferLimitExceeded]` on overflow. Close or drop an unused
  branch to release its backlog early. See [lazy branching](../architecture/iteration.md#lazy-branching-with-explicit-buffering).

<!-- example: docs/examples/iteration_branching.mojo -->

- **Alignment (`align`, `align_with`, `pad_zip`):** Walks two streams to the
  longer length (`align` yields `Ior[A, B]` where `Left`/`Right` mean stream
  sides; `pad_zip` yields `(Optional[A], Optional[B])` with at least one value
  present).

<!-- example: docs/examples/iteration_alignment.mojo -->

- **Scans (`scan_left`, `scan_map`, `map_accumulate`):** Use `scan_left` for
  running accumulator snapshots (requires `Copyable`), `scan_map` when carry and
  output types differ or carry is move-only, and `map_accumulate` when you need
  both `(final_carry, List[output])`.

<!-- example: docs/examples/iteration_scan_map.mojo -->

## Traverse and search into an effect { #traverse-into-an-effect }

`traverse`, `sequence`, `traverse_void`, `traverse_tap`, `traverse_filter`,
`flat_traverse`, `filter_effect`, `fold_effect`, `fold_map_effect`,
`any_effect`, `all_effect`, `find_effect`, and `find_map_effect` infer their
target family automatically from `Optional`, `Result`, `List`, `Reader`, `State`,
`Writer`, `IO`, or a `Kleisli` chain. Pass `[Accumulate]` or
`[ValidationFamily[S]]` to accumulate errors instead of stopping at the first:

<!-- example: docs/examples/fluent_effects.mojo -->

<!-- example: docs/examples/iteration_effect_search.mojo -->

For `fold_map_effect`, the monoid also defaults automatically for `String` and
`List` (see [family inference](algebra.md#family-inference)).

<!-- api: iteration -->
