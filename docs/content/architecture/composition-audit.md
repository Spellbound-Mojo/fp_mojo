# Composition audit

Start with the smallest operation that decides **what gets evaluated**.
For example, `indexed().filter(p).map(f).count()` needs the predicate
but can discard `f`. Add another filter after the map and that filter
may need `f` on every accepted input. The same rule should decide what
a CPU loop calls and what a GPU launch must carry.

The [operation index](operation-basis.md) covers all 1,183 public
operation names in the core inventory. To follow a computation, start
with its row, then resolve the selected carrier, callback and storage.
For example, a variadic product starts with a singleton and extends it
with the same binary operation as `map2`. Its family decides when to
evaluate the next operand.

| Finding | What follows |
|---|---|
| [Borrowed Result folds](#result-branches) now share one dispatcher. [Completed searches](#the-stopping-contract) retain their answer. | Both previous findings are resolved. Keep the ownership and stopping tests. |
| [Products](#products-and-observable-call-order) have many native signatures but few execution rules. | Count independent decisions before trying to remove overloads. |
| [All 104 inventoried algebra operations](#algebra-and-family-selection) have a first decision or protocol boundary recorded. | Follow the selected family to determine evaluation, storage and stopping. |
| [Sequential layers](#when-a-layer-runs-the-right-effect) derive lazy products from guarded bind. | Leave scheduling to the base family for parallel products. |
| [Matching and rewriting](#matching-and-rewriting) derive coverage and reachability from the same clause order. | Preserve how each path handles a declined guard and what it does after the last decline. |
| [Array plans](#indexed-jobs) already reuse ordinary folds, maps and zips. The [latest tensor work](#results-of-passes-506545) shares selected views, range scans and output writers. | Start a new operation with a reference expression over those owners. |
| [Ordered folds](#ordered-folds) and independent reductions can have the same value law and different demand. | Preserve early stopping, permitted regrouping, moves and borrows separately. |

The sections below examine selected derivations in detail. The
[laws](laws.md) state the assumptions behind the equations. Tests and
[device qualification](#qualification-for-passes-377388)
supply evidence for particular specializations. The audit establishes
neither LLVM correctness nor universal device compatibility.

## What the inventory counts

The [core API](../reference/index.md) covers 13 namespaces.
The export inventory lists 334 types, traits and aliases, 259 free
functions and 924 qualified methods. The **1,183 operation names** have
4,639 signature entries at 4,605 distinct source locations. Re-exports of
`as_unary`, `as_binary` and four `Interruption` methods account for the
difference.

The [operation index](operation-basis.md) groups every name by its
first execution decision, constructor or protocol requirement. Rows
in each namespace are disjoint. The index covers the 12 namespaces
with operations. `fp.algebra.contracts` exports types only. Of the
4,639 entries, 140 declare protocol methods. The implementation
chosen by a caller can introduce further obligations.

| Namespace | Names | Signatures |
|---|---:|---:|
| [`fp.callables`](operation-basis.md#fpcallables) | 38 | 104 |
| [`fp.functions`](operation-basis.md#fpfunctions) | 142 | 2,431 |
| [`fp.data`](operation-basis.md#fpdata) | 62 | 299 |
| [`fp.matching`](operation-basis.md#fpmatching) | 9 | 105 |
| [`fp.algebra`](operation-basis.md#fpalgebra) | 104 | 177 |
| [`fp.control`](operation-basis.md#fpcontrol) | 5 | 39 |
| [`fp.iteration`](operation-basis.md#fpiteration) | 174 | 589 |
| [`fp.arrays`](operation-basis.md#fparrays) | 69 | 112 |
| [`fp.adt`](operation-basis.md#fpadt) | 107 | 114 |
| [`fp.effects`](operation-basis.md#fpeffects) | 272 | 424 |
| [`fp.effects.async_runtime`](operation-basis.md#fpeffectsasync_runtime) | 189 | 233 |
| [`fp.effects.async_runtime.protocols`](operation-basis.md#fpeffectsasync_runtimeprotocols) | 12 | 12 |
| **Total** | **1,183** | **4,639** |

`pixi run -e docs --locked docs-check` rejects missing, duplicate and
unknown operations and a changed number of declarations in a row.
The existing export check catches signature and provider changes.
Both checks need a human review when a body changes without changing
its signature.

The inventory excludes the optional
[NuMax extension](../reference/numax.md) and omits some operations
reached through native syntax. For example, `left & right` invokes
`Fold.__and__` and advancing an `Iter` invokes `Iter.__next__`. Inherited
and extension methods can be callable without a declaration on `Plan`.
The tensor routes below are traced separately.

To refresh the counts, compare `export_inventory()` in
`scripts/export_contract.py` with `docs/public-exports.json`. Group
`declaration_sites()` from `scripts/declaration_contract.py` by
`operation` for names and by `(path, line)` for distinct locations.
For each operation, inspect the first decision in the body and follow
the selected [shared implementation](overview.md#shared-mechanisms).
Count a factory separately from the operation it eventually runs. Use
`split_public_name` in `scripts/module_layout.py` to distinguish a method
from a free function in a nested namespace.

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

The 225 signatures for immediate and stored pipelines divide as follows.

| Entry points | Signatures | Where execution begins |
|---|---:|---|
| `pipe` | 34 | 29 forward to another overload. One returns the input, three call a single function directly and one checks the result types and runs `_pipe_at` for a nonempty pack. |
| `flow`, `compose` | 136 | Each has 45 forms that build a `Composition` and 21 that adapt arguments and call the same constructor function again. The zero- and one-stage cases of `compose` delegate to `flow`, which returns an identity or the stage itself. |
| `Composition.then`, `Composition.compose` | 46 | 44 adapt a stage. The other two call `_extend` to append or prepend in logical order. |
| `Composition.call`, `call_mut`, `call_once` | 9 | For each receiver mode the unary case enters `_pipe_at` at stage zero. A thunk or binary head runs first and the rest start at stage one. |

For stored composition, `_StoredShared` and `_StoredExclusive` preserve
different access to the same tuple of stages. When no stage needs to move
out, `call_once` delegates to `call_mut`. Otherwise `_owned_cells` leaves
the remaining stages owned for cleanup.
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

## Algebra and family selection

The [algebra API](../reference/algebra.md) already distinguishes what a
family must supply from what FP can derive. The 28 free functions have
101 signatures. The following derivations apply to the family selected
at the call site. They do not assume that every family is a monad.

| Free functions | Signatures | Operation that supplies the behavior |
|---|---:|---|
| `map`, `flat_map`, `traverse` | 21 | For each, one entry calls the family directly and six adapt a native callback through `_map_as`, `_flat_map_as` or `_traverse_as`. |
| `pure`, `fail`, `map2_lazy`, `empty`, `combine` | 5 | The family's payload constructor, stored failure or lazy combination, or the selected algebra's identity or binary operation. |
| `map2`, `ap`, `product`, `product_l`, `product_r` | 5 | `map2` supplies a ready right operand to `map2_lazy`. The other four choose `_Apply`, `_Pair` or a side of `_KeepOperand` as the combiner. |
| `flatten`, `sequence`, `compact` | 3 | Supply `Identity` to `flat_map`, `traverse` or `filter_map`, respectively. |
| `filter`, `filter_not`, `filter_map` | 11 | `_filter_with` selects the borrowed predicate or its negation for the family's `filter`. A consuming projection uses the separate `filter_map` capability. |
| `if_effect`, `or_else_absent`, `get_or_else_effect` | 30 | Bind a continuation through `_flat_map_as`. The Boolean selects a thunk. An absent optional demands the fallback. On presence the two fallback operations differ in whether they keep the optional wrapper. |
| `tail_rec_m` | 3 | `_fold_effect` over `_LoopTicks` carries a continuation or a completed answer. A final map extracts the answer. |
| `par_traverse`, `par_sequence` | 8 | Traverse into the parallel counterpart of the chosen family. Sequencing supplies `Identity`. |
| `par_traverse_n`, `par_sequence_n`, `par_traverse_void_n` | 15 | Check the limit before `_limited_as` enters the target's bounded loop. Collect answers or discard them according to the request. |

### How a product grows

On `Pipeline`, the seven `map2` signatures and the three binary product
methods call `algebra.protocols._map2_as`. The single `ap` and `flatten`
methods delegate to the free functions. The single `sequence` method
calls the source family's `traverse` with `Identity`.

The other 116 signatures are [variadic combinations](../reference/combinators.md#combine-and-inspect-effects).
`product_n` and `par_product_n` each call `algebra._nary._ProductRun.run`.
`map_n` and `par_map_n` have 57 forms apiece. All call `_map_n_as`,
which uses the same product and maps the final callback over its result.
The parallel forms change the family used for these steps.

1. Map `_Singleton` over the first carrier. With no further operands,
   each successful payload is already a one-element tuple.
2. For each remaining carrier, take its slot from `_owned_cells` once.
   Combine it with the current prefix using `_AppendTuple`. The result
   is a flat tuple inside the family.
3. On a native error, unvisited slots still own their contents. A stored
   failure follows the family's combination rule. A deferred family can
   build a recipe here and run its callbacks later.

**Invariant to check.** After combining the first `k` operands, the
carrier represents exactly their ordered product under the chosen
family. The untouched slots own operands `k + 1` onward. For lists,
the last input varies fastest. For ordinary `Result`, the first stored
error wins. For validation, errors combine in operand order. These
observations distinguish the policies even when all successes agree.

For example, `tests/runtime/test_parallel_validation.mojo` combines
failures at positions one and three with a success in the middle.
The result contains both errors in order and the final constructor
receives no call. An implementation that stops at the first failure
would violate this contract. The same test checks a singleton and a
nine-operand product.

**Shared binary step.** `_ProductRun.step` passes the next carrier and
`_AppendTuple` to `_map2_as`. Only that helper wraps the right carrier
in `_ValueThunk` and calls `_map2_lazy_as` for these operations. The thunk can
transfer an already-built value once. For example, an absent left
`Optional` skips the thunk and the combiner. The right carrier has
already been constructed and still needs cleanup.

The binary signatures still require the family's operation predicate
through `OperationCompatible` or `FamilyCompatible`. Variadic signatures
admit the operand pack separately. The shared helper checks the step's
native error against the enclosing error type. A direct binary call
still avoids the extra tuple pass over a Cartesian list.

`tests/device/test_pure_host.mojo` compares each lane with independent
arithmetic. The same expression runs in `test_pure_arrays.mojo` over
131 inputs and three offsets. It distinguishes absence, success, the
first error and the sum of two errors. These fixed-size products need
only local storage. A Cartesian `List` product allocates a variable
number of owned elements on the host. Running an asynchronous product
also needs the host scheduler, cancellation and cleanup.

### When a layer runs the right effect

For `OptionalT[M]` and `ResultT[M, E]`, `_NestedLayer._bind` gives
the base monad a guarded callback. The guard supplies one decision.
On absence or a stored error it lifts that outcome through `M.pure`.
On success it passes the payload to the callback. Both paths retain the
base's concrete representation for the chosen action.

* `flat_map` uses the caller's continuation.
* `map2_lazy` uses `_LayerRight`. The first successful branch produces
  the right carrier and maps the partially applied combiner over it.
  Repeated branches reuse the cached right carrier and copy the
  combiner. A base with no successes never forces the right thunk.
* The parallel layer asks the base's parallel operation to run the
  effects. Once both inner values exist, `_InnerCombine` calls
  [the same binary step](#how-a-product-grows) as an ordinary product.

For example, give the left writer log 1 and the right writer log 2.
The sequential product keeps 1 when the left fails and 3 when only the
right fails. The fixed-size device test checks those logs and the
payload in each lane. The same source runs on Metal and cross-compiles
for the T4. A concurrent `Async` base needs a host scheduler, timers
and cancellation. The virtual-clock clients `par_fluent.mojo` and
`par_layers.mojo` in `experiments/async-state-machines/tests` check
concurrency, stored error order and cleanup on the host.

### Which constructor does a layer use?

`OptionalFamily` and `ResultFamily[E]` each choose a single
`_PureAction[A]`. Both `pure` and the identity-base `lift` invoke it.
Traversal maps it over the produced carrier. A transformer lifting a
base action maps that same constructor inside the base. For instance,
lifting a reader into `OptionalT` must still produce a reader mapped by
`_Present[A]`. An extra wrapper would change the type of the deferred
action. `test_algebra_transformer_lift.mojo` checks that type for
`Reader` and the corresponding `_OkOf[A, E]` type for `State`.

| Family | Operations | First decision or primitive |
|---|---|---|
| Identity | `pure`, `map` | Return the payload through `Identity` or invoke the callback once. |
| Identity | `flat_map`, `traverse` | Check the input and use `map`. The callback result already has the required shape. |
| Identity | `map2_lazy` | Force the right input once before the binary call. Both calls retain their native errors. |
| Result | `pure`, `lift`, `fail` | Use the data constructors `_keep_ok` through `_OkOf`, or `_keep_err` for failure. |
| Result | `map`, `flat_map`, `or_else`, `bimap` | Call the corresponding consuming method on `Result`. The two-sided operation calls `map_both`. |
| Result | `traverse` | `_ResultGuard` preserves an error or runs the producer and maps `_OkOf` over its result. |
| Result | `map2_lazy` | `_result_map2` with the first-error policy skips the right input on a left error. Validation selects an accumulating policy. |

### Consuming an Optional

`algebra._branches._optional_choose` consumes an optional and a context.
It moves the context into exactly one branch. Only the present branch
can take a payload. That rule also applies when the context owns a
move-only callback, a thunk or both.

| Operation | Derivation |
|---|---|
| `pure`, `lift` | Construct a present value. |
| `traverse[G]` | `_OptionalGuard` chooses between pure absence and the producer followed by a map of `_Present` in `G`. |
| `map` | Traverse into `IdentityFamily`. A callback returning an optional still produces a nested optional. |
| `flat_map`, `filter_map` | Bind uses the same guard with the identity target and passes through the callback's optional. Filtering by a consuming projection uses bind directly. |
| `map2_lazy` | Choose on the left. On presence bind the first argument, force the right once and map the bound callback over it. |
| `get_or`, `get_or_else`, `to_result` | On an optional, all 17 pipeline signatures select the default or construct the stored error only on absence. An eager default is already built and travels in a value thunk. |

The other nine pipeline default signatures delegate to `Result`. Its
eight default signatures converge on `value_or` through a thunk that
ignores the stored error. The [consuming Result fold](#result-branches)
selects the branch. The two effectful absence operations instead join
the selected action in the base family through `_AbsentFallback`.

For a skipped right operand, the factory must be released before the
combiner. If the factory throws, the combiner must be released before
the left payload. `test_context_map2_contract_ownership.mojo` checks
these orders independently of the result. The local device expression
checks defaults, conversion to a stored error and effectful fallback
using a concrete `Thunk` with no allocation.

**Metal qualification.** On the M2 Max, the same expression also
passed at `-O3` with a bare function as the fallback. At `-O0` Apple's
`air-lld` crashed linking that variant with both the previous and the
refactored package. The concrete thunk passed at both levels. Use
`-O3` for this kernel. It calls MAX `elementwise` directly, outside the
[operation-specific NuMax checks](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules).
Those checks can raise a host error before launch. They cannot catch a
linker failure while compiling a caller's kernel.

### When an optional accumulator stops

`OptionalFamily` and `OptionalT` share `_OptionalAcc[K]`. Start by
injecting `K.start()` into a present value. Each step first checks
whether the current answer is present and `K.live` still holds.

* If the accumulator has stopped, keep it unchanged and drop the
  incoming item. Even an absent item must preserve a completed answer.
* For a live accumulator, use the [binary product](#how-a-product-grows)
  with `_AccumulatePair[K]`. Absence ends the traversal. Two present
  payloads call `K.combine` once and retain its native error type.

The ready-operand helper lives beside `_map2_lazy_as` in
`algebra.protocols` so a family can use it without importing the
family inference code in `_derived`.

The ownership test exercises all 16 combinations of presence on both
sides, stopping and a throwing combiner. On device, `traverse_void`
visits the fixed-size array `[x, x + delta, delta]` through
`OptionalT[Writer]`. Each visit logs one and a negative number yields
absence. For `[2, -2, -4]` the log is 2. That checks that traversal
stops before visiting the last element, even though visiting it would
give the same final absence.

### Why the empty product has one branch

A traversal into `ListFamily` starts with `pure(K.start())`. For a
collecting traversal that means one empty list. With no inputs the
result is `[[]]`. With one input that produces no alternatives the
result is `[]`. The difference determines whether any later callback
can run.

| List operation | Derived behavior |
|---|---|
| `pure` | Start the standard list append policy and move one payload into it. |
| `traverse[G]` | Pass the owned iterable or iterator to `G.collect` without restarting it. |
| `map` | Check the list and repeatable callback, then traverse into `IdentityFamily`. |
| `filter_map` | Run `_map_accumulate` with `_Keep[_Append]`. Only a present projection contributes an element. |
| `flat_map` | `_gather` uses the same driver with list concatenation. `_ListProducer` preserves cleanup order on a native error. |
| `map2_lazy` | Skip the thunk for an empty left list. Otherwise produce the right once and call `_expand` for each left value. |

The two axes of a Cartesian product now use `_each_index` with the
original error type. Each pair copies the left operand before the right
and invokes the same mutable combiner. If the first pair in the second
row raises, the rest of that row and later rows are never visited.
The traversal loop also uses `_expand` for each live branch. Stopped
branches move through once. In `test_algebra_traversal.mojo`, mapping
`x → [x, x + 10]` over `[1, 2]` gives `[[1, 11], [2, 12]]`. Traversing
into lists gives the four choices `[[1, 2], [1, 12], [11, 2], [11, 12]]`.

These owning list operations need dynamic allocation, growth and
destruction as the number of results changes. Keep that storage on the
host. A fixed-size source can still use the same traversal policies in
a device lane, as in the [three-element example](#when-an-optional-accumulator-stops).

### Remaining algebra operations

The 28 free operations and 76 qualified methods account for all 104
names in the algebra inventory. Of the methods, 63 are concrete
declarations and 13 are on traits. The four families above account for
27 concrete declarations. The table covers the remaining 49 methods,
including the trait declarations.

| Owner | Names | Execution or obligation |
|---|---:|---|
| `ValidationFamily` | 6 | `bimap`, `fail`, `or_else`, `map` and `pure` use `ResultFamily`. `map2_lazy` uses `_result_map2` with the accumulating error policy. |
| `Accumulate` | 4 | `collect` infers validation for a list of errors. `map`, `pure` and `map2_lazy` are unavailable on the selector itself. |
| `NonEmptyListFamily` and `NonEmptyListSemigroup` | 5 | Map, filter, filter-map and traverse the underlying list. Combine through `ListMonoid`. Map, traversal and concatenation restore nonemptiness through `_NonEmptyAfter`. Filtering can return an empty list. |
| `IorFamily.flat_map` | 1 | `_ior_bind` skips the callback for diagnostics alone. Otherwise it binds the right payload and combines any earlier and later diagnostics in that order. |
| Integer sum and product, SIMD sum, Boolean all and any | 10 | Each supplies its native scalar or lane operation and identity. |
| String, list and dictionary monoids | 6 | Start empty. Append strings, extend lists by moving elements, or drive the right dictionary entries and combine duplicate values through the selected semigroup. |
| Product and optional monoids | 4 | Construct and combine product components left to right. Optional uses absence for its identity and `_Keep[_OptionalCombine]` for present contributions. |
| Protocols | 13 | The default `Applicative.collect` runs the family loop with `_Append`. The other twelve signatures require the instance to supply map, bimap, filter, filter-map, pure, lazy combination, recovery, failure, bind, traversal, combination or identity. |

The inherited `Ior` operations illustrate a limit of counting declarations.
Both policies split diagnostics and payload into two optionals.
`_ior_map` maps the payload through `OptionalFamily`. Diagnostics combine
through `OptionalMonoid` without requiring an identity for a diagnostic.
The sequential product skips the right thunk on `Left`. The accumulating
product still runs it to collect diagnostics.

Once the right side has run, bind the left payload to the binary
callback and map over the optional right payload. With no left payload,
the unused combiner must drop before the right payload. Passing both
through a fresh lazy product would reverse that order.
`test_context_map2_contract_ownership.mojo` checks the releases.
The device client uses fixed-size inline alternatives and an integer
sum. Variable-length diagnostic lists still need host allocation.

## How effects carry their input

The 12 methods on `ReaderT` and 12 on `StateT` build deferred actions.
The 12 on `WriterT`, `writer` and `WriterValue.into_base` manipulate
a base carrier. A writer can itself wrap a deferred computation.

| Operation | Reader | State | Writer |
|---|---|---|---|
| `pure` | Inject a captured value when run. | Inject the value paired with the incoming state. | `_WithLog` supplies the empty log before base injection. |
| `lift` | Return the base action unchanged. | Map pairing with the current state over the base action. | Map `_WithLog` over the base action. This can defer the log construction. |
| `map` | Run with the environment and use base map. | Run and map the first field. | Map the second field. |
| `flat_map` | Run the continuation with the same borrowed environment. | Give the continuation the state returned by the previous action. | Bind the base and prepend the earlier log. |
| `map2_lazy` | Apply base lazy combination with the same environment on the right. | Bind the left and map the partially applied callback over the right action at the resulting state. | Combine base actions and append logs before combining values. |
| `fail`, `or_else` | Run the selected base failure or recovery at the current environment. | A stored failure drops the state. A recovery restarts from the saved initial state. | Delegate to the base on the underlying pairs. |
| `bimap` | Transport the two handlers to the base. | Transport the value handler on the first field and the error handler unchanged. | Transport the value handler on the second field and the error handler unchanged. |

`ReaderT.ask`, `StateT.get` and `Ref.get` all project with the same
borrowed `_Copy`. The deferred actions remain default-constructible.
Reader projection borrows the input at the original run origin.
State projection ends that borrow before moving the original state to
`_StatePure`. The same injection pairs unit with the new state after
`modify`. Abandoning an action copies nothing. Running it copies once.

Reader `local` runs the child at a transformed environment. Reader and
State `endpoint` use the caller's base action directly. Writer `tell`
injects a log with unit, `listen` copies the observed log and `censor`
maps the log field. `writer` checks and wraps an existing pair carrier.
`unwrap` and `into_base` move it back out.

On a GPU a lane can own the entire fixed-size computation. The device
test uses a scalar environment, state and log. A shared `Ref` requires
the host's lock, cancellation and wakeup protocol even though the local
projection is identical.

### Selecting a base effect

A lifted operation has two construction steps. `_lift_constructed`
invokes the selected base capability once, then `_lift_as` places the
result in the enclosing layer. If either construction raises, the caller
receives its original native error. Neither step runs a deferred action.

| Surface | Signatures | How it composes |
|---|---:|---|
| `project`, `asks`, `inspect` | 31 | Adapt the borrow and invoke the chosen projection. `LiftProject` passes the callback through the shared construction rule. |
| Ask, Local, Stateful, Tell, Listen and Censor operations and selections | 22 | `LiftAsk`, `LiftStateful` and `LiftTell` use the same rule. `put` modifies by replacement. Scope, observation and log transformation transport the selected operation through the layer. Appending to an existing writer uses `censor` with a bound semigroup operation. |
| `run`, `run_value`, `run_state`, `run_log`, `action`, `lift` | 9 | Run a Reader or State action, or unwrap a writer. A projection maps `_KeepOperand` over the resulting base action. Construction delegates to the chosen endpoint or lift. |
| `effects.protocols` | 11 | The eight capability methods and the two action runners plus writer unwrapping specify the contracts for the selected implementation. |

The device expression selects a state under a reader, reads and
modifies it, and extracts a log from a writer under another reader. It
also lifts environment reads and projections through an optional layer.
The arithmetic reference checks each returned field independently.

### Cleanup, coordination and scheduling

A callback failure, an explicit raise and a failed release factory
start with the same `EffectFailure._single`. It consumes the original
error, preserves its type and sets the cancellation bit to false. The
async program stores that failure using `_Program._failed`. A callback
already in a running loop can install it directly. Only settlement and
cleanup can add cancellation or append later errors. Check the order
against `_finish` when reasoning about nested resource scopes.

A `Ref` needs two transitions. Inspection borrows a locked value.
Modification consumes it and returns the next value and an answer.
The three updates select unit, the old value or the new value through
`_Update` and share `Ref._modify`. This keeps a move-only update free
of copies. Async handles reuse these transitions with a bounded lock
attempt. Waiting for a change and retrying is a scheduler operation.

`TestControl.tick_all` and `tick_for` now share one deadline loop.
It drains ready work before consulting the next deadline and includes
a deadline exactly at the bound. Only `tick_for` advances to a requested
end time after early completion. The clock, driver and fiber records
live on the host. Kernel code cannot poll the host scheduler, acquire a
host lock, fire a timer or guarantee release after a host cancellation.
The callbacks and pure state transitions can still specialize separately
when their payloads and effects permit it.

## Tree and graph traversal

A strict tree has one path to each occurrence. When a local memo
would have no hits, the borrowed visit and both bottom-up folds now
call their ordinary, unmemoized forms. The stateful fold still passes
the initial state. A caller-supplied workspace can span multiple roots,
so that shortcut applies only to local storage.

`GraphScratch._begin` applies the same generation policy to explicit
graphs and inductive values. A new walk clears the generation unless
the caller retains it. With a retained table, a raw inductive root is
still visited. Its shared child handles carry the identities. An
indexed graph can identify even its root. A failed graph fold must
also retire in-progress markers before returning the error.

Flat constructor dispatch can run inside a kernel. Recursive walks
use host-owned node handles, spillable stacks or dynamically growing
memo tables. Each visitor or fold handler supplies the local decision.
Moving the traversal itself to a device would require a storage and
capacity contract for those frames and identities.

## Matching and rewriting

The [matching API](../reference/matching.md) separates the choice of a
clause from how its arguments are obtained.

| Entry points | Signatures | First decision |
|---|---:|---|
| `match` | 64 | 32 enter `_match` for one subject with or without context. It selects inline or recursive execution. The other 32 enter `_match_all` for multiple subjects. |
| `rewrite` | 32 | 16 call `_rewrite` for a borrowed `Node`. The other 16 call `_rewrite_owned` for a consumed `OwnedNode`. |
| `when`, `when_owned` | 4 | Three borrowed forms and one consuming form test a guard before calling a clause. On decline the consuming form returns the argument in `GuardedMove`. |
| `Guarded` and `GuardedMove` methods | 5 | Both expose `accepted` and `take`. Only the consuming form has `take_declined`. |

For one constructor, enumerate applicable clauses in source order
through the first clause that cannot decline. This one sequence determines
the number of candidates, the clause at a given index and whether a
clause is reachable for that constructor. A guard can decline at run
time, so a later candidate must remain available.

`matching._engine._order` computes that sequence at compile time.
`_Constructor` tests a recursive constructor. A consuming rewrite
requires the exact owned constructor and recognizes `GuardedMove`.
`_Tags` uses the inline matcher's ordinary coverage test on a combination
of up to three subject tags.

For a fixed input case, let `stop` be the index of its first applicable
unconditional clause, or the number of clauses if there is none.

- A clause at index `j` is reachable for that case exactly when it
  applies and `j <= stop`. A clause must be reachable for some case.
- A case is covered if `stop` is a real clause. An exhaustive match
  requires this for every case.
- The inline matcher may skip the tag check for clause `j` if it
  applies to every case with `stop >= j`. Guards still run in order.

Only the borrowed rewrite adds a rebuild candidate to the user clauses
when a case lacks unconditional coverage. It can preserve shared nodes.
An owned rewrite with no candidates passes the node through untouched.
If every owned guard declines, the last declined argument supplies the
rebuild. Both tree traversals stay on the host because they manage
dynamically sized stacks and heap-owned nodes. Flat matches on local
values require neither and can run in a GPU thread.

The two rewrite tests give complementary observations.
`tests/runtime/test_rewrite.mojo` checks that unchanged children stay
shared. In `tests/runtime/test_inductive_extensions.mojo`, the first
guard declines the inner sum and the second keeps its left child, 42.
Four of five tokens are destroyed during simplification. The fifth
stays with 42 until the result is dropped.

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

### Raising a stored error

`Result.raise_on_err` is now `value_or` with a consuming handler that
propagates the stored error. The free function and pipeline forms reach
the same owned fold. A plain function parameter distinguishes register
and memory conventions before a generic error has specialized. The
private `_Rethrow` receiver keeps the original type through that boundary,
including `Never` and errors carrying an origin. The device example
catches a local integer error in the same kernel invocation.

### Where family selection still matters

The six transformations below account for 862 `Pipeline` signatures
and 96 direct `Result` signatures. They show why deleting every apparent
duplicate at the public boundary would be premature.

| Operation | First route in `Pipeline` | Convergence on a direct `Result` |
|---|---|---|
| `ensure` | 99 use `_flat_map_as`, 99 call the carrier method. | 15 adapters forward to the remaining form, which uses `_conditional_result`. |
| `recover_if`, `or_else_if` | For each, 72 call the algebra helper and 72 call the carrier method. | For each, seven forward and nine call `_conditional_result` directly. |
| `map_both` | 64 call `_map_both`, 64 call the carrier method. | All 16 call `_result_both`. |
| `redeem`, `redeem_with` | For each, 64 use `_selected_redeem` and 60 call the carrier method directly. | All 16 of each call `_result_both`. |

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

The 39 methods declared directly on `arrays.Plan` have 58 signatures.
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
| `map_with_index` | 2 | Zip logical positions with the bound view. |
| `chain`, `align_with` | 3 | Join the two input domains or supply a pair of optional reads at the same index. |
| `first`, `last`, `is_empty` | 3 | Bind length and select an endpoint when requested. |
| `contains`, `count_where`, `sum_by`, `fold_map` | 7 | Apply equality before `any`, filter before counting, or map before a sum or monoid fold. |
| `min_by`, `max_by` | 4 | Choose a stable keyed extremum. Tensor jobs retain the winning index in the ordered tree. |
| `partition`, `partition_map` | 3 | Pair complementary selections or projections of the two branches of a local result. |
| `find`, `find_map`, `take_while`, `drop_while` | 8 | Reduce to the first accepted or rejected position, then project or slice. |
| `reduce_optional` | 1 | Check the bound length and request an ordinary reduction only when nonempty. |
| `filter`, `filter_map` | 3 | Build `_Query` with a predicate and projection, or adapt a static optional stage first. |
| `any`, `all`, `sum` | 5 | Map a predicate to flags and combine with Boolean algebra, or bind the integral addition algebra when the dtype is known. |
| `fold` | 1 | Construct a one-row fold. Unwrap the result only at the answer boundary. |
| `combine_all`, `reduce`, `prefix`, `fold_rows`, `scan` | 5 | Store a request with `_Rows`. The target supplies the concrete consumer when the job runs. |
| `fork` | 2 | Choose the default sharing policy or record both branches and an explicit storage choice. |

### Counting rows and lanes

`_each_index` is `_indexed` with a unit accumulator. Dense writes
of structured elements, row folds and row scans supply only the
per-index action. Each scan creates its own carry before traversing
the row. An empty row still produces its seed. A zero-length dense
domain writes nothing.

An ordered packed reduction uses `_indexed` twice. The first traversal
reads whole packs and folds lanes from left to right. The tail starts
at the first unprocessed element and carries the same accumulator.
There is no partial pack read or second identity. Native vectorized
writers still use the pack iterator because its load width varies at
the tail. The indexed GPU experiment checks an order-sensitive sequence
of writes to thread-local state. Owning output lists and choosing a
backend stay with the host.

### Indexed membership and early exit

When facts justify an ordered search, `_edge` runs `while_loop` over
a half-open interval. The step compares the midpoint with the key and
discards at least one position. Direction and inclusion decide which
side survives. This preserves both extreme integer keys. It never
needs to increment the key or negate it.

A unique key has at most one hit. Its count equals the integer value
of `any` over the positions. To keep indexed queries independent of
iterator storage, `_any_index` runs `while_loop` while the position is
valid and the predicate declines. `ListFamily._any_live` uses the
same search with the liveness predicate on its borrowed branches. The first hit or the end
of the domain stops the search. An inverted test subtracts the count
from the length. Admission and cost selection perform no reads.

### One prefix step across storage layouts

The ordered tensor kernel now uses the same `_prefix_step` as a host
row and a packed segment. Each group runs `fori_loop` over its valid
positions. A leaf reads the indexed producer and emits the requested
inclusive or exclusive prefix. A parent reads scratch and always emits
an **inclusive** prefix. It must include the current group in the
offset supplied to the next group. A reduction without outputs uses
only `_OrderedTerms.join`.

For a reverse scan the input order of the join and the output position
both matter. `experiments/numax/ordered.mojo` now checks shifted
exclusive suffixes against a direct scalar sum, including widths 0,
1, 31, 32, 33 and 1,027. Comparing host and tensor results alone could
miss a mistake in the shared transition.

The loop that submits levels and the propagation of group offsets
remain on the native execution path. Each launch depends on the
previous level. Only the first level needs the user expression.

### Positions and optional results

`_WithIndex` binds the parent first. An indexed stride from zero to
its length supplies the left operand of a zip. A preceding slice
renumbers the view. A later slice selects positions in the numbered
view. Both use the same domain checks and neither allocates indices.

A search maps each decision to its logical position or the identity
`Int64.max`. The ordinary ordered reduction takes the minimum. The
first accepted position answers `find` and `find_map`. The first
rejected position supplies the boundary for `take_while` and
`drop_while`. The identity lies outside every valid domain, so the
ordinary clipping rule also handles an all-matching prefix.

`_when_present` delays the final read. A missing match needs no
projection and an empty optional reduction needs no algebra value.
A present match projects one position through the existing map
and slice. An optional reduction uses the checked length of the
original view and the same `reduce` job as a nonempty vector. Only
the reusable descriptors are copied. Inputs stay borrowed.

On tensors `run` reads a position or a final scalar on the host.
For supported queries, [`run_resident`](../reference/numax.md#reuse-a-one-element-result)
keeps both the winning position and the resulting scalar on the input
context.
A cut returns a new vector on the input context. The first position in
logical order wins, even if the reduction evaluates every predicate.
The [iterator stopping contract](#the-stopping-contract) stays separate.

### How guarded consumers handle a miss

Consider the checked example in `experiments/numax/coordinate_jobs.mojo`.
From `[[0, 3, 5], [6, 0, -1]]`, keep positive values, compute `60 // x`
and keep quotients greater than 10. The accepted values are 20 and 12.
A zero must never reach division.

| What the consumer needs | What runs | What a miss means |
|---|---|---|
| Membership | The predicate and every preceding projection it needs. A final map can be erased after validation. | A false flag. Column counts are `[0, 1, 1]`. |
| Accepted values | A guarded read from `_Query._items` for a row fold. Stable compaction separately finds positions before projecting. | No consumer step. A row with no matches still starts and finishes its consumer. |
| Packed axis | Reindex by slice, then share one flag vector between stable selection and a cumulative count. | No packed value. Repeated ends preserve empty slices. |
| Seeded scan | `_Query._items` supplies the same optional read to the ordinary scan. | The step receives `None` and decides both outputs. |
| Floating vector statistic | Stable selection supplies a resident vector to the NuMax reduction. | The denominator excludes the rejected item. |
| Floating axis statistic | Additive and multiplicative identities, a checked extremum or an ordered Welford fold. | A miss leaves the statistic unchanged. The count of accepted values determines validity and the divisor. |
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
| Singleton and axis broadcasts | Zip with a reindexed right operand. `_at_positions` binds repeated or matrix coordinates. | Check vector length or matching and singleton dimensions before reading. A broadcast slot cannot also supply positional values. |
| Ordered folds | `_FoldRows._range` calls ordinary `fold` over a mapped or filtered range of positions. Both host and tensor row jobs use it. | Fresh consumer per row. Check demand before reading. An optional input accepted by the consumer stays intact. |
| Seeded scans | `arrays.terminals._scan_row` drives a transition via `_internal.loops._indexed` on host and tensor inputs. | The caller owns the carry and destination. Reverse traversal preserves emission coordinates. |
| Ordered totals and prefixes | Host and packed prefixes supply the same monoid step to the scan. The uniform tensor tree combines adjacent summaries. One axis order maps reads and emissions to their original positions. | A total needs no full prefix output. A parallel witness allows regrouping within its domain, never arbitrary permutation. |
| Pair outputs | Maps and forks share `_render`, `_Dense` and `_fill`. Paired row folds and maps both use `_Column`, `_Product` and field writes. | Each scalar field has its own tensor with the chosen layout. A fork marked expensive still stores its shared input once. |
| Joint statistics | `mean_variance` requests both outputs of NuMax's Welford reduction or uses its state in a guarded fold. The averages can feed an ordinary broadcast zip. | Check the divisor and empty slices. A projected reduction can still need a resident intermediate. |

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

## What the unification passes changed

Count decisions at the point where work happens. These seven changes
reuse existing operations. The new calls introduce no traversal loop.

| Responsibility | Before | After |
|---|---|---|
| Arrange a nested two-stage operation for a device | Separate `_After` and `_And` adapters | One adapter preserves the parent's evaluation rule |
| Build a numerical vector sum | Unary and binary constructors | One constructor on `_Specializable` |
| Choose the matrix axis and complete the reduction | Sum and other statistics dispatched independently | One dispatch and completion point |
| Choose which side receives the new term in a reverse prefix | Separate host and tensor definitions | One definition in `_OrderedTerms` |
| Bind eligible folds to an ordered tree | No binding | A map and a finishing destination around the existing tree |

The library gained **109 source lines** across these passes, including
docstrings. The tensor integration shrank by seven lines. The changes
after the new calls landed in `2c390c5` removed 45 lines net. To check
the full cost, run `git diff --shortstat dc6541e 4132a5a -- src`.
It reports 639 insertions and 530 deletions.

### 1. Share predicate decisions before selecting a terminal

A lane operation and a selection rule both supply a `_MembershipTest`.
The binding in `iteration._selection_views` pairs it with the current
domain. The logical proof sees only the length, value facts and test.
An unused projection never has to be copied or invoked to obtain that
evidence. The array plan still validates its source and stages first.

For an exact count `k` in a bound vector of length `n`, `any` returns
`k > 0` and `all` returns `k == n`. An unknown count goes through the
Boolean monoid. Static functions and reusable predicates construct the
same job. A vector mask, axis count and Boolean reduction now use one
indicator map. Only compaction needs packed positions. No
whole-vector count substitutes for the counts of distinct rows.
[Iterator searches](#the-stopping-contract) retain their stopping rules.

### 2. Derive reductions from eligible folds

Use `indexed().fold_rows[make, parallel=Add](rows)` when `Add` witnesses
the **actual monoid** of a repeatable consumer. Omit `rows` for a matrix.
The host keeps the ordered consumer as the reference computation. On
a tensor the same job composes three existing operations.

1. An independent map starts the consumer and steps it on one item.
   A guarded miss contributes the initial state. The consumer's own
   `contramap`, `filter` and `filter_map` still decide what reaches the fold.
2. The ordered tree combines adjacent states. Scratch stores one
   column per state leaf, with no materialized vector of contributions.
3. The final destination applies `finish` exactly once per row, including
   an empty row. Its result and state may have different leaf types.

`_Transformed` identifies wrappers that preserve the child's accumulator
and demand. Each branch must lead to the exact monoidal consumer named
by its witness. At a product, check the left and right children against
their corresponding `ProductMonoid` components. A limit, arbitrary update
or different algebra fails admission.
The witness and consumer must be non-raising. The caller promises purity,
repeatable factory calls and defined arithmetic for every regrouping.

The example in `experiments/numax/coordinate_jobs.mojo` squares even
inputs from 0 through 6 and adds one to the final sum. It yields 57.
Finishing two halves independently would give 58.
`tests/laws/test_fold_regrouping.mojo` checks adjacent splits.
`experiments/numax/ordered.mojo` checks first-nonzero order across
group boundaries up to 1,027 items per row.

### 3. Make stage preparation follow the expression

`_After` stores the two child operations. Its guarded form, `_And`, passes
the original scalar to the right child only when the left test succeeds.
The ordinary form passes the left result. Both forms encode compatible
fields directly and share one preparation rule for nested stages.
`Composition` still supplies logical order. A binary head still consumes
a local pair. The [native argument boundary](static-callables.md) keeps
the direct field borrow that preserves captured values on Metal.

### 4. Derive result storage from product structure once

`_Vectors` supplies scalar columns and pairs of columns for consumers,
forks and mapped results. A fork gives `_Dense` its known storage directly.
The expensive form stores the shared producer once before evaluating
the branches. Each column retains its own mutable origin.

For a generic mapped result, including a `merge` after type erasure to
the view's element type, Mojo 1.3 cannot unpack a tuple through a
deferred associated storage type. The tuple extension therefore still
extracts two native dtypes. Nested consumer products keep their known
structure. The parallel tree derives scratch from the known accumulator
tree. A nested tuple returned by an opaque map still lacks that
evidence. A fork preserves separate branch types. Conditional leaves
use the same writer after encoding the presence or success flag.

### 5. Unify the contribution to a numerical reduction

Generic unary maps, zips and broadcasts share a sum constructor.
NuMax's vector reduction takes a contribution directly. Its axis
operations take a tile. An axis sum, including an integral count, now
uses the same axis dispatch, empty-shape handling and completion point
as the other matrix statistics. Ordinary unary maps still queue work.

For the two-by-three `Float32` deviation example, the source requests
three computational launches on a GPU. NuMax computes row means with
Welford, a single indexed map subtracts and squares, then NuMax sums
the projected tile. That tile holds six scalars, or **24 bytes**.
The two means use 8 more bytes. NuMax's mean also allocates an 8-byte
variance vector internally. This accounting follows call sites and
logical extents. It excludes allocation, initialization and internal
MAX work. The launch count describes the three library requests.
The physical launch count depends on MAX's choice of schedule.

To check the map, isolate the matrix example from `coordinates` in
`experiments/numax/coordinate_jobs.mojo`. Compile at `-O3` with
`--emit llvm --target-accelerator=nvidia:sm_75 --target-cpu=x86-64-v3`.
With the locked compiler and precompiled package, the indexed kernel's
IR reads the input and row mean, subtracts, multiplies the difference
by itself and stores one scalar. The other 40 GPU files are rowwise
variants. Counting compiled variants would overstate executed work.

### 6. Share the transition where ownership allows it

`_OrderedTerms` owns identity and operand order for guarded misses,
host prefixes and the tensor tree. Reverse traversal still places the
new item on the left. A change to this law now reaches both targets.

The native scan adapters retain direct calls for plain and raising
functions. A shared out-of-line invocation lost a move-only capture's
updates under full unrolling at `-O3`. The step missed its second-call
error in `tests/ownership/test_control_flow.mojo`. Keep the native
raising bridge inline. The two scan drivers already share `_indexed`
and `_Carry.replace`. A consumed list can transfer move-only inputs
and unwind a partial list on error. An indexed row reads its source
and writes at a coordinate. Keeping the adapters preserves these
different ownership, emission and error contracts.

### 7. Extend the audit beyond array jobs

The generator now lets 120 intrinsic `redeem` and `redeem_with` overloads call
the corresponding carrier method directly. It uses the same rule as
other two-handler transformations. The selected family still controls
deferred execution. For `ensure` and selective recovery the common
decision is already in `_guard_owned`. Only the chosen continuation
receives the payload. A rejected value alone demands error construction.
Inlining an eager carrier into a family continuation could move that
construction to an earlier time.

## How to extend the basis

Before adding a new primitive, write the expansion of the proposed
operation and look for a decision with two implementations. A native
signature, argument order or result shape can require a separate
adapter. Keep execution in the existing owner wherever the expansion
preserves moves, origins, cleanup, call order and device placement.

For example, the indexed unique-key search has the same value law as
`any`. It shares the conditional loop below the iterator layer. Calling
the public iterator terminal would pull cursor storage into an indexed
query. The module-layer tests enforce that boundary.

A host effect can combine a portable projection with a native operation
such as acquiring a lock. The proof obligations then include both the
local calculation and the guarantees of the host operation.

The [opaque mapped pair](#results-of-passes-506545) remains a separate
type inference question. The existing writers already share their
execution. Revisit it when a packaged client can retain the field types
without another public wrapper.

## How to check a proposed rewrite

For a product, compare against independently chosen values, callback
counts and destruction counts. Check a deferred recipe both when run
and when abandoned. Include native errors, stored errors, move-only
values and rejected programs. The `fluent_nary_` and `context_native_nary_`
fixtures check admission. `tests/ownership/test_context_native_nary_ownership.mojo`
checks cleanup. For matching, retain the `match_` diagnostics and the
rejection of a borrowed guard in a consuming rewrite.

For a device-compatible local rule, compare the original expression
with a scalar reference, a direct kernel where supported and the composed job.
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

## Verification of the core refactors

The product and matching checks used Mojo 1.3.0 on Linux and Apple M2 Max.
The Metal clients `test_pure_arrays.mojo` and `test_flat_matching.mojo`
rejected CPU fallback and passed from source and
`fp.mojoc` at `-O0` and `-O3` with the Apple linker. Both imports
cross-compiled on Linux for `sm_75` and `x86-64-v3` at `-O3`.
These checks did not execute on NVIDIA hardware.

The flat matching client compares guards with native union matching
and checks which payloads were read. The recursive checks include
sixteen clauses, shared children, two declining guards and a raising
guard. `inductive_rewrite_owned_unreachable.mojo` checks that inserting
a different constructor between two rules cannot hide shadowing.

Later passes exercised the following paths on Mojo 1.3.0. All Metal
runs in these passes used `-O3` and the Apple linker on the M2 Max.
The earlier lower-level runs above are historical observations. The
optional tensor launch checks have operation-specific minimum levels.
Direct kernels have no blanket optimization-level check.

| Changed path | Independent checks |
|---|---|
| Reader, State, Writer and lifted capabilities | Copy timing, move and origin rejections, and scalar expectations in the pure array kernel |
| Failure, cleanup, coordination and timers | Host success and failure paths, cancellation, retained errors, exclusive updates and bounded virtual time |
| Trees and graphs | Borrowed and consuming walks on Linux, plus pruning and a retained workspace on Linux and ARM |
| Counted iteration and indexed search | Empty and partial rows, read counts, loop checksums and frequency queries on Metal |
| Result error extraction | Move-only errors and borrowed origins on the host, plus locally caught integer errors in a Metal kernel |
| Ordered tensor prefixes | Scalar suffix oracle, structured ranges, rank-dependent axes and multiple levels on host and Metal |

The direct device clients and NuMax device, range and axis clients
also cross-compiled for `sm_75` at `-O3` from source and package.
The T4 execution for the earlier inclusive-or pass does not cover
these later changes.

The remaining sections record earlier plans and their outcomes. Costs,
test totals and device results refer to the revisions named in each
section.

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

## Qualification for passes 377–388

The checks used Mojo 1.3.0. The [previous tensor checks](tensor-producers.md#qualification-for-passes-361376)
cover a different revision.

- **Core.** The precompiled package passed all 1,189 runtime programs
  and rejected all 2,987 negative fixtures as expected. Both audits
  reported zero failures. The 127 tooling tests, generated API check
  and docstring check passed. All six array examples ran from source
  and bytecode at `-O0` and `-O3`.
- **Linux CPU.** The coordinate client ran at `-O0` and `-O3`. The
  host and resident clients and three NuMax examples ran at `-O3`.
  All 14 source and bytecode builds ran in Bubblewrap without Python.
- **Apple M2 Max.** On Metal the coordinate client passed from source
  at `-O0` and `-O3` and from bytecode at all four optimization levels.
  At lower levels it verified that the row fold rejects the call before
  launch. At `-O3` the resident client passed from source and bytecode,
  and the device and ARM CPU clients passed from bytecode.
- **CUDA.** All 84 device rejection checks passed. The coordinate,
  resident and device clients cross-compiled from source and bytecode
  at `-O3` for `sm_75` and `x86-64-v3`. These passes did not run on
  NVIDIA hardware.

## Removing remaining duplication after pass 388

### Ordered tensor levels

Only the first level submits the indexed producer. Each higher level
uses MAX elementwise over group summaries in scratch. They share the
same ordered combination and final destination. The distinction is
visible at compile time, so the parent launch carries neither the
input view nor its stages. This removes repeated argument preparation.
The earlier loop already skipped input reads at higher levels.

Both totals and prefixes reserve one scratch slot per non-root
group. The prefix output itself holds the per-position values.
The layout no longer reserves an alternative copy of those values
or records a previous width. The ordered client checks a mapped
reverse exclusive prefix on two rows of up to 1,027 values, where
a group size of 32 requires three levels.

### Shared fork inputs

The host previously traversed the producer once per branch. Now the
dense writer and the fork share the pack traversal. Both branches
consume each loaded pack, including a scalar tail, using the existing
lane adapters. Each output retains its native dtype and span origin.
The [fork contract](../reference/arrays.md) still distinguishes an
explicit materialization from a local value shared by two branches.
Independent stages must be pure. A trace of producer reads now records
one evaluation per position on both hosts and tensors.

### Selection consumers

Host selection needs two operations on packs. Count accumulates the
membership bits. Stable compaction projects the accepted lanes and
writes them in order. Both use `iteration._cpu_lanes._each_pack`, the
same traversal as dense maps and forks. It handles full packs and the
scalar tail. A known count can still skip the traversal, and a known
empty result still requires a valid destination.

Only tests and benchmarks used the separate search, widened sum and
prefix implementations. They now use `find_map`, `any`, `all`, indexed
combination and the ordinary row prefix. The experiment borrows the
selection, widens accepted values to `Int64` and contributes zero for
misses. Its overflow check lives in test support. The benchmarks vary
SIMD width only for operations that still choose a width.

### Source and build costs

Together these changes remove 263 lines from `src` relative to
`c65ff9c`. The additional MAX launch definition has a code size cost.
With only the ordered tree changes, a mapped sum of 1,027 `Int32`
values grew from 78,696 to 116,700 bytes in the `text` column of
GNU `size` on Linux. Both builds used Mojo 1.3.0 at `-O3` for
`sm_75` and `x86-64-v3`. The generated device code shows the mapped
input only in the leaf kernel. These measurements establish no
runtime speedup.

The core passed 1,189 runtime programs and rejected all 2,987 negative
fixtures as expected. The six array examples passed from source and
bytecode at `-O0` and `-O3`. Ten Linux clients ran without Python.
The M2 Max passed twelve ARM and Metal checks, including the three-level
prefix and the host fork and selection tests. The CUDA clients
cross-compiled from source and bytecode. This check did not include
execution on NVIDIA hardware.

## Implementation plan for composable tensor operations

Start from `acc6951`. The goal is for a new composition to reuse a
producer, a consumer or a storage policy. Count new traversal loops
separately from public signatures. Keep placement with the input,
validation before writes, and all GPU execution in native Mojo through
NuMax or MAX. The core package must still work on its own.

| Pass | Change and existing owner | Acceptance test |
|---|---|---|
| 390 | Zip a virtual range of logical positions with the current expression for `map_with_index`. Use the same binding for lists, spans and tensors. | Compare a slice before the map with a slice after it. Include empty inputs, shorter zips, strided views and composed callbacks. No index allocation. |
| 391 | Derive nested product destinations from the existing row fold columns and field writer. Keep branch types visible for explicit forks. | Use unequal scalar dtypes, nested pairs and a rejected non-scalar leaf. Check early type resolution in a generic client. |
| 392 | Separate output layout from product structure. Apply the existing coordinate and shape checks to matrix maps and forks. | Keep empty extents and distinct origins. Compare both fork policies and retain the full temporary for an explicitly expensive producer. |
| 393 | Use the same Boolean indicator and ordered monoid for vector and matrix truth queries. | Check both axes, uniform and mixed predicates, vacuous truth and a composed producer. Keep a resident flag per slice. |
| 394 | Supply guarded reads to the existing scan transition. Let the step decide the carry and emission for an absent input. | Compare forward and reverse scans with a hand calculation, including an empty row and a partial projection. Apply the existing Metal checks. |
| 395 | Feed accepted floating values to existing numerical reductions. Preserve the denominator, empty input rules and floating order contract. | Compare mixed, empty and all-rejected selections to explicit stable compaction followed by the same statistic. Never include a rejected value in a mean. |
| 396 | Derive first matches and prefix boundaries from one ordered position search. Use the existing projection and slice machinery for the answer. | Test no match, first and last positions, a nonmonotone predicate, leftmost ties, empty input and a partial projection. Ordinary iterators must retain their pull order. |
| 397 | Derive an optional reduction from the checked logical extent and existing nonempty reduction. | Distinguish absence from an actual identity value. Reject invalid slices even when empty. |
| 398 | Review source, generated declarations, diagnostics, output placement and hardware results. | Check host and tensor clients, Python-free execution, Metal on one Mac, CUDA cross-compilation, package tests, examples and docs. Record unverified cases explicitly. |

A local tuple can stay inside one thread. A product written to memory
requires a destination for every leaf. A parallel product reduction
also needs readable intermediate state and evidence for combining each
component. A product scan needs matching seed, carry and emission
representations. The [sequence plan](sequence-composition.md#products)
records the boundaries of those representations.

Variable-length expansion and grouping use different ordering rules.
An expansion describes each output segment by its size. A grouped
consumer needs a key representation, fresh state and explicit ordering
within each group.

## Results of passes 390–398

The [array reference](../reference/arrays.md) covers shared calls.
The [tensor reference](../reference/numax.md) gives their placement,
completion and optimization requirements. The new examples in
`experiments/numax/composed_jobs.mojo` use the public interfaces.

- **Positions and searches.** A virtual zip supplies coordinates to
  user callbacks and the first-position reduction. Four search and cut
  operations share that reduction. Dense length and ordinary reduction
  supply the optional total.
- **Products.** The field writer accepts the output layout separately
  from the product structure. Scalar pairs from a map and both fork
  policies now preserve matrix shape and empty axes. Nested row-fold
  results still work. In a Mojo 1.3 probe a recursive output type
  worked for a concrete tuple but prevented existing callers from
  unpacking and reading the two separate tensors. The mapped result
  contract therefore remains a scalar or a pair of native scalars.
  The later [product work](sequence-composition.md#products) extends
  forks, ordered products and scans with separate columns.
- **Guards.** Axis truth uses the Boolean flag monoids. Guarded scans
  pass the existing optional read to the ordinary recurrence. Floating
  statistics reuse stable selection and a NuMax reduction. The
  temporary holds just the accepted population. Integer sums continue
  to use identity contributions without compaction.

Across these changes the library adds **no traversal loop or device
kernel**. A composition can still require several operations. In
particular, a successful tensor search reduces positions before
reading the winning projection. A guarded floating mean compacts the
input before reducing it. Neither operation promises fusion.

### Cost and verification

From `acc6951` through `dfe63c6`, `git diff --shortstat` on `src`
reports 657 insertions and 79 deletions. The net increase of 578 lines
includes 265 docstring lines, 84 other blank lines, 10 comment lines
and 219 lines of declarations or implementation. The count treats a
whole triple-quoted docstring as documentation, including its examples
and blank lines. The core adds six method names and eleven signatures.
The optional tensor extension is outside that declaration count.

With Mojo 1.3.0 and the locked NuMax 0.5.0 environment, the checks
covered the following cases.

- The standalone core package passed 1,189 runtime checks, 2,987
  expected compilation failures and 127 tooling tests. Both updated
  array examples ran from source and bytecode at `-O0` and `-O3`.
- Ten Linux tensor clients passed the Python-free execution check.
  Eight CUDA builds targeted `sm_75` from source and bytecode. The
  device checks rejected all 84 invalid configurations as expected.
  NVIDIA execution was outside this qualification.
- The M2 Max ran the composition client at all four optimization
  levels, including the expected low-optimization Metal scan error.
  The packaged ARM and Metal regression clients passed. Additional
  cases at `-O1`, `-O2` and `-O3` covered a physical stride, an empty
  floating selection, invalid axes and a zero-valued first match.
  The expanded Linux client also ran at `-O0` and `-O3` from both
  source and bytecode and cross-compiled for CUDA.


## Results of passes 399–421

The [detailed sequence plan](sequence-composition.md) tracks the
implementation and qualification. The new core surface adds 13
qualified method names and 20 signatures. The tensor extensions and
methods on inferred private results are outside the core inventory.

| Public computation | Shared implementation | Materialization or synchronization |
|---|---|---|
| `filter(p).then(job)` | A scoped selection rebinds slot zero. All other slots still use ordinary input binding. | Lists and spans collect matches. For ordinary array jobs, tensors use selected indices with no buffer for proven full or empty membership. |
| `filter(p).find(q)`, `first`, `last`, `min_by`, `max_by` | A validated position selects one value. A guarded search composes its predicate before reducing positions. | Endpoints need only length and one item. Key extrema reduce pairs of positions and keys through the ordered product tree. |
| `contains`, `count_where`, `sum_by`, `fold_map` | Equality and truth, filtered count, mapped sum and mapped ordered combination. | The underlying terminal determines completion and arithmetic. |
| `chain`, `align_with` | A two-source view chooses a side or uses each source's checked optional lookup. | No padded or concatenated input allocation. |
| Ordered product totals and prefixes | Read and write the same scalar columns in the existing reduction tree. | Separate scratch and output per leaf. The caller still supplies the regrouping witness. |
| Column folds, scans and transpose | One coordinate permutation maps into the original matrix. | A scan uses that permutation again at emission. Only a requested transpose creates the transposed matrix. |
| `partition`, `partition_map` | Complementary selections or two optional projections of a local `Result`. | The classifier may run repeatedly. Outputs preserve order independently. |
| `run_lengths`, `group_by` | Compare adjacent values and compact changes. A group uses the row consumer over a variable interval. | Group by stable permutation and restore first-seen order with a second sort of the original first positions. |
| Sized `flat_map` | Cumulative sizes, right insertion points and an indexed emission. | Read the checked total before allocating output. The offsets, queries and owners remain on the tensor context. |

A large duplicate-key case exposed a difference between the two
NuMax sort paths. The CPU result changed the first key and the first
two inputs of a stopped fold. Host grouping now asks Mojo's standard
sort to compare keys and break ties by original index. The device
path uses NuMax's stable index sort. Both paths use the same range
fold and output ordering.

See the [array reference](../reference/arrays.md#work-with-the-sequence-of-matches)
and the [tensor reference](../reference/numax.md#sequences-and-variable-output-sizes)
for the user contracts.

## Results of passes 422–447

The [plan and qualification](composing-results.md#results) cover the
new compositions. They add 646 net lines under `src` relative to
`290f69d`. The additions include type witnesses, validation, native
signatures and documentation. They add **no device kernel and no new
loop over input elements**. The permutation code visits axes, and a
resident optional answer performs one guarded read of the winning
position. The number of launches depends on the composition.

| Operation | Where its behavior comes from | Cost to keep visible |
|---|---|---|
| `filter(p).then(job)` | The target substitutes the projected type in slot zero, recursively. A view can feed an array job. A completed selection can feed another terminal. | Each boundary that needs an owner keeps a temporary on the input context. |
| Group summaries and parallel product folds | The fold's result form chooses output columns. The accumulator form independently selects scratch. The explicit witness must match every underlying monoid. | Each leaf has its own allocation. The ordinary group and row folds keep their stopping rules. |
| Sized expansion and pair destinations | Existing segment owners supply the input and local index. The same field writer handles freshly allocated and borrowed columns. | Check both destinations before writing. Read the checked total for exact expansion. |
| Axis totals, folds, scans and broadcasts | One order maps a slice and offset to an original position. The reverse calculation maps a position to its retained coordinates. | Flatten only the retained dimensions of totals and seeds. Preserve input coordinates on emissions. |
| Guarded floating statistics | Identity contributions for addition and multiplication. Count accepted items for extrema and moments. Feed accepted items to MAX's Welford state through a normal row fold. | Read one validity flag for nonempty populations. A predicate can run twice. |
| Resident queries | Keep the existing scalar output or use one winner lookup and a pair of columns. | The result is complete. Avoid reading the winning position or payload on the host. |

The [tensor reference](../reference/numax.md) distinguishes shape
discovery from endpoint lookup. A resident answer removes a host read
of that answer. A prior exact-size selection or expansion can still
need a host size. Keep those decisions separate when assessing a new
composition.

## Results of passes 448–475

The [implementation record](structured-jobs.md#results) starts at
`aa07696`. The source change through `4625d9d` adds 637 lines and
removes 114 under `src`. The net 523 lines include signatures,
validation, field encodings, documentation and coordinate arithmetic.
There is **no new device kernel or loop over input elements**. The
additional operations do introduce storage and scheduling choices.

| User operation | Shared implementation | Cost or restriction |
|---|---|---|
| Whole-vector fold | A one-row request uses the ordinary range fold. | One result per field. The host reads the completed answer for `run`. |
| Search by axis | A guarded read and an ordered endpoint consumer. | A first match stops its slice. A last match visits the remaining positions. |
| Integer extrema | `minimum[T]()` and `maximum[T]()` are existing optional consumers. | Empty input has an explicit absence flag. |
| Conditional result | A native alternative becomes a flag and its scalar columns at the writer. | Each payload has its own dtype and owner. |
| Reusable segments | A mask feeds NuMax `nonzero` and `cumsum`. The same projection and range fold serve the packed values. | One size read for exact allocation, one exclusive end per slice and storage for the selection. |
| Resident statistics and continuations | Numerical axis reduction over one row, or the downstream job's resident answer. | A one-row temporary or a completed selection can be necessary. |
| Permutation and reversal | Reindex using logical dimensions and signed strides. A vector can use an ordinary descending stride. | NuMax gathers a padded input before binding a multidimensional coordinate job. |

For a single aggregate over matching values, prefer
`query.fold_rows[make](axis=...)`. This can stop early and needs no
packed vector. Choose `compact(axis=...)` when another consumer will
reuse those positions or needs explicit boundaries. The two operations
have the same order and empty-slice semantics. They have different
demand and storage costs.

## Results of passes 476–505

The [plan and verification record](composable-views.md#results) starts
at `9827c84`. The changes under `src` add 835 lines and remove 374.
The net increase of 461 lines includes native signatures, types,
validation and documentation. There is no new device kernel or traversal
loop over elements. Some compositions still require additional passes
over data through existing operations.

| User operation | Shared implementation | Cost or restriction |
|---|---|---|
| `columns[T]()` and structured scan seeds | A positional zip calls the same field decoder as the seed reader. Conditional values reuse the writer's unpacking rule. | Each logical value consumes two or three physical slots. Require equal lengths within an item. |
| Structured selection | The same selected view supplies both the dense allocator and caller storage. Counting checks the predicate independently of the final output form. | The allocating call writes one column per field. At this revision caller storage and continuations had one value slot. See the [later generalization](#results-of-passes-506545). |
| Packed map and zip | Ordinary indexed map or zip over the flat vector. | Copy the ends on the same device. Zipping compares all boundaries through the existing count. |
| Packed search | Filter the stopping endpoint consumer, then fold each range. | A hit can stop the current segment independently. |
| Packed scan and prefix | Fixed widths and exclusive ends both provide a start and length to `_scan_ranges`. The host and packed prefix use `_prefix_step`. | Check the ends before parallel writes. The carry is sequential within one segment. |
| Coordinate changes | A signed stride reverses an axis, a zero stride repeats an operand, and an offset selects a window. `_Reindexed` performs the read. | A numbered map retains the logical order where it appears. A padded input can need a gather. |
| Axis consumers | The same row fold and ordered tree read an original or transformed view. Projected numerical axis operations share one rendering step. | A NuMax axis sum needs a physical tensor. The row fold can stop without rendering the whole view. |

The previous axis slice rendered its full producer before slicing. The
new one changes the read coordinates. A partial operation still needs
a guard wherever its argument could be invalid. Neither a coordinate
change nor an optimization promises a particular callback count.

## Results of passes 506–545

See the [plan and verification record](composing-producers.md#results).
Relative to `3e934a8`, the changes under `src` add 928 lines and remove
607, a net increase of 321. The new clients and rejection fixtures add
450 lines separately. The extra declarations cover shapes, ownership,
column forms and validation. The number of GPU kernels and loops over
input elements in FP did not increase.

| Previously separate decision | Shared owner now | Remaining boundary |
|---|---|---|
| Which consumers can follow a coordinate change | `_Axes` binds a reindexed source on `Plan`. `_extents` follows the logical shape through a map or zip. | Shape checks apply even at zero size. Numerical reductions can require a dense operand. |
| How to read a selected value | `_after_matches` gives `_resume` the selected view and unchanged later slots. Seeded scans use the same binding as maps and folds. | A nested terminal requiring an owned vector still replaces one scalar slot. |
| How to represent a guarded read | Native lane rules serve scalar projections. For a structured item the existing Optional filter and map stages protect a partial projection. | A count can discard a final projection. A subsequent test on that projection cannot. |
| How a search distinguishes absence | A direct lookup, axis endpoint and packed search store a presence flag and the ordinary value columns. | Presence and a payload's own tag express different decisions. |
| How to read a range of products | `_stored` reuses `_FromColumns` for groups and packed ranges. `_seeded` binds the initial state. `_scan_ranges` executes the shared transition. | Numeric keys determine groups. Boundaries must agree for a zip and be valid before a parallel write. |
| Who writes a final result | `_Writer` consumes typed buffers. `_Dense` allocates them or a caller supplies them. Prefixes and scans have two independently sized results. | Check every destination before submission. Ordered levels still need scratch. Totals no longer allocate an empty prefix tensor. |

A product returned by an opaque map still has a different type
boundary from a product of two known consumers. A further change here
should first demonstrate a packaged client that imports promptly and
retains the native field types. The [reference](../reference/numax.md#produce-two-tensors)
gives the supported forms for each call.
