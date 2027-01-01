# 13. Reader, State and Writer

Passing configuration structs through six layers of helper functions, threading
counters by hand, and plumbing log lists everywhere quickly clutters business
logic. `Reader`, `State`, and `Writer` turn those three patterns into ordinary
values you can compose with the `map`, `flat_map`, and `pipeline` operations
from [Lesson 12](algebra.md).

| Effect | What it threads for you | How you run it |
|---|---|---|
| `Reader[R]` | Shared, read-only configuration `R` | `.run(environment)` borrows `R` and returns the result |
| `State[S]` | Evolving state `S` passed from step to step | `.run(state)` consumes the initial state and returns `(value, final_state)` |
| `Writer[W]` | Log accumulated with monoid `W` | `.run()` returns `(log, value)` |

`Reader` and `State` are lazy recipes: building and chaining steps does no work
until you call `.run(...)`. `Writer` runs eagerly over the default
`IdentityFamily`, or inherits deferred execution when stacked on a deferred
base like `Reader` or `State`.

## Read configuration with Reader

A `Reader` shares one read-only environment across every step of a run. Below,
we price three items from a `TutorialPricing` struct holding unit price and
shipping.

<!-- example: docs/examples/effects_reader.mojo -->

`PricingReader` aliases `Reader[TutorialPricing]`. `asks[PricingReader](quote)`
borrows the configuration and computes a price directly—the config only needs
to be `Movable`, because neither `asks` nor `run` copies it. Use `ask` instead
when you want a copy of the whole environment as your payload.

Building `standard` leaves `calls` at `0`. Running it with unit price `12` and
shipping `5` calls `quote` once and returns `12 * 3 + 5 = 41`.

Need to override configuration for just one sub-computation? `local` runs a
computation under a temporary modified environment. Here `free_shipping` sets
shipping to `0` for a promotional quote of `36`, leaving the original config at
shipping `5`. The temporary environment lives only for that call—`local`
rejects computations whose result would hold a borrow to it.

### Keep captured references alive until the run

`asks` owns its callback and any owned captures inside it, while `quote` here
captures a reference to `calls`—so both runs finish while `calls` is alive and
unmoved. Owning a callback never extends the lifetime of a borrowed reference
inside it. Move callbacks with owned captures using `^`.

When you pass a native closure to `.map`, `flat_map`, or `traverse` on a
deferred `Reader` or `State`, the closure stays borrowed until `run` executes
(plain functions are copied). Keep the closure alive and unmoved until then, or
store it by value with `as_unary(f^)`. Any borrowed references captured inside
still follow normal lifetime rules. Because Mojo 1.3 doesn't flag every invalid
reassignment of a captured owner, treat this as a strict rule. See
[Ownership and errors](../start/ownership.md) for the full lifetime rules.

## Pass an evolving counter through State

`State` separates what a step *returns* from the state it *passes onward*.
Formatting a ticket label reads the counter without changing it; issuing the
next ticket increments it.

<!-- example: docs/examples/effects_state.mojo -->

`inspect[CounterState](ticket)` borrows the current state to build `"ticket 10"`
and passes the state onward untouched, so `run(10)` returns `("ticket 10", 10)`.
Because `inspect` borrows, it works on move-only state too; use `get` when you
want a copy of the whole state.

`modify(increment)` updates the state and returns `None`. Chaining
`.product_r(get[CounterState]())` runs the update and then reads the new state.
Both recipes are constructed up front, yet nothing runs until `.run(10)`, which
returns `(11, 11)`. (Use `.followed_by(factory)` if building the second recipe
should also wait until execution.)

`put(0)` overwrites the state, so following it with `get` returns `(0, 0)`.
Notice that each `run` starts fresh from its initial state—there's no hidden
global counter. To continue where one run left off, pass its returned final
state into the next run.

`State.run` consumes both the computation and the initial state (`Int` copies
implicitly; move owned state with `^`). When you only want one half of the
pair, call `.run_value(initial_state)` for the payload or
`.run_state(initial_state)` for the final state—both keep the base effect and
drop the unused half without copying it (see
[State execution outputs](../reference/effects.md#choose-a-state-execution-output)).

## Accumulate output with Writer

`Writer` pairs each result with a log combined through a `Monoid`. With
`StringMonoid`, the identity is `""` and combination appends text in execution
order.

<!-- example: docs/examples/effects_writer.mojo -->

`tell("ready")` records a log entry with a `None` payload without printing
anything; `.run_log()` pulls out the log so you can print it (use `.run_value()`
for just the payload, or `.run()` for `(log, payload)`—all three move what you
ask for without copying the rest).

`writer` builds a `Writer` from `(log, payload)`. Starting with `("start; ", 3)`,
`.map(add_fee)` updates the payload to `5` and `.tell("fee +2")` appends to
the log, giving `"start; fee +2"`. Notice `add_fee` is an ordinary `Int -> Int`
function—you only need `flat_map` when the next step produces both a new
payload and its own log.

Next, `listen` pairs the payload with a copy of the log so far, and `censor`
wraps the outer log in brackets, producing:

```text
("[start; fee +2]", (5, "start; fee +2"))
```

Because `listen` copied the log *before* `censor` ran, the inner copy stays
unbracketed. Copying requires a `Copyable` log; use `ListMonoid[T]` when you
want a structured list of events instead of one concatenated string.

## Combine effects with monad transformers

A monad transformer layers one effect on top of another `Monad`: `StateT[M, S]`
adds state to `M`, and `ResultT[M, E]` adds stored errors. Plain `State[S]`,
`Reader[R]`, and `Writer[W]` are just `StateT`, `ReaderT`, and `WriterT`
stacked on `IdentityFamily`. Call `lift` to promote a base computation up into
the transformer layer.

Stack order matters—it decides both the return shape and what survives a
failure:

<!-- example: docs/examples/state_result.mojo -->

Both computations set the state to `15` and then fail with `Err("rejected")`.
`product_r` sequences the two steps and keeps the failure (`StateT` recipes
infer their own family, while `pipeline[Keep]` selects the erased `ResultT`
layer explicitly):

- **`ResultT[State[Int], String]`** puts `Result` *inside* `State` and runs
  with `run[State[Int]]`, returning `(Err("rejected"), 15)`—so you still see
  the state reached before failure.
- **`StateT[ResultFamily[String], Int]`** puts `State` *inside* `Result` and
  runs with `StateT`, returning just `Err("rejected")`—a success would have
  held `Ok((payload, state))`, while failure drops the state entirely.

Neither order rolls back external side effects made inside callbacks.

## Handle errors when a computation runs

Stored `Err` values live in your `Result` layer, while native `raises` errors
still propagate as exceptions with their exact type. For deferred `Reader` and
`State`, a callback exception fires when `run` executes—not while you're
building the pipeline with `map` or `flat_map`.

Catch exceptions from a raising deferred computation with `try`/`except` inside
the function that runs it—a plain `raises` annotation on an enclosing function
can't propagate its error alias (see
[Troubleshooting](../guides/troubleshooting.md#symptoms) for the exact compiler
message). Because `run` consumes the computation, `.copy()` it first if you
want to run a copyable recipe more than once.

See [fp.effects](../reference/effects.md) for all transformer combinations and
return shapes, and [fp.algebra](../reference/algebra.md) for shared operations.

## Where to go next

Next, [14. Accumulating errors](accumulation.md) collects every independent
validation error at once instead of stopping at the first failure. From there,
[Lesson 15](capabilities.md) shows how to write effectful code against
capabilities instead of fixed stacks, and [Lesson 16](generic-libraries.md)
shows how to author reusable generic libraries with operation contracts.
