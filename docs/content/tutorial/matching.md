# 4. Algebraic data and pattern matching

Algebraic Data Types (ADTs) model domain structures by combining sum types
(disjoint variants or choices) with product types (records of fields). For example,
a geometric shape can be represented as a circle with a radius, a rectangle with two
dimensions, or a dimensionless point.

Pattern matching decomposes ADT values into their underlying constructors. In FP Mojo,
`fp.match` enforces exhaustive pattern matching at compile time: leaving any constructor
unhandled results in an immediate compilation failure. Clauses are non-capturing functions
or lambdas; additional runtime parameters can be passed explicitly through a borrow context
or as multi-subject tuples.

## Declare a type and match it

<!-- example: docs/examples/shapes.mojo -->

The program prints one line per shape: `a circle 3.0 12.0`,
`a rectangle 6.0 24.0`, `a square 4.0 16.0` and `something else 0.0 0.0`.

- **Constructors are ordinary structs.** `Shape` lists `Circle`, `Rect` and
  `Dot` in `Cases`. `S` is short for `Choice[Shape]`, which stores one
  constructor in place. A constructor converts to `S` implicitly, so
  `S(Circle(1.0))` and `var s: S = Dot()` both work.
- **A clause's parameter type selects its constructor.** `fp.match(s, ...)`
  calls the clause for the constructor `s` holds and returns its result. Every
  clause returns the same type: `area` returns `3.0` for `Circle(1.0)`.
- **Every constructor must be handled.** Leave out the `Dot` clause in `area`
  and the program does not compile:
  `fp.match: constructor Dot has no clause that cannot decline`.
- **A parameter of the whole type is a catch-all.** In `describe`, the last
  clause takes `S` and handles every constructor that no earlier clause
  handled, so `Dot()` gives `"something else"`.

## Add a guard to a clause

`fp.when[guard, clause]` is a clause that applies only when `guard` returns
`True` for the same argument. When it returns `False`, the next clause for that
constructor is tried. In `describe`, the square clause takes `Rect(2.0, 2.0)`
but declines `Rect(2.0, 3.0)`, whose sides differ, and the plain `Rect` clause
returns `"a rectangle"`. A guarded clause alone never covers a constructor, so
the plain `Rect` clause is required.

Keep the constructor type in `lambda (r: Rect): r.width == r.height`.
It identifies which values can reach the guard. Mojo infers the Boolean
result. A false guard tries another clause, while a native `guard`
statement takes an early exit from the enclosing block.

Clauses are tried in the order written, and the first that applies is used. A
clause that can never be selected, because an earlier clause for the same
constructor cannot decline, is a compile-time error.

## Pass data through a context

Clauses do not capture variables. Pass data that every clause needs, such as a
scale factor or an environment, with `context=`; it arrives as each clause's
second parameter. `scaled_area(s, 2.0)` multiplies each area by `2.0 * 2.0`, so
the circle's `3.0` becomes `12.0`. The match borrows the context.

## Several values at once

`fp.match((a, b), ...)` matches two values together, and `(a, b, c)` three.
Each clause takes one parameter per value, and the first clause whose parameters
all apply is used. In `shapes.mojo`, `same_kind` returns `True` for two
rectangles and `False` for a circle and a dot. Building the tuple copies
the two borrowed shapes explicitly. The match then borrows that tuple.

The next program implements the same traffic light twice. Read `native_step`
first. A native `enum` names the three lights. A `union` lets the outage
event carry a code. Compare `step`, where the parameter types select the
corresponding `Choice` constructors.

<!-- example: docs/examples/traffic_light.mojo -->

Starting from red, four ticks give `green`, `amber`, `red` and `green`.
An outage turns any light red. Both implementations cover every pair.

In `native_report` and `report`, the third value is the queue length.
The native `if n > 3` guard and `fp.when` draw the same line. With a red
light and a tick, three cars give `"normal"` and four give
`"red with a queue of 4"`. An outage reports its code regardless of the queue.

## Raise from a clause

A clause may raise. Every clause raises nothing or one common error type, and
the match raises that type unchanged; the first raise stops the match. The
[job router](application.md#route-commands-with-guarded-clauses) dispatches
through guarded clauses that raise a typed error.

The [architecture chapter](../architecture/matching.md) explains how coverage
is checked. Next, store non-recursive algebraic data types [in place](choices.md)
and match `Result` and `Optional` with the same clause syntax.
