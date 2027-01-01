# 5. Algebraic data types stored in place

When your sum type doesn't refer to itself, store it directly on the stack with
`Choice[F]`. Backed by Mojo's native `Variant`, `Choice` adds zero heap
allocations and zero pointer chasing. You declare constructors with `Cases`—just
like in [chapter 4](matching.md)—and match them exhaustively with `fp.match`.

`Choice` and `Node` share the exact same pattern-matching syntax; the only
difference is memory layout. `Node` uses reference counting so it can represent
recursive trees and shared subgraphs, whereas `Choice` stores the active
constructor inline. (Unlike a bare `Variant`, where `fp.match` hands the whole
value to a clause, `Choice` dispatches clauses by constructor type.)

## Store a value in a Choice

<!-- example: docs/examples/foundations.mojo -->

`fold_left(range(1, 6), 0, add)` returns `15` after 5 calls to `add`.
`Pair(total, 7)` converts to `Choice[Term]`, and `fp.match` runs the `Pair`
clause to compute `15 + 7 = 22`. `Capture[InvalidCount]().run(checked)` wraps
that answer in `Ok`, and `raise_on_err` unwraps `22`, printing
`fold = 15 ; match = 22 ; callbacks = 5`.

`Term` lists its constructors in `Cases`, and each constructor converts
implicitly to `Choice[Term]`. Copying a `Choice` copies the active constructor,
so `Choice` is `Copyable` when every constructor is—and still works for
move-only constructors (`unwrap[C]()` moves the stored constructor back out).

Every match clause borrows the active constructor without copying, and a clause
taking `Choice[Term]` acts as a catch-all. For quick direct checks, you also
have `value.isa[Pair]()`, `value[Pair]`, and `value == Pair(15, 7)`.

Try to put a recursive field in a `Choice` and the compiler catches it with:
`Choice: field left of Plus is recursive; a value of a recursive data type is a Node`.
The [next chapter](recursion.md) covers recursive `Node` types.

## Match Result, Optional and ControlFlow

<!-- example: docs/examples/optional.mojo -->

`sum_or_missing` returns `42` for `[10, 12, 20]` and `-1` for `None`.
`describe` returns `"large"` for `Ok(42)`, `"small"` for `Ok(7)`, and
`"failed: no data"` for `Err("no data")`.

- **`Result`** stores `Ok[T]` or `Err[E]` inline, and clauses match those
  constructors directly (in `describe`, the guarded clause matches values above
  40). All of `Result`'s methods (`map`, `flat_map`, `fold`) still work; use
  `fp.match` when you want exhaustiveness checks and guards.
- **`Optional`** is Mojo's standard `Optional[T]`. Write a clause taking `T`
  for present values and `NoneType` for `None`, or `Optional[T]` as a catch-all.
  Matching borrows, so `subject` keeps its list afterward.
- **`ControlFlow`** (returned by `fold_until`) is a `Choice` of `Break[B]` and
  `Continue[C]`.

You can mix any of these in multi-value matches too:
`fp.match((result, optional), ...)` checks every combination of `Ok`/`Err` with
present/`None`. Copy non-implicitly-copyable values into the tuple with
`.copy()`, or move them in with `^`.

## Take a value out

Because `fp.match` borrows, reach for each type's consuming method when you
need to move the payload out: `Result.fold_owned` or `raise_on_err`,
`Optional.take()`, or `Choice.unwrap`.

See [fp.adt](../reference/adt.md), [fp.data](../reference/data.md), and
[fp.matching](../reference/matching.md) for the full API. Next, build recursive
trees with [inductive data types](recursion.md).
