# 4. Functional loops and scans

Sometimes you want a loop that threads an evolving value—a carry—from step to
step without mutating local variables outside the loop or scattering loop state
across a function. `fp.control` provides three expression-oriented primitives
for that job:

- **`while_loop`** (and **`while_loop_mut`**): repeat a step while a predicate
  on the carry holds, then return the final carry.
- **`fori_loop`** (and **`fori_loop_mut`**): step across an integer range
  `[lower, upper)` passing `(index, carry)`, returning the final carry.
- **`scan`**: thread a carry across any sequence, returning both the final
  carry and a `List` of per-step outputs.

All three keep the carry's type fixed, move the carry through each iteration
without copying it (so move-only owners work cleanly), preserve exact typed
errors, and work inside pure GPU kernels when callbacks do not allocate or
raise.

## Choose the right loop or scan

| Need | Use | Why |
|---|---|---|
| Thread a carry until a condition stops holding | `while_loop` / `while_loop_mut` (`fp.control`) | No range needed; predicate borrows the carry without copying it |
| Thread a carry over `[lower, upper)` (optionally unrolled) | `fori_loop` / `fori_loop_mut` (`fp.control`) | Clean integer loop expression; supports `unroll=k` and static `unroll=0` |
| Thread a carry over a sequence and collect `(final_carry, outputs)` | `scan` (`fp.control`) | Supports `reverse=True`, `length` validation (`ScanError`), move-only carries, and unrolling |
| Stream running states lazily without allocating a `List` | `iterated(xs).scan_left(...)` / `.scan_map(...)` (`fp.iteration`) | Zero-allocation lazy pull stream; stops early on `.take` / `.find` |
| Run parallel row-wise scans on SIMD or GPU tensors | `indexed().scan[step](rows)` (`fp.arrays` / `fp.numax`) | Independent equal-length rows with static pure numeric steps |

## `while_loop`, `fori_loop`, and stateful callbacks

Start with plain functions, closures, or reusable library callables. When you
want to inspect a stateful callable's counters or accumulated data *after* the
loop finishes, pass it by mutable borrow (`fori_loop_mut`, `while_loop_mut`, or
`mut_ref(...)`):

<!-- example: docs/examples/control_flow.mojo -->

Walk through the patterns in this program:

- **Plain functions and lambdas.** `while_loop(below_ten, lambda x: 2 * x, 1)`
  doubles `1 -> 2 -> 4 -> 8 -> 16`, stops when `below_ten(16)` returns `False`,
  and returns `16`. `fori_loop(0, 5, add_index, 0)` adds `0 + 1 + 2 + 3 + 4`
  to produce `10`. Empty or reversed bounds (`lower >= upper`) return the
  initial carry untouched without running the body.
- **Reverse `scan`.** `scan(running_total, 0, xs^, reverse=True)` processes
  `[1, 2, 3]` from right to left (`3`, then `2`, then `1`), producing final
  carry `6` and outputs `[6, 5, 3]` aligned back to the original positions.
- **Retaining updated callable state (`_mut` and `mut_ref`).**
  - `fori_loop_mut[unroll=2](0, 4, body, 0)` borrows `body` mutably across all
    four iterations, leaving `body.calls == 4` readable afterward.
  - `while_loop_mut(predicate, advance, 0)` borrows `advance` mutably (`calls == 4`)
    and accepts a captured borrowing predicate via
    `BorrowSignature[Int, Bool].capture(before_limit)`.
  - Passing `mut_ref(stop)` lets a stateful `BorrowMutableCallable` predicate
    keep its updated state too (`stop.checks == 4`, `measured.calls == 3`—the
    fourth check returns `False` and stops before running the body).
- **Transferring ownership when you don't need the state afterward.** Moving a
  temporary or `body^` into `fori_loop`, `while_loop`, or `scan` still invokes
  `MutableUnary` / `MutableBinary` / `BorrowMutableCallable` cleanly and drops
  the callable when the loop ends. Consuming-only (`UnaryOnce`) callables are
  rejected at compile time because a loop body must be repeatable.

## Move-only carries, typed errors, and compile-time unrolling

Because every iteration moves the carry into the step and moves the returned
carry out, carries never need `Copyable`. You can also propagate exact domain
errors and unroll hot loops at compile time:

<!-- example: docs/examples/control_flow_advanced.mojo -->

- **Zero-copy move-only carries.** `Ledger` implements `Movable` and
  `Deinitable`, not `Copyable`. It flows through `fori_loop` (`balance = 100`,
  `entries = 4`), moves (`funded^`) into `while_loop` (`balance = 10`,
  `entries = 10`), and moves (`remaining^`) into `scan` (`balance = 20`,
  `entries = 14`, `history = [15, 12, 24, 20]`) with zero copies.
- **Compile-time unrolling (`unroll`).**
  - `unroll=1` (the default) emits a standard rolled loop.
  - `unroll=k` (`k > 1`, as in `fori_loop[unroll=2](0, 5, ...)`) expands `k`
    steps per iteration with exact bounds checks for the trailing partial chunk.
  - `unroll=0` fully unrolls a statically bounded loop: pass compile-time
    bounds (`fori_loop[0, 4, unroll=0](...)`) or a compile-time sequence length
    (`scan[static_length=4, unroll=0](...)`). Requesting `unroll=0` without
    static bounds, or passing a negative unroll factor, is a compile-time error.
  - `while_loop` has no `unroll` parameter because its trip count is dynamic.
- **Exact typed error propagation.** In `fori_loop[unroll=2](0, 5, checked_debit, 25)`,
  index `0` spends `10` (leaving `15`), and index `1` needs `20` and raises
  `Overdraft(1, 5)`. Execution stops immediately without running indices `2..4`
  and delivers `Overdraft` intact to `except err`. In `while_loop`, the
  predicate and body must either share one error type or have one side raise
  `Never`.
- **Safe mutable captures on Mojo 1.3.** When a loop closure mutates an outer
  local variable (like `observed_sum`), borrow it explicitly with
  `{mut observed_sum}` (or use a `MutableBinary` / `MutableUnary` struct). For
  raising closures that mutate an owned capture, prefer `{mut ...}` or a
  mutable library callable so updates are never lost at `-O3` (see
  [Troubleshooting](../guides/troubleshooting.md#symptoms)).

## Validate `scan` lengths and handle step failures

When a caller expects a specific sequence length—or when a scan step can raise
a typed error—pass `length=...` to `scan`. Length checking runs *before* any
step callback executes, and both failure modes arrive in one typed
`ScanError[E]` variant:

<!-- example: docs/examples/scan_errors.mojo -->

- **First call (`length=3` on a 2-element list):** Fails immediately with
  `ScanLengthError(expected=3, actual=2)` before `debit` ever runs; `problem`
  returns `3 - 2 = 1`.
- **Second call (`length=2`):** Passes the length check, debits `4` from `10`
  (leaving `6`), then fails on `9` with `ScanStepError[Int](3)`; `problem`
  returns `3`.
- **Explicit output type.** `scan` normally infers the output element type from
  the second slot of the step's returned `Tuple[Carry, Out]`. If Mojo cannot
  infer it from context, spell it explicitly as `scan[Out](step, initial, xs^)`.

For every signature and overload of `while_loop`, `fori_loop`, `scan`, and
`ScanError`, see the [`fp.control` reference](../reference/control-flow.md).
Next, model domain failures as typed values and catch native exceptions in
[5. Results and recovery](results.md).
