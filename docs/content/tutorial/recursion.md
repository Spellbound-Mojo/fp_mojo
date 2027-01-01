# 9. Inductive data types

When your data references itself—expression trees, syntax trees, folder
hierarchies, or graphs—declare the recursive slots with a type parameter `R`
and store the values in `Node`.

`fp.match` handles structural recursion over `Node` directly. Each clause tells
the matcher whether it wants a child subtree raw (as stored) or already
evaluated by the same match. Because traversal runs on an explicit heap stack,
trees millions of levels deep never overflow the call stack.

## Evaluate, render and simplify an expression

<!-- example: docs/examples/expression.mojo -->

Here `x` is `Add(Mul(1, 6), Add(4, 0))`. `render(x)` produces
`(1 * 6 + (4 + 0))`, and `evaluate(x)` gives `10`. `simplify` strips out
multiplying by `1` and adding `0`, turning `x` into `(6 + 4)` (still `10`).

- **Mark recursive fields with `R`.** `Add[R]` holds two fields of type `R`,
  and `Expr` forwards `R` so a stored `Add` holds two `Node[Expr]` children. A
  constructor like `If[C, B]` can use separate parameters when a clause wants
  to evaluate the condition while keeping the branches raw.
- **Ask for evaluated children.** Taking `Add[Int]` tells `fp.match` to
  evaluate both children with the same clauses first and hand you two `Int`s;
  `render` takes `Add[String]` and receives the rendered child strings.
- **Keep a branch unevaluated.** Taking `If[Int, E]` evaluates the condition
  but passes both branches as raw `Node`s. Returning `Next(chosen)` tells the
  matcher to evaluate *only* the selected branch—so `If(zero, big, 7)` returns
  `7` without ever touching `big` (a product of 2⁴⁰ ones).
- **Rewrite bottom-up.** `fp.rewrite` transforms a tree from the leaves up in a
  single pass. Write clauses only for constructors you want to change (their
  children are already rewritten); everything else rebuilds automatically, and
  unchanged subtrees are reused without copying. In the first rule, the guard
  names `Add[E]`, so the replacement lambda only needs `lambda (a) -> E: a.right`.
- **Share immutable subtrees.** Copying a `Node` shares it by reference count,
  so `Add(shared, shared)` points to the same node twice. After 61 doublings of
  `Num(2)`, `evaluate(shared)` returns `4611686018427387904`, computing each
  shared node only once per match.
- **Handle extreme depth safely.** Matching tracks pending frames on an
  explicit stack and drops nodes iteratively, so `deep` (a million nested
  `Add` nodes) evaluates to `1000000` without blowing the call stack.

## Lists and optional children

Recursive fields can also be `List[R]` or `Optional[R]`:

<!-- example: docs/examples/file_tree.mojo -->

`Folder[Int]` receives the already-summed sizes of every entry, and
`Shortcut[Int]` receives its target's size if present. `home` contains
`notes.txt` (`120`), `photos` (`5000`), a shortcut to `photos` (`5000`), and a
broken shortcut (`0`), totaling `10120`. By contrast, `listing` takes raw
`Shortcut[T]` so it prints `latest@` without chasing the target.

## Why every match terminates

Because a `Node` is immutable and can only point to nodes that already exist,
every `Node` graph is finite and acyclic. Structural recursion only descends
into children, and `Next` verifies at runtime that the node it jumps to has
strictly smaller height (aborting otherwise). That guarantees the matching
traversal always ends—any loops or extra matches you write *inside* a clause
are still ordinary Mojo code.

Next, build move-only `Owned` trees, custom `Indirect` structs without
`Data.Layer[R]`, and arena-backed `GraphView` DAGs in
[10. Custom inductive unions and DAGs](inductive-unions.md).
