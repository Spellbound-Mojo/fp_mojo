# fp.matching

`fp.matching` provides compile-time exhaustive pattern matching, guarded
clauses, and bottom-up term rewriting over `Choice`, `Node`, `Result`,
`Optional`, and tuples of up to three subjects. Missing constructor cases fail
to compile rather than failing at runtime.

```text
import fp
from fp.matching import Next, Guarded
```

Because the root package re-exports `match`, `rewrite`, and `when`, `import fp`
is enough to write `fp.match(...)`, `fp.rewrite(...)`, and `fp.when[...]`.
Start with [Algebraic data and pattern matching](../tutorial/matching.md) and
[Inductive data types](../tutorial/recursion.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Exhaustively match 1 to 3 values (with optional `context=`) | [`match`](#match) |
| Rewrite an inductive `Node[F]` bottom-up with guarded rules | [`rewrite`](#rewrite) |
| Add a boolean guard predicate to a match or rewrite clause | [`when`](#when) |
| Defer evaluation to a chosen child branch (short-circuiting) | [`Next`](#Next) |

## Key rules

- **Exhaustive at compile time:** Every constructor in the subject's `Cases`
  must be covered by at least one unguarded clause. A guarded `fp.when[...]`
  clause never counts toward exhaustiveness on its own.
- **Clauses are plain functions or non-capturing lambdas:** Up to 16 clauses
  per call. Pass external data via the `context=` keyword argument or as an
  additional subject in a tuple match.
- **Constant native stack:** Matching and rewriting a `Node[F]` runs on an
  explicit evaluation stack, handling trees millions of levels deep safely and
  memoizing shared subexpressions when folding into copyable results.
- **Read-only borrow:** Clauses borrow the matched constructor and return a
  value. To move payloads out of a `Result`, `Choice`, or `Optional`, use
  `Result.fold_owned`, `Choice.unwrap`, or `Optional.take`.

## Evaluate, render, and rewrite a recursive type { #evaluate-render-and-rewrite-a-recursive-type }

`evaluate` asks for the children of `Add` and `Mul` already folded to `Int`,
while its `If` clause returns `Next` with the chosen branch so the untaken
branch is never evaluated. `simplify` applies bottom-up guarded rewrites with
`fp.rewrite`, turning `(0 + 4)` into `4`. The final checks evaluate a shared
DAG doubled 61 times and a chain a million levels deep without overflowing the
stack:

<!-- example: docs/examples/expression.mojo -->

## Match several values at once { #match-several-values-at-once }

Match two or three values together by passing a tuple as the first argument.
Here `step` covers every `(Light, Event)` pair exhaustively, and `report` adds
an `Int` queue length with an `fp.when` guard. Compare `native_step` and
`native_report` for the same rules expressed with Mojo tuple patterns.

<!-- example: docs/examples/traffic_light.mojo -->

An ordinary native `enum` or `union` counts as **one whole subject** in
`fp.match`. A clause can borrow `Change` and use native `match` to read
`.outage(code)`. A clause taking `Int` cannot select that case directly.
Use `Choice` when clauses need to select individual constructors through
`SumView`. See [native sums and ownership](../architecture/mojo-13.md#phase-5-native-sums).

<!-- api: matching -->
