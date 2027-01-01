# 17. Independent array jobs

`pipeline` transforms whole containers eagerly; `iterated` pulls items one at a
time when order or early exit matters. When every position in a list or span can
be computed independently—with no shared mutable state and no raised errors—use
`indexed` from `fp.arrays` (or the root `fp` prelude).

Because stages are pure and position-independent, `fp.arrays` can skip unused
work (like projections during `.count()`), vectorize contiguous maps and zips
with SIMD automatically, reuse preallocated output storage, and run the exact
same jobs on CPU or GPU tensors once you add [`fp.numax`](numax.md).

## Views vs. reusable plans

Call `indexed` in one of two ways depending on whether you already have your
data:

| Form | When to use it | Example |
|---|---|---|
| **`indexed(xs)`** (borrowed view) | Your list or span is ready now and you want lazy random access (`.at(i)`) or a one-off query | `indexed(xs).slice(1, 6).map[widen]()` |
| **`indexed()`** (reusable `Plan`) | You want to build the job once and run it across many inputs—or inspect it with `Executor` | `var job = indexed().filter(Above(Int32(0))).map(add(Int32(5)))` |

Both forms stay lazy until you read or run them.

### Build once, run on any list or span

<!-- example: docs/examples/array_job.mojo -->

`job` describes filtering positive `Int32` values and adding `5`, without
holding any input data. Calling `job.run(xs)` borrows `xs`, filters `[-1, 3, 0,
7]` down to `[3, 7]`, and produces `[8, 12]` while leaving `xs` intact.

To combine two inputs in one plan, name the second input slot with
`indexed[1]()`:

<!-- example: docs/examples/array_compare.mojo -->

- `deltas` subtracts input `1` from input `0` up to the shorter length (`3`
  elements: `2`, `-1`, `0`).
- Moving `deltas^` into `.filter(Above(Int32(0)))` builds `over`, which keeps
  only positive differences.
- Passing `Count()` to `ex.run(over, Count(), actual, expected)` counts the
  `1` over-budget item while keeping `over` alive so you can immediately swap
  the arguments (`over.run(expected, actual)`) to find the `1` item under
  budget (`6 - 5 = 1`).

### Borrow spans and guard partial projections

Pass existing lists directly to `indexed(values)` when you want to slice, zip,
filter, and compact into an output buffer without building a standalone plan:

<!-- example: docs/examples/indexed_arrays.mojo -->

- `slice(1, 6)` borrows elements `1..5` without copying (`[6, 0, 4, 3, 7]`),
  widens them to `Int32`, and subtracts `offsets` (`[1, 0, 2, 4]`) to get
  `[5, 0, 2, -1]`.
- `.filter[positive]()` rejects `0` and `-1` *before* `quotient` (`60 // x`)
  runs, so integer division never sees zero.
- `query.count()` counts the `2` matches without running `quotient`; then
  `query.compact(output)` writes `12` (`60 // 5`) and `30` (`60 // 2`) into
  `output` and returns `2`.

### Pass static functions and copied scalar parameters

Because `fp.arrays` plans can vectorize or run on accelerators, stages take
compile-time pure functions—never dynamic closures over host memory:

- Pass a unary or binary function in brackets: `.map[square]()`,
  `.filter[positive]()`, `.zip_with[difference](indexed[1]())`.
- Capture a plain scalar argument by value alongside the function:
  `.filter[above](limit)` copies `limit` into the plan so later mutations to
  your local variable never affect the plan.
- Use built-in threshold and arithmetic stages (`Above`, `AtLeast`, `add`,
  `multiply`, `square`, `convert`, …) when you want a compact plan without
  writing helper functions.

<!-- example: docs/examples/array_counts.mojo -->

Here `drop(1)` skips the `99` header before testing `above(x, 3)`. Only `4` and
`7` pass, so `.count().run(xs)` returns `2`.

## Inspect execution, reuse storage, and force CPU backends

Wrap execution in an `Executor` when you want to inspect how a job will run,
pass different terminal requests to the same reusable plan, or test scalar vs.
SIMD parity:

<!-- example: docs/examples/array_executor_explain.mojo -->

- **Composing stages with `stage` and `flow`.** `stage[scale_add](Int32(1))`
  packages a static function and its copied scalar into a stage value that
  composes with `flow(...)` into a single fused map stage.
- **Inspecting with `explain`.** `ex.explain(dense, xs)` validates lengths and
  returns a `Report` without running any stages: `length` is `16`, `simd` is
  `Exclusion.eligible`, and `ex.explain(dense, Count(), xs).known_count` proves
  the count is `16` at zero runtime cost.
- **Forcing scalar vs. SIMD.** Setting `ex.force = Backend.scalar` or
  `Backend.simd` overrides automatic backend choice so you can verify exact
  parity (reset `ex.force = None` to restore automatic selection). Forcing
  `Backend.simd` on an ineligible layout raises instead of falling back
  silently.
- **Reusing one plan and one output buffer.** `ex.run(dense, Reduction[Sum](), xs)`
  reduces the already-built `dense` plan to `2384`. For guarded plans,
  `positive.run_into(buffer, xs)` writes the `11` matching outputs into
  `buffer[0..10]` and leaves `buffer[11]` (`-1`) untouched. Remember that a
  guarded `run_into` destination must have capacity for every pre-filter
  candidate (here `len(xs)`).

## Ordered reductions, per-row prefixes, and seeded scans

When you want to collapse values with an associative combiner—or compute
running totals across equal-length rows—use `ParallelMonoid`, `.reduce`,
`.combine_all`, `.prefix`, and `.scan`:

<!-- example: docs/examples/array_rows.mojo -->

- **Associative `ParallelMonoid`.** Wrapping a `Monoid` (such as
  `SIMDSumMonoid[.int32, 1]`) in `ParallelMonoid` certifies that `combine` is
  pure, non-raising, and associative: regrouping adjacent elements produces the
  same answer even if `combine` is not commutative. `.reduce[Sum]()` requires a
  nonempty input (`1 + 2 + 3 + 4 = 10`); `.combine_all[Sum]()` returns the
  monoid's `empty()` identity on empty inputs.
- **Per-row prefixes and suffixes.** `prefix[Sum, reverse=True, exclusive=True](rows=2)`
  splits `[1, 2, 3, 4]` into two equal rows `[1, 2]` and `[3, 4]` and computes
  right-to-left exclusive sums: row 0 has total `3` and exclusive suffixes
  `[2, 0]` (printed as `totals[0] = 3`, `remaining[0] = 2`, `remaining[1] = 0`).
- **Per-row seeded scans.** `scan[advance](rows=2)` infers the carry (`Int32`),
  input (`Int32`), and emitted (`Int16`) types directly from `advance`, borrows
  one seed per row (`[10, 20]`), and returns `(finals, before)`: row 1 starts
  at `20`, emits `20` and `23`, and finishes with `27`.

For the full list of built-in math stages, `prepare` caching, and `Report`
fields, see the [`fp.arrays` reference](../reference/arrays.md). Next, run
these same jobs on CPU and GPU tensors in
[18. Numerical tensor jobs with NuMax](numax.md).
