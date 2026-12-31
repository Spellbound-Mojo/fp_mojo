# fp.functions

`fp.functions` gives you fluent eager pipelines (`pipeline`), concise left-to-right
application (`pipe`), reusable function composition (`flow`, `compose`, `kleisli`),
and partial application (`partial`).

```text
from fp.functions import (
    pipeline, pipeline_values, pipe, flow, compose, partial, kleisli,
    flip, identity, first, second, split, merge, tupled, untupled,
)
```

Start with the [Eager pipelines tutorial](../tutorial/pipelines.md) for a
hands-on introduction, and see [Choose a callback form](../start/ownership.md#choose-a-callback-form)
for when to pass a function, closure, `partial`, `flow`, or `kleisli`.

## Quick lookup

| What you want to do | Use |
|---|---|
| Chain any number of eager stages over a value, container, or effect | [`pipeline`](#pipeline), [`Pipeline`](#Pipeline) |
| Transform values of a `Dict` or `StringDict` while keeping keys & order | [`pipeline_values`](#pipeline_values) |
| Pass a value through 2 to 8 plain functions in one expression | [`pipe`](#pipe) |
| Build a reusable function chain (left-to-right or right-to-left) | [`flow`](#flow), [`compose`](#compose) |
| Bind leading positional arguments of a plain function | [`partial`](#partial) |
| Compose functions that return effects (`Result`, `Optional`, `List`, `Reader`, …) | [`kleisli`](#kleisli) |
| Transform pair elements or adapt tuple/binary signatures | [Adapting & combining functions](#api-adapting-combining-functions) |
| Run an [ordered fold](../tutorial/iteration.md#get-several-answers-from-one-stream) over a collection | [`Pipeline.fold(consumer)`](#Pipeline.fold) followed by `.get()` |
| Finish a `Result` or `Optional` pipeline into a plain value | [`Pipeline.fold`](#Pipeline.fold), [`Pipeline.get_or`](#Pipeline.get_or), [`Pipeline.get_or_else`](#Pipeline.get_or_else), [`Pipeline.value_or`](#Pipeline.value_or), [`Pipeline.raise_on_err`](#Pipeline.raise_on_err) |

## Select family and native errors before callbacks { #select-family-and-native-errors-before-callbacks }

`pipeline(value)` automatically picks the right family for your value:

| Input value | Selected family | What `.map(f)` does |
|---|---|---|
| `List`, `Optional`, `Result`, `Deque`, `LinkedList`, `NonEmptyList` | Its element family | Transforms payloads inside the container |
| `Reader`, `State`, `Writer`, `IO` recipe | Its declared effect family | Defers the transformation inside the recipe |
| `Array` | `Identity` until `.elements()` | Call `pipeline(arr^).elements().map(f)` for element mapping |
| `Dict` / `StringDict` | `Identity` (or `pipeline_values(d^)`) | `pipeline_values` maps values while preserving keys & insertion order |
| Any other struct or scalar | `IdentityFamily` | Applies `f` once to the whole value |

For list literals, give the element type explicitly:
`pipeline[List[Int]]([1, 2, 3])` or `pipeline[List[Int]]([])`. Use `.then(f)`
whenever you want to transform the entire container or switch families, and
`.get()` to unwrap the final carrier.

For a `List[Int]`, `pipeline(xs^).filter(lambda x: x > 0).get()` keeps
positive values. Use `filter_not` with the same predicate to keep zero and
negative values. Mojo infers both types for a noncapturing, non-raising
predicate. If you capture a threshold, write
`.filter(lambda (x: Int) {imm k} -> Bool: x > k)`. See
[eager lambda inference](../architecture/mojo-13.md#phase-2-eager-pipelines)
for examples and limits.

**Native errors (`.raising[E]()`):** A raising plain function selects its own
error type automatically when none is selected yet. Before passing a raising
**closure**, call `.raising[MyError]()` once at the start of the chain—later
stages inherit that error type without affecting stored `Result.Err` values.

### Inference for effect recipes { #inference-for-effect-recipes }

`pipeline(recipe)` recognizes `Reader`, `State`, `Writer`, and `IO` recipes
without repeating their family on every `.map` or `.flat_map`. Selection does
not run a deferred recipe—finish with `.run(env)` for `Reader`, `.run(state)`
/ `.run_value(state)` / `.run_state(state)` for `State`, `.run()` /
`.run_value()` / `.run_log()` for `Writer`, or `.run_io()` for `IO`. When a
transformer shares its base's storage (such as `ResultT[Reader[Env], E]`) or
when you want error accumulation (`ValidationFamily`), pass the family
explicitly: `pipeline[Family](value)`.

<!-- example: docs/examples/selected_pipeline.mojo -->

### Transform dictionary values in place

`pipeline_values(dict^)` maps, filters, and folds dictionary values while
keeping keys, key order, and hasher intact (even for move-only keys and values):

<!-- example: docs/examples/dictionary_values.mojo -->

## Chain stages and combine workflows { #chain-ten-stages-with-pipeline }

`pipeline(...).then(...)` chains any number of plain functions, capturing
closures, and `partial`s with no stage limit:

<!-- example: docs/examples/chained_pipeline.mojo -->

### Handle checkout errors

`checkout` adds shipping and tax to a valid order. It returns an invalid
amount as a stored `String` error. An offline service raises
`WorkflowTransportFailure` directly.

<!-- example: docs/examples/selected_workflow.mojo -->

In `checkout_text`, the call to `raise_on_err()` raises the stored
validation error. The `except String as message` handler returns that
message for display. The `except WorkflowTransportFailure as failure`
handler raises the status code so the caller can handle a service outage.
A valid order reaches neither handler and returns `"total: 34"`.

## Selected error mapping, recovery, and observation

All error-handling methods on `Pipeline` honor the selected family—including
`Result`, `ValidationFamily`, and deferred transformers like `ResultT` and
`ReaderT`:

- **Map errors (`map_err`, `map_both`):** Change the stored error type or map
  both branches at once. `Result` infers the new `ResultFamily`; `Validation`
  uses `Target=ValidationFamily[...]` when the error type changes.
- **Recover (`recover`, `or_else` / `handle_error_with`, `recover_if`, `or_else_if`, `attempt`):**
  Replace a stored error with a value or fallback effect, conditionally or
  unconditionally, or materialize it with `.attempt()`.
- **Observe & validate (`tap_err`, `flat_tap_err`, `ensure`, `redeem`, `redeem_with`, `attempt_tap`):**
  Inspect errors or complete outcomes without losing stored failures, validate
  successes with `ensure`, or fold both outcomes back into the family with
  `redeem` / `redeem_with`.
- **Value terminals (`fold`, `fold_owned`, `value_or`, `get_or`, `get_or_else`, `raise_on_err`, `to_optional`):**
  The two-callback `Result` fold extracts a value directly. The
  single-consumer fold over a collection returns a pipeline.
  Other value terminals also extract a value directly. See
  [Finish with a value](../tutorial/results.md#finish-with-a-value),
  [Optional input to Result](../tutorial/results.md#turn-optional-input-into-a-result),
  and [Optional defaults](../tutorial/pipelines.md#choose-a-constant-or-lazy-default).

<!-- example: docs/examples/selected_error_mapping.mojo -->

<!-- example: docs/examples/selected_recovery.mojo -->

<!-- example: docs/examples/selected_error_observation.mojo -->

<!-- example: docs/examples/mapping_error_observation.mojo -->

<!-- example: docs/examples/selected_conditional_recovery.mojo -->

<!-- example: docs/examples/selected_validation_workflow.mojo -->

<!-- example: docs/examples/selected_outcomes.mojo -->

<!-- example: docs/examples/selected_outcome_observation.mojo -->

## Bind leading arguments with partial { #bind-leading-arguments-with-partial }

`partial(fn, arg1, ...)` binds a positional prefix of up to 8 arguments of a
plain function, copying bound arguments on construction and on each call. Use a
native closure when you need keyword arguments or reordered parameters:

<!-- example: docs/examples/partial.mojo -->

## Compose functions and effectful chains { #compose-effectful-functions }

- `flow(f1, f2, ...)` runs left to right; `compose(f2, f1)` runs right to left.
  Extend an existing chain with `.then(next)` or prepend with `.compose(before)`.
- `first`, `second`, `split`, `merge`, `tupled`, and `untupled` adapt pair and
  binary signatures cleanly without boilerplate lambdas.
- `kleisli[Family](parse).then(validate).map(render)` builds a reusable
  effectful chain that can be passed by name directly into `Pipeline`, `Iter`,
  and `Result` methods (borrowed without copying captures; pass `chain^` to move):

<!-- example: docs/examples/kleisli.mojo -->

## Other pipeline entry points { #other-pipeline-entry-points }

For compact single-expression calls with up to 8 plain functions (or
`as_unary`-wrapped callables), `pipe(value, f1, f2, ...)` runs immediately
without `.get()`. Reusable generic helpers can forward library callables
directly through `Pipeline`:

<!-- example: docs/examples/callable_pipeline.mojo -->

<!-- example: docs/examples/callable_pipeline_generic.mojo -->

For writing generic wrappers over `Pipeline` operations (`OrElseContract`,
`RedeemContract`, `RedeemWithContract`, and `fp.algebra.contracts`), see the
[Generic wrappers guide](../guides/generic-wrappers.md).

<!-- api: functions -->
