# 6. Reusable callables, Capture, and Kleisli

Everyday FP Mojo lets you pass plain functions and lambdas directly to
`pipeline`, `iterated`, and `Result`. As your codebase grows, you will often
want to **store a callback once and reuse it across several call sites**—or
wrap a mutating, raising native Mojo function so it behaves cleanly inside
`map` and `traverse`.

Three tools handle those boundaries cleanly:

| Tool | What it stores | When to reach for it |
|---|---|---|
| **`as_unary`, `as_binary`, `BinarySignature.capture`, `BorrowSignature.capture`** | Native functions and closures as library callables | Reuse a callback by name across `pipeline`, `iterated`, and `Result` without repeating annotations |
| **`Capture[E].stateful(...)` + `mut_ref`** | A mutating, raising native function paired with owned state | Wrap stateful native Mojo APIs into a reusable `Result`-returning callable that keeps its updated state |
| **`kleisli[Family](...)`** | A chain of effect-returning functions (`A -> F[B] -> F[C]`) | Store one validation or effect pipeline and run it in eager `pipeline`, lazy `iterated`, and `traverse` |

## Store and reuse native closures, predicates, and mutable callables

In Mojo, a native closure has a unique unnameable type that you normally borrow
at a single call site. Wrapping it in a library callable adapter gives it a
reusable, first-class value you can borrow by name across different consumers
and finally move with `^` when you are done:

<!-- example: docs/examples/native_callback_reuse.mojo -->

Notice how each adapter matches a specific callback shape:

- **`as_unary(closure^)`** owns a unary closure (including move-only captures
  like `prefix^`). Borrow `formatter` in `pipeline(Optional(2)).map(formatter)`
  and `pipeline(3).then(formatter)`, then move it on the last call with
  `formatter^`.
- **`as_binary(add)`** stores a plain binary function so you can reuse it across
  `scan_left` and `zip_with`.
- **`BinarySignature[A, B, R].capture(...)`** and
  **`BorrowSignature[A, R].capture(...)`** capture closures with state for
  binary and borrowing-predicate boundaries—so `selected` works in both
  `iterated(...).filter(selected)` and `pipeline(...).filter(selected)`.
- **`mut_ref(callable)` and `shared_ref(callable)`** borrow a named stateful
  library callable (`BorrowMutableCallable`, `MutableUnary`, `MutableBinary`,
  or a captured observer) so its counters stay readable after each pass. Moving
  a temporary like `EveryOther(0)` transfers ownership and drops it when the
  operation finishes.

## Wrap stateful native functions with `Capture[E].stateful`

[Lesson 5](results.md) introduced `Capture[E]` for catching a single raising
native call into a `Result`. Reuse one `Capture[E]()` context across many
calls—or call `.stateful(fn, initial_state^)` to turn a mutating, raising
native function `def step(mut state: S, var input: A) raises E -> R` into a
reusable mutable callable returning `Result[R, E]`:

<!-- example: docs/examples/capture_context.mojo -->

- `capture.mutable(balance).take(4).run(debit)` borrows `balance` mutably for
  one call (`10 -> 6`), and the second call (`6 - 8 = -2`) catches `-2` as
  `Err(-2)`.
- `var account = capture.stateful(debit, 20)` owns the balance internally.
  `account.run(5)` updates it to `15`.
- Passing `mut_ref(account)` to `pipeline([5, 20, 100]).traverse(...)` runs
  `15 - 5 = 10`, fails on `10 - 20 = -10`, stops before `100`, and leaves
  `account.state()` readable (`-10`). When you are finished with the owner,
  call `account^.into_state()` to move the state back out.

## Build reusable effectful chains with `kleisli`

When you chain several functions that each return an effect—such as
`String -> Result[Int, String]` followed by `Int -> Result[Int, String]`—wrap
them once with `kleisli[Family]` instead of rewriting the `.flat_map(...).map(...)`
sequence at every call site:

<!-- example: docs/examples/kleisli.mojo -->

`chain` composes `kleisli_parse`, `kleisli_validate`, and `kleisli_render` into
one reusable `ResultFamily[String]` callable. You can pass the exact same
`chain` to eager `pipeline(values^).map(chain)`, lazy `iterated(more^).map(chain)`,
`traverse(all_values^, chain)`, or a single value `pipeline(String("12")).then(chain)`.

## Combine all three in one workflow

Here is how `as_unary`, `as_binary`, `BorrowSignature`, `BinarySignature`,
`Capture[E].stateful`, `mut_ref`, and `kleisli` fit together in a single
order-processing module:

<!-- example: docs/examples/callables_workflow.mojo -->

- `tagger`, `sum_two`, `is_large`, and `note` package reusable formatting,
  aggregation, and filtering logic without leaking capture lifetimes.
- `wallet = Capture[String]().stateful(debit, 100)` guards against overdrafts
  *before* mutating `budget`, so after charging `35` and `20`, failing on `50`
  returns `Err("short by 5")` while keeping `45` intact—which `wallet^.into_state()`
  moves out at the end.
- `price_chain` turns raw cent strings into formatted dollar strings across
  `traverse` and single-value `pipeline` calls with zero duplicated logic.

For all callable protocols, receiver priority rules, and adapter constructors,
see the [`fp.callables` reference](../reference/callables.md) and
[`fp.functions` reference](../reference/functions.md).

That completes **Part I (Everyday Functional Mojo)**. Next, begin **Part II**
by modeling closed domain types and matching them exhaustively at compile time
in [7. Algebraic data and pattern matching](matching.md).
