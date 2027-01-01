# fp.control

`fp.control` turns imperative loops into expressions that thread an accumulator
(carry) from one step to the next without mutating local variables. Use
`while_loop` and `fori_loop` when you want the final carry, and `scan` when you
also want to collect a list of step outputs.

```text
from fp.control import while_loop, while_loop_mut, fori_loop, fori_loop_mut, scan, ScanError
```

For lazy folds and scans over iterators and collections, see the
[iteration tutorial](../tutorial/iteration.md) and
[`fp.iteration`](iteration.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Repeat while a condition holds and return the final carry | [`while_loop`](#while_loop) |
| Run a `while` loop while keeping a named mutable library body's state | [`while_loop_mut`](#while_loop_mut) |
| Loop over an integer index range `[lower, upper)` | [`fori_loop`](#fori_loop) |
| Run a counted loop while keeping a named mutable library body's state | [`fori_loop_mut`](#fori_loop_mut) |
| Thread a carry across a sequence and collect `(final_carry, outputs)` | [`scan`](#scan) |
| Match or inspect `scan` length vs. callback step failures | [`ScanError`](#ScanError), [`ScanLengthError`](#ScanLengthError), [`ScanStepError`](#ScanStepError) |

## Key rules

- **Callbacks and ownership:** Pass plain functions, closures, or library
  callables directly. Pass `body^` to transfer ownership of a stateful callable,
  or `mut_ref(body)` (or `while_loop_mut` / `fori_loop_mut`) when you want to
  inspect its updated state afterward. Consuming-only callables cannot repeat.
- **Errors:** Predicate and body errors must match (or one must be `Never`). A
  raised error stops the loop immediately and preserves any state updates made
  before the failure. In `scan`, length validation runs before any callback; step
  errors arrive wrapped in `ScanStepError`.
- **Reverse scans:** `scan(..., reverse=True)` invokes the step from back to
  front while returning outputs in their original positions.
- **Mojo 1.3 closure capture note:** When a raising native loop or scan body
  updates a counter or moves non-copyable values, borrow the state with
  `{mut state}`, use a `MutableUnary` / `MutableBinary` library callable, or
  mark an owning closure `@always_inline` (see
  [known compiler defects](../architecture/native-boundaries.md#known-compiler-defects)).

## Write loops and a scan as expressions { #write-loops-and-a-scan-as-expressions }

This program runs `while_loop`, `fori_loop`, `scan(..., reverse=True)`, and
stateful library bodies—both moved (`body^`) and kept alive (`fori_loop_mut` /
`while_loop_mut`):

<!-- example: docs/examples/control_flow.mojo -->

- `while_loop(below_ten, lambda x: 2 * x, 1)` doubles `1` until it reaches
  `16`. The initial carry fixes both types for the loop body.
- `fori_loop(0, 5, add_index, 0)` sums indices `0` through `4` to `10`.
- `scan(running_total, 0, xs^, reverse=True)` visits `3`, `2`, `1` (ending at
  carry `6`) and places outputs in input order (`[6, 5, 3]`).
- `Weighted` and `Advance` keep their call counts across steps without extra
  adapters—pass by name with `_mut` (or `mut_ref(...)`) to inspect state
  afterward, or pass a temporary/moved value when the loop owns it.

## Handle scan failures

Check the length before interpreting a step error. The first call is short by one item. The second has the right length but runs three units over budget.

<!-- example: docs/examples/scan_errors.mojo -->

<!-- api: control -->
