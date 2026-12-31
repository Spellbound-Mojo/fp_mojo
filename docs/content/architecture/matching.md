# Algebraic data and matching

Algebraic data types describe a value through its constructors. Inductive types
add recursive fields, so constructors can build expressions, lists or trees
from smaller values. In FP Mojo, you declare those constructors as structs and
write match clauses to handle them.

The compiler checks that the clauses are exhaustive and their types agree.
For recursive values, the matching engine uses an explicit stack and follows
only children or `Next` values of smaller height. The traversal therefore
terminates on finite data without depending on native stack depth. Clauses
themselves are ordinary Mojo functions; the guarantees below distinguish
their behavior from the engine's traversal.

The [data and matching](../tutorial/matching.md) and
[recursive data](../tutorial/recursion.md) tutorials show complete programs;
the schematic forms below use the names of `docs/examples/expression.mojo`.

## Declaring data

A data type lists its constructors. Each constructor is an ordinary
`@fieldwise_init` struct; a field that holds a sub-value of the same type has
the type parameter `R`:

```text
struct Num(Copyable):                  var value: Int
struct Add[R: Value](Movable):         var left: R;  var right: R
struct If[C: Value, B: Value](Movable): var cond: C;  var then: B;  var other: B

struct Expr(Data):
    comptime Layer[R: Value] = Cases[Num, Add[R], If[R, R]]
```

- `Value` is `Movable & Deinitable`.
- `Layer[R]` is the type's constructors with every recursive position filled by
  `R`. A recursive position is a field of type `R`, `List[R]` or `Optional[R]`;
  any other use of `R` in a field is a compile error.
- A constructor may take several type parameters, as `If` does, so that a clause
  can treat its fields differently. The declaration passes `R` to each.
- Constructor names are distinct within a type. The same declaration describes
  a non-recursive sum type when none of its constructors has a recursive field.

## Values

`Node[F]` is a value of data type `F`: one constructor whose recursive fields
hold `Node[F]` values. A constructor converts to a `Node` implicitly:

```text
comptime E = Node[Expr]
var x: E = Num(2)
var e: E = Add(x, E(Add(x, x)))        # x is shared
```

- **Immutable and shared.** Copying a `Node` shares it, in constant time; nothing
  can change a node after construction.
- **Finite and acyclic by construction.** A node can only refer to nodes that
  already exist, so every node and everything it reaches form a finite directed
  acyclic graph. Shared sub-values make it a graph rather than a tree.
- **Inspection.** `node.isa[Num]()`, `node[Num]` (a reference; a wrong
  constructor aborts) and `node == Num(0)` for constructors that are
  `Equatable`.
- **Height.** Each node stores its height, the longest path to a leaf, computed
  once at construction.
- **Destruction** runs in a loop, so dropping a value a million levels deep—including
  repeated-child DAGs such as `Add(x, x)`, duplicate `List[Node]` elements, or
  mixed `Optional[Node]` links—does not recurse. When a cell's reference count
  reaches zero, each child handle is detached without incrementing its reference
  count and released directly; only children whose atomic release transitions to
  the last reference enter the work list. A non-recursive `Data` type frees its
  cell directly at compile time, and a node whose children remain shared
  elsewhere allocates no work list. Non-child payload fields and `List` buffers
  run their ordinary destructors once.
- **Cost.** One allocation per node, holding a 32-bit atomic reference count,
  a 31-bit height plus a 1-bit conservative internal-sharing flag (`MAY_SHARE`),
  and the node's own constructor, not space for the largest one: about 24 bytes
  per node of a binary tree whose leaves hold an `Int`. For a data type of at
  most 16 constructors the handle records which constructor it holds, so
  inspecting a node's constructor reads no memory; a wider type records it in
  the node. Copying increments the count, and releasing the only handle to a
  value skips the atomic decrement. Building, traversing and releasing a tree of
  262,143 nodes takes 0.5–0.8× the time of hand-written `ArcPointer` cells
  ([`node_*` benchmarks](../contributing/benchmarks.md#runtime-benchmarks)).
- **Limits.** At most 4,294,967,295 handles may refer to one value, and a value
  may be at most 2,147,483,647 levels high; exceeding either aborts.

## Values stored in place

`Choice[F]` is a value of a data type with no recursive field, stored where it
is declared in a native `Variant`:

```text
struct Shape(Data):
    comptime Layer[R: Value] = Cases[Circle, Rect]

var s: Choice[Shape] = Circle(1.0)
```

- **Ownership.** Copying a `Choice` copies its constructor; it is
  `Copyable`, or `ImplicitlyCopyable`, only when every constructor is. A
  constructor that is only `Movable` can be stored, and `unwrap[C]()` moves it
  out.
- **Storage.** A `Choice` adds no allocation or reference count beyond the
  constructor stored in its `Variant`.
- **Inspection.** `isa[C]()`, `s[C]` and `s == C(...)`, as for a `Node`.
- **Not recursive.** A field of type `R`, `List[R]` or `Optional[R]` is a
  compile error naming the field: a recursive value is a `Node`.

`Result[T, E]` (`Ok[T]` or `Err[E]`) and `ControlFlow[B, C]` (`Break[B]` or
`Continue[C]`) are stored the same way. A `Node` of a non-recursive type is
still valid, when sharing is wanted.

## Two-tier inductive protocol

Generic traversals, visitors, serializers and folds should not require every
recursive type to store its nodes in `Node[F]` or parameterize every constructor
by `R`. `fp.adt` therefore separates the structural contract into two tiers:

| Tier / capability | Trait | Purpose |
|---|---|---|
| Base sum projection | `SumView` | Exposes `Cases: CaseList`, `tag()`, and `get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]`. No `Copyable`, allocation, or `Layer[R]` requirement. `Cases.tag` and `Cases.project[i](self)` (which enforces at compile time that the owner stores a unique inline `Cases.Subject` field) implement `SumView` for inline `Variant` sums with zero unsafe code. Implemented directly by `Node`, `Choice`, `Result`, `ControlFlow`, and `Ior`, and dispatched uniformly through one `SumView` path in `fp.match`. |
| Recognizable child handle | `ChildHandle` | Marks structural child fields and exposes immutable `deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target`. Implemented by `Node`, `Indirect`, `Owned`, and custom handles. |
| Tier 1 inductive union | `InductiveUnion(SumView)` | Names `Child: ChildHandle` (`Child.Target == Self`), enabling compile-time discovery of `Child`, `List[Child]`, and `Optional[Child]` positions with neither `Copyable` nor `Data.Layer[R]`. |
| Tier 2 layered family | `LayeredInductive(InductiveUnion)` | Associates `Of: Data` (`Of.Layer[R]`) for typed folded clauses and bottom-up rewriting. Implemented by `Node`. |
| Allocation identity | `Identifiable` | Exposes `identity()` and `shared()` on shared handles (`Node`, `Indirect`) for identity checks, memoization, and pointer-short-circuiting equality without forcing every `SumView` or uniquely-owned tree to be reference-counted. |

The explicit immutable origin `[o: ImmOrigin, //]` prevents a mutable handle
binding from mutating shared or boxed storage through `get` or `deref`. Mojo
1.2's `std.builtin.enum_like.EnumLike._unsafe_get_enum_payload` preserves
receiver mutability and therefore remains unsuitable as the public immutable
view of a shared handle.

`fp.adt.indirect` provides two recognizable recursive handles that delegate
reflection-based iterative worklist teardown to `fp.adt._reclaim`:

- `Indirect[T]`: shared atomic-refcounted smart pointer (`ChildHandle`,
  `Identifiable`, `ImplicitlyCopyable`).
- `Owned[T]`: uniquely-owned move-only smart pointer (`ChildHandle`, `Movable`)
  with zero reference-count header or atomic operations and consuming `take()`.

`Node`, `Indirect`, and `Owned` all steal `Child`, `List[Child]`, and
`Optional[Child]` fields—directly on recursive structs or inside the unique
inline `Cases.Subject` of a `SumView`—and free descendants in constant native
stack space.

`borrowed_visit`, `borrowed_visit_memoized`, `bottom_up_fold`,
`bottom_up_fold_mut`, `bottom_up_fold_memoized`, `bottom_up_fold_memoized_mut`,
and `structural_eq` (`fp.adt.algorithms`) operate over any `InductiveUnion`
without depending on `Node`, `Indirect`, or `Owned`. Traversal borrows each node
through `ChildHandle.deref` using inline small-buffer stacks (`_SmallStack`,
up to 64 slots for small values) and compact flat cursor frames (16/24 bytes
fixed-arity, 24/32 bytes general), single-dispatch leaves, and a leaf-pruned
resume loop, producing zero reference-count traffic across shared DAGs,
stack-rooted inline sums, and uniquely-owned move-only trees alike.
`BorrowVisitor` (with optional `should_descend` pruning) and `FoldHandler` (with
optional `enter` pre-order short-circuiting) default `Error = Never` and
propagate typed errors (`raises Self.Error`) immediately while unwinding partial
results cleanly; `FoldHandler.fold` takes `mut self` so stateful algebras need
no interior mutability. `structural_eq` compares active tags and `Equatable`
non-child fields iteratively and short-circuits equal `Identifiable` handles in
constant time.

The ADT, graph and matching traversals share `adt._stack._PinnedStack`.
Its aligned inline storage stays at one address, and the live prefix owns
every initialized slot. `_SmallStack` checks capacity and moves those slots
on growth. Matching's `_ExactStack` uses a depth bound from the node height
to allocate at most once. Its push omits the growth check at compile time.
Zero-sized values need only a logical length under both policies.

For arena- or context-backed DAGs whose nodes are non-owning handles requiring
external context and potentially fallible reads, `fp.adt.graph` provides
`GraphView`, `GraphVisitor`, `GraphFoldHandler` (with `enter` pruning and
optional top-down `State` / `child_state` / `state_key`), and reusable
`GraphScratch` (O(1) generation-stamped 2-word `(state_key, node_key)` memo
table) powering `dag_visit`, `dag_visit_memoized`, `dag_fold`, and
`dag_fold_memoized` with zero heap allocation per call once warmed (depth ≤ 64).

Memoized and ordinary walks share the same iterative visit and fold loops.
The compiler removes the scratch table and frame keys for an ordinary walk,
so its fold can still return a move-only value. A memoized fold copies a
completed value into the table. Pruning runs before child lookup in both
cases. A visit marks a node when it pops the node from the stack, preserving
left-to-right order when several pending paths share a child.

The generation table probes for a matching key or the first vacant slot.
A visit can test and mark a node in one probe sequence. Replacing a live
entry keeps the table size and capacity unchanged. A stale slot still owns
its previous value until reuse, growth, generation wrap or destruction.

## Matching

```text
fp.match(e,
    lambda (n: Num) -> Int: n.value,
    lambda (a: Add[Int]) -> Int: a.left + a.right,
    lambda (c: If[Int, E]) -> Next[E]: Next(c.then if c.cond != 0 else c.other))
```

`fp.match(subject, clauses...)` takes one to sixteen clauses. A clause is a
plain function or a lambda without captures. Its parameter type says which
constructor it handles and how each field arrives:

| Clause field type | The field arrives |
|---|---|
| The constructor's own field type | As it is: copied, or shared for a `Node` |
| `R` in place of a recursive field | Evaluated first: the result of matching that child with the same clauses |
| `List[R]`, `Optional[R]` in place of `List[Node]`, `Optional[Node]` | Each element evaluated first |

A parameter of the whole type, `lambda (e: E) -> ...`, is a catch-all that
accepts any constructor as it is. A clause returns the result type, or
`Next(node)`: the result of this value is the result of matching `node` instead.

**Guards.** `fp.when[guard, clause]` is a clause that applies only when `guard`
returns true for the same argument; otherwise the next clause for that
constructor is tried. Literal and nested patterns are guards and nested
matches: `fp.when[lambda (a: Add[E]) -> Bool: a.left == Num(0), ...]`, or an
`fp.match` on a field inside a clause. Fields a declining clause had evaluated
are kept for the next one, so a field is evaluated at most once per value.

**Selection.** For a value with constructor `C`, the clauses for `C` and the
catch-alls are tried in the order written; the first that applies is used.
Clauses for different constructors may come in any order.

**Subjects that are not Nodes.** The subject may also be a value stored in
place (`Choice`, `Result`, `ControlFlow`), any user type conforming to
`SumView`, whose clauses take a constructor or the whole type, or a standard
`Optional[T]`, whose clauses take `T` for a present value, `NoneType` for an
absent one, or `Optional[T]`. A clause receives a reference to the stored
constructor or value, so nothing is copied, and guards, context, errors and
admission work as for a `Node`. There is nothing to evaluate first and nothing
to continue with, so evaluated fields and `Next` are for `Node` subjects only.
Any other value can be a subject too, matched by clauses that take its type.

**Context.** `fp.match(subject, clauses..., context=value)` passes the same
borrowed value to every clause as a second parameter, for data a clause needs
but the subject does not hold, such as an environment. Clauses do not capture
state, so a match is a deterministic function of its subject and context.

**Errors.** A clause may raise. Every clause raises `Never` or one common error
type, which the match raises unchanged. A raise stops the match immediately; no
later clause or sibling runs, and pending results are released.

## Rewriting

`fp.rewrite(node, clauses...)` transforms a value bottom-up. Clauses handle only
the constructors that change and return the new node; recursive fields arrive
already rewritten. Every other node is rebuilt from its rewritten children, and
a node whose children are unchanged is reused, so sharing is preserved:

```text
fp.rewrite(e,
    fp.when[lambda (a: Add[E]) -> Bool: a.left == Num(0),
            lambda (a: Add[E]) -> E: a.right])
```

A rewrite is a single pass; it is not repeated until nothing changes. A rewrite
clause takes a constructor, never the whole type.

## Several subjects

`fp.match((a, b), clauses...)` matches two or three values together. Each clause
takes one parameter per component, as for a single subject: a constructor (for a
`Node`, as stored) or the whole type, the type of a present `Optional` value or
`NoneType`, or the component's own type. The first clause whose parameters all
apply and that does not decline is used, and every combination of cases must be
covered. Fields of several subjects arrive as they are; evaluated fields and
`Next` are not available with several subjects. The tuple holds its
components: a `Node` is shared into it, and a value that is not implicitly
copyable is copied with `.copy()` or moved with `^`.

## Admission

The compiler checks the following rules before a match can run. Diagnostics
identify a constructor or a clause's position, counting from 0:

- Every constructor has a clause that cannot decline, or a catch-all does; with
  several subjects, every combination of constructors does.
- A clause that can never be selected, because earlier clauses that cannot
  decline cover everything it applies to, is an error.
- A clause's parameter is a constructor of the subject's type, the whole type, or
  a context, `Optional` case or component type as above; each field follows the
  table above.
- Every clause produces the same result type, apart from `Next`, and at least
  one produces a value.
- Every clause raises `Never` or the common error type.
- With a context, every clause's second parameter is the context's type.
- Fields that arrive as they are and are not `Node`s must be `Copyable`; a
  guarded clause that evaluates fields needs a `Copyable` result.

## Guarantees and their sources

| Guarantee | Source |
|---|---|
| Exhaustive and well typed | The admission rules |
| Terminates on finite data | Evaluated fields are strict sub-components of the matched value, and `Next` must continue with a value of smaller height (checked once per step; a violation aborts). Values are finite and acyclic, so every chain of steps is finite. |
| No stack limit | Pending values are kept on an explicit stack in one loop; nothing recurses natively |
| Shared sub-values once | When the result type is `Copyable`, a node referenced more than once is evaluated once per match and its result copied to every use; otherwise once per occurrence |
| Only demanded work | A field is evaluated only if a clause that is tried asks for it; the branch an `If` does not take is never evaluated |

The guarantees cover the matching itself. A clause is an ordinary function: its
own loops, or another match it starts on a different value, are ordinary code.

## Execution

A match runs one loop over a stack of pending values. At compile time, the
engine builds a plan for each constructor: which clauses to try, which fields
each clause needs evaluated, and where their results belong. Each pending value
occupies a 32-byte frame containing the value, its current step in the plan,
and the position where its children's results begin on the value stack.

- The frame on top runs its steps until it needs a child. The child is started
  at once: if it completes in one step, as a leaf does, its result is pushed and
  no frame is made; otherwise its frame is pushed and the loop continues with it.
- When a clause runs, the results of the fields it takes are popped from the
  value stack into its argument; the other fields are copied from the value.
  The result is pushed for the parent, or, for `Next`, the frame continues with
  the new value.
- A declining `when` clause receives copies, so the results stay for the next
  clause, which evaluates only the fields not evaluated yet.

The inline dispatcher handles tuples and single subjects that need no
traversal. This includes a single `Node` when the clauses borrow its stored
constructors or the whole node without folding children or returning `Next`.
It allocates no frame stack or memo table.

At compile time, `_SubjectKind` classifies a subject as a `SumView`,
an `Optional`, a borrowed context or a plain value. `Node` and `Choice`
share the `SumView` path and keep their own diagnostic wording.
The private `_Selection` union records what each parameter can borrow.
`.whole()` accepts every case, `.one(i)` selects a constructor or an
`Optional` case, and `.invalid()` rejects the signature during admission.

The compiler checks reachability and exhaustiveness by running `_covers`
on the possible combinations of tags. Dispatch reads each sum's tag or
optional's presence once and uses the same test on the live combination.
When a clause covers every remaining combination, it skips the tag test.
A false guard still tries the next clause.

For recursive `Node` matches, the engine lowers statically after admission into
one of two flat iterative loops:

- **Fixed-arity fast path (`_run_fast`)**: selected automatically whenever there
  is no `rewrite`, no `Next`, no `fp.when` guards, and every folded field is a
  direct `Node[F]` child. Uses `root._height()` to bound both stacks upfront
  (inline stack storage for `height <= 64`, one exact heap allocation above
  that, with zero capacity checks or reallocations inside the loop), packs the
  child-ordinal bit into bit 3 of the 16-byte-aligned raw handle word (8 bytes
  per frame with single-nibble state dispatch when unmemoized with `K ≤ 8` and
  arity `≤ 2`; 16-byte frames otherwise), evaluates leaf children inline
  without pushing frames, and passes the most recent child result through a
  local accumulator register (`acc`) so unary nodes and chains perform zero
  value-stack traffic.
- **General loop (`_run_general`)**: handles guards, `Next`, `List`/`Optional`
  folded fields, and `rewrite`, hoisting `Next` continuation dispatch out of
  `_start` and pruning non-suspending constructors from `_advance`.

Structural folds and fixed-arity matches use `adt._fields._FoldFields` to
count selected children, find each child's stored field, and identify
constructors that suspend. A structural fold selects every recursive field.
A match selects only the fields that its clause evaluates. For example,
a raw `List[Node[F]]` is data for the clause, while folding that list
requires the general loop. Fixed frames admit up to 255 direct children.
The leaf test uses a 64-bit mask for up to 64 constructors and dispatches
by tag for larger sets. The structural fold validates the tag before
testing it. Each engine keeps its own frames and stack allocation policy.

Memoization uses two complementary mechanisms shared with `fp.adt.algorithms`
via `fp.adt._memo`:

- **Zero-cost strict-tree proof (`MAY_SHARE`)**: because `Node[F]` is immutable
  and acyclic, any node reachable via two paths from `root` has a lowest common
  ancestor whose construction observed either `count > 1` on a direct child or
  `MAY_SHARE` on a child. Checking `root._may_share()` once at entry runs
  strict trees on the completely unmemoized fast loop with zero per-node
  refcount reads (matches with `Next` stay memoized because a continuation can
  jump to an external DAG).
- **Out-of-line `_MemoTable` (`_LazyMemo`)**: when `MAY_SHARE` is set, the loop
  holds only an 8-byte null pointer until the first shared node is stored,
  calling `@no_inline` helpers backed by an append-only Fibonacci-hashed
  open-addressed pointer table rather than inlining `std.collections.Dict`.

The ordinary memo table shares one linear probe between lookup and
insertion. Key zero has a separate optional value. Nonzero keys grow the
table at its load threshold before probing, including on replacement.
`GraphScratch` keeps its own two-word probe because a vacant slot in the
current generation can still own a value from an earlier generation.
Reusing the slot, growing the table or destroying it releases that value.

Constructor dispatch, field movement and argument construction are generated
from the clause types, and `@always_inline` on the forwarding match wrappers
devirtualizes literal clause lambdas into the loop; no pattern is interpreted at
run time.

With clauses that do almost nothing, on an x86-64 host
(`tests/benchmarks/bench_match.mojo` and `tests/benchmarks/bench_node.mojo`,
Mojo 1.2.0, AOT `-O3`):

| Value | Hand-written recursion | `fp.match` |
|---|---|---|
| Large binary tree, 262,143 values (`match_large`) | 1× (about 1.4 ns per value) | about 1.17× |
| Balanced tree, 9,556 values (`match_balanced`) | 1× (about 1.2 ns per value) | about 1.03–1.07× |
| Chain 10,000 deep (`match_chain`) | 1× (about 8.5 ns per value) | about 0.35× (2.9× faster) |
| 32 path-copy revisions of 65,535 values (`node_revisions`, shared DAG memo) | 1× (`ArcPointer` + rec) | about 0.95× (faster than native) |
| Balanced rewrite, 9,556 values (`rewrite_balanced`) | 1× | about 1.2× |

Hand-written recursion over a `Node` reads each value's constructor from its
handle and its fields from one small cell, so it costs about a nanosecond per
value, and the loop's own work per value (dispatch on its plan, pushing and
popping frames and results) is most of a match's time. Before values were
stored in compact cells, the same benchmark measured about 3× and 1.2×: the
memory traffic of larger, scattered nodes was a larger share of both sides,
and a hand-written explicit-stack loop then took about 2.4× and 0.9×.
`fp.rewrite`, which allocates the values it rebuilds, takes about 1.1× the
hand-written version. The trip count
of the loop plays no part: recursion does not know the depth in advance either.

## Compile time

The clause forms are one generated overload per clause count and form (see
`scripts/generate_plain_overloads.py`): Mojo 1.1 reads a plain function's
signature only at a parameter of its function type. The generated signatures
spell the result and error types flat over the clause types, because deriving
them from the clause list takes compile time exponential in the number of
clauses ([native boundaries](native-boundaries.md#generic-code)).
Importing `fp.matching` adds about a second to a cold build, and a program that
matches and rewrites an expression type builds in about 8 seconds at O3.

## Limits

- Sixteen clauses per match and three subjects.
- Clauses do not capture; use `context=` or a component of a subject tuple.
- Recursion over several subjects, matches that return references into the
  subject, and values computed on demand are not provided.
- A match borrows; it never consumes its subject. Consuming access belongs to
  the types: `Choice.unwrap`, `Result.fold_owned`, `Optional.take`.
- A bare `Variant` or [native union](mojo-13.md#phase-5-native-sums) is
  a single case for coverage. A clause borrows the whole value. For
  selection by constructor type, store the alternatives in a `Choice`.
- `Optional[NoneType]` would bind `NoneType` for both presence and absence.
  The matcher rejects this subject even when a clause takes the whole
  optional.
