# Ownership and errors

FP Mojo builds directly on Mojo's native ownership, origin tracking, and typed
error channels. Every function signature tells you upfront whether an argument
is borrowed, mutated, or consumed, and what exact error type can be raised—with
no hidden allocations or exception erasure.

Keep this guide nearby as you read the [Tutorials](../tutorial/index.md) and
[API reference](../reference/index.md).

## Reading argument conventions

| Signature spelling | What it means |
|---|---|
| `value: T` | Read-only borrow for the duration of the call. |
| `ref value: T` | Borrow whose origin can flow into a returned reference or view. |
| `var value: T` | Consumes ownership. Pass a non-copyable local with `value^`. |
| `mut value: T` | Exclusive mutable borrow. |
| `deinit self` | Consuming method (`Result.map`, `Result.raise_on_err`, `Choice.unwrap`). |
| `value.copy()` | Explicit copy using `T`'s copy constructor. |
| `ref[origin] T` | Returned reference tied to a live owner. |

A callback can declare read-only parameters even when an operation passes owned
values: `def twice(value: Int) -> Int` works directly in `pipeline`, `fold_left`,
and `map`, and the value is destroyed after the call. Add `var` only when your
callback needs to store or consume its argument.

## Borrowing, copying, and moving

- **Borrowing operations** leave the source intact and never return a reference
  that outlives its owner.
- **Consuming operations** show ownership transfer via `var`, `deinit self`, or
  an explicit name (`fold_owned`, `Capture.take`).
- **Copying happens only when the semantics require it**—for example, `scan_left`
  snapshots or the bound prefix of `partial`. Copying always uses Mojo's
  standard copy constructor.
- **`fp.match` always borrows.** Matching a `Choice`, `Result`, or `Optional`
  lends the active payload to your clause. To move values out instead, use
  `Result.fold_owned`, `Choice.unwrap`, or `Optional.take`.
- **Iterators resume; collections move.** `fold_left(values^, 0, add)` moves the
  list and passes owned elements; `iter(values)` borrows it. Passing a `List`
  without `^` asks for an implicit copy, which Mojo rejects.
- **`Result.fold` vs. `fold_owned`:** `fold` borrows the active payload;
  `fold_owned` moves it into the chosen handler. In both methods, named shared
  library handlers are borrowed while moved/temporary handlers are consumed, and
  `mut_ref(handler)` lets you keep mutable handler state.

## Keep callable state { #keep-callable-state }

Repeated operations (`map`, `filter`, `fold_left`, etc.) keep **one** callback
for the whole run—they never copy it per element. Composed functions (`flow`,
`compose`) own their stages directly. The one exception for bound arguments is
`partial`, which stores a copy of its bound prefix and passes a fresh copy on
each call.

Library callable protocols describe how a callable accesses its own state:

| Receiver mode | Traits | Behavior |
|---|---|---|
| **Shared** | `Unary`, `Binary`, `Thunk`, `BorrowCallable` | Read-only receiver; safe to call repeatedly. |
| **Exclusive (mutable)** | `MutableUnary`, `MutableBinary`, `MutableThunk`, `BorrowMutableCallable` | Mutates receiver state sequentially in place. |
| **Consuming** | `OnceUnary`, `OnceBinary`, `OnceThunk`, `BorrowOnceCallable` | Consumes its own state on a single call. |

Receiver ownership is independent of argument ownership: a shared callable can
consume its arguments, and a consuming callable can borrow them.

## Choose a callback form { #choose-a-callback-form }

Start with a plain Mojo function or closure. Reach for a library callable when
you want partial application, stored composition, or explicit mutable/consuming
state:

| What you need | Use | Notes |
|---|---|---|
| Pass a function or capture local variables | Plain function or native closure | Borrowed or owned according to the operation's signature; captured references keep their origins. |
| Bind leading positional arguments | `partial(fn, prefix...)` | Copies bound args on build and each call (up to 8 args). Use a closure for keywords or `mut`/`var` remaining args. |
| Compose ordinary functions | `flow(f1, f2)` / `compose(f2, f1)` | Passes each whole output to the next stage; extend with `.then(...)` or prepend with `.compose(...)`. |
| Transform pair elements or adapt tuples | `first`, `second`, `split`, `merge`, `tupled`, `untupled` | Moves pair elements without copying (`merge` copies its shared input once). |
| Compose effect-returning functions | `kleisli[Family](f).then(g)` | Sequences stages via `Family`'s `flat_map` (`Result` stops on `Err`, `Optional` on `None`). |
| Store a unary function/closure as a value | `as_unary(fn)` / `as_unary(closure^)` | Keeps exact argument, result, and error types. |
| Store a binary function or closure | `as_binary(fn)` / `BinarySignature[A, B, R, E].capture(closure^)` | Reusable across `zip_with`, `map_with_index`, `scan_left`, and `scan_map`. |
| Store a borrowing predicate or projection | `BorrowSignature[A, R, E].capture(fn^)` | Owns captures while borrowing each input payload. |
| Keep mutable state in a predicate/observer | `BorrowMutableCallable` | Mutates `self` via `invoke_mut(mut self, ref payload)` without copying elements. |
| Lend a named callable without moving it | `shared_ref(cb)` or `mut_ref(cb)` | `shared_ref` selects shared calls; `mut_ref` lets owning operations mutate `cb` in place so you can inspect it afterward. |
| Keep mutable state across loops/scans | `while_loop_mut`, `fori_loop_mut`, or `mut_ref(step)` | Preserves state updates even if the loop raises an error. |
| Catch a library thunk into a `Result` | `Capture().run(thunk^)` / `shared_ref` / `mut_ref` | Keeps the thunk's exact error type (`Never` when pure). |

Two-stage `flow` / `compose` and immediate `pipe` accept plain functions or
stored thin pointers right alongside library stages (e.g., `flow(add, partial(scale, 2))`).
For an immediate `pipe` example reusing a named `partial`, see
[Other pipeline entry points](../reference/functions.md#other-pipeline-entry-points).

## Reuse callbacks by name { #reuse-callbacks-by-name }

Operations with shared callback support borrow a named `partial`, `as_unary`,
shared `flow`/`compose`, or shared `kleisli` chain directly—no capture copying.
Pass `callback^` when you want to move ownership into the operation instead.
Two-argument `partial`, binary `flow`/`compose`, and `flip` support the same
named reuse in `zip_with`, `map_with_index`, `scan_map`, and `scan_left` (see
[Prefixes and indexed mapping](../reference/iteration.md#prefixes-indexed-mapping-and-consuming-terminals)).

<!-- example: docs/examples/callback_reuse.mojo -->

In this example, `pending` borrows `price` and `affordable` lazily while the
eager pipeline uses both immediately. Finally, `price^` transfers ownership into
`owned`.

Notice that callback ownership and element ownership stay independent:

| Call in example | Callback receiver | Element payload |
|---|---|---|
| `map(price)` | Borrowed | Consumed by mapping |
| `filter(affordable)` | Borrowed | Borrowed by predicate, then kept or dropped |
| `map(price^)` | Moved into iterator | Consumed by mapping |

**Lifetime rule:** Keep any borrowed callback alive and unmoved while a lazy
iterator, branch handle, or deferred effect (`Reader`/`State`) still references
it. Immediate operations release the borrow as soon as they finish.

## Keep failure channels apart { #keep-failure-channels-apart }

FP Mojo never silently mixes different failure channels:

| Failure channel | Representation | Handled by |
|---|---|---|
| Domain failure | `Result[T, E]` (`Err[E]`) | `Result` methods, `fp.match`, `raise_on_err()` |
| Callback / runtime exception | Native `raises E` | `try`/`except`, caller propagation, or `Capture[E]` |
| Async failure or cancellation | `Outcome[T, E]` / `EffectFailure[E]` | `fold_outcome`, `handle_error_with`, `fiber^.join()` |
| Missing match case | Compile-time error (`fp.match` is exhaustive) | Mojo compiler |
| Iterator end | `StopIteration` from the source | Iterator consumer or `for` loop |
| Empty `reduce` | `EmptyReductionError` / `ReductionError` | Caller of `reduce` |

Five rules hold everywhere in the library:

1. **No silent catching:** Higher-order operations propagate raised errors
   unchanged unless you explicitly use a bridge (`Capture.run`, `raise_on_err`).
2. **Fail fast on raise:** A raised exception stops the operation immediately—no
   further stages, elements, or callbacks run.
3. **Exact error types:** Errors are never converted to strings or erased.
4. **Pure stays non-raising:** When callbacks don't raise, the operation
   specializes to `raises Never`.
5. **No automatic rollback:** Recovery does not undo external side effects
   already performed, though owned values and `Resource` scopes still clean up
   deterministically.

When an operation combines multiple callbacks (composition, `fp.match`,
two-branch folds), every raising participant must share one common error type
(or raise `Never`). Map distinct error types explicitly (for example, into a
sum type) when you want to combine them.

## Choosing lambda annotations { #choosing-lambda-annotations }

On Mojo 1.3, you can pass inline lambdas directly to FP Mojo operations and
omit whichever types the enclosing call already fixes:

| Operation | Inline lambda | What you can omit |
|---|---|---|
| Eager or lazy `filter` / `filter_not` (non-capturing) | `lambda x: x > 0` | Input type and `-> Bool` |
| Lazy `filter` capturing a local variable | `lambda (x) {imm k}: x > k` | Input type and `-> Bool` |
| Eager `pipeline(...).filter` capturing a local variable | `lambda (x: Int) {imm k} -> Bool: x > k` | Keep both types and capture list |
| `pipeline(...).then` or `map` (eager or lazy) | `lambda (x) -> Int: x * x` | Input type (keep `-> Out` because the stage can change the type) |
| Non-raising `fold_left` with same accumulator and element type | `lambda a, b: a + b` | Input types and return type (name input types when accumulator differs) |
| Unseeded `reduce` | `lambda a, b: a + b` | Omit both sides or specify both (partial annotations are ambiguous) |
| `while_loop` body | `lambda x: 2 * x` | Input type and return type (the initial carry fixes both) |
| Direct `Result.map` / `Result.flat_map`, `fori_loop`, `scan` | `lambda (x: Int) -> Int: ...` | Keep both input and return types |
| `fp.match` clauses | `lambda (x: CaseType) -> Out: ...` | Keep the case type (it selects the constructor) |

For a chain, pick annotations per stage:

```text
(
    iterated(xs^)
    .filter(lambda x: x > 0)
    .map(lambda (x) -> Int: x * x)
    .fold_left(0, lambda a, b: a + b)
)
```

Use a named function when its name clarifies intent or when several call sites
share it.

## Generic callbacks & SIMD predicates

- Accumulator, element, input, and output types can all differ freely.
- Predicates must return a scalar `Bool`—SIMD boolean masks are never collapsed
  silently; reduce them with `.reduce_and()` / `.reduce_or()` first.
- See [Support and limitations](../guides/status.md) for current compiler
  boundaries on callback forms.

Ready to try it in code? Start with [1. Eager pipelines](../tutorial/pipelines.md).
