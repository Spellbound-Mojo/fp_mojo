# fp.adt

Algebraic data types, recursive trees, and arena-backed graphs built from
ordinary Mojo structs. Use `Choice` for stack-allocated non-recursive sum types,
`Node` for shared recursive trees and acyclic graphs, and `GraphView` +
`GraphScratch` for zero-allocation iterative DAG traversals. Start with
[7. Algebraic data and pattern matching](../tutorial/matching.md),
[8. ADTs stored in place](../tutorial/choices.md),
[9. Inductive data types](../tutorial/recursion.md), and
[10. Custom inductive unions and DAGs](../tutorial/inductive-unions.md).

```text
from fp.adt import Data, Cases, Choice, Node, OwnedNode, Value
from fp.adt import GraphView, GraphVisitor, GraphFoldHandler, GraphScratch, dag_fold, dag_fold_memoized
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Store a non-recursive sum type in place on the stack** | [`Choice`](#Choice) |
| **Build a shared, immutable recursive tree or DAG** | [`Node`](#Node), [`Data`](#Data), [`Cases`](#Cases) |
| **Build a uniquely-owned, move-only recursive tree with zero refcounting** | [`OwnedNode`](#OwnedNode), [`Data`](#Data), [`Cases`](#Cases) |
| **Hold a shared or uniquely-owned child in a custom recursive struct or `union`** | [`Indirect`](#Indirect), [`Owned`](#Owned), [`Reclaimable`](#Reclaimable) |
| **Traverse, fold, compare, or hash any `InductiveUnion` in constant stack** | [`bottom_up_fold`](#bottom_up_fold), [`borrowed_visit`](#borrowed_visit), [`structural_eq`](#structural_eq), [`structural_hash`](#structural_hash) |
| **Mutate, rewrite in place, or consume uniquely-owned trees** | [Unique-ownership mutation & consuming folds](#api-unique-ownership-mutation-consuming-folds) |
| **Convert between `OwnedNode[F]` and shared `Node[F]`** | [`freeze`](#freeze), [`to_owned`](#to_owned) |
| **Traverse or fold an arena/index-backed DAG with reusable scratch** | [`GraphView`](#GraphView), [`GraphScratch`](#GraphScratch), [`dag_fold`](#dag_fold), [`dag_visit`](#dag_visit) |
| **Memoize or propagate top-down state during shared-graph traversals** | [Memoized & stateful traversals](#api-memoized-stateful-traversals) |

## Choosing a representation

| Representation | Storage | Recursion | Best for |
|---|---|---|---|
| **Native `enum`** | Named values | None | Fixed set of states such as red, green, and amber |
| **Native `union`** | Case-specific payloads | Iterative with `Owned`/`Indirect` + [`Reclaimable`](#Reclaimable) | Local events or custom recursive unions with Mojo `match` |
| **`Choice[F]`** | Inline `Variant` | None | Named constructors exposed to `fp.match` and generic `SumView` code |
| **`Node[F]`** | Reference-counted heap nodes | Arbitrary depth (heap-safe) | ASTs, expressions, shared immutable DAGs matched with `fp.match` and `fp.rewrite` |
| **`OwnedNode[F]`** | Move-only heap nodes (0B header <=16 cases) | Arbitrary depth (heap-safe) | Move-only `Data` trees with `fp.match`, consuming `fp.rewrite`, `consume_fold`, and `mut_rewrite` |
| **Custom `InductiveUnion` (`Indirect` / `Owned`)** | Shared or uniquely owned | Arbitrary depth (heap-safe) | Custom recursive structs or mutually-recursive handle graphs without `Data.Layer[R]` |
| **`GraphView` + `GraphScratch`** | Zero allocation once warmed | Arbitrary depth | Arena-indexed or columnar DAGs where child reads use external context or raise |

See [7. Algebraic data and pattern matching](../tutorial/matching.md) (`shapes.mojo`),
[9. Inductive data types](../tutorial/recursion.md) (`file_tree.mojo`), and
[Match several values at once](matching.md#match-several-values-at-once) for
sum-type and recursive-tree walkthroughs. All `fp.adt` traversals use an
explicit heap stack so native stack depth stays bounded.

## Count shared children

A visit follows each edge; a memoized fold reuses each shared child's answer
while still counting it once per edge:

<!-- example: docs/examples/graph_traversal.mojo -->

<!-- api: adt -->
