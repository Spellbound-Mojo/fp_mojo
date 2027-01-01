# fp.functions

Fluent eager pipelines (`pipeline`), concise left-to-right application (`pipe`),
reusable function composition (`flow`, `compose`, `kleisli`), and positional
partial application (`partial`). Start with the
[Eager pipelines tutorial](../tutorial/pipelines.md) if you are new to these APIs.

```text
from fp.functions import (
    pipeline, pipe, flow, compose, partial, kleisli,
    flip, identity, first, second, split, merge, tupled, untupled,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Chain eager stages over a value, container, or effect** | [`pipeline`](#pipeline), [`Pipeline`](#Pipeline) (`.then`, `.map`, `.filter`, `.flat_map`, `.get`) |
| **Transform `Dict` / `StringDict` values keeping keys & order** | `pipeline(d^).values()` |
| **Pass a value through 2–8 plain functions in one call** | [`pipe`](#pipe) |
| **Build a reusable function chain (L→R or R→L)** | [`flow`](#flow), [`compose`](#compose), [`Composition`](#Composition) |
| **Bind leading positional arguments of a plain function** | [`partial`](#partial), [`Partial`](#Partial) |
| **Compose functions returning effects (`Result`, `Optional`, `Reader`, …)** | [`kleisli`](#kleisli), [`Kleisli`](#Kleisli) |
| **Handle stored errors & recovery on a `Pipeline`** | [`Pipeline.map_err`](#Pipeline.map_err), [`Pipeline.recover`](#Pipeline.recover), [`Pipeline.or_else`](#Pipeline.or_else), [`Pipeline.ensure`](#Pipeline.ensure), [`Pipeline.redeem`](#Pipeline.redeem) |
| **Finish a `Result`, `Optional`, or collection pipeline** | [`Pipeline.fold`](#Pipeline.fold), [`Pipeline.get_or`](#Pipeline.get_or), [`Pipeline.get_or_else`](#Pipeline.get_or_else), [`Pipeline.value_or`](#Pipeline.value_or), [`Pipeline.raise_on_err`](#Pipeline.raise_on_err) |
| **Adapt pair, tuple, or argument order signatures** | [`flip`](#flip), [`first`](#first), [`second`](#second), [`split`](#split), [`merge`](#merge), [`tupled`](#tupled), [`untupled`](#untupled) |

## Family and error selection { #select-family-and-native-errors-before-callbacks }

`pipeline(value)` selects the right family automatically:

| Input value | Selected family | What `.map(f)` does |
|---|---|---|
| `List`, `Optional`, `Result`, `Deque`, `LinkedList`, `NonEmptyList` | Element family | Transforms payloads inside the container |
| `Reader`, `State`, `Writer`, `IO` recipe | Declared effect family | Keeps execution deferred until `.run(...)` / `.run_io()` |
| `Array` | `Identity` until `.elements()` | Call `pipeline(arr^).elements().map(f)` for element mapping |
| `Dict` / `StringDict` | `Identity` (or `.values()`) | `pipeline(d^).values()` maps values keeping keys & order |
| Any other struct or scalar | `IdentityFamily` | Applies `f` once to the whole value |

- **List literals:** Pass the element type explicitly: `pipeline[List[Int]]([1, 2, 3])`.
  Use `.then(f)` to transform the whole container and `.get()` to unwrap.
- **Native errors (`.raising[E]()`):** Raising plain functions infer their own
  error type automatically; call `.raising[MyError]()` once before the first
  raising **closure**. Stored `Result.Err` values stay separate from raised errors.
- **Lambda annotations:** Non-capturing `filter`/`filter_not` infer both types
  (`lambda x: x > 0`); mappers declare their return type (`lambda (x) -> Int: x * x`).
  See [choosing lambda annotations](../start/ownership.md#choosing-lambda-annotations).
- <span id="inference-for-effect-recipes" class="api-anchor"></span>**Effect recipes:** `pipeline(recipe)`
  keeps `Reader`, `State`, `Writer`, and `IO` deferred; finish with `.run(env)`,
  `.run(s)` / `.run_value(s)` / `.run_state(s)`, `.run()` / `.run_value()` / `.run_log()`,
  or `.run_io()`. Pass `pipeline[Family](value)` explicitly when selecting a
  non-default policy (`ValidationFamily`, `ResultT[Reader[Env], E]`).
- **Error mapping & recovery:** `map_err`, `map_both`, `recover`, `or_else`,
  `recover_if`, `or_else_if`, `tap_err`, `flat_tap_err`, `ensure`, `redeem`,
  `redeem_with`, `attempt`, and `attempt_tap` all honor the selected family.
- **Value terminals:** The two-callback `Result` `fold` and `get_or`,
  `get_or_else`, `value_or`, `raise_on_err`, `to_optional` unwrap a value directly;
  single-consumer collection `fold(consumer)` stays in the pipeline until `.get()`.
- **Reusable chains & partial application:** `flow`/`compose` compose ordinary
  functions; `kleisli[Family](f).then(g)` composes effect-returning functions
  and can be borrowed by name across `Pipeline`, `Iter`, and `Result`;
  `partial(fn, args...)` binds up to 8 leading positional arguments of a plain
  function (use a closure for keywords or `mut`/`var` remaining parameters).

## Runnable examples

### Handle checkout errors { #handle-checkout-errors }

`checkout` keeps invalid amounts as stored `String` errors while offline
transport calls raise `WorkflowTransportFailure`; `raise_on_err()` lets one
`try` block handle both cleanly. See also
[1. Eager pipelines](../tutorial/pipelines.md) (`chained_pipeline.mojo`)
<span id="chain-ten-stages-with-pipeline" class="api-anchor"></span>.

<!-- example: docs/examples/selected_workflow.mojo -->

### Compose effectful functions with `kleisli` { #compose-effectful-functions }

<!-- example: docs/examples/kleisli.mojo -->

<details class="api-examples" id="transform-dictionary-values-in-place" markdown="1">
<summary>More examples: Dict values, effect recipes, partial, and <code>pipe</code> (5 programs)</summary>

**Selected pipeline & effect recipes:**

<!-- example: docs/examples/selected_pipeline.mojo -->

**Transform dictionary values in place:**

<!-- example: docs/examples/dictionary_values.mojo -->

<span id="bind-leading-arguments-with-partial" class="api-anchor"></span>**Bind leading arguments with `partial`:**

<!-- example: docs/examples/partial.mojo -->

<span id="other-pipeline-entry-points" class="api-anchor"></span>**Immediate `pipe` and generic forwarding:**

<!-- example: docs/examples/callable_pipeline.mojo -->

<!-- example: docs/examples/callable_pipeline_generic.mojo -->

</details>

<details class="api-examples" id="selected-error-mapping-recovery-and-observation" markdown="1">
<summary>More examples: selected error mapping, recovery, and outcome observation (8 programs)</summary>

<!-- example: docs/examples/selected_error_mapping.mojo -->

<!-- example: docs/examples/selected_recovery.mojo -->

<!-- example: docs/examples/selected_error_observation.mojo -->

<!-- example: docs/examples/mapping_error_observation.mojo -->

<!-- example: docs/examples/selected_conditional_recovery.mojo -->

<!-- example: docs/examples/selected_validation_workflow.mojo -->

<!-- example: docs/examples/selected_outcomes.mojo -->

<!-- example: docs/examples/selected_outcome_observation.mojo -->

</details>

For generic wrappers over `Pipeline` operations (`OrElseContract`,
`RedeemContract`, `RedeemWithContract`), see
[Generic wrappers](../guides/generic-wrappers.md).

<!-- api: functions -->
