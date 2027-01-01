# 5. Results and recovery

`Result[T, E]` models a computation that can finish in one of two ways: `Ok[T]`
when it succeeds, or `Err[E]` when it hits a domain failure. Unlike exceptions,
`Result` puts error handling in the type signature so the compiler checks that
you handle both branches. Use `map` to transform a success value, and
`flat_map` to chain steps that can fail too.

Stored `Result` failures and native `raises` exceptions stay completely
separate. If a native callback raises, that exception propagates straight out;
when you *want* to catch an immediate raising call into a `Result`, use
`Capture[E]`.

## Construct a Result with one type argument

Call `ok[ErrorType](value)` to infer the success type from `value`, or
`err[ValueType](error)` to infer the error type from `error`. Each builds a
complete `Result` and consumes its payload. Like
[Cats' `asRight` and `asLeft`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/syntax/either.scala#L473),
you only name the side Mojo can't infer on its own.

<!-- example: docs/examples/result_constructors.mojo -->

Both factories produce `Result[Int, String]` in that example and feed straight
into `pipeline`. Literals, move-only values, and borrowed origins keep their
native types. You always name the missing side explicitly—the factories never
guess a default type.

When a function already declares `-> Result[T, E]`, returning `Ok(value)` or
`Err(error)` is still shorter: the uppercase constructors build one branch
while the lowercase factories give you a full `Result` immediately.

## Turn optional input into a Result

Use `pipeline(optional^).to_result(make_error)` when an empty `Optional` should
become a stored error. A present value becomes `Ok`; `None` calls your
zero-argument factory and wraps its error in `Err`. Both payload and error
types are inferred, so later `Result` steps need no type annotations:

<!-- example: docs/examples/optional_result.mojo -->

This matches [Cats OptionT's `toRight`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/data/OptionT.scala#L495),
named `to_result` for this library's `Result` type. Pass the factory itself so
the error is built only when `optional` is empty. Call `.to_optional()` to go
the other way (discarding any stored error), or `.swap()` to flip the branches.

Both the `Optional` and any owned library factory are consumed (including
cleaning up a skipped factory). Native captured factories are borrowed and stay
reusable. Move-only payloads, error values, and borrowed origins are preserved.
If the factory raises a native error, it propagates unchanged rather than
becoming an `Err`. Select custom closure errors with `.raising[MyError]()`
before converting, and that error selection stays active for later steps.

## Finish with a value

When you're ready to unwrap a `Result` back into a plain value, pick the
terminal that fits your fallback:

- `get_or(value)` uses a default you already have in hand.
- `get_or_else(make_default)` calls a zero-argument factory only on `Err`.
- `value_or(on_err)` builds the fallback from the stored error.
- `to_optional()` drops the error and keeps only the success in Mojo's native
  `Optional`.
- `raise_on_err()` returns the success value or raises the stored error as a
  native exception.

<!-- example: docs/examples/result_values.mojo -->

All of these finish a `pipeline` directly—you don't need `.get()` or manual
unwrapping. Each consumes its `Result`, so move named locals with `result^`.
Move-only payloads work without copying. A skipped library callback is
destroyed; native callbacks and named shared factories stay borrowed and
reusable.

If you want to format or collapse *both* branches into a single type, finish
with `.fold(describe, describe_error)`. Each handler borrows its payload, and
the pipeline frees that payload once the handler returns—so you can format
either branch into a `String` without copying errors or writing `var`
parameters. Use `fold_owned` when a handler needs to consume or return its
payload. Both pipeline terminals consume the `Result`; call direct
`result.fold(...)` if you want to keep the original `Result` around.

These methods match
[Cats Either's `valueOr`, `getOrElse`, and `toOption`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/syntax/either.scala),
using snake_case and an explicit zero-argument factory for lazy defaults. For
constants, `get_or(0)` skips the factory (it consumes the default even on `Ok`
and destroys it if unused; see the
[eager and lazy default example](pipelines.md#choose-a-constant-or-lazy-default)).
Your fallback must return the exact type `T` including origins—no implicit
widening. Unlike `recover`, `value_or` returns `T` instead of `Result[T, E]`.
`raise_on_err()` matches
[Cats EitherT's `rethrowT`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/data/EitherT.scala#L251)
using Mojo's native `raises`: it raises the stored `E` independently of the
pipeline's callback error type, and a stored `Never` keeps extraction pure.

If a fallback callback raises a native error, it propagates unchanged. Plain
functions announce their own error type, and non-raising closures (or closures
raising `Error` or `Never`) work directly. For a closure raising a custom
error, select it first: `pipeline(result^).raising[MyError]().get_or_else(factory)`
or `.value_or(handler)`. That selection is independent of the stored `E` and
gives clearer compiler errors when callback types don't line up. Library
callables carry their own declared error automatically.

## Replace or discard a successful value

Call `result^.fill(value)` to swap out an `Ok` payload, or `result^.void()` to
keep only the pass/fail outcome. In the example above, `fill` replaces a count
with `"accepted"`, while `void` turns a successful count into `Ok(None)` and
keeps `"negative count"` untouched on failure. Neither needs a `Pipeline` or a
callback.

These correspond to
[Cats `Functor.as` and `Functor.void`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/Functor.scala).
Across `fp_mojo`, replacement is always named `fill`. It infers the new type
and returns `Result[U, E]`; `void` returns `Result[NoneType, E]`. Both consume
the `Result` without raising a stored error.

Remember that Mojo evaluates `value` before calling `fill`, even on `Err`: it
moves into `Ok` without copying or gets destroyed on `Err`. Move-only values
and borrowed origins work cleanly. Use `map` when you only want to compute the
replacement on `Ok`. Both `pipeline(result^).fill(value)` and `.void()` work on
pipelines too.

## Work with the error as a value

`swap()` flips the two cases: `Ok(value)` becomes `Err(value)` and `Err(error)`
becomes `Ok(error)`, turning `Result[T, E]` into `Result[E, T]` (like
[Cats EitherT's `swap`](https://github.com/typelevel/cats/blob/main/core/src/main/scala/cats/data/EitherT.scala#L104)).

Call `.swap().to_optional()` when you only want the error, or
`.swap().map(transform).swap()` to apply success-side helpers to the error
channel (for a single error transform, `map_err` is shorter). Swapping twice
restores the original branch and type. Payloads move without copies, including
move-only values and borrowed origins.

On a pipeline, `pipeline(result^).swap()` switches the active `Result` family
so subsequent `map` and `flat_map` calls operate on the former error channel.
Your native error selection stays intact, and `swap` never raises a stored
error.

## Transform only the active branch

<!-- example: docs/examples/results.mojo -->

`positive(21)` returns `Ok(21)`, and `map(twice)` turns it into `Ok(42)`.
`positive(-1)` returns `Err`, so `twice` never runs. `fold` borrows whichever
payload is active and calls `success` or `failure`, producing `"ok: 42"` and
`"domain: expected a positive value"`.

`positive` returns `Ok(value)` or `Err(...)` directly, converting to the
declared `Checked` alias. `map` consumes its `Result`, so move named locals
with `value^.map(callback)` (temporaries like `positive(...)` move on their
own). Returning a different type produces `Result[U, E]`, while an `Err` passes
through untouched.

You can chain transformations so each step runs only on the branch it handles:

- `flat_map` sequences another step that returns a `Result` with the same
  stored error type.
- `map_err` transforms the error payload.
- `or_else` recovers from an `Err` with another `Result`.

Generic code over algebra families reaches the same operations via
`map[ResultFamily[E]]`.

## Compose validation and recovery

Use `ensure` to validate a success value, `flat_tap` to run a fallible side
check while keeping that value, `tap_err` to log or inspect a failure, and
`recover` to turn a stored error back into a success without wrapping `Ok` by
hand:

<!-- example: docs/examples/result_combinators.mojo -->

For `4`, the predicate passes and `double` yields `8`. `record` prints `8` and
returns `Ok(9)`, while `flat_tap` keeps `8`. For `-2`, `invalid` builds the
error, both success callbacks are skipped, and `log_error` prints the failure
before `fallback` recovers it as `0`.

Every method here consumes the `Result` and runs immediately. Because `ensure`,
`flat_tap`, `flat_pair_with`, and `tap_err` borrow the payload for your
callback, the original value stays ready to move onward—move-only types need no
copies. `recover` moves the error into your callback and returns `Result[T, E]`,
keeping both declared types. Native callback exceptions propagate straight out
instead of turning into stored errors.

When the next step doesn't need the previous value, use
`followed_by(make_next)` to keep the next result or `before(make_next)` to keep
the previous success. Pass the factory itself so it runs only on `Ok`. Use
`flat_pair_with(project)` to keep both the original and projected successes in
a tuple. Any `Err` returned by these callbacks becomes the final `Err`.

Notice how the example starts with `pipeline(ok[String](value))`: `value` sets
the success type, and `String` sets the stored error type for the whole chain.
`raise_on_err()` unwraps the final `Int` or raises any leftover stored error;
reach for `.get()` only when you want the complete `Result` value back.

Pass native callbacks directly. If a capturing closure raises a custom native
error, add `.raising[MyError]()` ahead of it (completely independent of the
stored `String` error). Direct `Result` methods offer the exact same operations
when you don't need a pipeline.

## Recover selected errors

Use `recover_if(predicate, recover)` when only certain stored errors have a
fallback value, or `or_else_if(predicate, recover)` when recovery itself can
return an `Err`. Both predicates borrow the error; if the predicate returns
`True`, recovery takes ownership of the error. Unmatched errors pass through
untouched, and `Ok` skips both callbacks.

<!-- example: docs/examples/selective_recovery.mojo -->

Here, `retry` recovers to `42`, `missing` recovers to `0`, and `fatal` stays an
error. Each observer runs ahead of its predicate, and once recovery succeeds,
later error handlers are skipped.

`flat_tap_err` runs an observer returning `Result[U, E]`: if the observer
returns `Ok`, `U` is discarded and the original error stays; if the observer
returns `Err`, the observer's error replaces the original one so logging or
audit failures can participate in the chain. All three methods keep both `T`
and `E` fixed—in particular, `or_else_if` can't change `E` because unmatched
errors still need to fit in the return type. For reusable thresholds, matching
rules, or observers, bind leading arguments with `partial`. The same named
`partial` works in pipelines and direct `Result` methods with no wrapper lambda
needed (see [reusable Result handlers](../reference/data.md#reuse-result-predicates-and-observers)).

Native raised errors propagate unchanged, including errors raised by predicates.

The pipeline starts with `err[Int](message)` to name the missing success type
once, and finishes with `.fold_owned(success, failure)` to render either branch
as a `String`. `fold_owned` consumes the `Result`, moves its active payload
into the matching handler (success first, error second), and returns that
handler's result—no `.get()`, manual unpacking, or extra type annotations.

Native handlers are borrowed and named shared Kleisli chains stay reusable.
Other owned library handlers are consumed (even the skipped one) using their
declared shared, mutable, or consuming receiver mode. Return types and raised
errors keep their exact types and origins. Select a custom native closure error
with `.raising[E]()` before folding; library handlers carry their own error
type.

## Compose either outcome

When you want to handle both branches in one step:

- `map_both(on_ok, on_err)` maps the success to `U` or the error to `V`,
  returning `Result[U, V]`.
- `redeem(on_ok, on_err)` turns either branch into the same success type `U`,
  wrapped in `Ok`.
- `redeem_with(on_ok, on_err)` runs a handler returning a `Result[U, V]` for
  whichever branch was active, letting you change both success and error types.

Arguments always go `(on_ok, on_err)`, matching `fold_owned`. Each method
consumes the `Result` and runs only the handler for its original branch—an
`Err` returned by `on_ok` never triggers `on_err`. Native raised errors still
propagate unchanged.

<!-- example: docs/examples/result_outcomes.mojo -->

The first input keeps its invoice; the missing invoice falls back to a default;
the fatal error turns into a readable failure message. `redeem` wraps all three
final messages in `Ok` (use `fold_owned` instead when you want the unwrapped
value right away).

`attempt_tap(audit)` borrows the whole `Result` once regardless of branch. If
`audit` returns `Ok`, its payload is discarded and the original outcome is
kept; if `audit` returns `Err`, that error replaces the original outcome.
Because an original error may survive, `audit` must use the same stored error
type (including origins). Move-only payloads and consuming library observers
need no copies.

You pass these native handlers directly, and their return types determine the
next `Result` types. `raise_on_err()` finishes the example with its `String`.
You only need `kleisli` when you want to compose and reuse a multi-step
callback—not for a single function. See
[function composition](../reference/functions.md) for reusable chains,
[Generic wrappers](../guides/generic-wrappers.md) for generic forwarding, and
[Support and limitations](../guides/status.md) for compiler boundaries.

## Keep raised errors raised

`may_raise` declares `raises String` and raises on `21`. Calling
`positive(21).map(may_raise)` lets that exception jump straight to the `except`
block and print `raised: callback failed`—even though the `Result` also uses
`String` for its stored error, raised exceptions never silently become `Err`.

To convert an exception into a `Result` explicitly, call
`Capture[String].args(21).run(may_raise)`. That catches `"callback failed"`
into `Err("callback failed")`. Going the other way, `raise_on_err` consumes a
`Result` and raises its stored error. Together, they give you clean, explicit
boundaries between values and exceptions.

## Bind arguments before the callback

For a zero-argument callback, call `Capture().run(callback)` or
`Capture[Failure]().run(callback)` (or the equivalent empty bundle
`Capture.args().run(callback)`). Constructing `Capture[E]()` pins down the
error type before matching the callback. Save `var capture = Capture[E]()` if
you want to reuse direct `run` or `stateful` calls—the context stays reusable
even after a failure. When you're binding arguments, use the type-level
factories like `Capture[E].args(...)` directly without creating an instance.

`Capture[E]` picks the native error type up front:

- `args(...)` binds 0 to 8 owned arguments in one call.
- `borrow`, `mutable`, and `take` bind individual arguments with their exact
  native conventions.
- `run(callback)` borrows `callback` and runs it once.

Pure and `raises Never` callbacks always return `Result[R, Never]`, even under
a context selecting another error type. Closures raise the selected error
(`Error` by default). Under `Capture()`, a raising plain function keeps its own
error type—so `Capture().run(parse)` returns `Result[Int, ParseError]`—while a
context naming a specific error requires plain functions to match it.

In the example below, `Capture.args(7).kwargs(factor=3).run(scale)` binds `7`
and `factor=3` (expanding a typed dictionary with `kwargs(**options^)` works
too). For a mutating call,
`Capture[String].mutable(balance).take(amount).run(debit)` borrows `balance`
mutably and moves `amount`—and any changes made to `balance` stay visible even
if `debit` raises.

<!-- example: docs/examples/capture_native.mojo -->

A pending bundle owns its moved arguments and keyword values and tracks the
origins of borrowed arguments. Moving the bundle transfers that ownership, and
dropping it unused frees its owned arguments without calling anything. Each
bundle runs once; conflicting borrows and use-after-consume are caught at
compile time.

For an ordinary consuming function, pass all arguments together in `args(...)`—
types and positions are inferred, including move-only values—or chain
`.take(value^)` up to 8 arguments with no wrapper closure needed:

<!-- example: docs/examples/capture_arguments.mojo -->

Here, `invoice` takes four arguments and returns either a receipt or the exact
`String` it raised, and `value_or(explain)` renders either outcome as a plain
`String`. Nothing runs while you're binding arguments; `run` executes the call.

The purchase call mixes three conventions—mutable access to `balance`, shared
access to `price`, and ownership of the item name—followed by keyword fees. If
the callback raises mid-way, changes already written to `balance` are not
rolled back.

A few limits to know up front:

- Mixed `borrow`/`mutable` bundles take up to 3 positional arguments, and a
  homogeneous keyword pack can follow at most 3 positional arguments.
- An empty keyword pack needs `kwargs[K=Int]()` or a typed dictionary so Mojo
  knows the value type `K`.
- Fixed named parameters, omitted defaults, or more arguments belong in a
  zero-argument closure or a `OnceThunk`.
- Capturing a function that returns a `Result` nests it inside `Ok`—capture
  doesn't flatten stored errors.

For stateful repeated calls through a plain `def(mut State, var Input)`
function, use `Capture().stateful(step, state^)`: `run(value^)` captures each
call, `state()` borrows the state, and `into_state()` consumes the owner. Pure
and `raises Never` steps keep `Never` even under another context error. This
gives you mutable owned state without writing a custom callable struct or
mutating through a closure capture.

Stored native function pointers work with both argument bundles and stateful
owners—keeping native register/memory calling conventions with no callback type
annotations needed. A stateful owner stores its pointer by value, so
reassigning the original variable doesn't change it. Generic wrappers with
symbolic native signatures work too. Note one Mojo quirk: for a stored pointer
taking a homogeneous keyword pack, its explicit pointer type must name the pack
`kwargs` (for example, `def(var **kwargs: Int) thin -> Int`), even if the
function declaration itself uses a different name. Direct function calls and
captured callbacks keep their original keyword spelling.

`Capture` replaces the older `attempt` functions, convention selectors, and
borrowed adapters; see the
[convention table](../reference/data.md#select-a-native-argument-convention) to
map any callback signature to its binding.

## Aggregate a sequence

`collect_results` walks a sequence of `Result` values in order. If every entry
is `Ok`, you get `Ok(List[T])`. At the first `Err`, it stops immediately
without pulling any more inputs, returns that error, and drops the collected
prefix and source cleanly. The [configuration processor](application.md) uses
this to separate parsing from validation.

## Generic transaction helpers

`submit` and `transaction` are generic helpers that keep the callback's exact
success and error types. After both return, you hold the `Result` and decide
how to handle it.

<!-- example: docs/examples/attempt_generic.mojo -->

The balance starts at `10`. The first debit takes `6` plus `fee=1`, leaves the
balance at `3`, and returns `"3"`. The second takes `5`, leaves the balance at
`-2`, and returns `Declined(-2)`—catching the error never rolls back the debit.
Both calls reuse the same callback once each and forward the keyword options
through both helpers. Inside the inner helper,
`Capture[X].mutable(state).take(payment^)` forwards the dictionary via
`kwargs(**options^)` before calling `run`, and the second call shows an empty
keyword pack.

## Generic transformations

`mapped` and `forwarded` consume a `Result` and borrow the same reusable
callback, forwarding the native error type `X` explicitly so you can chain
success transforms, error translations, or recovery.

<!-- example: docs/examples/result_transform_generic.mojo -->

The three inputs produce `accepted`, `notice 107`, and `raised 90`:

- `Ok(6)` becomes `12` through `process`, and `accepted` returns
  `Ok("accepted")`.
- `Err(Domain(7))` skips `process` and `accepted`; `map_err(explain)` turns it
  into `Notice(107)`, and `or_else(recover)` recovers it.
- `Ok(-1)` causes `process` to raise `ProcessingFailure(90)`, which exits the
  chain straight to `except`—`map_err` and `or_else` never see it.

The counter ends at `2` because only the two `Ok` inputs ran `process`. The
unchanged branch types in `flat_map` and `or_else` are fixed by their native
callback signatures.

Next, store and reuse native callbacks, wrap stateful native functions with
`Capture.stateful`, and compose effect chains in
[6. Reusable callables, Capture, and Kleisli](callables.md). For every
operation's exact ownership mode and error signature, see
[fp.data](../reference/data.md).
