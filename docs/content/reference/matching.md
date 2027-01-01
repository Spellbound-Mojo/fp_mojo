# fp.matching

Compile-time exhaustive pattern matching, guarded clauses, and bottom-up term
rewriting over `Choice`, `Node`, `OwnedNode`, `LayeredInductive`, `SumView`,
`Result`, `Optional`, and tuples of up to three subjects. Missing constructor
cases fail to compile rather than failing at runtime. Start with
[7. Algebraic data and pattern matching](../tutorial/matching.md) and
[9. Inductive data types](../tutorial/recursion.md).

```text
import fp
from fp.matching import Next, Guarded, GuardedMove, when_owned
```

Because the root `fp` prelude re-exports `match`, `rewrite`, and `when`,
`import fp` is enough to write `fp.match(...)`, `fp.rewrite(...)`, and
`fp.when[...]`.

## Quick lookup

| What you want to do | Use |
|---|---|
| **Exhaustively match 1 to 3 values (with optional `context=`)** | [`match`](#match) |
| **Rewrite an immutable `Node[F]` or uniquely-owned `OwnedNode[F]` bottom-up** | [`rewrite`](#rewrite) |
| **Attach a boolean guard predicate to a borrowing match or rewrite clause** | [`when`](#when), [`Guarded`](#Guarded) |
| **Attach a borrowing guard to a consuming `OwnedNode[F]` rewrite clause** | [`when_owned`](#when_owned), [`GuardedMove`](#GuardedMove) |
| **Short-circuit a recursive match to a chosen child branch** | [`Next`](#Next) |

## Key rules

- **Exhaustive at compile time:** Every constructor in the subject's `Cases`
  must be covered by at least one unguarded clause. A guarded `fp.when[...]`
  clause never counts toward exhaustiveness on its own.
- **Clauses:** 1 to 16 plain functions or non-capturing lambdas per call. Pass
  external data via `context=` or as an additional tuple subject.
- **Constant native stack:** Matching any `LayeredInductive` (`Node[F]`,
  `OwnedNode[F]`, or custom layered sums) and rewriting `Node[F]` or
  `OwnedNode[F]` runs on an explicit evaluation stack, handling trees millions
  of levels deep safely and memoizing shared subexpressions for copyable results
  (see [9. Inductive data types](../tutorial/recursion.md#evaluate-render-and-simplify-an-expression)
  for `expression.mojo` <span id="evaluate-render-and-rewrite-a-recursive-type" class="api-anchor"></span>).
- **Read-only borrow vs. consuming rewrite:** `fp.match` clauses borrow the
  matched constructor and return a value; `fp.rewrite(var owned_node, ...)`
  consumes `OwnedNode[F]` trees in place with zero copying (using `when_owned`
  for guards). To move non-recursive payloads out, use `Result.fold_owned`,
  `Choice.unwrap`, or `Optional.take`.
- **Native `enum` and `union`:** An ordinary native `enum` or `union` counts as
  **one whole subject** in `fp.match` (a clause can borrow the union and inspect
  its cases with native `match`). Use `Choice` when clauses need to select
  individual constructors through `SumView` (see
  [Choosing a representation](adt.md#choosing-a-representation)).

## Match several values at once { #match-several-values-at-once }

Match two or three values together by passing a tuple as the first argument.
Here `step` covers every `(Light, Event)` pair exhaustively, and `report` adds
a queue length with an `fp.when` guard alongside the native Mojo tuple-pattern
equivalent:

<!-- example: docs/examples/traffic_light.mojo -->

<!-- api: matching -->
