# 7. Algebraic data and pattern matching

An algebraic data type (ADT) lets you model a value that can be one of several
distinct shapes—like a circle with a radius, a rectangle with a width and
height, or a dimensionless point—without booleans, sentinel flags, or tag
integers that can drift out of sync.

When you inspect an ADT with `fp.match`, the compiler checks that you handled
every constructor. Miss a case and the build fails on the spot. Clauses are
non-capturing functions or lambdas; if every clause needs extra runtime data,
pass it explicitly through `context=` or match a tuple of values together.

## Declare a type and match it

<!-- example: docs/examples/shapes.mojo -->

The program prints one line per shape: `a circle 3.0 12.0`,
`a rectangle 6.0 24.0`, `a square 4.0 16.0`, and `something else 0.0 0.0`.

- **Constructors are plain structs.** `Shape` lists `Circle`, `Rect`, and `Dot`
  in `Cases`. `S` is short for `Choice[Shape]`, which holds one constructor in
  place. Each constructor converts to `S` implicitly, so both `S(Circle(1.0))`
  and `var s: S = Dot()` work.
- **A clause's parameter type picks its constructor.** `fp.match(s, ...)` runs
  the clause matching whichever constructor `s` holds and returns its result.
  Every clause returns the same type (`area` returns `3.0` for `Circle(1.0)`).
- **Every constructor must be covered.** Drop the `Dot` clause from `area` and
  compiling fails with:
  `fp.match: constructor Dot has no clause that cannot decline`.
- **Taking the whole type creates a catch-all.** In `describe`, the last clause
  takes `S` and catches every constructor not handled above it, returning
  `"something else"` for `Dot()`.

## Add a guard to a clause

`fp.when[guard, clause]` runs `clause` only when `guard` returns `True` for
that argument. When `guard` returns `False`, matching continues to the next
clause. In `describe`, the square clause accepts `Rect(2.0, 2.0)` but declines
`Rect(2.0, 3.0)`, falling through to the plain `Rect` clause (`"a rectangle"`).
Because a guarded clause can decline, it never satisfies exhaustiveness on its
own—you still need the plain `Rect` fallback.

Keep the constructor type on the guard parameter (`lambda (r: Rect): r.width == r.height`)
so `fp.match` knows which constructor it guards (Mojo infers the `Bool` return
type). Notice the difference from Mojo's `guard` statement: a false `fp.when`
guard tries the next match clause, whereas `guard ... else:` exits the
enclosing block early.

Clauses are checked top to bottom and the first match wins. Putting an
unreachable clause after an unconditional clause for the same constructor is a
compile-time error.

## Pass data through a context

Match clauses can't capture local variables. When every clause needs extra data—
like a scale factor or configuration struct—pass it with `context=`. The match
borrows that value and hands it to every clause as a second parameter. Above,
`scaled_area(s, 2.0)` scales each area by `2.0 * 2.0`, turning the circle's
`3.0` into `12.0`.

## Several values at once

Match two values together with `fp.match((a, b), ...)` or three with
`fp.match((a, b, c), ...)`. Each clause takes one parameter per value, and the
first clause whose parameters all match wins. In `shapes.mojo`, `same_kind`
returns `True` for two rectangles and `False` for a circle and a dot. Because
building a tuple takes owned values, the example copies the two borrowed shapes
into the tuple, and `fp.match` borrows that tuple.

The next program writes the same traffic light twice. Read `native_step` first:
a native `enum` names the three lights and a `union` lets the outage carry an
error code. Then compare `step`, where parameter types pick the matching
`Choice` constructors directly:

<!-- example: docs/examples/traffic_light.mojo -->

Starting from red, four ticks give `green`, `amber`, `red`, and `green`; an
outage turns any light red. Both versions cover every pair.

In `native_report` and `report`, the third value is the queue length. The
native `if n > 3` guard and `fp.when` draw the exact same boundary: on a red
light and a tick, 3 cars report `"normal"` while 4 report
`"red with a queue of 4"`, and an outage reports its code regardless of queue
length.

## Raise from a clause

Clauses can raise. Every clause must either be non-raising or raise the same
error type, and `fp.match` propagates that exact error type unchanged on the
first raise. The
[job router](application.md#route-commands-with-guarded-clauses) uses guarded
clauses that raise a typed error.

See [`fp.matching`](../reference/matching.md) for the full reference. Next,
store non-recursive ADTs directly on the stack in
[8. Algebraic data types stored in place](choices.md) and match `Result` and
`Optional` with the exact same syntax.
