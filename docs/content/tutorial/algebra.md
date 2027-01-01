# 12. Functors, applicatives and monads

You've already seen `map`, `flat_map`, and `traverse` show up on `List`,
`Optional`, `Result`, and `IO`. They aren't separate coincidences—they are the
same few operations applied to different containers and effects. `fp.algebra`
defines those shared interfaces so you can write generic helpers once and run
them on any container or effect without boxing or extra runtime wrappers.

This lesson walks through the core typeclasses, contrasts independent
combination (`map2`, `ap`) against dependent sequencing (`flat_map`) using a
small order-pricing example, and shows how `traverse` and `sequence` invert
nested containers.

## Choose an instance

An *instance* tells an algebra operation how to work with a family of values.
For built-in containers, the family is inferred straight from the value:
`map(value, f)` uses `OptionalFamily` on an `Optional`, and `map(values^, f)`
uses `ListFamily` on a `List`. Values keep their exact native types—nothing
gets wrapped. Pass an explicit instance in square brackets only when the value
has no built-in family (`map[IdentityFamily](3, f)`) or when you want a
different policy for the same type.

| Instance | Value type | What `map` transforms |
|---|---|---|
| `IdentityFamily` | `Int`, `String`, or any bare value | The value itself |
| `OptionalFamily` | `Optional[T]` | Present value (`None` skips the callback) |
| `ResultFamily[E]` | `Result[T, E]` | `Ok` payload (`Err` passes through untouched) |
| `ListFamily` | `List[T]` | Every element in order |

The container holding a payload is called its *carrier* (for instance,
`Optional[Int]` is a carrier of `OptionalFamily`). Families resolve at compile
time, and payload and return types are inferred from your value and callback.

<!-- example: docs/examples/algebra_core.mojo -->

Above, `twice` turns `3` into `6` in every context, and turns `[1, 2, 3]` into
`[2, 4, 6]`. `pure[ResultFamily[Error]](3)` wraps `3` as `Ok(3)` (just as
`pure[OptionalFamily](3)` creates a present `Optional` and `pure[ListFamily](3)`
creates `[3]`). Note that `pure` here means "lift a plain value into this
family"—it isn't claiming your callbacks have no side effects.

When your code already works specifically with `Result`, calling `value^.map(f)`
directly uses the exact same implementation as `map[ResultFamily[E]](value^, f)`.
Reach for the free algebra operations when the container family is a generic
parameter or when combining several algebra steps.

## Choose the operation by what the next step needs

| Interface | Operations | Use it when |
|---|---|---|
| `Functor` | `map` | Your callback turns a payload into a plain value |
| `Applicative` | `pure`, `map2`, `ap` | You lift a value or combine computations whose inputs don't depend on each other |
| `Monad` | `flat_map` | The next step depends on the previous payload and returns another value in the same family |
| `Traversable` | `traverse`, `sequence` | You run an effect over every element while keeping the container's shape |
| `Monoid` | `empty`, `combine` | Values have an associative combine operation and a neutral identity (like string concatenation and `""`) |

Every `Monad` is also an `Applicative` and a `Functor`. Pick the weakest
operation that expresses your step's real dependency: computing a subtotal only
needs `map`, whereas checking stock can return `None` and needs `flat_map`.

<!-- example: docs/examples/algebra_choices.mojo -->

### Transform a payload with map

`pure[OptionalFamily](3)` represents a quantity of `3`, and `partial(subtotal, 12)`
fixes the unit price to `12`. Calling `map` applies that function inside the
`Optional` and returns a present `36`.

Because `map` always keeps the outer wrapper, returning an `Optional` from a
`map` callback nests two layers: `in_stock(8)` returns `None`, so
`map(Optional(8), in_stock)` yields a *present* `Optional` containing `None`
(`Optional[Optional[Int]]`).

### Sequence a dependent computation with flat_map

`flat_map` avoids that extra nesting. It unwraps the payload, passes it to your
callback, and returns the callback's container directly. On `in_stock(8)`, you
get a flat empty `Optional[Int]`; on an already-empty input, `in_stock` never
even runs.

On `ResultFamily[E]`, `flat_map` feeds `Ok` into the next step and stops on
`Err`. Stored errors stay in `E`, while a native exception raised by a callback
still propagates as an exception.

### Combine independent inputs with map2 and ap

When price and quantity arrive independently, `map2` combines them if—and only
if—both `Optional`s are present (`12 * 3 = 36`, or `None` if either is absent).

Notice that `map2` takes a library `Binary` callable, which is why the example
adapts `subtotal` with `partial(subtotal)`.

Use `ap` when the function *itself* lives inside a context:
`Optional(partial(subtotal, 12))` applied to `Optional(3)` also gives `36`,
while absence on either side gives `None`. The wrapped function must be a
library `Unary` callable (provided here by `partial(subtotal, 12)`).

Independent inputs don't mean parallel threads—Mojo evaluates both arguments
before calling `map2`. If you want to skip computing the right operand when the
left already failed, use [`map2_lazy`](../reference/algebra.md#map2_lazy),
which takes a `Thunk` called at most once.

Each family decides what combination means. On `ListFamily`, `map2` takes the
Cartesian product in left-major order—not element-by-element zipping—so prices
`[10, 20]` and quantities `[1, 2]` produce `[10, 20, 20, 40]`.

## Collect results with traverse and sequence

`traverse[OptionalFamily, ListFamily]` turns a list of inputs into one optional
list of outputs: the first family is the effect returned by your callback, and
the second is the source container.

<!-- example: docs/examples/algebra_traversal.mojo -->

On `[1, 3, 5]`, every quantity is in stock, so `traverse` returns a present
list of all three values. On `[1, 8, 3]`, `available(8)` returns `None`, so
traversal stops after two calls and never checks `3`. An empty source returns a
present empty list without calling the callback.

Use `sequence` when you already have a `List[Optional[Int]]` and want to flip
it into `Optional[List[Int]]`: `[Optional(1), Optional(3)]` becomes a present
`[1, 3]`, while any `None` makes the whole result `None`. Because those
`Optional`s were already built beforehand, `sequence` can't prevent their work—
use `traverse` whenever you want a failure to stop later calls.

With `ResultFamily[E]`, `traverse` and `sequence` return the first stored `Err`
and stop (they don't accumulate multiple errors—[Lesson 14](accumulation.md) covers validation).

## Ownership and callback effects

Algebra operations consume their carriers. Move lists and named `Result`s with
`^` (or `.copy()` first if you still need the original). Implicitly copyable
values like `Optional[Int]` pass straight in.

`map`, `flat_map`, and `traverse` borrow native functions and closures and run
them before returning (for eager containers). Owned library callables like
`partial` are consumed. Any callback that can run on multiple elements must
support repeated calls.

Callbacks are allowed to have side effects, like the call counter in the
traversal example. The [algebraic laws](../architecture/laws.md) hold under
their stated purity, termination, and ownership assumptions. Deferred families
like `Reader` and `State` introduce one extra timing rule: their callbacks wait
until you run the computation. Next, [13. Reader, State and Writer](effects.md)
puts them to work on configuration, state, and logging.
