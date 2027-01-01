# 15. Programming against capabilities

In [Lesson 13](effects.md), every effect computation named a concrete stack
like `Reader[TutorialPricing]` or `State[Int]`. Whenever you combined layers
with monad transformers, you had to lift base operations by hand with
`lift[Keep]`. Hardcoding concrete stacks makes refactoring painful: adding or
reordering one layer forces edits at every call site.

Capabilities decouple your business logic from the concrete stack layout,
following [Cats MTL](https://typelevel.org/cats-mtl/). Instead of naming a
concrete transformer, write your function against generic capability traits
like `C: Ask` or `C: Stateful`. At the top level, you pass the capability
selection that matches your stack, and the same logic runs on any stack order
without rewriting intermediate code.

| Capability | Operations | Selects | Implemented by | Lift through one layer |
|---|---|---|---|---|
| `Ask` | `ask` | `Environment` | `ReaderT[M, R]`, including `Reader[R]` | `LiftAsk` |
| `Local`, extends `Ask` | `ask`, `local` | `Environment` | `ReaderT[M, R]` | `LiftLocal` |
| `Stateful` | `get`, `modify`, `put` | `StateType` | `StateT[M, S]` | `LiftStateful` |
| `Tell` | `tell` | `Log` (a `Monoid`) | `WriterT[M, W]` | `LiftTell` |
| `Listen`, extends `Tell` | `tell`, `listen` | `Log` | `WriterT[M, W]` | `LiftListen` |
| `Censor`, extends `Listen` | `tell`, `listen`, `censor` | `Log` | `WriterT[M, W]` | `LiftCensor` |

Every capability also names its `Family`—the family whose computations its
operations return. A capability is a zero-cost compile-time dictionary (a trait
implemented by `StateT`, `LiftStateful`, and friends) with no runtime wrapper
carrier: `ask[C]()` returns a normal computation in `C.Family` that you combine
and run just like in Lesson 13. Unlike Scala's implicit search in Cats MTL,
selection here is always explicit—the library never guesses which layer you
meant.

## Write each step once and choose its layer

Suppose a checkout needs both the pricing config from Lesson 13's `Reader`
example and the ticket counter from its `State` example. Below, we write both
steps once and run them on two different stacks: `State` over `Reader`, and
`Reader` over `State`.

<!-- example: docs/examples/capabilities_checkout.mojo -->

`read_pricing[C: Ask]` returns `C.Asked` (the selected family's carrier for the
environment) and raises `C.AskError` (the exact native error of constructing
that read). Its `where` clause forwards `C.AskAvailable` (true when the
environment is `Copyable`) and pins `C.Environment == Pricing`.
`take_ticket[C: Stateful]` follows the same pattern for `modify`:
`ModifyCompatible[NextTicket]` checks the callback and `C.StateType == Int`
pins the state type. Because `NextTicket` is a library `Unary` struct, the
return type can name it directly as `C.Modified[NextTicket]`.

Neither helper mentions `Reader` or `State`. You pass the stack selections at
the call site:

| Stack | `take_ticket` selection | `read_pricing` selection | Runs |
|---|---|---|---|
| `Outer = StateT[Reader[Pricing], Int]` | `Outer` | `LiftAsk[Outer, R]` | `run[Outer]` from ticket `10`, then `run[R]` with `pricing` |
| `Inner = ReaderT[State[Int], Pricing]` | `LiftStateful[Inner, S]` | `Inner` | `run[Inner]` with `pricing`, then `run[S]` from ticket `10` |

Every transformer implements the capabilities for its own layer, so `Outer`
provides its own state and `Inner` provides its own environment.
`LiftAsk[Outer, R]` lifts the `Reader` right beneath `Outer` into `Outer`'s
family, letting you combine both steps inside `pipeline[Outer]`. `product_r`
sequences the ticket update before the pricing read and keeps `Pricing`;
`map(total)` computes `12 * 3 + 5 = 41`; `.get()` unwraps the recipe without
running it.

Building `counted` runs neither step. `run[Outer](counted^, 10)` consumes the
computation and initial ticket to produce a `Reader` computation, and
`run[R](reader^, pricing)` borrows `pricing` to return `(41, 11)`. (`ask`
copies `Pricing` when the `Reader` runs, which is why `Pricing` is `Copyable`.)
The second stack swaps the selections and the run order—`run[Inner]` borrows
`pricing` to produce a `State` computation, and `run[S]` runs from `10` to
return the exact same `(41, 11)`.

Capabilities never change what a stack computes. Because neither stack here can
fail, both orders return the same pair; once you add a stored error layer, the
[stack-order rules](effects.md#combine-effects-with-monad-transformers) from
Lesson 13 determine whether state changes survive failure.

## Read and scope configuration through a selected Reader

`Local` extends `Ask` with scoped overrides: `local[C](computation, change)`
runs a computation under the modified environment returned by `change`. Below,
one generic reader runs directly, under a `State` layer with a scoped override,
and against two stacked `Reader`s that share the same `Int` environment type.

<!-- example: docs/examples/environment_capabilities.mojo -->

`read_config[C: Ask]` forwards `ask[C]()` with its `AskAvailable` constraint.
With `Reader[Int]`, it reads `5`.

The second run stacks `State` above `Reader`. `LiftLocal[S, R]` reaches the
`Reader` below `State` and provides both `Ask` and `Local`, so one alias works
for both `read_config[C]()` and `local[C]`. `local` consumes the computation
and `increase`. When the `Reader` runs, `increase` borrows `5` and returns `8`,
which the inner read sees for that run only. `State` passes through untouched,
returning `(8, 42)`, while your original `environment` is still `5`.

`Two = ReaderT[Reader[Int], Int]` stacks two `Int` environments: `100` on the
outer layer and `5` on the inner layer. `read_config[Two]()` reads `100`, while
`read_config[Inner]()` (with `Inner = LiftLocal[Two, R]`) reads `5`. Because
you pick layers by position, identical environment types are never ambiguous.

Notice the ownership difference between `ask` and `local`: `ask` copies the
environment (so it requires `Copyable`), while `local` borrows the current
environment and owns the temporary override only for that run, so you can scope
move-only environments too. Native callbacks like `increase` borrow their
argument as usual, and `local` rejects any computation whose result or error
would escape with a borrow of the temporary environment. Generic scoping
helpers forward `C.LocalCompatible[V]` and constrain the callback's `Payload`
and `Result` to `C.Environment` (see
[environment capabilities](../reference/effects.md#program-against-environment-capabilities)).

If you want to borrow an environment or state without copying it (like Lesson
13's `asks` and `inspect`), use the `Project` capability and lift it with
`LiftProject` (see
[projections](../reference/effects.md#project-without-copying-an-environment-or-state)).

## Select a state once and reuse an update

Write a `State` helper against `Stateful`, define a `comptime` alias for each
stack's selection once, and pass it everywhere. Below, one `add_count` helper
runs directly on `State`, through a `ReaderT`, through a `ResultT` above that
`ReaderT`, and against two stacked `Int` states.

<!-- example: docs/examples/stateful_capabilities.mojo -->

`add_count[C: Stateful](amount)` adds `amount` to whichever `Int` state `C`
points to. `AddCount` consumes the old state and returns the new one; `modify`
stores it and runs it only when the selected `State` runs, so building these
computations executes nothing.

- `run_state[S]` runs `add_count[S](3)` from `10` and keeps only the final
  state: `13`.
- `RC = LiftStateful[R, S]` reaches the `State` below
  `ReaderT[State[Int], String]`. Running `Reader` with `"config"` returns a
  `State` computation, which runs from `10` to yield `13`.
- `C = LiftStateful[T, RC]` nests one lift inside another to cross `ResultT`
  and `ReaderT`. `put[C](25)` replaces that inner state, returning `Ok` with
  final state `25`.
- `Two = StateT[State[Int], Int]` holds two `Int` states: `100` (outer) and
  `10` (inner). `add_count[Inner](3)` updates only the inner state to `13`,
  `add_count[Two](3)` updates only the outer state to `103`, and `get[Inner]()`
  copies the inner state (`10`).

Because the outer run's `(payload, outer_state)` pair becomes the payload of
the inner `State`, a two-`State` stack returns
`((payload, outer_state), inner_state)`—that's why the example reads the outer
state at `[0][1]` and the inner state at `[1]`.

`get` copies the state (requiring `GetAvailable`), `modify` moves the old state
into your callback and returns `None`, and `put` replaces it and destroys the
old state on execution. Both `modify` and `put` work with move-only state and
captures (pass `var` on native callbacks to `modify`). Capabilities don't add
automatic rollback: stored failures keep or drop state based on stack order,
and raised native errors stay raised exceptions.

## Record, observe and rewrite a selected log

`Tell`, `Listen`, and `Censor` select one `Writer` log by position. Below, the
same generic write and observation run directly on `Writer`, two layers deep
below `StateT` and `ReaderT`, and in a stack that fails partway through.

<!-- example: docs/examples/writer_capabilities.mojo -->

`emit[C: Tell]` writes an entry and forwards `C.TellAvailable`.
`hear[C: Listen, V]` pairs a computation's payload with a copy of its log and
forwards `C.ListenCompatible[V]`. The example calls `censor` directly with
`tag`, which takes the log by `var` and returns the rewritten log.

In `Writer[StringMonoid]`, `emit` writes `"saved"`, `censor` wraps it into
`"[saved]"`, and `hear` observes `"[saved]"` because it wraps the censored
computation. `run[W]` returns `(log, payload)`, so both the output log and the
observed copy are `"[saved]"`.

The second stack puts `ReaderT` and `StateT` above `Writer`. `LiftCensor[R, W]`
reaches `Writer` below `Reader`, and `LiftCensor[S, ...]` lifts that alias
through `State`, letting one alias reach two layers down to produce `"[nested]"`.
The `State` layer keeps its shape—the observed log sits beside the payload while
the state stays separate: `((None, "[nested]"), 42)`.

In `ResultT[Writer[StringMonoid], String]`, the `Result` sits *inside* the
`Writer`. `flat_map[T]` sequences the write with `reject`, returning a stored
`Err` via ordinary Lesson 12 algebra. Because `"attempted"` was logged before
the failure, it stays in the `Writer` and `censor` still rewrites it to
`"[attempted]"`, while `hear` preserves the error (there's no success payload
to pair with the log). Reverse the stack to
`WriterT[ResultFamily[String], StringMonoid]` and a failure carries no log at
all, so neither `listen` nor `censor` runs.

`tell` moves its log, `listen` copies the log once when the selected `Writer`
runs (requiring `Copyable`), and `censor` consumes the computation and old log
(so `tell` and `censor` work on move-only logs). `listen` and `censor` only
cover the computation you pass them—writes outside stay untouched. To append to
an existing computation's log while keeping its payload, call
`tell[C](log, computation)` with a `Censor` selection.

## Select layers by position

All three examples follow the same six rules:

- Every transformer implements the capabilities of its own layer (`ReaderT`/`Reader`
  for `Ask` and `Local`; `StateT`/`State` for `Stateful`; `WriterT`/`Writer`
  for `Tell`, `Listen`, and `Censor`).
- `LiftAsk[Layer, Capability]` and its siblings lift `Capability` across
  `Layer` from its immediate base (`Capability.Family` must equal `Layer`'s
  base). `ReaderT`, `StateT`, `WriterT`, `OptionalT`, and `ResultT` all support
  lifting; `OptionalFamily` and `ResultFamily[E]` sit directly on `Identity`
  and have no base layer beneath them.
- Stack one `Lift` per layer you cross, like `LiftStateful[T, LiftStateful[R, S]]`.
- Selection is strictly positional—never type-based—so two layers with the same
  environment, state, or log type never collide.
- `LiftLocal` includes `Ask`, and `LiftCensor` includes `Tell` and `Listen`, so
  one alias covers every operation on that layer.
- Capability calls only build computations; lifting keeps all other layers'
  logs, states, absence, stored errors, and native error types intact. You
  still run the stack outermost layer first.

The compiler catches mismatched selections right away:
`get[LiftStateful[StateT[State[String], Int], State[Int]]]()` fails because
`GetAvailable` evaluates to `False`. It also catches generic helpers that
forget to forward an admission predicate like `where C.GetAvailable`. See the
[effects reference](../reference/effects.md#program-against-a-selected-state)
for every capability's predicates.

Next, learn how to write reusable generic libraries over any container or
effect family in
[16. Writing generic libraries with operation contracts](generic-libraries.md).
