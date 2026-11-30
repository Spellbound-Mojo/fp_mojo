"""Algebraic data types declared from your own structs, and their values.

A data type lists its constructors, ordinary structs, in a `Cases`; a
constructor field that holds a value of the same type has the layer's
parameter `R`, `List[R]` or `Optional[R]`:

```text
struct Expr(Data):
    comptime Layer[R: Value] = Cases[Num, Add[R], If[R, R]]
```

A value holds one constructor, and comes in two kinds:

- `Node[F]` is immutable and shared: copying it shares it in constant time. A
  node can only refer to nodes that already exist, so a value is a finite
  acyclic graph. Recursive data needs it; each node is one allocation.
- `Choice[F]` is owned and stored in place, in a native `Variant`, with no
  allocation, for a type with no recursive field. Copying it copies the
  constructor.

A constructor converts to either implicitly. `fp.match` matches both, and
`fp.rewrite` transforms nodes.

For generic libraries over arbitrary recursive ADTs, `SumView`, `ChildHandle`,
`Identifiable`, and `InductiveUnion` expose immutable borrowed case projection
and structural child discovery without requiring `Copyable` or `Data.Layer[R]`,
while `LayeredInductive` refines `InductiveUnion` with `Data.Layer[R]`.
`Indirect` (shared, reference-counted) and `Owned` (uniquely owned, move-only,
zero atomic overhead) provide recognizable child handles with reflection-based
iterative teardown for ordinary recursive structs and sums. `borrowed_visit`,
`bottom_up_fold`, `bottom_up_fold_mut`, `bottom_up_fold_memoized`,
`bottom_up_fold_memoized_mut`, and `structural_eq` operate iteratively by
borrow over any `InductiveUnion` in constant native stack space with typed
error propagation.
"""

from .protocols import (
    CaseList,
    Cases,
    ChildHandle,
    Data,
    Identifiable,
    InductiveUnion,
    LayeredInductive,
    SumView,
    Value,
)
from .data import Choice, Node
from .indirect import Indirect, Owned
from .algorithms import (
    BorrowVisitor,
    FoldHandler,
    borrowed_visit,
    borrowed_visit_memoized,
    bottom_up_fold,
    bottom_up_fold_memoized,
    bottom_up_fold_memoized_mut,
    bottom_up_fold_mut,
    structural_eq,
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
