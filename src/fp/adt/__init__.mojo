"""Algebraic data types declared from your own structs, and their values.

List the constructors of a data type in `Cases`. For example, an expression
can use `Cases[Num, Add[R], If[R, R]]`. For a recursive field, use the
layer's parameter `R`, `List[R]`, `Optional[R]`, or `Array[R, N]`.

A value holds one constructor, and comes in three kinds:

- `Node[F]` is immutable and shared: copying it shares it in constant time. A
  node can only refer to nodes that already exist, so a value is a finite
  acyclic graph. Recursive shared data uses it; each node is one allocation.
- `OwnedNode[F]` is uniquely owned and move-only with zero reference-count
  overhead (and zero header bytes for up to 16 constructors), supporting
  `fp.match`, consuming `fp.rewrite`, `consume_fold`, `mut_visit`,
  `mut_rewrite`, and conversion to/from `Node[F]` via `freeze` and `to_owned`.
- `Choice[F]` is owned and stored in place, in a native `Variant`, with no
  allocation, for a type with no recursive field. Copying it copies the
  constructor.

A constructor converts to each implicitly. `fp.match` matches `Node[F]`,
`OwnedNode[F]`, any `LayeredInductive`, `Choice[F]`, and `SumView`, and
`fp.rewrite` transforms `Node[F]` and `OwnedNode[F]` bottom-up.

For generic libraries over arbitrary recursive ADTs, `SumView`, `ChildHandle`,
`MutChildHandle`, `OwnedChildHandle`, `Identifiable`, `InductiveUnion`,
`MutInductiveUnion`, `ConsumableInductive`, and `LayeredInductive` separate
structural recursion from storage and ownership. `Indirect` (shared,
reference-counted) and `Owned` (uniquely owned, move-only, zero atomic
overhead) provide recognizable child handles with reflection-based iterative
teardown—including heterogeneous/mutually-recursive handles and opt-in
`Reclaimable` support for native Mojo `union`s via `ReclaimQueue`.
"""

from .protocols import (
    CaseList,
    Cases,
    ChildHandle,
    ConsumableInductive,
    Data,
    Identifiable,
    InductiveUnion,
    LayeredInductive,
    MutChildHandle,
    MutInductiveUnion,
    OwnedChildHandle,
    SumView,
    Value,
)
from .reclaim import ReclaimQueue, Reclaimable
from .data import Choice, Node, OwnedNode, freeze, to_owned
from .indirect import Indirect, Owned
from .algorithms import (
    BorrowVisitor,
    FoldHandler,
    StatefulFoldHandler,
    borrowed_visit,
    borrowed_visit_memoized,
    bottom_up_fold,
    bottom_up_fold_memoized,
    bottom_up_fold_memoized_mut,
    bottom_up_fold_mut,
    stateful_fold,
    stateful_fold_memoized,
    stateful_fold_memoized_mut,
    stateful_fold_mut,
    structural_eq,
    structural_hash,
)
from .unique import (
    ConsumeFoldHandler,
    MutRewriteHandler,
    MutVisitor,
    consume_fold,
    consume_fold_mut,
    mut_rewrite,
    mut_visit,
)
from .graph import (
    GraphFoldHandler,
    GraphScratch,
    GraphView,
    GraphVisitor,
    dag_fold,
    dag_fold_memoized,
    dag_visit,
    dag_visit_memoized,
)
