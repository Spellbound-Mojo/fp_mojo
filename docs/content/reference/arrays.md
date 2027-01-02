# fp.arrays

Reusable jobs and borrowed views over independent positions in lists and spans.
Pass your input now with `indexed(xs)` to read selected positions lazily, or
leave it out with `indexed()` to build a reusable `Plan` you can run across
different inputs—on host CPU (scalar or SIMD) with `fp.arrays`, or on CPU/GPU
NuMax tensors with [`fp.numax`](numax.md). Start with
[17. Independent array jobs](../tutorial/arrays.md).

```text
from fp.arrays import (
    indexed, stage, run, prepare, scan,
    Executor, Backend, Count, Compact, Dense, Reduction, Prefix, Scan,
    Above, AtLeast, ParallelMonoid,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Borrow a list or span for lazy positional reads** | [`indexed`](#indexed)`(xs)` (`Indexed`, `Selection`) |
| **Build a reusable job over independent positions** | [`indexed`](#indexed)`()` (`Plan`) |
| **Wrap a static function (with an optional bound argument) as a stage value** | [`stage`](#stage) |
| **Filter with typed scalar thresholds (`>` / `>=`)** | [`Above`](#Above), [`AtLeast`](#AtLeast) |
| **Run a job, inspect placement, or force scalar/SIMD on CPU** | [`Executor`](#Executor), [`Report`](#Report), [`Backend`](#Backend) |
| **Request an explicit terminal (`Count`, `Compact`, `Dense`, `Reduction`, `Prefix`, `Scan`)** | [Terminal requests](#api-terminal-requests) |
| **Apply built-in arithmetic & math stages (`add`, `multiply`, `square`, `convert`, …)** | [Built-in elementwise operations](#api-built-in-elementwise-operations) |
| **Run the same jobs on CPU or GPU NuMax tensors** | [`fp.numax`](numax.md) (`from fp.numax import indexed`) |

| When your input is ready | Example | Result |
|---|---|---|
| **Now** | `indexed(xs).map[transform]().at(i)` | Optional value at position `i` (borrows `xs`) |
| **Later** | `var job = indexed().map[transform]()` | Reusable job you run across inputs with `job.run(xs)` |

## Essential rules

- **Views vs. reusable plans:** Both stay lazy until read or run. Pass a list
  or span to `indexed(values)` (or a slice `indexed(Span(values)[1:5])`), move
  named expressions with `^`, and keep the owner alive and unchanged through the
  last read. Reusable plans use zero-based input slots (`indexed()` /
  `indexed[0]()`, `indexed[1]()`) and bind to lists or spans with
  `job.bind(indexed(xs), indexed(ys))` while leaving `job` reusable. If stages
  depend on evaluation order or early exit, use [`iterated`](iteration.md)
  instead.
- **Slicing, drops, and takes:** Use `drop(n)` and `take(n)` before a filter to limit the input
  (measured at that point in the plan; nonpositive `take` keeps nothing,
  nonpositive `drop` skips nothing). Strict `slice` still validates bounds even
  if a later `take` discards everything. Ordinary zips stop at the shorter input.
- **One right value.** For `indexed().zip_with[shift](indexed[1]().broadcast())`,
  the second input must supply exactly one value. The result has the
  first input's length. This also works with [an existing tensor result](numax.md#reuse-a-one-element-result).
- **Boolean queries.** Use `indexed().any[above_zero]().run(xs)` to check
  whether any item is positive. Use `.all[above_zero]()` for every item.
  A reusable predicate works too, as in `indexed().any(Above(Int32(0)))`.
  On empty inputs these return `False` and `True`, respectively. A pure,
  total predicate may run at every position. Use [iteration](iteration.md)
  when later reads must stop after the answer is known.
- **Optional results.** Use `indexed().filter_map[positive]()` if `positive`
  returns an `Optional` scalar. It keeps present values in order. A
  matching position can be evaluated again. When a predicate alone
  determines membership, `.filter(...).map(...)` lets a count skip the map.
- **Static functions & `stage`:** Pass pure, non-raising functions as
  compile-time parameters: `.map[transform]()`, `.filter[positive]()`,
  `.zip_with[difference](other)`, or `.map[offset_by](Int32(2))` to copy and
  bind a second argument. That argument can be any copyable value. For
  example, if `adjust` takes an item and a settings record, use
  `.map[adjust](settings)`. Use `.filter[accept](settings)` for a predicate
  or `stage[adjust](settings)` for a reusable stage. The stage stores a
  copy and passes a copy to each call. A GPU argument also needs a
  [device-compatible representation](numax.md#typed-maps-and-zips).
- **Logical positions.** `.map_with_index[f]()` and
  `.map_with_index(stage[f]())` pass a zero-based `Int` and the item to
  `f`. On `[6, 7, 8]`, dropping the first value before numbering gives
  `(0, 7)` and `(1, 8)`. Dropping it afterwards gives `(1, 7)` and
  `(2, 8)`. The operation needs no index array.
- **First matches and prefix cuts.** Use `.find[p]()` for the first
  accepted item or `.find_map[f]()` for the first present projection.
  Use `.take_while[p]()` for the leading run of matches and
  `.drop_while[p]()` for everything from the first miss. All four accept
  a stage object, for example `.find(Above(Int32(0)))`. These jobs may
  test every item and revisit the winner. Use a pure, repeatable, total
  function. Choose the iterator operations when demand must stop early.
- **Inspecting & reusing plans (`Executor`):** `job.run(xs)` and
  `ex.run(job, xs)` bind inputs the same way (use `ex.run` in generic code
  taking `J: ArrayJob`). Call `ex.explain(job, xs)` to get a `Report` (`length`,
  `scratch_bytes`, `decision.backend`, `simd`, `known_count`, `proven_count()`)
  without running stages, or pass an explicit request (`Count()`,
  `Reduction[P]()`, `Prefix[P](rows)`, `scan[step](rows)`) to reuse one plan for
  multiple results. Force a CPU path with `Executor(force=Backend.scalar)` or
  `Executor(force=Backend.simd)` (forcing SIMD raises if layout/length rules it
  out; clearing `ex.force` restores automatic selection).
- **Ordered sums, monoids & scans:** `.sum()` uses native integer arithmetic
  without widening or overflow checks—every partial and total subset sum must
  fit the projected integer type (use `iterated(xs^).sum()` for ordered
  floating-point sums). `.reduce[P]()`, `.combine_all[P]()`, and
  `.prefix[P, reverse, exclusive](rows)` require an associative
  `ParallelMonoid` (`reduce` requires nonempty input; `combine_all` and empty
  prefix rows return identity). `scan[step, reverse](rows)` infers carry/input/
  emission types from `def step(var carry: C, var item: X) -> Tuple[C, Y]` and
  borrows `seeds` via `job.run(seeds, xs)`. Rejected positions in guarded plans
  never call later maps or projections, and `.count()` skips unused final
  projections. A guarded scan passes an `Optional` to the step at
  every position. The step decides how a miss affects both outputs.
- **One ordered result.** Use `indexed().fold[make]().run(xs)` for a
  single consumer over a vector. A list, span or tensor returns the
  native result. For example, `indexed().fold[minimum[Int32]]().run(xs)`
  returns `None` for an empty vector. A filtered job feeds only its
  matches to the same consumer. For a paired consumer, both branches
  borrow each item and can finish at different points.
- **Folding rows.** `.fold_rows[make](rows)` calls a zero-argument factory
  once for each equal-length row. After a filter or `filter_map`, a fold
  visits only matches within the original row. A prefix keeps every
  position, using the monoid identity on misses. Pair consumers with
  `&` to return a native tuple per row. A leaf can be a scalar, an
  optional scalar or a Result with two scalar alternatives. Each branch can stop
  early. Use a pure, non-raising factory and consumer. A matching
  [parallel witness](numax.md#parallel-row-folds) can allow tensor
  execution to regroup adjacent inputs. Host folds stay ordered. See the
  [row fold example](numax.md#ordered-reductions-prefixes-and-scans)
  for the same job on a tensor.
- **Reusing storage & host SIMD:** `job.run_into(output, xs)` writes into a
  disjoint initialized `List` or `Span` and leaves any extra suffix untouched
  (guarded `run_into` needs capacity for every pre-filter candidate and returns
  the count written). Use `run(expr, Request, ...)` for bound host expressions
  and `prepare[2, True](job^, Span(scratch))` to materialize an expensive host
  job read twice. Read dense lengths cheaply with `len(job)` or
  `run(job, Count())`; after guarded compaction, keep the returned count instead
  of re-evaluating. Contiguous scalar maps and zips automatically read full SIMD
  packs and fall back to scalar for strided views, structs, or trailing tails.
- **CPU & GPU NuMax tensors:** For generic floating numerical maps/zips,
  ordered tensor reductions/prefixes/scans, guarded vector selection, and Metal
  optimization rules, see [`fp.numax`](numax.md).

A plain `fork(left, right)` evaluates the producer once per position
and gives both branches the same input. On the host a SIMD pack can
serve both branches. The two output lists have separate storage.
Use `fork[True](left, right)` to store the entire producer before either
branch starts. The plain form needs no intermediate list.

| Job | Natural host result | Explicit `Executor` / `run` request |
|---|---|---|
| Input, slice, map, zip, or filter/selection | `List` of results or matches in order | `Dense()` / `Compact()` (into output list) |
| Fork | Two independent `List`s | — |
| `.count()` on dense or guarded plan | Length or match count (`Int`) | `Count()` |
| `.sum()` / `.combine_all[P]()` | Scalar (`0` or identity when empty) | — |
| `.find[p]()` / `.find_map[f]()` | First result or `None` | — |
| `.take_while[p]()` / `.drop_while[p]()` | Retained values in order | — |
| `.reduce_optional[P]()` | Ordered result or `None` for empty input | — |
| `.reduce[P]()` | One combined value (nonempty) | `Reduction[P]()` |
| `.fold[make]()` | Native result of a fresh consumer | — |
| `.fold_rows[make](rows)` | List of results in row order | — |
| `.prefix[P, reverse, exclusive](rows)` | `(totals, prefixes)` | `Prefix[P](rows)` |
| `.scan[step, reverse](rows)` | `(final_carries, emissions)` | `scan[step](rows)` |

## Work with the sequence of matches

Choose what an index counts. A `take` before a filter limits the source.
A `take` inside `then` limits the matches. For example,
`indexed().filter(Above(Int32(0))).then(indexed().drop(1).take(2))`
keeps the second and third positive values. For `[0, 4, -2, 5, 8]`,
the result is `[5, 8]`.

Inside `then`, `indexed()` reads the projected matches. Other slots keep
their original numbers. The same continuation can take a strict slice,
number items with `map_with_index`, zip, fork or reduce them. For instance,
`then(indexed().zip_with[combine](indexed[1]()))` pairs successive matches
with the second input. Numbering after `drop` starts at zero. To preserve
source positions, number the values before the filter.

A continuation can itself contain a selection. For example,
`indexed().filter(p).then(indexed().drop(1).filter(q).then(indexed().last()))`
skips the first match of `p` and returns the last remaining match of `q`.
If no value remains, the result is `None`. A seed argument precedes the
ordinary inputs, so `query.then(indexed().scan[step](1)).run(seeds, xs)`
scans the matches as one sequence.

On lists and spans the continuation uses a temporary list. On tensors
it can read through a vector of positions. Use `filter(p).find(q)` to
search the projected values without collecting them. When you need each
original row to keep its own boundaries, call `fold_rows`, `prefix` or
`scan` directly on the filtered job.

## Choose a vector operation

| Job | Meaning |
|---|---|
| `indexed().chain(indexed[1]())` | Read both vectors in order. Their element types must match. |
| `indexed().align_with[f](indexed[1]())` | Keep the longer length. Pass two optional values to `f`, with `None` on the missing side. |
| `indexed().first()` or `indexed().last()` | Return an optional host scalar. Empty input gives `None`. |
| `indexed().is_empty()` | Check the bound length, including all slice validations. |
| `indexed().contains(value)` | Test native equality with `any`. |
| `indexed().count_where[p]()` | Use `filter[p]().count()`. |
| `indexed().sum_by[f]()` | Use `map[f]().sum()`. Every subset sum must fit the integral result type. |
| `indexed().fold_map[M, f]()` | Use `map[f]().combine_all[M]()`. Provide a lawful `ParallelMonoid`. |
| `indexed().min_by[key]()` or `indexed().max_by[key]()` | Return the first original item with the winning key, or `None` on empty input. Keys must be totally ordered. Use finite floating keys. |
| `indexed().partition[p]()` | Return matches first and misses second. Both keep input order. |
| `indexed().partition_map[route]()` | Classify with a `Result`. Return the `Ok` values and the `Err` values in two separate sequences. |

Pass a stage directly when it holds a parameter. For example,
`indexed().count_where(Above(Int32(0)))` counts positive values.
`partition` and `partition_map` use two stable selections. The classifier
can run more than once. Use [iterator branching](iteration.md) for
single-pass effects or move-only items.

## Runnable examples

### Build and run a reusable plan

`job.run(xs)` returns `[8, 12]`. Call `job^.count().run(xs)` to count matches
without adding `5`, or pass `Count()` to an `Executor` to keep `job` reusable:

<!-- example: docs/examples/array_job.mojo -->

### Zip lists and count matches

Host zips stop at the shorter input; swapping the lists gives amounts under
budget:

<!-- example: docs/examples/array_compare.mojo -->

<details class="api-examples" id="work-with-bound-inputs" markdown="1">
<summary>More examples: borrowed spans, threshold counts, and per-row prefixes & scans (3 programs)</summary>

**Borrow spans and write matching projections into a list:**

<!-- example: docs/examples/indexed_arrays.mojo -->

<span id="supply-static-functions" class="api-anchor"></span>**Skip a header and count readings above a scalar threshold:**

<!-- example: docs/examples/array_counts.mojo -->

<span id="multiple-inputs-and-terminal-results" class="api-anchor"></span>**Per-row reverse exclusive prefix and seeded scan:**

<!-- example: docs/examples/array_rows.mojo -->

</details>

<!-- api: arrays -->
