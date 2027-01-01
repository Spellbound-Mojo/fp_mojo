# fp.adt

`fp.adt` lets you model algebraic data types, recursive trees, and arena-backed
graphs using ordinary Mojo structs. Use `Choice` for stack-allocated
non-recursive sum types, `Node` for shared recursive trees and acyclic graphs,
and `GraphView` + `GraphScratch` for zero-allocation iterative DAG traversals.

```text
from fp.adt import Data, Cases, Choice, Node, Value
from fp.adt import GraphView, GraphVisitor, GraphFoldHandler, GraphScratch, dag_fold, dag_fold_memoized
```

For hands-on walkthroughs, read
[Algebraic data and pattern matching](../tutorial/matching.md),
[Algebraic data types stored in place](../tutorial/choices.md), and
[Inductive data types](../tutorial/recursion.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Store a non-recursive sum type in place on the stack | [`Choice`](#Choice) |
| Build a shared, immutable recursive tree or DAG (`fp.match` / `fp.rewrite`) | [`Node`](#Node), [`Data`](#Data), [`Cases`](#Cases) |
| Store a shared or uniquely-owned child handle inside a custom recursive struct | [`Indirect`](#Indirect), [`Owned`](#Owned) |
| Traverse or fold any recursive `InductiveUnion` without stack overflow | [`bottom_up_fold`](#bottom_up_fold), [`borrowed_visit`](#borrowed_visit), [`structural_eq`](#structural_eq) |
| Traverse or fold an arena/index-backed DAG with reusable memoization | [`GraphView`](#GraphView), [`GraphScratch`](#GraphScratch), [`dag_fold`](#dag_fold), [`dag_visit`](#dag_visit) |
| Enable memoized or mutable traversals on shared graphs | [Memoized & mutable traversals](#api-memoized-mutable-traversals) |

## Choosing a representation

| Representation | Storage | Recursion | Best for |
|---|---|---|---|
| Native `enum` | Named values | None | A fixed set of states such as red, green and amber |
| Native `union` | Case-specific payloads | No automatic traversal | Events inspected locally with Mojo `match` and `case` |
| `Choice[F]` | Inline `Variant` | None | Named constructors exposed to `fp.match` and generic `SumView` code |
| `Node[F]` | Reference-counted heap nodes | Arbitrary depth (heap-safe) | ASTs, expressions, shared immutable DAGs matched with `fp.match` |
| Custom `InductiveUnion` (`Indirect` / `Owned`) | Shared or uniquely owned | Arbitrary depth (heap-safe) | Move-only recursive types or structs without `Data.Layer[R]` |
| `GraphView` + `GraphScratch` | Zero allocation per call once warmed | Arbitrary depth | Arena-indexed or columnar DAGs where child reads use external context or raise |

The [traffic light](matching.md#match-several-values-at-once) shows the same
state transitions with native patterns and `Choice`. For deep recursive
data, the traversal algorithms in `fp.adt` use an explicit evaluation stack
so native stack usage stays bounded.

## Runnable examples

### Stack-allocated sum types with Choice

<!-- example: docs/examples/shapes.mojo -->

### Shared recursive trees with Node

<!-- example: docs/examples/file_tree.mojo -->

## Count shared children

A visit follows each edge. A memoized fold can reuse a child’s answer and still count it once per edge.

<!-- example: docs/examples/graph_traversal.mojo -->

<!-- api: adt -->
