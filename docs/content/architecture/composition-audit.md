# Composition audit

Start with the smallest operation that decides **what gets evaluated**.
For example, `indexed().filter(p).map(f).count()` needs the predicate
but can discard `f`. Add another filter after the map and that filter
may need `f` on every accepted input. The same rule should decide what
a CPU loop calls and what a GPU launch must carry.

**Next priority.** Share the decision about membership, accepted values
and contributions across [indexed consumers](#one-guard-three-uses).
Then connect [composable folds](#2-derive-reductions-from-eligible-folds)
to the existing ordered reduction machinery. The [design principles](principles.md#cpu-and-gpu-compatibility)
apply to the components a job actually executes.

| Finding at `dc6541e` | What follows |
|---|---|
| [Borrowed Result folds](#result-branches) now share one dispatcher. [Completed searches](#the-stopping-contract) retain their answer. | Both previous findings are resolved. Keep the ownership and stopping tests. |
| [Products](#products-and-observable-call-order) have many native signatures but few execution rules. | Count independent decisions before trying to remove overloads. |
| [Array plans](#indexed-jobs) already reuse ordinary folds, maps and zips. | Start a new operation with a reference expression over those owners. |
| [Ordered folds](#ordered-folds) and independent reductions can have the same value law and different demand. | Preserve early stopping, permitted regrouping, moves and borrows separately. |

This source audit traces selected operations to their owners. The
[laws](laws.md) state the assumptions behind the equations. Tests and
[device qualification](tensor-producers.md#qualification-for-passes-361376)
supply evidence for particular specializations. The audit establishes
neither LLVM correctness nor universal device compatibility.

## What the inventory counts

At `dc6541e`, the [core API](../reference/index.md) covers 13 namespaces.
The export inventory lists 334 types, traits and aliases, 259 free
functions and 904 qualified methods. The **1,163 operation names** have
4,605 signature entries at 4,571 distinct source locations. Re-exports of
`as_unary`, `as_binary` and four `Interruption` methods account for the
difference.

The table groups the **1,831 entries across 101 operation names** whose
initial call, construction or branch was checked. Groups are disjoint.
One entry may specialize to several execution paths.

| Core declarations reviewed | Names | Signatures |
|---|---:|---:|
| `merge`, `split` | 2 | 242 |
| `Pipeline.fold`, `fold_owned` and `ensure` | 3 | 385 |
| `Pipeline.recover_if`, `or_else_if`, `map_both`, `redeem`, `redeem_with` | 5 | 664 |
| `Result.fold`, `fold_owned` and the six conditional or two-handler transformations below | 8 | 160 |
| Free `iteration.partition` | 1 | 7 |
| [Three sets of combinators](#how-much-execution-is-shared) on three surfaces | 63 | 349 |
| [Methods declared on `arrays.Plan`](#indexed-jobs) | 19 | 24 |

The inventory includes trait requirements. It excludes the optional
[NuMax extension](../reference/numax.md) and omits some operations
reached through native syntax. For example, `left & right` invokes
`Fold.__and__` and advancing an `Iter` invokes `Iter.__next__`. Inherited
and extension methods can be callable without a declaration on `Plan`.
The tensor routes below are traced separately.

To refresh the counts, compare `export_inventory()` in
`scripts/export_contract.py` with `docs/public-exports.json`. Group
`declaration_sites()` from `scripts/declaration_contract.py` by
`operation` for names and by `(path, line)` for distinct locations.
For each group above, inspect the first decision in the body and follow
the selected [shared implementation](overview.md#shared-mechanisms).
Count a factory separately from the operation it eventually runs.

### A small basis for portable computation

These are semantic responsibilities. Several already share one loop or
one native operation. Adding a trait for each row would create another
layer to maintain.

| Rule | Current owner or example | What composition must preserve |
|---|---|---|
| Invoke and sequence | `call_once`, `call_repeated`, `_pipe_at` | Receiver capability, arguments, error type and exact call order |
| Construct and eliminate products and alternatives | Native tuples, `MappedPair`, `Optional`, `Result.fold_once` | Explicit duplication, one selected branch and correct payload ownership |
| Read an indexed position | `_IndexedView._read`, `_Reindexed`, `_Pointwise`, `_ZipView` | Domain checks, original coordinates, origins and the right to repeat a read |
| Advance a state in order | `_indexed` for counted steps, `_consume` for demand-driven pulls | Initial state, step, optional emission, stopping and finalization |
| Combine adjacent summaries | `Monoid`, `_Combine`, `ParallelMonoid` | Identity, order, legal regrouping and defined intermediate values |
| Place a result | Host destinations, tensor `_Cell` and `_Fields`, native NuMax operations | Shape, disjoint writes, stable compaction, residency and completion |

A portable computation can run **inside** a host-only operation. For
example, a pure state transition can run inside a GPU row even when
constructing its source iterator, allocating output or synchronizing
belongs to the host. FP owns the meaning and simplifications of the
expression. NuMax and MAX own compatible native traversal and collectives.
Keep Python out of execution. Never transfer an input between devices
or silently fall back to the CPU to make a composition appear portable.

Some public operations also need an independent host contract. A family
instance determines injection, binding, branching and deferral. A tree
or graph traversal determines child order, sharing and reclamation.
An effect runtime owns suspension, cancellation and resource release.
Reuse the local computation within each of these boundaries. A scalar
kernel cannot supply the runtime guarantees.

### Where one name hides several operations

| Entry point | Paths observed in the declaration bodies |
|---|---|
| `Pipeline.fold` | 2 overloads run iteration consumers and return a pipeline. 121 consume a `Result` through `_fold_result_owned`, borrow its selected payload for the handler and return the handler's answer directly. |
| `Pipeline.fold_owned` | All 64 overloads call `_fold_result_owned`. They transfer the selected payload to the handler. |
| `iteration.partition` | 3 overloads build a conditional pair of folds, including two native predicate adapters. 4 construct independently pulled branches through `_branches`. Only the latter need queues, closing and overflow policies. |

The same name can also describe different evaluation times. For example,
`Iter.map` stores an adapter for later pulls. `Pipeline.map` delegates to
its selected family, which can run now, defer work or skip the callback
on an absent value.

## Function composition

The reusable rule for two successive stages is that every successful
output of the first must satisfy the input contract of the second. If the
first raises, the second must stay uncalled. A non-raising stage can still
mutate captured state.

| Public operation | How it executes | What to check |
|---|---|---|
| `call_once`, `call_repeated` | `callables.invoke` selects a consuming receiver when available for a one-shot call. Otherwise it uses repeated dispatch, preferring a mutable receiver over a shared one. | Handle thunk, unary and binary arity. Preserve the receiver's state and the exact raised type. |
| `invoke_borrowed`, `invoke_borrowed_once`, `invoke_borrowed_repeated` | The payload stays borrowed. The receiver can be shared, consumed or used mutably according to the selected entry point. | Distinguish the receiver lifetime from the payload origin. |
| `as_unary`, `as_binary`, `shared_ref`, `mut_ref` | Adapt the native function or borrow existing receiver storage. | A borrow must leave the owner usable when it ends. Preserve the distinction between a stored pointer and a captured closure. |
| `identity`, `pipe`, `flow`, `compose` | Forward an unchanged input, apply immediately, or store stages in forward or reverse execution order. Multi-stage execution shares `functions._pipeline._pipe_at`. | Account for zero and one stage and for a thunk or binary first stage where admitted. |
| `flip`, `tupled`, `untupled`, `partial` | Swap arguments, unpack a pair, construct a pair before calling, or bind a leading argument list. | `Partial._call` passes fresh copies of the bound arguments on every call. Pair rearrangement can transfer the original values. |
| `kleisli` | `functions.kleisli._compose_steps` builds a `Composition`. The next stage applies an input transformation, maps the payload or binds an effectful continuation. | The selected family determines which continuations run and when. |

For stored composition, `_StoredShared` and `_StoredExclusive` preserve
different access to the same tuple of stages. When a consuming stage needs
to move out, `_owned_cells` leaves the remaining stages owned for cleanup.
Any simplification has to release uncalled stages exactly once on failure.

### Products and observable call order

In `functions.products`, 120 overloads of `split` adapt arguments and
delegate to the general form. The same split of responsibilities holds
for `merge`. The general constructions reduce to four steps.

| Operation | Action |
|---|---|
| `first(f)` | Transform the left slot and forward the right slot. |
| `second(g)` | Forward the left slot and transform the right slot. |
| `split(f, g)` | Run `first(f)` followed by `second(g)` through `flow`. |
| `merge(f, g)` | Duplicate the input, then run `split(f, g)`. The left receives a copy and the right receives the original. |

For pure, terminating stages with equivalent copy and destruction behavior,
both expressions below yield `(h(f(x)), k(g(x)))`. Their successful call
orders differ.

| Expression | Calls |
|---|---|
| `merge(f, g).then(split(h, k))` | `f → g → h → k` |
| `merge(flow(f, h), flow(g, k))` | `f → h → g → k` |

If `g` raises, only the second expression has already run `h`.
`tests/laws/test_merge_laws.mojo` checks the value equation.
`tests/ownership/test_merge_ownership.mojo` checks copies, calls and
destruction, including failure of the left callback.

## Result branches

The basic operation in `data._result` selects one case and gives one
handler access to its payload. A handler that raises propagates a native
error. A handler that returns `Err` produces an ordinary carrier.

| Transformation | On `Ok(x)` | On `Err(e)` |
|---|---|---|
| `map(f)` | Wrap `f(x)` in `Ok` | Preserve `Err(e)` |
| `flat_map(f)` | Return `f(x)` | Preserve `Err(e)` |
| `map_err(g)` | Preserve `Ok(x)` | Wrap `g(e)` in `Err` |
| `or_else(g)` | Preserve `Ok(x)` | Return `g(e)` |
| `recover(g)` | Preserve `Ok(x)` | Wrap `g(e)` in `Ok` |

The owned transformation helper `_transform_result_owned` selects the
input case, the wrapping rule and the constructor. It delegates payload
transfer to `_fold_result_owned`. This lets `recover` change the case
without a separate way of taking ownership.

**Resolved at `f45a528`.** All 40 borrowed `Result.fold` overloads
now call `fold_once`. The four native combinations use `_NativeBorrowRef`
with the handler's original origin. One branch test selects the payload
for `invoke_borrowed_once`. The subject remains usable. Of the 24
`fold_owned` overloads, 20 call `fold_owned_once` and four adapt directly
to `_fold_result_owned`. All 24 reach that same owned dispatcher.

Keep both access modes. Check mixed handlers, native errors, lifetime
and use after a borrowed fold with `tests/ownership/test_result_fold_mixed.mojo`,
`tests/ownership/test_result_once.mojo` and
`tests/runtime/test_result_fold_mixed_abi.mojo`.

### Where family selection still matters

The six transformations below account for 862 `Pipeline` signatures
and 96 direct `Result` signatures. They show why deleting every apparent
duplicate at the public boundary would be premature.

| Operation | First route in `Pipeline` | Convergence on a direct `Result` |
|---|---|---|
| `ensure` | 99 use `_flat_map_as`, 99 call the carrier method. | 15 adapters forward to the remaining form, which uses `_conditional_result`. |
| `recover_if`, `or_else_if` | For each, 72 call the algebra helper and 72 call the carrier method. | For each, seven forward and nine call `_conditional_result` directly. |
| `map_both` | 64 call `_map_both`, 64 call the carrier method. | All 16 call `_result_both`. |
| `redeem`, `redeem_with` | For each, 64 use `_selected_redeem` and 60 call `_IntrinsicOutcome.apply` directly. | All 16 of each call `_result_both`. |

`_selected_redeem` itself calls the selected policy. For an intrinsic
result that policy already calls the carrier's method. A family can
instead control when the continuation runs and which carrier it returns.
Compare output family, native errors, handler consumption and callback
timing before merging any of these routes. The owned branch test already
has a single owner.

## Ordered folds

An ordered consumer owns its accumulator and borrows each item for one
step. `iteration.consumers.fold` starts it, `iteration._terminal._consume`
checks demand before pulling, and the consumer finishes once on success.
When demand is false initially, the consumer starts and finishes without
pulling. A callback raising `StopIteration` is a failure. Exhaustion comes
from the source.

| Operation | Composition | Extra obligation |
|---|---|---|
| `fold_left`, `fold_until` | Carry an initial value with unconditional demand or continue only while the state is `Continue`. | Transfer each input into the step. After `Break`, stop before the next pull. |
| `reduce_optional`, `reduce` | Seed from the first item and fold the rest. | Empty input yields absence or a distinct empty-reduction error. The owned array path seeds inside the loop to keep its cursor in place. |
| `sum(xs)`, `combine_all[M](xs)` | Use `_fold_map` with identity projection and `_Combine[M]`. Addition selects the numeric monoid. | Consume the projected operand. Keep operand order and the numeric type. |
| `sum()`, `combine_all[M]()` | Build `_Accumulated` with the same combination policy and `_operand`. | Copy each borrowed item to supply an owned right operand. |
| `count_where` | Run `count().filter(predicate)` for the input type. | Count visits according to predicate results, including observable calls on a source of known length. |
| `find`, `find_map` | Stop at the first accepted item or first present projection. | `find` tests a borrow and retains the original. `find_map` consumes the input and retains the projection. |
| `min_by`, `max_by` | Observe a key once per visited item and combine optional keyed candidates. | Replace on strict improvement only. Keep the earlier payload on ties and retain the left fold for partial orders. |

The same recurrence can support several implementations. For instance,
`_consume` can pull a cursor with `_pull` or let an adapter forward items
through `_drive`. Check that both stop at the same point. For resumable
adapters, compare the remaining cursor after a stop when the caller
retains the iterator. A consuming terminal gives up that cursor, but
extra pulls can still cause observable effects.

### Derive an invariant from a fold

In `tests/runtime/test_fold_transforms.mojo`, `positive` records a call,
doubles a positive integer and returns absence otherwise. The left
consumer is `(sum() & count()).take(2).filter_map(positive)`. Its sibling
counts every input from `range(-1, 6)`.

| Inputs processed | Left sum and count | Right count | Calls to `positive` |
|---|---|---|---|
| None | (0, 0) | 0 | 0 |
| −1, 0 | (0, 0) | 2 | 2 |
| −1, 0, 1 | (2, 1) | 3 | 3 |
| −1, 0, 1, 2 | (6, 2) | 4 | 4 |
| All seven inputs | (6, 2) | 7 | 4 |

For any prefix of length `i`, let `A` contain the doubled values of its
first two positive inputs, or all of them if fewer qualify. Within the
chosen integer range, the left state represents `(sum(A), len(A))`,
its remaining budget is `2 - len(A)` and the right count is `i`.
The call count is the length of the prefix up to and including the second
positive input, or `i` if it has yet to appear.

Each combinator contributes a part of the argument.

- `_Projected` skips absent results. Only a present result reaches `_Limited`,
  so the budget counts accepted values. Reversing the two wrappers would
  spend the budget on −1 and 0.
- `_Pair.live` takes the disjunction of the children's demand.
  `_Component.advance` checks each child separately. Once the left child
  stops, its projection and accumulator both stay untouched.

The same method extends to other consumers. `Fold.map` changes the final
answer. `contramap` changes what each step reads. For `group_by`, apply
the child invariant to the subsequence for each distinct key. The
classifier still runs for every input, even when a group has stopped.

A proof can check initialization, one arbitrary transition and exit.
For the compiled loop it must also relate the cursor to the prefix, justify
memory accesses and establish progress. The call count rules out a loop
that evaluates all seven projections and discards three answers.

See [several answers from one stream](../tutorial/iteration.md#get-several-answers-from-one-stream)
for the runnable consumer examples.

### The stopping contract

**Resolved at `a8ec099`.** An `_Accumulate` policy must preserve the
answer when `live` is false. `_FirstPresent[T]` is
`_RetainOptional[T, True]`. Its `combine` now returns an inactive
accumulator unchanged. The always-live form used for the last answer
still replaces it.

`tests/ownership/test_completed_search.mojo` installs a move-only
payload containing 42, then supplies absence and another payload
containing 8. The answer remains 42. Only the incoming 8 is destroyed.
The last-value policy then replaces 42 with 9. All three payloads
are destroyed exactly once by the end of the test.

Stopping a whole traversal and retaining a single completed branch are
separate obligations.

| Caller | Where it checks demand |
|---|---|
| `find_map` | `_map_accumulate` runs through `_consume`. The driver stops before another projection. |
| `find` | `_find_step` retains the matched input itself and uses the same demand policy. |
| `find_map_effect` | The family controls demand. In the default path, `algebra.protocols._Step._apply` retains an inactive branch before calling `_SearchStep`. |
| Applicative accumulation | The loop can continue for a live sibling. `algebra.protocols._Fold.call` can still hand a present item to `K.combine` on a completed branch. |

In `tests/runtime/test_iteration_effect_search.mojo`, one branch needs
another item while its sibling already holds 1. The final answers are
20 and 1, in that order, after two pulls and two callback invocations.
Preserving the answer does not license an extra callback.

## Indexed jobs

The 19 methods declared directly on `arrays.Plan` have 24 signatures.
An ordinary typed plan binds to indexed views. The tensor extension
borrows tiles on the input context. Both use the same node for a
logical operation. A numerical `FloatLike`
function can also stay generic until a tensor or typed stage fixes its
scalar type.

| Methods on `Plan` | Entries | First construction or decision |
|---|---:|---|
| `bind`, `run_into` | 2 | Bind the node or delegate to the host executor. Tensor destinations use extension methods. |
| `take`, `drop`, `slice` | 3 | Build `_Slice`. A strict slice checks its own domain even when a later operation discards everything. |
| `map`, `zip_with`, `broadcast` | 6 | Build `_Map` or `_Zip`, adapt a static callback or mark the right operand as a singleton. |
| `filter`, `filter_map` | 3 | Build `_Query` with a predicate and projection, or adapt a static optional stage first. |
| `any`, `all`, `sum` | 3 | Map a predicate to flags and combine with Boolean algebra, or bind the integral addition algebra when the dtype is known. |
| `combine_all`, `reduce`, `prefix`, `fold_rows`, `scan` | 5 | Store a request with `_Rows`. The target supplies the concrete consumer when the job runs. |
| `fork` | 2 | Choose the default sharing policy or record both branches and an explicit storage choice. |

### One guard, three uses

Consider the checked example in `experiments/numax/coordinate_jobs.mojo`.
From `[[0, 3, 5], [6, 0, -1]]`, keep positive values, compute `60 // x`
and keep quotients greater than 10. The accepted values are 20 and 12.
A zero must never reach division.

| What the consumer needs | What runs | What a miss means |
|---|---|---|
| Membership | The predicate and every preceding projection it needs. A final map can be erased after validation. | A false flag. Column counts are `[0, 1, 1]`. |
| Accepted values | A guarded read from `_Query._items` for a row fold. Stable compaction separately finds positions before projecting. | No consumer step. A row with no matches still starts and finishes its consumer. |
| One contribution at every coordinate | `_Query._contributions` maps a guarded read into the selected monoid. | The identity. An inclusive sum prefix keeps the previous total at that position. |

The optional stage stays intact through `_OnPresent` and `_NextRead`.
A direct read can reuse the payload. Stable compaction can read a
matching position again. The count test appends a host-only map that
would index an empty list. Removing that unused stage permits a GPU
count. Removing the division would change membership.

`iteration._selection_plan._Membership` already derives counts from
facts about a bound view and its predicate. An exact total is enough
to answer a Boolean query on that same domain. It generally gives no
positions. For instance, one hit in a two-row matrix could belong to
either row. Only a uniform decision or separate evidence for each slice
can justify a per-row shortcut.

### What already shares execution

| Operation | Canonical formulation | Boundary to keep |
|---|---|---|
| Singleton and axis broadcasts | Zip with a reindexed right operand. `_at_positions` binds repeated or matrix coordinates. | Check vector extent and matrix layout before reading. A vector slot cannot also supply a positional matrix. |
| Row folds | `_FoldRows._at` calls ordinary `fold` over a mapped or filtered range of positions. Both host and tensor row jobs use it. | Fresh consumer per row. Check demand before reading. An optional input accepted by the consumer stays intact. |
| Seeded scans | `arrays.terminals._scan_row` drives a transition via `_internal.loops._indexed` on host and tensor inputs. | The caller owns the carry and destination. Reverse traversal preserves emission coordinates. |
| Ordered totals and prefixes | The host prefix supplies a monoid step to the scan. The tensor tree combines adjacent summaries. Axis 0 reindexes reads by column. | A total needs no full prefix output. A parallel witness allows regrouping within its domain, never arbitrary permutation. |
| Pair outputs | Vector maps and forks share `_dense` and `_fill`. Paired row folds and maps both use `_Column`, `_Product` and field writes. | Each native scalar has its own resident vector. A fork marked expensive still stores its shared input once. |
| Joint statistics | `mean_variance` requests both outputs of NuMax's Welford reduction. The averages can feed an ordinary broadcast zip. | Check the divisor and empty slices. A projected reduction can still need a resident intermediate. |

The [runnable tensor example](../tutorial/numax.md#ordered-reductions-per-row-prefixes-scans-and-guarded-selection)
uses row means directly in a subtraction, square and sum. The
[tensor reference](../reference/numax.md) specifies shapes, completion
and optimization limits. The distinction between a reusable expression
and a fused kernel matters here. Sharing a formulation does not imply
that an intermediate disappears.

## How much execution is shared?

Three sets of operations in `scripts/operation_specs.py` account for
349 signatures across the free functions in `fp.iteration` and the
methods on `Iter` and `Pipeline`. Each count below describes the first
call or construction in those adapters. The [combinator reference](../reference/combinators.md)
lists the public calling forms.

| Set | Names per surface | Signatures | First implementation reached |
|---|---:|---:|---|
| `TERMINALS` | 7 | 114 | 57 use `_fold_map`, 38 use `_extremum`, 16 use `_find_map` and 3 build consumers. |
| `TRAVERSALS` | 8 | 121 | 65 use `_traverse_then`, 32 use `_traverse_as` and 24 use `_traverse_void`. |
| `EFFECT_REDUCTIONS` | 6 | 114 | 95 use `_fold_effect`, 17 use `_fold_map_effect` and 2 build a `Pipeline.fold_effect` stage awaiting its callback. |

Two boundaries matter when simplifying these routes.

- `algebra._traversal._traverse_then` normally traverses and maps a final
  operation inside the target effect. For eligible linear list collection
  it can accumulate the final form directly. Preserve the guards on
  destruction, expansion and failure. A later failure can otherwise leave
  work or observable drops that the original traversal would have skipped.
- `algebra._effect_combinators._fold_map_effect` constructs the monoid
  identity before binding the source, then delegates to `_fold_effect`.
  This initialization can raise even when the family defers the callbacks.
  Deferring the entire computation would change error timing.

## Next unification targets

These are proposals for library work. Start with existing calls and
require each change to remove an independent decision or let an
existing composition run safely on another target. Keep a separate
implementation when a native signature, ownership rule or measured
cost justifies it.

### 1. Share predicate decisions before selecting a terminal

Trace one predicate from `arrays._jobs._Query` through
`_Membership.for_rule`, tensor `_known`, vector `_mask`, axis counts and
`Plan._truth`. Today they share pieces of the proof or flag encoding,
but each consumer constructs its own route to the answer.

- Derive membership from the bound read domain and the last required
  predicate. Keep the original output validation before dropping an
  unused map. Reuse existing facts without a preliminary scan.
- Given an already proven count `k` on a domain of length `n`, derive
  `any` from `k > 0` and `all` from `k == n`. With unknown membership,
  keep the existing Boolean reduction. Do not allocate a count mask
  just to answer a Boolean. Opaque predicates may supply no facts.
- Reuse the zero-or-one contribution for vector masks and axis counts
  where the target accepts it. Keep the exact count range check, SIMD
  safety for mixed lanes and the Metal launch checks.

**Acceptance.** Compare empty, uniform, mixed, sliced and broadcast
inputs against a scalar reference. Include a partial projection, a
later predicate that needs it and a host-only map that a count skips.
A global count must never substitute for per-axis evidence.
`Iter.any` and `Iter.all` must still stop pulling immediately.

### 2. Derive reductions from eligible folds

A row consumer built from `combine_all`, `contramap`, `filter` and a
final `map` can describe the same computation as a guarded producer
followed by an ordered total. Today `_FoldRows._at` runs the consumer
sequentially within each row. An explicit `combine_all[P]` request can
use the tensor reduction tree.

Start with a user-defined monoid for which the caller has supplied a
`ParallelMonoid` witness. Check whether the existing consumer structure
can expose three operations without inspecting callback bodies.

1. Produce one contribution per position. Test the guard first and
   contribute the identity on a miss.
2. Combine adjacent summaries in order with the witnessed algebra.
3. Apply the final transformation once to the combined answer,
   including the identity for an empty row.

Require pure, total, independently readable inputs and stages, trivial
intermediate ownership, legal storage and explicit evidence for all
regrouping. A non-raising callback alone proves none of these.
Keep ordinary `Fold` semantics when evidence is missing. If exposing
the evidence needs a new public call, review that contract first.

**Acceptance.** In `tests/laws/test_fold_regrouping.mojo`, summing
squares of even inputs from 0 through 6 and adding one gives 57.
Finalizing both halves before combining gives 58. Taking the first
item independently in both halves also changes the answer. Compare
every adjacent split, a noncommutative monoid and an empty row.
Never infer a parallel reduction from `take`, arbitrary state updates
or floating addition alone.

### 3. Make stage preparation follow the expression

`functions.Composition` supplies the ordered stages. The tensor adapter
in `fp.numax._operand` still has to walk and rebuild several kinds of
callable. Check which stages can use the ordinary native field encoder
directly. For the remainder, reuse `_with_operand` and `_prepare_pair`
for the children and let each parent retain its own apply rule.
An eager chain and a short-circuiting guard have different rules even
when both contain two children.

**Acceptance.** Use a user-defined parameter record inside a flipped
binary head, a unary tail and a guarded pair. Compare direct calls,
host jobs and tensor jobs. Test an unused host-only final stage and
a required host-only stage separately. Keep the direct field borrow
in `MappedPair` unless the captured-value regression at Metal `-O0`
is ruled out. No second set of GPU versions of user functions is needed.

### 4. Derive result storage from product structure once

A paired consumer carries its tree through `_FormOf` and `_ResultForm`.
A vector map returning a pair discovers two scalar dtypes through
`_PairResult` and `_Storage`. A fork already knows both branch types.
All three eventually use the same field writer. Investigate whether
a structurally known producer such as `merge` can supply that same
result form directly, leaving tuple inspection only for an opaque
callback whose sole evidence is its return type.

**Acceptance.** Preserve inferred result types for generic callers,
independent mutable origins, empty outputs and the storage guarantee
of `fork[True]`. Check a mixed-dtype pair and a nested paired fold.
Nested mapped pairs remain a separate capability decision. A result
writer cannot by itself provide readable product scratch for a
parallel reduction.

### 5. Unify the contribution to a numerical reduction

A generic vector sum or product can feed a contribution to NuMax
directly. A projected axis statistic currently writes a resident tile
first. Trace both from the same typed producer. Use a native NuMax
operation when its layout, algebra and completion contract fits.
If an operation requires a tile, keep the explicit temporary and
measure it. Preserve the queued generic unary map and the completing
typed terminals.

**Acceptance.** Compare typed and inferred calls on static and dynamic
shapes. Count launches and intermediate bytes for the row-deviation
example. Check ordered first-nonzero, integer range, non-finite extrema,
empty slices and `ddof`. A tree reduction needs explicit permission to
regroup. Keep arbitrary folds sequential within each row.

### 6. Share the transition where ownership allows it

`control.fori_loop`, `control.scan`, indexed combination and array row
scans already use `_internal.loops._indexed`. Compare
`control.scan._scan_step` with `arrays.terminals._scan_row` at the
point where a step returns the next carry and an emission. Investigate
sharing that transition while retaining the distinct source and
destination operations. A consumed list can transfer move-only items.
A tensor read borrows storage. A fallible scan must clean up partially
constructed output.

**Acceptance.** Check reverse order, empty inputs, unequal carry and
emission types, typed failure and destruction order. Retain the two
adapters if sharing would introduce a copy, allocation or extra read.
The [stopping contract](#the-stopping-contract) still governs consumers
that can stop before the next item.

### 7. Extend the audit beyond array jobs

Start with the [family and carrier routes](#where-family-selection-still-matters)
for `ensure` and selective recovery. Compare their common domain with a
custom family that defers callbacks. Then trace flat matching, recursive
visits and effects. Keep local branch selection separate from recursive
worklists, memoization and the host scheduler.

For each remaining public name, record its reference expression, the
owner of each decision, the native boundary and one counterexample to
an unsafe rewrite. Reuse the [operation descriptions](#how-much-execution-is-shared)
and declaration inventory. Track how many independent implementations
remain after the change as well as how many signatures were reviewed.

## How to check a proposed rewrite

For a pure local rule, compare the original expression with a scalar
reference, a direct kernel where supported and the composed job.
Exercise scalar and SIMD host paths, then one Apple GPU for a routine
pass. Follow the [machine selection guidance](../contributing/development.md#choosing-a-machine)
for CUDA checks. Record compiler options, actual execution, expected
rejections and any untested targets. Cross-compilation alone establishes
no device result.

For future LLVM checks, write the expected contract independently of the
execution plan. If both derive stage order from the same faulty index,
they can agree on a reversed composition. As a control, applying doubling
then incrementing to zero must give one. Reversing those stages gives two.

Use the decomposition to propose intermediate assertions and loop
invariants. Check the actual emitted instructions or previously established
callee contracts for each covered specialization, target and set of build
options. A test can be retired only when the checked claims cover its
observations, including defined behavior, effects and cleanup. Keep
compile-time admission checks and any observations outside that boundary.

## Implementation plan for passes 377–388

Use the same scalar reference on each admitted target. Keep public
changes behind a separate review. An experiment that needs weaker
ownership, a new transfer or an unsupported native operation stops at
that boundary. Record the reason and keep the working formulation.

| Pass | Work | Acceptance check |
|---|---|---|
| 377 | Record the audit, baseline and scope. | Match the checked declarations, preserve both resolved findings and link this plan from the architecture section. |
| 378 | Reuse one membership calculation and flag representation for selection and Boolean answers. | Empty, uniform, mixed and unknown decisions agree with scalar iteration. No speculative calls or mask allocation for a Boolean answer. |
| 379 | Let reusable predicates enter the same Boolean job as static callbacks if approved. | Validate the bound domain, keep unknown predicates executable and keep iterator stopping separate. |
| 380 | Check which fold structures admit an explicit parallel witness. | Match the actual algebra under projection and final mapping. Reject limits, arbitrary updates, mismatched algebras and raising work. |
| 381 | Reuse the ordered tensor tree for eligible row summaries if approved. | Check all splits, multiple groups, guards, empty rows, noncommuting operands and exactly one finalization per answer. Preserve the sequential reference on the host. |
| 382 | Share preparation of composed operands. | Preserve direct field encoding where possible, short-circuiting guards, binary order and user-defined captures. |
| 383 | Unify product storage wherever structure is known. | One writer, independent column origins, mixed types, nested consumer products and the existing expensive-fork guarantee. |
| 384 | Consolidate numerical contributions at the NuMax boundary. | Preserve queueing, dtype, layout, destination and completion rules. Account for any retained projected tile. |
| 385 | Compare owned and borrowed scan transitions. | Reuse the lowest common step that preserves errors, move-only items, emission order and storage lifetimes. Check both directions. |
| 386 | Trace intrinsic and family-dependent branching. | Simplify equivalent routes without moving error construction or forcing deferred effects. Check both a native carrier and a selected family. |
| 387 | Refresh the inventory, examples and audit against the retained code. | Check API signatures, independent call counts, executable examples and links. Document any limits or rejected approaches. |
| 388 | Qualify the integrated changes. | Run core and device diagnostics, source and package clients, Python-free execution, one Apple GPU and the site checks. Record which targets actually ran. |

Use the [machine selection guidance](../contributing/development.md#choosing-a-machine).
Local CUDA compilation checks target admission. Routine execution uses
one Apple GPU. The user supplies no backend choice for a logical job.
