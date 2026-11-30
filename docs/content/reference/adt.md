# fp.adt

`fp.adt` defines algebraic and inductive data types from ordinary Mojo structs.
Use `Choice` to store a non-recursive sum type in place, or `Node` for shared
values and recursive structures such as expression trees. Both conform directly
to `SumView` and support exhaustive pattern matching through
[fp.matching](matching.md).

For generic libraries over arbitrary recursive types—including ordinary
recursive structs and sums using `Indirect` (shared) or `Owned` (uniquely
owned, move-only) without `Data.Layer[R]`—conform to `InductiveUnion` and use
`borrowed_visit`, `borrowed_visit_memoized`, `bottom_up_fold`,
`bottom_up_fold_mut`, `bottom_up_fold_memoized`, `bottom_up_fold_memoized_mut`,
or `structural_eq`. Types that also provide a `Data.Layer[R]` family conform to
`LayeredInductive`.

For arena- or context-backed DAGs whose nodes are lightweight non-owning handles
(such as integer indices or columnar store references) where reading children
requires external context and may raise, conform to `GraphView` and use
`GraphScratch` with `dag_visit`, `dag_visit_memoized`, `dag_fold`, and
`dag_fold_memoized`.

The tutorial covers [algebraic data and pattern matching](../tutorial/matching.md),
[storage in place](../tutorial/choices.md) and
[inductive data types](../tutorial/recursion.md).

<!-- api: adt -->
