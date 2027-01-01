# fp.iteration

Zero-allocation lazy iterator pipelines (`iterated(...)`), composable folds
(`Fold`, `&`, `group_by`), reductions, scans, branching, alignment, and
effectful traversals over native iterators and owned collections (`List`,
`Array`, `Deque`, `range`, and custom `Iterator`s). Start with [2. Folds and lazy iteration](../tutorial/iteration.md) for the
basics and [3. Advanced lazy streams and composable folds](../tutorial/streams.md)
for branching, alignment, `scan_map`, and single-pass multi-metric folds.

```text
from fp.iteration import (
    iterated, Iter, Fold, fold, accumulating, group_by, fold_left, fold_until, reduce, reduce_optional,
    sum, sum_by, find, find_map, any, all, collect_list, run_lengths,
    Unbounded, BoundedFail,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Start a fluent lazy chain over an iterator or owned collection** | [`iterated`](#iterated) (`Iter`) |
| **Name a function at compile time** | `.map[twice]()`, `.scan_left[add](0)`, `.zip_with[sub](other)` |
| **Transform or flatten lazily** | [`map`](#map), [`flat_map`](#flat_map), [`map_with_index`](#map_with_index), [`pair_with`](#pair_with) ([Transforming & mapping](#api-transforming-mapping)) |
| **Filter or slice lazily** | [`filter`](#filter), [`filter_not`](#filter_not), [`filter_map`](#filter_map), [`take_while`](#take_while), [`drop_while`](#drop_while) ([Filtering & slicing](#api-filtering-slicing)) |
| **Split, zip, or align multiple streams** | [`partition`](#partition), [`unzip`](#unzip), [`zip_with`](#zip_with), [`align`](#align), [`pad_zip`](#pad_zip) ([Splitting, zipping & aligning](#api-splitting-zipping-aligning)) |
| **Combine consumers in one pass or group by key** | [`fold`](#fold), [`Iter.fold`](#Iter.fold), [`Fold`](#Fold) with `&`, [`accumulating`](#accumulating), [`group_by`](#group_by) |
| **Fold, reduce, scan, sum, or count runs** | [`fold_left`](#fold_left), [`fold_until`](#fold_until), [`reduce`](#reduce), [`sum`](#sum), [`sum_by`](#sum_by), [`scan_map`](#scan_map), [`map_accumulate`](#map_accumulate), [`run_lengths`](#run_lengths) |
| **Search, count, or find extrema** | [`find`](#find), [`find_map`](#find_map), [`any`](#any), [`all`](#all), [`minimum`](#minimum), [`maximum`](#maximum), [`min_by`](#min_by), [`max_by`](#max_by) |
| **Traverse or query into `Optional`, `Result`, `List`, `Reader`, `State`, or `IO`** | [`traverse`](#traverse), [`sequence`](#sequence), [`fold_effect`](#fold_effect), [`find_effect`](#find_effect) ([Effectful traversals & queries](#api-effectful-traversals-queries)) |

## Essential rules

- **Passing a function.** Use `.map(twice)` for an ordinary call or
  `.map[twice]()` to keep the function in the iterator type. The bracket
  forms take non-raising functions known at compile time. Pass closures
  and callable values in parentheses. Both forms stay lazy.

- **Lazy construction does no work:** `map`, `filter`, `filter_map`, `flat_map`,
  `take_while`, `drop_while`, `scan_left`, `scan_map`, `align`, `zip_with`,
  `run_lengths`, and `partition` pull nothing until a terminal asks for items.
- **Iterators resume; collections move:** Passing an existing iterator continues
  from its current position. Move an owned collection with `values^`, or
  `.copy()` to keep the original.
- **Lazy callbacks cannot raise:** Return `Result[T, E]` elements from lazy
  stages to carry failures to a terminal. Consuming terminals propagate exact
  raised errors immediately and stop before the next pull.
- **Mojo 1.3 lambdas:** `iterated(xs^).filter(lambda x: x > 0)` infers the input
  and `-> Bool`; mappers declare their output (`lambda (x) -> String: ...`);
  non-raising `fold_left` with matching accumulator and element type omits all
  types (`lambda a, b: a + b`). See
  [choosing lambda annotations](../start/ownership.md#choosing-lambda-annotations).
- **Explicit buffering on branching:** `partition`, `partition_map`, and `unzip`
  require either `Unbounded()` or `BoundedFail(capacity)` (yielding
  `Result[Value, BufferLimitExceeded]` on overflow). Drop unused branches early
  to release their backlog.
- **Lookahead on `run_lengths`:** Emitting one `(value, count)` run reads the
  first differing element ahead and caches it for the next pull; dropping the
  iterator discards the cached element without pulling again.
- **Effect inference:** `traverse`, `sequence`, `fold_effect`, `fold_map_effect`,
  and `*_effect` queries infer `Optional`, `Result`, `List`, `Reader`, `State`,
  `Writer`, `IO`, and `Kleisli` targets automatically (see
  [family inference](algebra.md#family-inference)).

## Runnable examples

### Prefixes, indexed mapping, and consuming terminals { #prefixes-indexed-mapping-and-consuming-terminals }

<!-- example: docs/examples/iteration_expansion.mojo -->

### Count consecutive runs { #count-consecutive-runs }

<!-- example: docs/examples/iteration_run_lengths.mojo -->

<details class="api-examples" id="lazy-branches-alignment-and-separate-carryoutput" markdown="1">
<summary>More examples: branching, alignment, scans, projections, generic & non-empty folds, and effectful searches (7 programs)</summary>

<span id="reuse-projections-in-reductions" class="api-anchor"></span>**Reuse named projections across reductions and lazy mapping:**

<!-- example: docs/examples/reusable_projections.mojo -->

<span id="fold-scalars-simd-vectors-and-documents-with-one-function" class="api-anchor"></span>**Fold scalars, SIMD vectors, and move-only structs with one `fold_left`:**

<!-- example: docs/examples/generic_fold.mojo -->

<span id="use-a-non-empty-source-guarantee" class="api-anchor"></span>**Non-empty reductions without `Optional` unwrapping:**

<!-- example: docs/examples/non_empty_reductions.mojo -->

**Lazy branching (`partition` with `Unbounded` / `BoundedFail`):**

<!-- example: docs/examples/iteration_branching.mojo -->

**Aligning unequal streams (`align`, `pad_zip`):**

<!-- example: docs/examples/iteration_alignment.mojo -->

**Move-only scan carry with separate outputs (`scan_map`):**

<!-- example: docs/examples/iteration_scan_map.mojo -->

<span id="traverse-into-an-effect" class="api-anchor"></span>**Traverse and search into an effect (see also [Combinators](combinators.md#combine-and-inspect-effects) for `fluent_effects.mojo`):**

<!-- example: docs/examples/iteration_effect_search.mojo -->

</details>

<!-- api: iteration -->
