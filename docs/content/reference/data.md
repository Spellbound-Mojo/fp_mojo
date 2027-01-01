# fp.data

Stack-allocated algebraic containers for domain errors, warnings, early exits,
and guaranteed non-empty lists (`Result[T, E]`, `Ior[E, A]`, `ControlFlow[B, C]`,
`NonEmptyList[T]`), plus `Capture[E]` and `raise_on_err` to bridge cleanly
between native Mojo `raises` exceptions and stored `Result` values. Start with
[5. Results and recovery](../tutorial/results.md) for a step-by-step guide.

```text
from fp.data import (
    Result, Ok, Err, ok, err, raise_on_err, collect_results,
    Capture, NonEmptyList, Ior, Left, Right, Both, ControlFlow, Continue, Break,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Represent success (`Ok`) or stored failure (`Err`)** | [`Result`](#Result), [`Ok`](#Ok), [`Err`](#Err), [`ok`](#ok), [`err`](#err) |
| **Transform, chain, or recover a `Result`** | [`Result.map`](#Result.map), [`Result.flat_map`](#Result.flat_map), [`Result.recover`](#Result.recover), [`Result.or_else`](#Result.or_else) |
| **Extract a value or raise the stored error** | [`Result.get_or`](#Result.get_or), [`Result.get_or_else`](#Result.get_or_else), [`Result.value_or`](#Result.value_or), [`Result.fold`](#Result.fold), [`Result.raise_on_err`](#Result.raise_on_err) |
| **Catch a raising native call into a `Result`** | [`Capture`](#Capture) (`.args`, `.borrow`, `.mutable`, `.take`, `.kwargs`, `.run`, `.stateful`) |
| **Collect a sequence of `Result`s, stopping at the first `Err`** | [`collect_results`](#collect_results) |
| **Guarantee at least one element (e.g., validation errors)** | [`NonEmptyList`](#NonEmptyList) |
| **Carry a value alongside non-fatal warnings** | [`Ior`](#Ior), [`Left`](#Left), [`Right`](#Right), [`Both`](#Both) |
| **Signal continue vs. early exit in folds and `tail_rec_m`** | [`ControlFlow`](#ControlFlow), [`Continue`](#Continue), [`Break`](#Break) |

## Essential rules

- **Constructing & transforming `Result`:** Use `Ok(v)`/`Err(e)` when the target
  `Result[T, E]` is known, or `ok[E](v)`/`err[T](e)` when only one side is known.
  Methods consume `Result` without copying payloads and skip callbacks on `Err`.
  Native exceptions raised inside a callback propagate unchanged—never silently
  converted into `Err`.
- **Extracting values:** `get_or(default)` evaluates eagerly; `get_or_else(fn)`
  runs lazily on `Err`; `value_or(on_err)` maps `Err` to `T`; `fold` borrows
  payloads while `fold_owned` moves them; `raise_on_err()` raises the exact `E`.
- <span id="select-a-native-argument-convention" class="api-anchor"></span>**`Capture[E]` argument conventions:**
  Bind each argument's exact Mojo convention before `.run(callback)`:

| Callback signature | Call |
|---|---|
| No arguments | `Capture().run(f)` |
| Read-only borrow (`x: A`) | `Capture.borrow(value).run(f)` |
| Consumed (`var x: A`) | `Capture.take(value^).run(f)` or `Capture.args(a^, b^).run(f)` |
| Exclusive mutable (`mut x: A`) | `Capture.mutable(value).run(f)` |
| Mixed conventions (up to 3 positional) | Chain in order: `Capture.take(3).mutable(balance).run(deposit)` |
| Homogeneous `var **kwargs: K` | Append `.kwargs(k1=v1, k2=v2)` before `.run(f)` |

- **`NonEmptyList` & `Ior`:**
  <span id="non-empty-collections-and-validation" class="api-anchor"></span>
  `NonEmptyList[T]` guarantees at least one item (`first()` in O(1), `into_list()`
  without copying; pair with `NonEmptyListSemigroup[E]` for validation—see
  [14. Accumulating errors](../tutorial/accumulation.md#guarantee-at-least-one-error-with-nonemptylist)).
  <span id="success-with-warnings" class="api-anchor"></span>
  `Ior[E, A]` holds `Left(E)`, `Right(A)`, or `Both(E, A)`; choose `IorFamily[S]`
  (fail-fast on `Left`) or `IorValidationFamily[S]` (accumulates diagnostics across
  all operands—see [14. Accumulating errors](../tutorial/accumulation.md#keep-a-value-with-its-warnings)).

## Runnable examples

### Select native argument conventions with `Capture`

<!-- example: docs/examples/attempt_selectors.mojo -->

### Fold a `Result` with borrowed, owned, or consuming handlers { #fold-a-result-and-choose-what-to-keep }

<!-- example: docs/examples/result_once.mojo -->

<details class="api-examples" id="reuse-result-predicates-and-observers" markdown="1">
<summary>More examples: reusable Result handlers, stateful Capture contexts, and thunk capture (3 programs)</summary>

**Borrow named `partial` / `Kleisli` predicates and observers across `Result` methods:**

<!-- example: docs/examples/reusable_result_handlers.mojo -->

<span id="reuse-an-error-context" class="api-anchor"></span>**Reuse one `Capture[E]` error context & stateful native calls (for deferred effect state, see [`State`](effects.md#program-against-a-selected-state)):**

<!-- example: docs/examples/capture_context.mojo -->

<span id="capture-a-thunks-outcome" class="api-anchor"></span>**Capture a zero-argument library thunk or fully bound `partial`:**

<!-- example: docs/examples/attempt_once.mojo -->

</details>

<!-- api: data -->
