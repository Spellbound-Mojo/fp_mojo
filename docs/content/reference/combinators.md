# Combinators

`Pipeline` (eager chains), `Iter` (lazy chains), and the free functions in
[`fp.iteration`](iteration.md) and [`fp.algebra`](algebra.md) share the same
named collection and effect combinators. When the library can't infer a family
from the value, pick it once at the start with `pipeline[Family](value^)`;
every method after that keeps your choice.

## Quick lookup

| What you want to do | `Pipeline` / `Iter` methods |
|---|---|
| **Transform & reshape payloads** | `.map`, `.fill`, `.replace`, `.void`, `.tuple_left`, `.tuple_right`, `.pair_with`, `.tap_each`, `.tap` |
| **Filter & unwrap `Optional`s** | `.filter`, `.filter_not`, `.filter_map`, `.compact` |
| **Fold, reduce, sum & extrema** | `.fold_left`, `.fold_map`, `.combine_all`, `.sum`, `.sum_by`, `.min_by`, `.max_by`, `.find_map` |
| **Sequence dependent effects** | `.flat_map`, `.flatten`, `.flat_tap`, `.flat_pair_with`, `.followed_by`, `.before` ([details](#sequence-dependent-effects)) |
| **Combine independent effects** | `.map2`, `.map_n`, `.product`, `.product_n`, `.product_l`, `.product_r`, `.ap` ([details](#combine-and-inspect-effects)) |
| **Traverse, filter & search in effects** | `.traverse`, `.traverse_void`, `.traverse_tap`, `.sequence`, `.flat_traverse`, `.traverse_filter`, `.filter_effect`, `.fold_effect`, `.any_effect`, `.all_effect`, `.find_effect`, `.if_effect` ([details](#flatten-and-filter-effects)) |
| **Recover & observe stored errors** | `.recover`, `.recover_if`, `.or_else`, `.or_else_if`, `.map_err`, `.map_both`, `.tap_err`, `.flat_tap_err`, `.ensure`, `.redeem`, `.redeem_with`, `.attempt_tap` ([details](#recover-a-selected-error-layer)) |
| **Accumulate independent validation errors** | `.accumulate_errors().map_n`, `.accumulate_errors().product_n`, `.par_traverse`, `.par_sequence` ([details](#accumulate-independent-validation-errors)) |

When calling free functions directly, put the source last for value-first
helpers (`fill(value, source^)`, `replace(old, new, source^)`) and first for
reductions (`sum_by(source^, project)`, `fold_map[Monoid](source^, project)`).
`tap` inspects the whole `Pipeline` value, not just elements. For lazy
signatures, see [`fp.iteration`](iteration.md).

<details class="api-examples" markdown="1">
<summary>Complete 55-method combinator glossary</summary>

| Method | Meaning |
|---|---|
| `.map(transform)` | Transform each payload |
| `.fill(value)` | Replace payloads with `value`; single-call families move it, repeated mappings copy it |
| `.replace(old, new)` | Replace equal payloads; keep unmatched values |
| `.void()` | Replace each payload with `NoneType`, preserving shape |
| `.tuple_left(value)` | Attach `value` on the left; move it once or copy for repeated mappings |
| `.tuple_right(value)` | Attach `value` on the right; move it once or copy for repeated mappings |
| `.pair_with(project)` | Produce `(element, project(element))` |
| `.tap_each(inspect)` | Inspect each element and keep it unchanged |
| `.tap(inspect)` | Inspect the whole `Pipeline` value, including ordinary structs |
| `.filter(predicate)` | Keep accepted elements |
| `.filter_not(predicate)` | Keep rejected elements |
| `.filter_map(transform)` | Transform to `Optional` and keep present results |
| `.compact()` | Unwrap present `Optional` payloads and discard absent ones |
| `.find_map(transform)` | Return the first present transformed result |
| `.fold_left(initial, step)` | Fold in source order from an initial value |
| `.fold_map[Monoid](project)` | Project and combine in one pass |
| `.combine_all[Monoid]()` | Combine with the monoid's operation and identity |
| `.sum()` | Add in order from zero |
| `.sum_by(project)` | Project and add without building an intermediate collection |
| `.min_by(project)` | Return the element with the smallest key |
| `.max_by(project)` | Return the element with the largest key |
| `.flat_map(transform)` | Transform and flatten using the container's semantics |
| `.flatten()` | Remove one nesting level |
| `.flat_tap(inspect)` | Sequence an effect on a borrowed payload and keep the original per successful branch |
| `.flat_pair_with(project)` | Sequence an effect on a borrowed payload; emit `(original, projected)` per successful branch |
| `.followed_by(make_next)` | Sequence a zero-argument factory and keep its produced values |
| `.before(make_next)` | Sequence a zero-argument factory and keep the original per successful branch |
| `.map2(other, combine)` | Combine two already-constructed operands in their `Applicative` family |
| `.product(other)` | Combine two operands into tuples |
| `.product_r(other)` | Sequence both already-constructed effects and keep the right payload |
| `.product_l(other)` | Sequence both already-constructed effects and keep the left payload |
| `.ap(values)` | Apply callbacks stored in this carrier to another carrier's values |
| `.traverse(transform)` | Collect effectful results inside the target effect |
| `.traverse_void(transform)` | Run effects and discard successful payloads without collecting them |
| `.traverse_tap(inspect)` | Run effects on borrowed payloads and keep the original values on success |
| `.sequence()` | Turn a container of effects into an effect of a container |
| `.sequence_void()` | Sequence existing effects and discard successful payloads |
| `.flat_traverse(transform)` | Traverse effects and flatten one source-container level inside the effect |
| `.flat_sequence()` | Sequence existing effects and flatten one source-container level |
| `.traverse_filter(transform)` | Traverse effects containing `Optional` payloads and keep present results |
| `.filter_effect(predicate)` | Keep originals accepted by a borrowing, effectful `Bool` predicate |
| `.fold_effect(initial).run(step)` | Pass the accumulator and next element to an effectful step |
| `.any_effect(predicate)` | Test until an effectful predicate succeeds with `True` |
| `.all_effect(predicate)` | Test until an effectful predicate succeeds with `False` |
| `.find_effect(predicate)` | Keep the first element accepted by an effectful predicate |
| `.recover(handler)` | Replace the selected stored error with a success value |
| `.or_else(handler)` | Replace the selected stored error with another effect |
| `.if_effect(on_true, on_false)` | Select a zero-argument effect factory from an effectful `Bool` |

</details>

## Recover a selected error layer

When you want to catch a stored error without unwinding the whole stack, start
with `pipeline[Family](value^)`:

- `.recover(handler)` consumes a stored error and replaces it with a success value.
- `.or_else(handler)` consumes a stored error and runs a fallback effect.
- `.recover_if(predicate, handler)` and `.or_else_if(predicate, handler)` handle
  only matching errors. The predicate borrows the error and returns `Bool`. A
  match moves that error into `handler`; a non-match keeps it through the
  family's `fail`.
- `.tap_err(inspect)` borrows the stored error to log or inspect it, then keeps
  the original error unchanged. Whatever `inspect` returns is discarded—even if
  it's another stored failure.
- `.flat_tap_err(inspect)` sequences the observer's effect before the original
  failure. If the observer succeeds, the original error is restored. If the
  observer fails, the family decides how to combine errors: `Result` keeps the
  observer's error, while `Validation` accumulates the observer's errors ahead
  of the original errors. An empty observer effect (an empty `List` or absent
  `Optional`) stays empty.

Success always skips these handlers, and a failure returned by a recovery
handler passes onward without invoking the handler again. Direct `Result`
pipelines can change the stored error type through `.or_else(handler)`; other
error-capable families keep their selected error layer. See
[selected recovery](functions.md#select-family-and-native-errors-before-callbacks)
for the generic forwarding contracts.

`ResultFamily[E]`, `ValidationFamily[S]`, and `ResultT[Base, E]` provide these
methods through `ApplicativeError`. To build a stored failure directly, call
`fail[Family, A](error)` from `fp.algebra`, where `A` gives the missing success
type. For a list of `Result`s, pick `ResultT[ListFamily, E]` to recover failed
entries in place. `ReaderT`, `WriterT`, `OptionalT`, and `StateT` automatically
lift the same methods from an error-capable base `Monad`. (`StateT` recovery
needs copyable state.)

Observers borrow errors. Native callbacks stay borrowed until the computation
runs, while owned library callbacks move into the computation. Branching bases
need a repeatable observer and may need copyable stored errors when keeping them
across observer branches; success payloads don't need to be `Copyable`. Native
raised errors propagate unchanged—including errors raised by `fail` or a
`Validation` semigroup. `flat_tap_err` follows the selected family's timing,
state, and log rules.

<!-- example: docs/examples/error_recovery.mojo -->

The family you pick chooses *which* error layer recovery touches. With
`ResultT[ResultFamily[Outer], Inner]`, recovery handles only `Inner` and lets
`Outer` failures pass straight through—even when `Outer` and `Inner` are the
same type. `Validation` recovers its accumulated error as one value and stays an
`Applicative` (it has no `Monad` bind). Inferred `Result` pipelines keep all of
their existing contracts, including changing the error type in `.or_else(handler)`.

Each transformer handles recovery according to its base:

- **`ResultT`** follows its base's timing and branching. Over `List`, it handles
  each failed entry in input order, and the handler can return zero, one, or
  several entries. Over `Reader` or `State`, it defers recovery until `run`.
  State updates and `Writer` logs below `ResultT` stay in place. Native raised
  errors propagate with their exact types—these methods never turn exceptions
  into stored errors.
- **`ReaderT`** passes the same borrowed environment to the handler, even when a
  nested base keeps that borrow until a later `run`.
- **`OptionalT`** leaves absence untouched.
- **`WriterT`** has no log on a failed base, so recovery returns the handler's
  log; `.recover` introduces the monoid's empty log through `pure`.
- **`StateT`** saves a copy of the state at the recovery boundary and runs the
  source on that copy, so every handler starts from the saved input. `Copyable`
  does not guarantee a deep snapshot, and external mutation isn't rolled back.
  By contrast, `ResultT` stacked *above* `State` keeps the updated state and
  never needs to copy it.

<!-- example: docs/examples/transformer_recovery.mojo -->

In that example, `product_r` sequences an already-built failure recipe after the
state update. `StateT`'s recipe knows its own family, while `pipeline[Keep]`
explicitly picks the erased `ResultT` layer. Calling `.get()` pulls out the
underlying `State` recipe for `run[State[Int]]`, and `tupled(show_kept)` moves
both tuple elements into a normal two-argument function.

Keep these callback and error rules in mind:

- Native handlers are borrowed in place; keep them alive and unmoved until a
  deferred computation finishes.
- Owned library handlers move into the computation. Single-use paths accept
  consuming handlers and move-only values; branching bases need repeatable
  handlers.
- Native raises from a non-match's `fail` propagate, though `Reader` and `State`
  may defer constructing that failure until `run`.
- A raising native closure handler needs `.raising[E]()` once before it; a
  raising plain function announces its own error type.
- On inferred `Result`, `flat_tap_err` accepts `U` for the observer's success
  payload while fixing the return shape to `Result[U, E]` so error origins stay
  intact.
- When writing new generic wrappers, follow the forwarding contracts in the
  [generic-wrapper guide](../guides/generic-wrappers.md).

## Validate and observe outcomes

Pick an error-capable family once with `pipeline[Family](source^)`, then chain
`ensure`, `redeem`, `redeem_with`, and `attempt_tap` without repeating the
family. Every method keeps that family's stored error type.

| Method | Callback contract | Required capability |
|---|---|---|
| `ensure(predicate, make_error)` | Borrow a success for a `Bool` test; borrow it again to build an error only when rejected | `Monad` and `ApplicativeError` |
| `redeem(on_ok, on_err)` | Consume the original success or error; both handlers return the same success type | `ApplicativeError` |
| `redeem_with(on_ok, on_err)` | Consume the original success or error; both handlers return the selected family with a common success type | `Monad` and `ApplicativeError` |
| `attempt_tap(inspect)` | Borrow the whole `Result[A, E]` for the selected outcome; return an effect in the same family | `Monad` and `ApplicativeError` |

An existing failure skips both `ensure` callbacks. When `predicate` returns
`False`, `ensure` invokes the family's failure constructor, and any native
exception it raises propagates unchanged. Both `redeem` and `redeem_with` choose
their handler from the *original* outcome only: a stored failure returned by
`on_ok` never triggers `on_err` in the same call. `attempt_tap` restores the
original success or failure if the observer succeeds, replaces it if the
observer fails, and stays empty if the observer effect is empty. Native raised
errors always stay separate from stored outcomes.

<!-- example: docs/examples/shared_outcomes.mojo -->

That example ends by selecting the outer `List` and calling `sequence()`, which
turns a `List` of `Result`s into a `Result` holding a `List`. Calling
`raise_on_err()` then unwraps the rendered strings or raises the stored error.
Both steps move their payloads. The workflow declares `raises String`, and
`main` catches that error at the application boundary. If you want to keep mixed
outcomes instead of failing on the first error, format each branch with
`fold_owned` (as in the recovery example) or inspect it by borrow with `fold`.

`ResultFamily` and `ResultT` support all four methods, and `ReaderT`, `StateT`,
`WriterT`, and `OptionalT` inherit them from a matching base. `Validation`
supports `redeem`, but has no `Monad` bind so it doesn't support the other three.
An absent `Optional` or empty `List` produces no outcome to observe. With nested
error layers, only the selected layer becomes the observer's `Result`; failures
outside it still bypass your callbacks.

Ownership, timing, and generic forwarding follow the same rules as recovery:

- Native callbacks stay borrowed through deferred execution; owned library
  callbacks move into the computation (including unused captures).
- Branching bases need repeatable callbacks. `attempt_tap` also needs copyable
  outcomes when the observer can branch, though its discarded success payloads
  can be move-only. Single-use paths add no `Copyable` requirement.
- Restoring an observed failure calls `fail[A]`, so any native error it raises
  propagates. An observer failure skips that restoration.
- Native errors from callbacks and family operations must share one exact type
  (or be non-raising). The library never erases error origins or converts
  exceptions behind your back.
- For generic forwarding, pass complete callback result types `R` and `S`,
  native callback errors `X` and `Y`, and optionally `Z` for the shared
  construction error (`attempt_tap` needs only `R` and `X`). When a generic
  native handler returns a `Result`, name that whole return type and constrain
  it to the selected family's error type.

## Sequence dependent effects

`flat_tap`, `flat_pair_with`, `followed_by`, and `before` chain directly on
`Pipeline` and `Iter`. `Pipeline` infers `List`, `Optional`, and `Result`; for
any other `Monad`, name the family when you start the pipeline—for example,
`pipeline[Reader[Config]](action^).before(make_next)`. Every callback returns a
value in the same family as the source. On `Iter`, callbacks return native
iterables or iterators and flatten them lazily.

Here is how each helper handles the original payload:

- **`flat_tap`** borrows each payload for an effectful callback, then keeps the
  original once for each success the callback produces. Two `List` elements keep
  two copies of the original; an empty `List` keeps none.
- **`flat_pair_with`** borrows the original for an effectful projection and
  pairs it with every projected success. Returning `[11, 21]` for input `1`
  produces `[(1, 11), (1, 21)]`; returning an empty list produces no pair. Every
  pair always has two fields, even when the original is already a tuple.
- **`before`** calls a zero-argument factory once per source success and keeps
  the original once for each success the factory produces. It is *not* an
  unconditional cleanup hook—if the next effect fails, the original is dropped.
- **`followed_by`** calls a zero-argument factory once per source success and
  replaces the original with the factory's values.

An empty source, absent `Optional`, or stored `Result` error skips all four
callbacks and preserves the absence or error.

<!-- example: docs/examples/monad_sequencing.mojo -->

Ownership and timing rules depend on whether the family can branch or defer:

- **`List` and `Iter`** need `Copyable` originals for `flat_tap`,
  `flat_pair_with`, and `before`, even when a specific callback happens to yield
  only one element. `followed_by` drops the original, so it accepts move-only
  originals in every family.
- **`Optional` and `Result`** move their kept payloads and accept consuming
  callbacks.
- **Multi-element sources** need repeatable callbacks; owned library callbacks
  are consumed.
- **`flat_pair_with`** moves each projected value into its pair, so projections
  can be move-only even when a branching source needs copyable originals.
  Projected values can keep external origins, but can't borrow an original that
  moves into the output.
- **Timing:** `Pipeline`'s native `List`, `Optional`, and `Result` methods run
  immediately. `Reader` and `State` defer execution until `run`, and `Iter`
  pulls nothing until you advance it. Keep borrowed native callbacks alive and
  unmoved until a deferred `Pipeline` finishes. Lazy `Iter` owns its callbacks
  (including mutable captured state), resumes the source at its current
  position, and drops remaining state without running more callbacks if you
  abandon it.
- **Errors:** Native raised errors keep their exact types and stay separate from
  stored `Result` errors. `Iter` callbacks can't raise. Direct `Result` methods
  follow these exact same sequencing rules.

## Result composition

You can call these methods directly on `Result` or on `pipeline(result^)`. They
run immediately and consume the `Result`. Native callbacks are borrowed in
place; library callbacks are consumed, even on the branch that didn't run.

| Method | Selected branch and callback | Output |
|---|---|---|
| `flat_tap(project)` | Borrow `Ok`'s payload; return a `Result` with the same error type | Original success, or the projection's error |
| `flat_pair_with(project)` | Borrow `Ok`'s payload; return a `Result` with the same error type | Tuple of original and projected successes, or the projection's error |
| `followed_by(make_next)` | On `Ok`, call a zero-argument `Result` factory | Factory's `Result` |
| `before(make_next)` | On `Ok`, call a zero-argument `Result` factory | Original success, or the factory's error |
| `ensure(predicate, make_error)` | Borrow the success for `predicate`; call `make_error` (also borrowing) only on rejection | Original success or the constructed error |
| `recover(function)` | Consume `Err`'s payload and return a success value | `Result[T, E]`, preserving the declared error type |
| `tap_err(inspect)` | Borrow `Err`'s payload; discard the inspector's return value | Original `Result` |
| `recover_if(predicate, function)` | Borrow the error for `predicate`; consume it in `function` only on `True` | Recovered success or original `Result`; keeps `Result[T, E]` |
| `or_else_if(predicate, function)` | Same as `recover_if`, with `function` returning `Result[T, E]` | Recovery's `Result` or original `Result` |
| `flat_tap_err(inspect)` | Borrow the error; return `Result[U, E]` | Original error on observer success, observer error on failure; `Ok` unchanged |
| `map_both(on_ok, on_err)` | Consume the active payload; map success to `U` or error to `V` | `Result[U, V]`, preserving `Ok`/`Err` |
| `redeem(on_ok, on_err)` | Consume the active payload; either handler returns `U` | `Ok(U)` in `Result[U, E]` |
| `redeem_with(on_ok, on_err)` | Consume the active payload; either handler returns the same `Result[U, V]` | Selected handler's `Result` |
| `attempt_tap(inspect)` | Borrow the whole `Result[T, E]` once; return `Result[U, E]` | Original outcome on observer success, observer's `Err` on failure |
| `map2(other, combine)` | Consume two `Ok` payloads and combine them | Combined success, or the first stored error |
| `product(other)` | Consume two `Ok` payloads without a callback | Tuple of successes, or the first stored error |
| `ap(values)` | On two successes, consume the stored callback and its argument | Callback's result, or the first stored error |
| `if_effect(on_true, on_false)` | On `Ok[Bool]`, invoke the selected zero-argument `Result` factory | Selected `Result`, or the condition's stored error |

A few subtleties are worth keeping straight:

- None of the `Result` combinators copies payloads or requires `Copyable`.
  Results, captures, and raised errors keep their native origins.
- Native `raises` errors propagate unchanged—these methods handle only stored
  errors. When an operation takes two callbacks, they must share one native
  error type (or one callback must be non-raising).
- `flat_tap` propagates the callback's failure, while `tap_each` discards the
  return value. Likewise, `flat_tap_err` propagates the observer's failure,
  while `tap_err` discards whatever the observer returns—even a `Result`.
- `or_else_if` keeps the same stored error type because unmatched errors still
  need to fit in the return type.
- Two-branch methods always take `(on_ok, on_err)`, matching `fold_owned`. Only
  the original branch picks the handler: returning `Err` from `redeem_with`'s
  `on_ok` does not call `on_err`. `redeem` keeps the `Result` wrapper, while
  `fold_owned` returns the unwrapped value directly. `attempt_tap` observes
  stored outcomes and doesn't catch native raised errors.
- `map_err` and `or_else` also work through `Pipeline`, including when changing
  the stored error type. See
  [Results and recovery](../tutorial/results.md#compose-validation-and-recovery)
  for a full chain and generic forwarding conventions.

## Containers and capabilities

| `Pipeline` operations | Automatic native support | Explicit family capability |
|---|---|---|
| `map`, `fill`, `replace`, `void`, tuple methods, `pair_with`, `tap_each` | `List`, `Array`, `Deque`, `LinkedList`, `Dict`, `StringDict`, `Optional`, `Result` | `Functor` |
| `filter`, `filter_not` | `List`, `Deque`, `LinkedList`, `Dict`, `StringDict`, `Optional` | `Filterable` |
| `filter_map`, `compact` | `List`, `Deque`, `LinkedList`, `Dict`, `StringDict`, `Optional` | `FunctorFilter` |
| `flat_map`, `flatten` | `List`, `Optional`, `Result` | `Monad` |
| `map2`, `product`, `ap`, `map_n`, `product_n` | `List`, `Optional`, `Result` | `Applicative` |
| `flat_tap`, `flat_pair_with`, `followed_by`, `before` | `List`, `Optional`, `Result` | `Monad`; also lazy `Iter` methods |
| `recover`, `or_else`, `recover_if`, `or_else_if`, `tap_err`, `flat_tap_err` | `Result` | `ApplicativeError` |
| `redeem` | `Result` | `ApplicativeError` |
| `ensure`, `redeem_with`, `attempt_tap` | `Result` | `Monad` and `ApplicativeError` |
| `map_both`, `map_err` | `Result` | `Result` methods; no generic family overload |
| `traverse`, `sequence`, `traverse_tap` | `List`, `Optional`, `Result` | `Traversable` source and `Applicative` target |
| `traverse_void`, `sequence_void` | `List`, `Array`, `Deque`, `LinkedList`, `Optional`, `Result` | `Applicative` target; use `Iter` for other owned iterable sources |
| `flat_traverse`, `flat_sequence` | `List`, `Optional`, `Result` | `Traversable` and `Monad` source; `Applicative` target |
| `traverse_filter`, `filter_effect` | `List`, `Optional` | `Traversable` and `FunctorFilter` source; `Applicative` target |
| Reductions and searches | `List`, `Array`, `Deque`, `LinkedList`, `Dict`, `StringDict`, `Optional` | Use an owned iterator with `Iter` for other sources |
| `fold_effect`, `any_effect`, `all_effect`, `find_effect` | Owned iterable sources, iterators, and explicitly selected dictionary values | `Monad` target |
| `if_effect` | `List`, `Optional`, `Result` containing `Bool` | `Monad` |

**Dictionaries, deques, arrays, and results:**

- Call `pipeline(dictionary^).values()` to transform, fold, or search a `Dict`
  or `StringDict`'s values in insertion order. Transformations preserve keys and
  the hasher. Folds and searches move all values into a temporary `List` before
  calling your predicate or step (`Array` effectful reductions do the same).
- With `.values()`, every predicate receives the *value* type—even when keys
  have a different type. To iterate or search keys natively, drop `.values()` and
  use `pipeline(dict^)`.
- `Deque` keeps its bounds and storage policy. `Array` keeps its length for
  mapping, which is why you can't filter an `Array` in place without changing
  its type. `Result` can serve as the target of an effectful reduction, but has
  no native iteration, implicit filtering rule, or terminal that silently drops
  its error.

**Custom containers and target inference:**

- For your own container, name its family when you start the pipeline:
  `pipeline[TensorFamily](tensor^).fill(0)` or
  `pipeline[SourceFamily](source^).filter_map(transform)`. A custom `Functor`
  only needs to implement `map` to get all the mapping conveniences; a
  `FunctorFilter` only needs `filter_map` to get `compact`. You never need
  per-combinator boilerplate.
- `Pipeline` infers the source family for built-in types, and traversals infer
  their target from the callback's return type or the container's elements:
  `pipeline(values^).traverse(transform)` and `.sequence()`. Name the target
  explicitly when you want another policy—for example,
  `.traverse[ValidationFamily[M]](transform)`—or name both for a custom source:
  `pipeline[SourceFamily](source^).traverse[EffectFamily](transform)`.
- `flat_traverse` requires the callback's successful payload to belong to the
  same source family; for `Result`, the stored error type and its origins must
  match at both levels.
- For a range, borrowed iterator, or custom iterator, use `iterated(source)`.
  Native iteration rules apply (iterating a `Dict` yields keys). Its
  `traverse(callback)` and `traverse_void(callback)` infer recognized targets
  just like `Pipeline`; explicit target and callback bindings keep their order
  (see [iterator traversal](iteration.md#traverse-into-an-effect)). Iterators
  resume at their current position, fuse exhaustion, and destroy owned state
  without running further callbacks if abandoned.

## Evaluation, ownership and errors

Built-in `Pipeline` steps run immediately when you call each method—`.get()`
only unwraps the final value. `Iter` transformations (including `void` and
`tap_each`) run lazily as elements are pulled, so `void` never drains an
iterator. Terminals run right away; traversals follow their target effect's
timing, which may itself be deferred (such as `Reader` or `State`).

### Binary combination (`map2`, `product`)

`map2` and `product` consume two already-built operands. Over `List`,
combination takes the Cartesian product in left-major order and needs `Copyable`
payloads (`map2` also needs a repeatable callback). `Optional` and `Result`
combine at most once, support move-only payloads, and accept consuming
callbacks. If both `Result`s fail, the left error wins. Because the right
operand is already built before `map2` runs, use `map2_lazy` with a factory when
you want to skip building it after a left failure.

### Traversal variants

- **`traverse_void`** runs the target family's accumulation loop with a
  `NoneType` accumulator, so it never allocates an output collection. It
  consumes source elements and needs a repeatable callback (even for `Optional`).
  Empty input succeeds with `None`; branching targets can yield multiple `None`
  values; short-circuiting targets stop pulling elements after a failure. Over a
  `Result` source, `traverse_void` returns the target effect wrapping
  `Result[NoneType, E]`: a source `Err` passes through without calling the
  callback, while `Ok` runs the callback and discards its success payload. That
  `Result` path accepts consuming callbacks and move-only errors. As with
  `traverse`, `Optional` and `Result` sources need a target that represents both
  active and inactive branches with the same carrier type.
- **`traverse_tap`** borrows each element for the callback, moves the original
  into the output when the effect succeeds, and drops it on failed branches.
  `Pipeline` keeps the source family's shape (including an existing `Result`
  error inside the target effect); `Iter` and direct calls collect originals in
  a `List`. Single-output targets allow move-only originals, while branching
  targets need `Copyable` originals. `Optional` and `Result` sources accept a
  consuming borrowing callback. Both `traverse_void` and `traverse_tap` follow
  the target's timing (`Reader` and `State` defer until `run`), so keep borrowed
  native callbacks alive and unmoved until completion.
- **`sequence_void`** is `traverse_void` with an identity callback. Because the
  effects are already constructed, stopping early can't undo their creation. A
  `Pipeline` `Result` source keeps its stored error inside `Result[NoneType, E]`
  in the target effect, matching `traverse_void`.
- **`flat_traverse` and `flat_sequence`** traverse a callback (or existing
  effects) yielding an effect of another source container, then flatten one
  source level inside the effect—so a `List` source with an `Optional[List[U]]`
  callback returns `Optional[List[U]]`. A source `Result` error stays inside the
  target effect; target failures stay outside it.
- **`traverse_filter` and `filter_effect`** filter inside an effect without
  turning rejection into failure. `traverse_filter` moves each element into a
  callback returning an effect of `Optional[U]` and keeps present values;
  `filter_effect` borrows each element for a predicate returning an effect of
  `Bool` and keeps originals where the predicate succeeds with `True`. Neither
  absence nor `False` stops traversal, though target failure still stops a
  short-circuiting effect. Both work automatically on `List` and `Optional` (and
  explicitly on custom `Traversable` + `FunctorFilter` sources). `Result` has no
  implicit filter policy, and fixed-size containers can't drop rejected elements
  while keeping their type.

Flattening and compaction run after traversal succeeds. On `List`, that uses an
intermediate nested or `Optional` list plus a second pass, doing linear work in
the traversed and emitted elements per successful branch. `sequence_void` uses the
discard accumulator and creates no output collection. Across all traversal
helpers, native callbacks are borrowed in place while library callbacks are
consumed, and multi-element sources need repeatable callbacks. Single-output
effects support move-only payloads, while branching effects need copyable kept
values and accumulators. `Reader` and `State` defer both traversal and
post-processing, and native raised errors propagate unchanged (including errors
from custom flattening or compaction).

### Mapping, filling, and borrowing helpers

- **`fill`, `tuple_left`, and `tuple_right`** move their replacement or attached
  value on single-call families (`Optional`, `Result`, `Identity`), so move-only
  values work and copyable values skip an extra copy. Empty or failed carriers
  pass through and destroy the unused value. Collections, lazy `Iter` methods,
  and free iterator functions need `Copyable` and make one copy per emitted
  element or pair—even when the source happens to be empty. Deferred families
  keep the value until execution or disposal. In `tuple_left` and `tuple_right`,
  the original payload moves into the other slot and both slots keep their
  origins.
- **`replace`** compares whole payloads (never substrings), requires `old` and
  `new` to share the element type, copies `new` only on matches, and moves
  unmatched elements untouched.
- **`pair_with`, `tap_each`, `min_by`, and `max_by`** borrow each element for
  your callback, so move-only elements work. `pair_with` then moves the original
  beside its projection; `tap_each` moves the original onward and discards the
  callback's return value. Projection results keep their native origins, but
  can't borrow a local element that moves into the output. By contrast,
  `filter_map`, `find_map`, `fold_map`, and `sum_by` move elements directly into
  your callback.

### Callbacks, errors, and terminals

- **Callbacks and errors:** Eager and terminal native callbacks are borrowed in
  place; lazy `Iter` callbacks are owned by the iterator (including captured
  state); library callback arguments are consumed. Repeated transforms need
  repeatable callbacks, while `Optional` and `Result` keep their one-shot
  mapping and binding support. Native errors keep their exact type, and a
  callback raising `StopIteration` is never confused with iterator exhaustion.
  Lazy iterator callbacks can't raise domain errors—use effect-bearing elements
  and traversal when you need fallible steps.
- **Searches and monoids:** `find_map` stops pulling after its first match and
  returns an absent `Optional` if nothing matches. `min_by` and `max_by` return
  `Optional`, compute each key once, and keep the first element on ties.
  Monoidal reductions return the identity on empty input. Callback and monoid
  errors must share one exact native type (or be `Never`); unrelated errors need
  an explicit mapping.
- **`sum` and `sum_by`** work on native `Int` and numeric `SIMD` (including
  scalar aliases like `Float64`), preserving the numeric type, adding in order
  from zero, and keeping SIMD lanes independent. For custom numeric types, use
  `fold_map` or `combine_all` with a `Monoid`.
- **`Array` buffering:** `Array` mapping writes straight into the destination.
  However, `Array` terminals that move an owning cursor still buffer elements in
  a temporary `List` to satisfy Mojo 1.3 ownership, which takes O(N) temporary
  space even for early-stopping searches. Other reductions allocate no
  intermediate mapped container. See
  [shared mechanisms](../architecture/overview.md#shared-mechanisms) and the
  [iteration reference](iteration.md) for native source contracts.

## Combine and inspect effects

Use `.map_n((second, third), combine)` to combine multiple independent
effectful values without nesting lambdas; the receiver provides the first
argument to `combine`. Use `.product_n((second, third))` when you just want a
flat `Tuple[A, B, C]` in the same family. Start with `pipeline(value^)` for
native carriers and declared effect recipes, or `pipeline[Family](value^)` for
another `Applicative` or an erased layer—every step after that keeps your
selection.

Operands are already constructed and consumed in receiver-first order:

- On `List`, combination produces the Cartesian product with the last operand
  varying fastest (and keeps `List`'s copying rules).
- On `Result`, the first stored error wins; an absent `Optional` or failed
  `Result` skips `combine`. Both move their payloads, including move-only
  values.
- Native raised errors stay native, and all payload and stored-error origins
  must match exactly.
- `Reader` and `State` defer execution until `run` while preserving order.

Native functions and closures take one argument per operand (from 1 to 8) and
stay borrowed until the family finishes using them. Library `Unary`,
`MutableUnary`, and `OnceUnary` callbacks take the whole flat tuple instead,
with the family picking the receiver mode. `Pipeline` products and library
callbacks accept variadic operand packs (any arity for `List`, `Optional`,
`Result`, `Validation`, and `Identity`; up to 8 for deferred families), while
native callback overloads cover 1 to 8 operands. Passing an empty additional
tuple `()` produces a one-element product, and `.map_n((), f)` acts like unary
`.map(f)`.

Under the hood, combination builds tuple prefixes through `map2_lazy`, then
`map_n` maps your callback over the final tuple. On `List`, that allocates
intermediate Cartesian lists and visits the final list (whose length is the
product of the input lengths) once more to map. `Optional` and `Result` only use
stack tuple/optional storage with no heap allocation. For two operands, prefer
`map2` to skip the extra tuple pass.

Use `functions.ap(values)` when the callbacks themselves live inside an effect.
`Pipeline` infers native carriers or uses the family you picked at the start.
Because the receiver holds library unary callbacks as owned payloads (unlike the
borrowed callback passed to `map2`), wrap a native function or closure with
`as_unary` before storing it. Both operands are already constructed and
consumed:

- `Optional` and `Result` call a successful callback at most once, supporting
  move-only arguments and one-shot callbacks. Absence or failure skips the call,
  and `Result` keeps the first stored error in receiver-first order.
- `List` copies each callback and value into every Cartesian pair, looping over
  functions on the outside; each pair gets its own copy of a mutable callback's
  state. Empty lists produce empty output.
- `Reader` and `State` keep their deferred timing and order. Native errors and
  borrowed origins pass through untouched, and `ap` creates no extra collection
  beyond the combined output carrier.

In the example below, `check` returns a transformed number, yet `traverse_tap`
keeps the original input numbers. Its `Result` target is inferred from `check`,
and `.raise_on_err()` unwraps the success or propagates the stored error. On the
iterator, `traverse_void(check)` also infers `Result` and checks every element
without collecting a list.

<!-- example: docs/examples/fluent_effects.mojo -->

## Flatten and filter effects

`filter_effect` filters using effectful `Bool` checks while keeping original
values, whereas `traverse_filter` lets your callback transform the payload type
as it decides what to keep. Notice how `False` acts as a filter decision here,
while `sequence_void` discards it as a successful payload.

<!-- example: docs/examples/traversal_composition.mojo -->

## Fold and choose effects

When a fold, predicate, or branch needs an effect at each step, pick from these
four combinators:

- **`fold_effect`** consumes an accumulator and each element in order, returning
  an effect holding the next accumulator of the same type. On empty input, it
  returns `EffectFamily.pure(initial)`.
- **`any_effect` and `all_effect`** borrow each element for a predicate
  returning an effect of `Bool`. They return `False` and `True`, respectively,
  on empty input, and stop as soon as the answer is decided (`True` for
  `any_effect`, `False` for `all_effect`).
- **`find_effect`** borrows each element for the same kind of predicate and
  returns an effect holding `Optional` with the first match (or `None`).

<!-- example: docs/examples/effectful_reductions.mojo -->

The first fold adds `3`, `5`, and `8` to get `16`. The second chain checks for a
large value and runs `large` because the effect yields `True`. The last fold
stops as soon as `checked_add` returns `Err` on `-1` and never touches `8`. No
callback runs after a `Result` failure or `Optional` absence, and iterator
sources stop pulling immediately. A native error stops the work and propagates
unchanged.

`Pipeline` wraps the returned effect so you can keep chaining; `Iter` returns
the effect directly. Free functions put the source first:
`fold_effect[EffectFamily](source^, initial^, step)` and
`any_effect[EffectFamily](source^, predicate)`. Both forms run eager effects
right away. Over `Reader` or `State`, the source and callbacks stay stored
until `run`—keep borrowed native callbacks alive and unmoved until then.
Iterator sources start from their current position.

`if_effect(on_true, on_false)` consumes an effect of `Bool` and calls only the
chosen zero-argument factory—skipping both on a failed `Result` or absent
`Optional`. Both branches must return effects in the same family with the same
success type (and exact stored error type for `Result`). `Pipeline` infers
`List`, `Optional`, and `Result`, or uses the `Monad` picked with
`pipeline[Family](condition^)`; the free function is
`if_effect[EffectFamily](condition^, on_true, on_false)`. Owned library
factories are consumed even when skipped, while native factories are borrowed.
`Optional` and `Result` allow one-shot factories with move-only captures;
branching effects like `List` need repeatable factories.

Performance, branching, and generic forwarding details:

- **Branching vs. single-path targets:** Over a `List` target, reductions visit
  each live accumulator in order for every source element and copy that element
  per branch, so `List` targets require `Copyable` elements. Once a predicate
  branch finishes, it is kept once without further testing or expansion; pulling
  stops when no live branches are left. Non-branching targets move inputs and
  support move-only elements and accumulators. Every fold step must be
  repeatable, and a mutable library binary callback can keep its own state
  across steps.
- **Memory and stack:** These reductions allocate no mapped source collection
  and run in constant stack depth, holding only the target's accumulator carrier
  and one element at a time (branching targets still grow their own outputs).
  `Pipeline` `Array` sources buffer into O(N) temporary `List` storage first,
  even when a predicate stops early. Custom eager `Monad` families with a stable
  carrier inherit the shared driver automatically; deferred families provide
  their own fold hooks on their `Monad` instance.
- **Generic native forwarding:** Keep the signature's parameter names and pass
  payload equality as evidence. A binary fold uses `A`, `B`, `R`, and native
  error `X` (with `Z=X` for construction errors); predicates use `P`, `R`,
  native error `E`, and `X=E`; `if_effect` factories use `U`/`Y` on the true
  branch, `W`/`D` on the false branch, and `X` for the shared construction
  error. For example, a generic `Optional` fold needs both `R == Optional[A]`
  and `OptionalFamily.Element[R] == A`, because Mojo doesn't derive the second
  equality from the first. These parameters pass exact type evidence and never
  convert errors or relabel their origins.

## Accumulate independent validation errors

Normal `Result` chains stop at the first failure. When you have independent
checks and want to collect *every* stored error at once, use these four methods:

| Method | Available on | Successful result |
|---|---|---|
| `.accumulate_errors().map_n((second, third), construct)` | `Pipeline` holding `Result` | Output of `construct` (runs once, only if every operand is `Ok`) |
| `.accumulate_errors().product_n((second, third))` | `Pipeline` holding `Result` | Flat tuple of successes, receiver first |
| `.par_traverse(validate)` | `Pipeline` holding `List`, `Optional`, or `Result`; `Iter` | Validated payloads in source shape (`List` for `Iter`) |
| `.par_sequence()` | `Pipeline` holding `List`, `Optional`, or `Result`; `Iter` | Unwrapped payloads in source shape (`List` for `Iter`) |

The receiver passes the first operand to `map_n` and `product_n`, followed by
a tuple of the remaining operands. `par_traverse` runs `validate` on every
element of a finite source and collects all stored errors in source order;
`par_sequence` collects errors from `Result`s already inside a source. Native
raised errors still stop work immediately and propagate with their exact type.

<!-- example: docs/examples/parallel_validation.mojo -->

In that example, the first combination totals `9`, while the second reports both
`-2` and `-4`. Traversal reports `-3` and `-5` together, and the iterator
squares `1`, `4`, and `9`. A shared Kleisli chain plugs straight into either
pipeline form. The product keeps `(2, 3)`, and sequencing gathers both failures
from the pre-built list of checks.

By default, errors accumulate as `List[E]` concatenated with `ListMonoid[E]`,
so your validators return `Result[A, List[E]]` directly (an `Err` holding an
empty list still counts as an `Err`). To accumulate into a different type, pass
any associative `Semigroup` policy:

- `.accumulate_errors[ErrorCombiner]().map_n((second, third), construct)`
- `.accumulate_errors[ErrorCombiner]().product_n((second, third))`
- `.par_traverse[ErrorCombiner](validate)`
- `.par_sequence[ErrorCombiner]()`

An `ErrorCombiner` only needs `Value`, an optional native `Error`, and a
consuming `combine(left, right)`—no `empty` element required. For instance,
`StringMonoid` concatenates scalar `String` errors when selected explicitly.
Multiple inhabited native error types must agree; neither callback nor combiner
exceptions ever become stored validation errors.

Keep these execution and ownership details in mind:

- **Shapes:** `Pipeline` keeps `List`, `Optional`, and `Result` source shapes
  inside the output `Result` and wraps it for further chaining. `Iter` pulls
  from its current position, collects a `List`, and returns the `Result`
  directly. Empty sources succeed without calling `validate`. On a `Result`
  source, an existing stored `Err` stays inside the target as `Ok(Err(...))`,
  separate from errors produced by `validate`.
- **Execution:** All four methods run immediately. Despite the `par_` prefix,
  they select *independent error accumulation* rather than spawning threads.
  N-ary operands are already evaluated before the call; use `par_traverse` when
  you want to run validators over a collection.
- **Callbacks and arity:** `List` and `Iter` traversal need repeatable
  callbacks; `Optional` and `Result` sources also accept consuming callbacks
  because they run at most once. N-ary combination accepts consuming tuple
  callbacks. Native n-ary callbacks take 1 to 8 arguments, while library tuple
  callbacks and `accumulate_errors().product_n` are variadic (including with an
  explicit `ErrorCombiner`). Passing an empty tuple `()` maps the receiver alone
  or wraps its success in a 1-tuple—and that 1-tuple product can't raise even if
  the policy can, because there are never two errors to combine. Likewise,
  `Optional` and `Result` sequencing never invokes the combiner, while `List`
  and `Iter` sequencing can raise the policy's exact `Error` type.
- **Ownership:** Payloads, errors, and callback owners move without hidden
  copies. Native callbacks and shared Kleisli chains are borrowed for the call.
- **Custom sources:** For a custom `Traversable` source family, call
  `traverse[ValidationFamily[ErrorCombiner], SourceFamily]` directly—no extra
  trait implementation needed. Meanwhile, `map_n`, `traverse` with
  `ResultFamily`, and dependent `flat_map` keep their usual short-circuit
  behavior.
