# fp.control

Functional loops and scans that thread an accumulator (carry) as expressions
without mutating local variables. Use `while_loop` and `fori_loop` when you
want the final carry, and `scan` when you also want a `List` of step outputs.
Start with [4. Functional loops and scans](../tutorial/control-flow.md), or
see [`fp.iteration`](iteration.md) for lazy folds and scans over iterators.

```text
from fp.control import while_loop, while_loop_mut, fori_loop, fori_loop_mut, scan, ScanError
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Repeat while a predicate holds and return the final carry** | [`while_loop`](#while_loop) |
| **Loop over an integer range `[lower, upper)`** | [`fori_loop`](#fori_loop) |
| **Keep a named mutable library body's state after the loop** | [`while_loop_mut`](#while_loop_mut), [`fori_loop_mut`](#fori_loop_mut) |
| **Thread a carry across a sequence and collect `(carry, outputs)`** | [`scan`](#scan) |
| **Inspect `scan` length vs. callback step failures** | [`ScanError`](#ScanError), [`ScanLengthError`](#ScanLengthError), [`ScanStepError`](#ScanStepError) |

## Key rules

- **Callbacks and ownership:** Pass plain functions, closures, or library
  callables directly. Pass `body^` to move a stateful callable, or
  `mut_ref(body)` / `while_loop_mut` / `fori_loop_mut` to inspect its updated
  state afterward. Consuming-only callables cannot repeat.
- **Errors:** Predicate and body errors must match (or one must be `Never`). A
  raised error stops the loop immediately. In `scan`, length validation runs
  before any callback; step errors arrive wrapped in `ScanStepError`.
- **Reverse & unrolled loops:** `scan(..., reverse=True)` runs from back to
  front while returning outputs in input order; `fori_loop` and `scan` accept
  compile-time `unroll` (`unroll=0` fully unrolls statically bounded loops).
- **Mojo 1.3 closure capture note:** When a raising native loop or scan body
  mutates state or moves non-copyable values, borrow with `{mut state}`, use a
  `MutableUnary`/`MutableBinary` callable, or mark an owning closure
  `@always_inline` (see [Troubleshooting](../guides/troubleshooting.md#symptoms)).

## Write loops and a scan as expressions { #write-loops-and-a-scan-as-expressions }

<!-- example: docs/examples/control_flow.mojo -->

<details class="api-examples" id="handle-scan-failures" markdown="1">
<summary>More examples: handling <code>scan</code> length and step failures (1 program)</summary>

Check the length before interpreting a step error: the first call is short by
one item, while the second has the right length and exceeds the budget by three:

<!-- example: docs/examples/scan_errors.mojo -->

</details>

<!-- api: control -->
