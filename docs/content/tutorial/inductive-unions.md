# 10. Custom inductive unions and DAGs

[Lesson 9](recursion.md) showed how to build shared recursive trees with
`Node[F]` and match them with `fp.match` and `fp.rewrite`. That model works
well when you want immutable, reference-counted trees and folded pattern
matching, but real programs sometimes need different ownership or storage:

- A **uniquely owned, move-only tree** with non-copyable payloads and zero
  reference-counting overhead.
- A **custom shared recursive struct** without writing a `Data.Layer[R]`
  wrapper.
- An **arena- or index-backed DAG** stored in a flat `List` or columnar buffer,
  where traversals run repeatedly with zero heap allocations.

`fp.adt` separates structural recursion from storage through two small
interfaces: `InductiveUnion` for self-contained recursive values, and
`GraphView` + `GraphScratch` for arena-backed DAGs.

## Choose a recursive representation

| Representation | Ownership & storage | Supports `fp.match` / `fp.rewrite` | Best for |
|---|---|---|---|
| **`Choice[F]`** | Inline `Variant` on the stack | `fp.match` (non-recursive) | Flat sum types with zero heap allocation |
| **`Node[F]`** (`LayeredInductive`) | Shared atomic reference-counted heap cells | Both `fp.match` and `fp.rewrite`, plus all `InductiveUnion` algorithms | Shared ASTs, expression simplification, structural rewriting |
| **`OwnedNode[F]`** (`LayeredInductive`, `MutInductiveUnion`, `ConsumableInductive`) | Unique move-only heap cells (zero refcount, 0B header <=16 cases) | Both `fp.match` and consuming `fp.rewrite` (`when_owned`), plus `mut_visit`, `mut_rewrite`, `consume_fold` | Move-only `Data` trees, zero-copy resource extraction, in-place mutation |
| **Custom `InductiveUnion` + `Indirect[Self]` / `Owned[Self]`** | Shared or unique handles (also supports native Mojo `union` via `Reclaimable`) | Non-recursive `fp.match` (or recursive if `LayeredInductive`), plus generic visits, folds, `structural_eq`, `structural_hash` | Custom recursive structs, native unions, or mutually-recursive handle graphs |
| **`GraphView` + `GraphScratch`** | External arena or index table; zero allocation once warmed | `dag_visit*` and `dag_fold*` (including stateful memoization) | Compiler IRs, columnar stores, repeated graph queries with pruning |

All five keep native stack depth constant: recursive teardowns, visits, folds,
and equality checks use an explicit worklist so million-node chains never
overflow the call stack.

## Build custom `Owned` and `Indirect` inductive unions

To make your own recursive type conform to `InductiveUnion`, declare two
associated types and two small read-only methods:

- `comptime Cases = Cases[...]` — the constructors in declaration order.
- `comptime Child = Owned[Self]` or `Indirect[Self]` — the child handle type
  stored inside recursive fields.
- `tag(self) -> Int` and `get[i](ref self) -> ref Self.Cases.Case[i]` —
  delegated straight to `Self.Cases.tag` and `Self.Cases.project[i]`.

Compile-time field reflection automatically discovers every field of type
`Child`, `List[Child]`, `Optional[Child]`, or `Array[Child, N]` inside your
constructors (and rejects hidden handles inside wrapper structs, nested sums, or
maps at compile time). Neither `Copyable` nor `Data.Layer[R]` is required. If
you wrap a native Mojo `union` in `Owned` or `Indirect`, conform it to
`Reclaimable` so iterative teardown can steal children from each case safely,
and use `Self.Cases.project_payload[i](self, v)` /
`Self.Cases.project_payload_mut[o, i](v)` inside `get` / `get_mut` to project
matched `case` arms without manual pointer casts. For `Data` types that need
unique ownership without writing a custom struct, use `OwnedNode[F]` directly
alongside `mut_visit`, `mut_rewrite`, `consume_fold`, consuming `fp.rewrite`,
and constant-stack `freeze` / `to_owned` conversions between `OwnedNode[F]` and
shared `Node[F]`. For top-down context over shared `InductiveUnion` DAGs, use
`StatefulFoldHandler` with `stateful_fold_memoized` and `GraphScratch`, or hash
any inductive value topology-invariantly with `structural_hash`.

!!! note "Where compile-time handle checks stop"
    `Data` declarations (`Node[F]` and `OwnedNode[F]`) substitute a probe type
    for `R`, so they catch any unsupported placement of a recursive field at
    compile time. Custom non-`Data` `InductiveUnion` types rely on field
    reflection, which catches wrapper structs, nested sums, `List`/`Optional`/
    `Array`/`Deque`/`LinkedList`/`Set`, homogeneous `Tuple`s, and `Dict[K, Child]`
    directly, but Mojo 1.3 cannot reflect into heterogeneous `Tuple`s, bare
    `Variant`s, plain non-`Reclaimable` native `union`s, or non-parametric
    `Dict` values—so keep `Child` handles out of those containers in custom
    inductive unions.

<!-- example: docs/examples/inductive_owned_and_indirect.mojo -->

Notice what one shared `SumAll` fold and one `NodeCounter` visitor can do across
two completely different memory layouts:

- **`OwnedTree` is strictly move-only.** `OwnedTagged` holds a non-copyable
  `Token`, and its children live behind `Owned[OwnedTree]`—direct heap boxes
  with no reference count. `bottom_up_fold` sums `small` to `42` and folds
  `deep` (20,000 nested nodes) to `20000` in constant stack space, then
  `Owned.__deinit__` tears down all 20,000 heap nodes iteratively when `deep`
  goes out of scope.
- **`SharedExpr` shares subtrees with `Indirect`.** Calling `shared.copy()`
  bumps an atomic reference count instead of cloning the subtree. Thirty
  doublings create a DAG with 2³⁰ paths through just 31 allocations. Because
  `Indirect` implements `Identifiable`, `bottom_up_fold_memoized_mut` computes
  `1073741824` in 31 fold steps, and `borrowed_visit_memoized` visits each
  unique node once.
- **`structural_eq` compares any `InductiveUnion` iteratively.** `a` and `b`
  are separate allocations with the same shape and leaf values, so
  `structural_eq(a, b)` returns `True` without recursion or copying handles.
- **No handles are copied during traversal.** Both `borrowed_visit` and
  `bottom_up_fold` borrow every constructor and child in place through
  `ChildHandle.deref`, so move-only fields never block inspection.

## Propagate typed errors and prune subtrees

`Node[F]` implements `LayeredInductive`, which refines `InductiveUnion` with
`Data.Layer[R]`. That means any `Node[F]` tree you build for `fp.match` also
works directly with `borrowed_visit`, `bottom_up_fold`, and `structural_eq`.

When a fold can fail—or when you already know a subtree's answer before
descending—set `comptime Error` on your `FoldHandler` and override `enter`:

<!-- example: docs/examples/inductive_typed_errors.mojo -->

- **Pre-order pruning with `enter`.** Returning `Optional(value)` from `enter`
  short-circuits that node before reading or descending into its children, and
  skips `fold` for that node. On `guarded`, `Skip(True, 14, bad)` returns `14`
  immediately, so `bad` (`10 // 0`) never runs: `h1.pruned` is `1`, only `Lit(3)`
  and `Mul` call `fold` (`h1.folded == 2`), and the result is `42`.
- **Typed error unwinding.** On `live`, `Skip(False, ...)` returns `None` from
  `enter`, so traversal descends into `Div(Lit(10), Lit(0))`. Raising
  `DivByZero(10)` stops the fold at once, cleans up pending frames and partial
  child results, and delivers the exact `DivByZero` struct to your `except`
  block—never erasing it to a stringly-typed `Error`.
- **Pruning visits too.** `BorrowVisitor` has the matching hooks: set
  `comptime Error` for typed visitor failures, and override `should_descend` to
  return `False` when you want to skip a node's children after inspecting the
  node itself.

## Traverse arena-backed DAGs with `GraphView` and `GraphScratch`

Compiler IRs, expression tables, and columnar graphs often live in a flat
`List` or arena where nodes are integer IDs rather than pointers. Reading a
node's children requires borrowing the arena (and might even raise a typed
error if an index is invalid or I/O-backed).

`GraphView` models that external read-only view, and `GraphScratch[V]` owns the
reusable memo table:

<!-- example: docs/examples/graph_arena_pruning.mojo -->

Walk through what happens on this six-node arena:

- **Context-dependent memoization (`State` + `state_key`).** `DepthWeightedFold`
  propagates a `UInt32` scope depth from parent to child in `child_state`. Leaf
  `0` (value `3`) is reached directly at depth `0` (`3`) and again through
  scope node `1` at depth `1` (`3 + 10 = 13`). Memoization keys entries by the
  pair `(state_key(state), node_key(node))`, so node `0` is evaluated once per
  distinct depth while shared node `1` is reused from cache on its second edge,
  giving `29` in `6` fold calls.
- **Pre-order pruning skips child reads.** Node `2` has `live = False`.
  `enter` returns `Optional(0)` before `dag_fold_memoized` even calls
  `child_count` or `child` on node `2`, so dead sub-DAGs cost one check.
- **O(1) scratch reuse.** Passing `fold_scratch` to a second
  `dag_fold_memoized` call advances an internal generation counter in O(1)
  without reallocating or zeroing the backing table.
- **Early-stopping search and `keep_memo=True`.** `FindValue` overrides
  `should_stop()` to halt the entire walk the moment it sees leaf `3` (taking
  only `4` visits: `5 -> 4 -> 3 -> 0`). Calling `dag_visit_memoized` again with
  `keep_memo=True` keeps the previous visited set, so revisiting root `5`
  performs `0` visits—useful when scanning a forest of roots that share
  sub-DAGs.

For a quick side-by-side comparison of all `fp.adt` traits and functions, see
the [`fp.adt` reference](../reference/adt.md). Next, bring Parts I and II
together in [11. Capstone 1 — A configuration processor](application.md).
