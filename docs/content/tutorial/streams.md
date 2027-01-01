# 3. Advanced lazy streams and composable folds

[Lesson 2](iteration.md) covered the everyday lazy stream operations (`map`,
`filter`, `fold_left`, `take`, `find`). Real data pipelines frequently need
more than linear one-in-one-out chains:

- Splitting one lazy stream into **two independent consumers** without
  evaluating the source twice.
- Comparing **unequal-length streams** without silently discarding trailing
  items.
- Threading a **move-only running carry** while emitting outputs of a
  completely different type.
- Compressing runs of consecutive equal items or computing **several
  independent metrics in one pass**.

`fp.iteration` builds all of these on top of zero-overhead lazy iterators and
composable `Fold` consumers.

## Split a stream lazily with explicit buffering (`partition` and `partition_map`)

When two consumers pull from the same stream at different speeds—such as
routing accepted and rejected items—one branch inevitably gets ahead of the
other. `partition` and `partition_map` force you to choose the buffering policy
explicitly (`Unbounded()` or `BoundedFail(capacity)`):

<!-- example: docs/examples/iteration_branching.mojo -->

- **Lazy classification.** `predicate` runs `0` times before you pull from
  either branch, and only `5` times total across both consumers.
- **Explicit backpressure with `BoundedFail(1)`.** When branch `0` pulls ahead
  and would force branch `1`'s unread buffer past `1`, both branches surface
  `Err(BufferLimitExceeded(branch, capacity))` rather than growing memory
  unboundedly.
- **Closing an unused sibling.** Calling `closed[1].close()` tells the splitter
  nobody will read branch `1`, so branch `0` keeps pulling every matching value
  with zero buffering.
- **Typed routing with `partition_map`.** Passing a function returning
  `Result[T, E]` splits `Ok` values onto branch `0` and `Err` values onto
  branch `1` with distinct payload types.

## Align unequal streams without truncating (`align_with` and `pad_zip`)

Ordinary `zip` stops as soon as the shorter input ends. When trailing items on
either side still matter, use `align_with` (producing `Ior` values: `Both`,
`Left`, or `Right`) or `pad_zip` (producing `(Optional[A], Optional[B])` pairs):

<!-- example: docs/examples/iteration_alignment.mojo -->

`range(2)` aligned with `range(10, 11)` emits `both=0,10` followed by `left=1`;
`range(1)` aligned with `range(10, 13)` emits `both=0,10`, `right=11`, and
`right=12`. Neither side is ever silently dropped.

## Thread a move-only carry with `scan_map` and `map_accumulate`

`scan_left` emits the running carry itself (which requires copying the carry at
every step). When your carry is **move-only**—or when you want each step to
emit a different output type—use lazy `scan_map` (or eager `map_accumulate` to
also get the final carry back):

<!-- example: docs/examples/iteration_scan_map.mojo -->

- `RunningTotal` is `Movable` only (not `Copyable`). Each call to `step` moves
  `carry` in, updates `carry.value`, and returns `(carry^, text^)`.
- Because `scan_map` is lazy, `.take(3).to_list()` runs `step` only `3` times
  on a 4-element range, and an empty input runs `step` `0` times.
- `map_accumulate(range(1, 4), 0, price)` consumes the whole input eagerly and
  returns `(final_total, collected_outputs)` in one tuple.

## Put them together in a telemetry stream

Now combine `align_with`, move-only `scan_map`, `partition_map`, `run_lengths`,
the single-pass multi-metric `&` and `group_by` folds introduced in
[Lesson 2](iteration.md#get-several-answers-from-one-stream), and a total
`reduce_non_empty` over `NonEmptyList` (which returns a value directly instead
of `Optional`) in one telemetry pipeline:

<!-- example: docs/examples/stream_telemetry.mojo -->

- `align_with` diffs `actual` (`[12, 10, 15, 8, 20]`) against a shorter
  `baseline` (`[10, 12, 15]`) to get `[2, -2, 0, 8, 20]`.
- `scan_map` threads a move-only `WindowState` to format running averages
  without copying state (`"n=5 avg=5"`).
- `partition_map` routes non-negative gains (`[2, 0, 8, 20]`) and drops
  (`[-2]`) into separate streams; `run_lengths` collapses `[200, 200, 200, 503,
  503, 200]` into `3` `(value, count)` runs starting with `(200, 3)`.
- One `.fold(...)` pass computes `total = 28`, `n = 5`, `min = -2`, `max = 20`,
  while `group_by(bucket_of, sample_totals)` aggregates per-bucket sums in a
  single pass, and `reduce_non_empty` returns `25` directly with no
  `Optional` unwrap.

For every stream combinator and fold builder, see the
[`fp.iteration` reference](../reference/iteration.md). Next, express
carry-threading loops and ordered scans as pure expressions in
[4. Functional loops and scans](control-flow.md).
