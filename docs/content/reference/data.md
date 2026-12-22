# fp.data

`fp.data` gives you algebraic data containers for handling errors, warnings,
early exits, and guaranteed non-empty lists without heap indirection:
`Result[T, E]`, `Ior[E, A]`, `ControlFlow[B, C]`, and `NonEmptyList[T]`. It
also provides `Capture[E]` and `raise_on_err` to bridge cleanly between Mojo's
native `raises` exceptions and stored `Result` values.

```text
from fp.data import (
    Result, Ok, Err, ok, err, raise_on_err, collect_results,
    Capture, NonEmptyList, Ior, Left, Right, Both, ControlFlow, Continue, Break,
)
```

For a step-by-step introduction, follow the
[Results and recovery tutorial](../tutorial/results.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Represent a success (`Ok`) or stored failure (`Err`) | [`Result`](#Result), [`Ok`](#Ok), [`Err`](#Err), [`ok`](#ok), [`err`](#err) |
| Transform, chain, or recover a `Result` | [`Result.map`](#Result.map), [`Result.flat_map`](#Result.flat_map), [`Result.recover`](#Result.recover), [`Result.or_else`](#Result.or_else) |
| Extract a `Result` value or raise its stored error | [`Result.get_or`](#Result.get_or), [`Result.get_or_else`](#Result.get_or_else), [`Result.value_or`](#Result.value_or), [`Result.fold`](#Result.fold), [`Result.raise_on_err`](#Result.raise_on_err) |
| Catch a raising native function/closure into a `Result` | [`Capture`](#Capture) (`.args`, `.borrow`, `.mutable`, `.take`, `.kwargs`, `.run`, `.stateful`) |
| Collect a sequence of `Result`s, stopping at the first `Err` | [`collect_results`](#collect_results) |
| Guarantee at least one element in a list (great for error lists) | [`NonEmptyList`](#NonEmptyList) |
| Carry a value alongside non-fatal warnings | [`Ior`](#Ior), [`Left`](#Left), [`Right`](#Right), [`Both`](#Both) |
| Signal continue vs. early exit in folds and `tail_rec_m` | [`ControlFlow`](#ControlFlow), [`Continue`](#Continue), [`Break`](#Break) |

## Working with Result

- **Constructing:** Use `Ok(v)` / `Err(e)` whenever the target `Result[T, E]`
  type is known (such as a function return). When only one side's type is known,
  use `ok[E](value)` or `err[T](error)` to build the full `Result[T, E]` without
  spelling both type arguments (see
  [Construct a Result](../tutorial/results.md#construct-a-result-with-one-type-argument)).
- **Transforming & sequencing:** `map`, `flat_map`, `flatten`, `fill`, `void`,
  `tuple_left`, `tuple_right`, `flat_tap`, `flat_pair_with`, `before`, and
  `followed_by` all consume the `Result` without copying payloads. On `Err`,
  callbacks are skipped and the error passes through unchanged.
- **Extracting values:**
  - `get_or(default)` returns the success or an already-evaluated default (consuming the default even on `Ok`).
  - `get_or_else(factory)` calls a zero-argument factory only on `Err`.
  - `value_or(on_err)` computes a replacement `T` from the error.
  - `to_optional()` moves `Ok` into `Optional[T]` and discards `Err`.
  - `swap()` flips `Result[T, E]` to `Result[E, T]` (combine with `.to_optional()` to inspect only the error).
  - `raise_on_err()` returns `T` or raises the exact stored `E` (see [Finish with a value](../tutorial/results.md#finish-with-a-value)).
- **Stored errors stay separate from raised errors:** A native exception raised
  inside a `Result` callback propagates immediately as a native error—it never
  turns into `Err`.

### Reuse Result predicates and observers { #reuse-result-predicates-and-observers }

Bind a predicate or observer with `partial` (or a shared `Kleisli` / `Thunk`)
and pass it by name to `.ensure`, `.tap_err`, `.flat_tap_err`, `.attempt_tap`,
`.recover_if`, `.or_else_if`, `.map_err`, `.map_both`, `.redeem`, or
`.redeem_with`. Named shared handlers are borrowed without copying captures;
pass `handler^` to transfer ownership instead. See
[Reuse callbacks by name](../start/ownership.md#reuse-callbacks-by-name).

<!-- example: docs/examples/reusable_result_handlers.mojo -->

### Fold a Result and choose what to keep { #fold-a-result-and-choose-what-to-keep }

Use `fold(on_ok, on_err)` to borrow the active payload (leaving the `Result`
intact) or `fold_owned(on_ok, on_err)` to move the payload into the chosen
handler. Both accept plain functions, thin pointers, and shared, mutable
(`mut_ref(...)`), or consuming library handlers in any combination.
`fold_once` and `fold_owned_once` remain available when you want explicit
single-use consumption of both handlers:

<!-- example: docs/examples/result_once.mojo -->

## Capturing native raised errors with Capture

`Capture[E]` converts an immediate raising call into `Result[R, E]`. Bind each
argument's exact Mojo convention **before** passing the callback to `.run(...)`,
so Mojo never needs explicit callback-type bindings or adapter wrappers.

### Select a native argument convention { #select-a-native-argument-convention }

| Callback signature | Call |
|---|---|
| No arguments | `Capture().run(f)` |
| Read-only borrow (`x: A`) | `Capture.borrow(value).run(f)` |
| Consumed (`var x: A`) | `Capture.take(value^).run(f)` or `Capture.args(a^, b^).run(f)` |
| Exclusive mutable (`mut x: A`) | `Capture.mutable(value).run(f)` |
| Mixed conventions (up to 3 positional) | Chain in order: `Capture.take(3).mutable(balance).run(deposit)` |
| Homogeneous `var **kwargs: K` | Append `.kwargs(k1=v1, k2=v2)` before `.run(f)` |

See [Bind arguments before the callback](../tutorial/results.md#bind-arguments-before-the-callback)
for the full ownership walkthrough:

<!-- example: docs/examples/attempt_selectors.mojo -->

### Reuse an error context & stateful native calls { #reuse-an-error-context }

Construct `var capture = Capture[E]()` once to reuse `.run(callback)` and
`.stateful(step, state^)` across multiple calls (for static argument builders
like `Capture[E].args(...)`, prefer the type-level form so Mojo doesn't warn on
an unused local). `capture.stateful(step, state^)` returns a mutable unary
callable that you can pass via `mut_ref(owner)` to `.map(...)` or `.traverse(...)`,
preserving state updates even after a captured failure. For deferred effect
state, use [`State`](effects.md#program-against-a-selected-state).

<!-- example: docs/examples/capture_context.mojo -->

### Capture a thunk's outcome { #capture-a-thunks-outcome }

`Capture().run(...)` also accepts zero-argument library thunks (`OnceThunk`,
`MutableThunk`, `Thunk`) and fully bound `partial(...)` calls directly, keeping
the thunk's own exact error type (`Never` for pure thunks). Pass
`mut_ref(counter)` to keep mutable state, or `shared_ref(sum)` to reuse a
shared thunk:

<!-- example: docs/examples/attempt_once.mojo -->

## Non-empty collections and validation { #non-empty-collections-and-validation }

`NonEmptyList[T]` guarantees at least one element (`first()` borrows it in
O(1), `into_list()` moves the buffer without copying). Build one with
`NonEmptyList(first, rest)`, `NonEmptyList[T].from_list(values^)` (returns
`Optional`), or `NonEmptyList[T](values=values^)` (raises `Error` if empty).

Pair it with `NonEmptyListSemigroup[E]` in `ValidationFamily` or `par_*` when
you want non-empty error lists, and select `NonEmptyListFamily` when mapping or
traversing should preserve non-emptiness (filtering returns an ordinary `List`):

<!-- example: docs/examples/non_empty_validation.mojo -->

## Success with warnings (Ior) { #success-with-warnings }

`Ior[E, A]` holds `Left(E)` (diagnostics only), `Right(A)` (value only), or
`Both(E, A)` (value plus non-fatal warnings). Inspect it with `isa`, `unwrap`,
`into_payload()`, or exhaustive `fp.match`.

Select a family explicitly for `fp.algebra` or `pipeline` operations:

| Family | On `Left` | On `Both` | Collection traversal |
|---|---|---|---|
| `IorFamily[S]` | Stops dependent steps | Runs next step and appends diagnostics via `S` | Stops at the first `Left` |
| `IorValidationFamily[S]` | Still evaluates independent operands | Keeps a value only if every operand has one | Visits all inputs, accumulating diagnostics |

<!-- example: docs/examples/ior_validation.mojo -->

<!-- api: data -->
