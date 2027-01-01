# 1. Eager pipelines

`pipeline` lets you chain step-by-step transformations without juggling
intermediate variables or writing manual wrappers. Start with
`pipeline(value^)` (or `pipeline(expr)` for a temporary), chain as many plain
functions, closures, or library callables as you want, and finish with `.get()`
or a recovery terminal. These tutorials target Mojo 1.3.0 from the
[`main` checkout](../start/installation.md#work-from-a-checkout); if you want a
refresher on ownership and error basics first, see
[Ownership and errors](../start/ownership.md).

<a id="run-a-pipeline-over-a-list"></a>
<a id="use-combinators-for-collection-stages"></a>

## Map and filter collection elements

A `List` pipeline operates on elements automatically. Use `.filter(predicate)`
to keep matching elements, `.map(transform)` to transform them, and
`.sum_by(project)` to project and add in one pass. All of the same methods have
lazy counterparts on `iterated`:

<!-- example: docs/examples/combinators.mojo -->

The eager chain keeps `3`, `4`, and `5`, sums their squares to `50`, and
formats the result with `.then(report)`. Each eager stage finishes before the
next begins. The lazy chain builds an iterator and does no work until
`.sum_by(square)` pulls through it. `filter_not(positive)` keeps the two
negative values instead.

See the [API guide](../start/choosing-api.md) to choose between eager
pipelines, lazy iteration, direct `Result` methods, and `Capture`. If a direct
function call fits your algorithm better than chaining, the same operations
exist as free functions in `fp.iteration` (summarized in
[Combinators](../reference/combinators.md)).

For a bare list literal, give `pipeline` the concrete type so Mojo doesn't have
to guess between a `List` and a literal sequence:
`pipeline[List[Int]]([1, 2, 3]).map(square).get()` (and
`pipeline[List[Int]]([])` for an empty list). A named `List` already knows its
type, so `pipeline(values^)` needs no type arguments.

For a fixed-size `Array`, call `.elements()` to map its elements while keeping
its exact length—an `Array` of three `Int`s maps to another `Array` of three
`Int`s (or three `String`s if your callback changes the element type).

<a id="choose-a-pipeline-form"></a>

## Choose between payloads and the whole value

Pipelines draw a clear line between transforming the values *inside* a
container and transforming the container *itself*:

- **`.map(transform)`** works inside the active container: it transforms `List`
  elements, a present `Optional`, or a `Result.Ok` payload. Empty lists,
  `None`, and `Result.Err` skip your callback automatically.
- **`.flat_map(next)`** sequences dependent steps: your callback returns a new
  container in the same family (like another fallible `Result`), and the
  pipeline flattens one layer.
- **`.then(stage)`** consumes the whole value once. Use it to total a list,
  inspect a `Result` directly, or switch container types. If `stage` returns a
  `List`, `Optional`, or `Result`, the pipeline switches to that family
  automatically; any other type uses `Identity`.

Move named variables in with `pipeline(values^)` (temporaries move
automatically). Calling `.get()` just unwraps the finished result—because
native pipeline stages run eagerly, `.get()` triggers no extra work.

<a id="mix-closures-and-library-values"></a>

## Mix functions, closures and partials

`.then(...)` accepts plain functions, capturing closures, and library callables
interchangeably—no `as_unary` wrapper needed:

<!-- example: docs/examples/chained_pipeline.mojo -->

Those ten stages produce `"total: $58.30"`. `discount` and `ship` capture local
arguments as ordinary closures, while `partial` binds the multiplier and coupon
amount. The final stage adds the label with
`.then(lambda (amount) -> String: "total: " + amount)`. The previous stage gives
the input type; keep the explicit `-> String` return type because `then` is
allowed to change types.

<a id="stop-at-the-first-failure"></a>

## Select native errors once

If a capturing closure can raise a custom error, call `.raising[MyError]()`
once ahead of it. Plain functions announce their own error type automatically,
so `pipeline(text).then(parse_cents).then(closure)` needs no `.raising` when
`parse_cents` is a plain function—later stages inherit that error type, and a
mismatched error is rejected at compile time. Raising closures can't infer
their error type on their own, so add `.raising[MyError]()` before the first
raising closure. Above, selecting `PriceError` once covers all ten stages. Pure
and `raises Never` callbacks stay non-raising. If `parse_cents` raises, later
stages don't run and you catch the exact `PriceError`. Library callables always
carry their own declared error types.

A stored `Result.Err` is separate from a raised exception. `map` and `flat_map`
skip a stored `Err`, while `.then(...)` lets you inspect the whole `Result`.
Finish a `Result` pipeline with `.value_or(on_err)` (compute a fallback from
the error), `.get_or(value)` (ready default), `.get_or_else(factory)` (lazy
default), or `.to_optional()` (drop the error). To re-throw a stored error as a
native exception, finish with `.raise_on_err()`, which raises the `Result`'s
own error type. In the
[checkout example](../reference/functions.md#handle-checkout-errors), one
handler returns a validation message while another surfaces a transport status
code. See [Results and recovery](results.md) for the full set of `Result`
tools.

## Gather effects without family annotations

Use `.traverse(callback)` when each element produces an `Optional`, `Result`,
`List`, or an effect recipe with a declared family—the pipeline infers the
target family straight from your callback's return type. Use `.sequence()` when
you already have a collection of effects. Both invert the nesting (turning a
`List[Result[T, E]]` into a `Result[List[T], E]`) and keep chaining in the
target effect's family:

<!-- example: docs/examples/inferred_traversal.mojo -->

This matches
[Cats' `traverse` and `sequence`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/Traverse.scala):
`Optional` stops on `None`, `Result` stops on the first `Err`, and `List`
enumerates every combination in order. Raised callback errors still follow
`.raising[E]()`, separate from stored `Result` errors. Payload types, origins,
and move-only ownership are preserved.

Name the target family explicitly when you want a different policy—for example,
`.traverse[Accumulate](validate)` to gather every `List` of errors,
`.traverse[ValidationFamily[Policy]](validate)` for a custom combiner, or an
erased transformer layer. `Reader`, `State`, `Writer`, and `IO` recipes declare
their own families automatically (see
[effect-family inference](../reference/functions.md#inference-for-effect-recipes)),
and explicit family/callback bindings still work when you want them.

The same target inference works across the rest of the traversal family:

| Call | Result on success |
|---|---|
| `traverse_tap(effect)` | Run effects while keeping the original payloads |
| `filter_effect(predicate)` | Keep payloads whose effect returns `True` |
| `traverse_filter(transform)` | Transform into effectful `Optional`s, keeping present values |
| `flat_traverse(transform)` | Transform into effectful collections and flatten one inner level |
| `traverse_void(effect)` | Run effects and discard their successful payloads |
| `sequence_filter()`, `flat_sequence()`, `sequence_void()` | Apply the same policies to effects you already have |

See the
[complete traversal example](../reference/combinators.md#flatten-and-filter-effects).
Each method keeps its source shape, ownership, and error rules; name an
explicit target when you want validation, an erased transformer layer, or a
custom policy.

## Search with effects

`any_effect(predicate)`, `all_effect(predicate)`, `find_effect(predicate)`, and
`find_map_effect(transform)` also infer `Optional`, `Result`, `List`, and
declared effect recipes. The first three borrow each element; `find_map_effect`
consumes elements and returns an effect holding an `Optional` match:

<!-- example: docs/examples/inferred_queries.mojo -->

`any_effect` stops on the first `True`, `all_effect` stops on the first
`False`, and search methods stop at the first match. Absence or a stored error
in `Optional`/`Result` stops the query immediately too. If nothing matches, you
get an empty `Optional` inside the effect—so `.raise_on_err()` propagates any
stored `Result` error while leaving the `Optional` answer intact.

Pass `[Target]` explicitly to pick another `Monad` or an erased layer.
Declared `Reader`, `State`, `Writer`, and `IO` recipes infer their target
automatically, and native callback errors still follow `.raising[E]()`. See
[effectful queries and folds](../reference/functions.md#select-family-and-native-errors-before-callbacks)
for full source-consumption rules and explicit fold forms.

## Fold with effects

Use `.fold_effect(initial).run(step)` when each fold step returns an
`Optional`, `Result`, or `List`. Passing `initial` first fixes the accumulator
type before Mojo checks your callback, and your callback's return type gives
the effect family:

<!-- example: docs/examples/inferred_fold.mojo -->

`step` consumes the accumulator and one element, returning the next accumulator
of the same type inside the effect. On empty input, the fold returns `initial`
inside the effect without calling `step`. `Optional` and `Result` stop on
absence or a stored error, while native callback errors stay separate under
`.raising[E]()`.

Calling `.fold_effect(initial)` consumes the source and accumulator without
running any callback yet; `.run(step)` runs once, and dropping the bound stage
frees both inputs. Move-only accumulators and borrowed origins are preserved.
Pass `.fold_effect[Target](initial).run(step)` to choose a custom or deferred
`Monad` explicitly.

## Choose between effects with an effectful condition

When your `Bool` condition lives inside an effect—such as `Result[Bool, E]`—use
`.if_effect(on_true, on_false)` to run only the matching branch's factory:

<!-- example: docs/examples/effectful_reductions.mojo -->

`.any_effect[ResultFamily[String]](is_large)` checks `3`, `5`, and `8` in order
and stops at `8` with `Ok(True)`. `.if_effect(large, small)` then calls only
`large` and never touches `small`. Both branches are zero-argument factories
returning effects in the same family (`Result[String, String]` here). If the
condition itself holds an `Err`, both factories are skipped and that error
passes through. `.raise_on_err()` unwraps `"large value found"`.

The same program totals the list with `fold_effect` (`16`), checks every
element with `all_effect`, and shows a fold stopping at the first stored error:
on `[3, -1, 8]`, `checked_add` fails at `-1`, so `8` is never processed.

## Sum effectful values

Use `.sum_by_effect(transform)` when each item returns a numeric `Optional`,
`Result`, or `List`, and `.sum_effect()` when those numeric effects are already
in a collection. Both infer the effect family, numeric type, and SIMD width,
adding in a single pass with no intermediate list:

<!-- example: docs/examples/effectful_sums.mojo -->

Empty input returns `0` inside the effect. `Optional` stops on `None`, `Result`
stops on the first `Err`, and `List` enumerates sums in branch order. Addition
runs in source order (preserving floating-point rounding). Native callback
errors still use `.raising[E]()`, and `[Target]` lets you pick a custom or
deferred `Monad` (`Reader` and `State` defer pulls and callbacks until `run`).
Under the hood, these share the same fold as `fold_map_effect[Monoid]`.

## Combine effectful values

When you want a combining rule other than numeric addition, use
`.fold_map_effect[Monoid](transform)`. The `Monoid` provides the identity and
ordered combine operation, while your callback provides the `Optional`,
`Result`, or `List` effect—the same pattern as
[Cats' `foldMapM`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/Foldable.scala):

<!-- example: docs/examples/inferred_monoid_fold.mojo -->

`StringMonoid` joins strings, `ListMonoid[T]` joins lists, and you can plug in
any custom `Monoid`. Empty input returns the monoid's empty value inside the
effect without calling `transform`. `Optional` and `Result` stop on failure;
`List` preserves branch order. Pass `[Monoid, Target]` to pick a custom or
deferred effect explicitly.

If you already have a collection of effects, skip the transform and call
`.combine_all_effect[Monoid]()`:

<!-- example: docs/examples/combine_effects.mojo -->

It keeps the same target inference, identity, ordering, and failure rules
without forcing you to write a dummy callback. Existing eager effects are
already built before the call; explicitly chosen deferred effects still wait
until `run`. Pass `.combine_all_effect[Monoid, Target]()` for another `Monad`,
or use `.sum_effect()` when you just want numeric addition.

## Choose a constant or lazy default

Use `.get_or(value)` to unwrap an `Optional` or `Result` pipeline with a
default you already have: `.get_or(0)` needs no callback or type parameter, and
Mojo uses the payload type to convert literals (so `.get_or(0)` works for
`Float64` too). Both the pipeline and the default are consumed (an unused
default is destroyed), and the returned value keeps its exact type and origins.

<!-- example: docs/examples/value_defaults.mojo -->

Keep in mind that Mojo evaluates function arguments before calling the method,
so `get_or(compute_default())` runs `compute_default()` even when the value is
present. Pass the function itself to `get_or_else(compute_default)` whenever
the fallback is expensive or has side effects. `Result` exposes both methods
directly too.

## Finish an Optional with a lazy default

`.get_or_else(make_default)` unwraps a native `Optional` or `Result` pipeline
and calls `make_default` only when the value is missing (for `Optional`, a
present value moves straight out without calling the factory):

<!-- example: docs/examples/optional_default.mojo -->

This matches Cats `Option.getOrElse` with Mojo's zero-argument factory. The
factory must return the exact payload type including origins. Nested
`Optional`s stay nested: a present outer `Optional` holding an empty inner
`Optional` skips the default. Select custom closure errors with
`.raising[MyError]()`; owned library factories keep their declared errors and
are consumed (cleaned up even when skipped), while native captured factories
are borrowed.

## Map sequence elements

`pipeline(values^)` works directly on elements of a `List`, `Deque`,
`LinkedList`, or `NonEmptyList`. For an `Array`, call `.elements()` first
because Mojo can't extract its fixed length from a generic type parameter.
Everything else—container, element type, and array length—is inferred with no
family imports or annotations:

<!-- example: docs/examples/collection_families.mojo -->

The deque filters with `.filter(lambda x: x > 0)` to keep `42` (element type
from the deque, `Bool` from `filter`). On the array,
`.map(lambda (label) -> Int: label.byte_length())` converts each string to its
byte length while keeping the fixed array length. The named `text` function
works in both chains.

Calling `.elements()` just moves the array. `Array` mapping preserves its fixed
length; `Deque` and `LinkedList` also support `filter` and `filter_map`;
filtering a `NonEmptyList` returns a `List` because filtering can leave zero
elements. Any error selected with `.raising[MyError]()` stays active.

Until you call `.elements()`, `pipeline(array^)` treats the array as a single
whole value—just like a `Dict`, number, or custom struct (`Identity` family).
Use `pipeline(dictionary^).values()` to work over dictionary values and
`iterated(values^)` when you want lazy processing. Generic code can still name
a family explicitly, such as `pipeline[ArrayFamily[N]](values^)`.

<a id="forward-through-a-generic-function"></a>

## Reuse and generic code

Build reusable callables with `flow`, `compose`, and `partial`. You can pass a
named shared unary chain straight into multiple pipelines with no `.copy()` or
re-wrapping:

<!-- example: docs/examples/composition_reuse.mojo -->

`flow(add_one, double)` runs left to right; `compose(double, add_one)` runs
right to left. You can reuse one named chain across many pipelines. If a chain
returns an `Optional`, `Result`, or `List`, `traverse` and `then` infer that
effect family automatically while keeping their usual short-circuit and
ownership rules.

Two-stage chains mix plain functions and library callables directly:
`flow(add_one, partial(scale, 3))` adds one and triples the result, and
`compose(partial(scale, 3), add_one)` does the same in reverse order. You can
start a binary chain with plain `add` and pass it straight into `scan_left`—no
adapter needed.

Two methods let you grow an existing chain:

- **`.then(next)`** appends a stage to the end:
  `price^.then(display).then(excited)` runs nothing at construction time, then
  maps `1` to `"price=6!"` and `2` to `"price=9!"`. Appending to a `compose`
  chain still puts the new stage last.
- **`.compose(before)`** prepends a stage to the front:
  `rendered^.compose(add)` takes two numbers, adds them, and feeds the sum into
  the saved pricing and formatting chain, so `combined(2, 3)` returns
  `"price=18!"`.

Move a chain with `chain^` to transfer ownership into an operation. A deferred
operation borrows a shared chain until it executes or is dropped; mutable and
consuming-only chains always require ownership and aren't shared implicitly.

Unary `partial` values reuse the same way: bind the leading arguments once,
then pass the `partial` by name to as many pipelines as you like. Passing the
`partial` doesn't copy its stored arguments (each invocation copies them as
`partial` specifies). See the
[partial application example](../reference/functions.md#bind-leading-arguments-with-partial)
for reusable multipliers and predicates; named partials also work directly in
`.filter`, `.filter_not`, `.tap_each`, `.pair_with`, `.ensure`, and `.fold`,
borrowing each payload during the call.

A saved `as_unary` adapter follows the same rule: reuse it by name or move it
with `callback^` (see the [native callback example](../reference/callables.md)).
Plain functions and closures need no adapter for `Pipeline`.

If you're writing a wrapper function generic over a family, forward its public
operation contract as shown in the
[wrapper guide](../guides/generic-wrappers.md)—ordinary fluent pipelines never
need that boilerplate.

Finally, `pipe(value, first, second, ...)` applies up to 8 plain functions in
one expression (see
[other pipeline entry points](../reference/functions.md#other-pipeline-entry-points)).
Reach for `pipeline` whenever you want closures, container operations, or
longer chains.

Next, learn how [2. Folds and lazy iteration](iteration.md) processes streams
without allocating intermediate collections.
