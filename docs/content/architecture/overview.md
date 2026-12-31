# Architecture overview

FP Mojo builds functional programming abstractions on Mojo's native types,
ownership and error handling. Its packages cover function composition, partial
application, folds and lazy iteration, typed results, algebraic and inductive
data types, exhaustive pattern matching, monad transformers, and structured
asynchronous concurrency.

Shared mechanisms have one implementation: packages delegate invocation, data
storage, iteration and error propagation to their respective owners. This page
maps those dependencies; the [design principles](principles.md) explain the
rules behind them.

The [array fusion and GPU compatibility plan](array-fusion.md) describes
how indexed computations could share element operations with sequential
iteration while keeping device execution explicit.
The [GPU execution and MAX compatibility plan](gpu-compatibility.md)
extends that work to control flow, structured data and host effects.
It tracks native MAX execution and MAX Graph integration separately.
The [shared contracts and execution boundaries plan](abstraction-refactors.md)
tracks the subsequent consolidation of capability checks, value encoding,
storage, execution policy and asynchronous ownership.
The [GPU programming model and MAX integration plan](gpu-programming-model.md)
tracks six phases, from reusable callables and a public indexed API to
structured control flow and Graph integration.
The [current MAX integration contract](max-integration.md) defines the boundary
between functional operations, native execution and optional adapters.
The [unified computation and backend selection plan](unified-computation.md)
describes how to write one indexed job and choose scalar CPU, SIMD or MAX
execution when the inputs and requested result are known. All paths follow
the [Python-free execution requirement](principles.md#python-free-execution).
The Python MAX Graph clients in earlier plans are experiments.
The [traversal and accumulation plan](compositional-traversal.md) traces
how shared execution mechanisms serve collections, effects and arrays.
The [composable folds plan](composable-folds.md) extends the same
traversal to consumers with independent stopping conditions.

## Packages

Each public package has an `__init__.mojo` that re-exports its supported names
and contains nothing else. Import a name from the package that owns it, for
example `from fp.data import Result`. The package root `fp` re-exports only
`match`, `rewrite` and `when` from `fp.matching`, so `import fp` is enough to
write `fp.match(...)`.

| Package | Responsibility | Modules |
|---|---|---|
| `fp.callables` | Fixed-arity callable protocols, borrowed endpoints, receiver dispatch and native functions as library values (`as_unary`) | `protocols`, `invoke`, `native`, `products`, `_receiver` |
| `fp.functions` | Eager pipelines, function composition, argument flipping and partial application | `pipeline`, `_stages`, `composition`, `flipped`, `partial` |
| `fp.iteration` | Lazy adapters, scans, folds, reductions and predicate terminals over native iterators and owned collections | `adapters`, `folds`, `_terminal`, `_advance`, `_callbacks` |
| `fp.control` | Functional `while_loop`, `fori_loop` and carry/output `scan` | `loops`, `scan`, `_loops` |
| [`fp.arrays`](../reference/arrays.md) | Independent indexed expressions over borrowed spans and guarded selection | `indexed` |
| `fp.adt` | Algebraic and inductive data types: pure structural protocols (`SumView`, `ChildHandle`, `InductiveUnion`, `LayeredInductive`), compact `Node`s, inline `Choice`s, `Indirect` and `Owned` handles, shared iterative worklist reclamation, pointer-keyed memo table, and borrowed flat-frame algorithms (`borrowed_visit`, `bottom_up_fold`, `bottom_up_fold_mut`, `bottom_up_fold_memoized`, `bottom_up_fold_memoized_mut`, `structural_eq`) | `protocols`, `_reclaim`, `_fields`, `_stack`, `_memo`, `data`, `indirect`, `algorithms` |
| `fp.data` | `Result`, `Ior`, `ControlFlow`, `NonEmptyList` and native-error bridges | `_result`, `result`, `control`, `non_empty_list`, `ior` |
| `fp.algebra` | Functor, Filterable, Applicative, Monad, Traversable and Monoid interfaces with native instances | `protocols`, `operations`, `filtering`, `instances`, `collections`, `_derived`, `monoids` |
| `fp.algebra.contracts` | Operation contracts (`MapContract` and others) for generic wrappers | Re-exports from the algebra modules that own each operation |
| `fp.effects` | Reader, State and Writer computations and the OptionalT, ResultT, ReaderT, StateT and WriterT transformers | `protocols`, `reader`, `state`, `writer`, `layers`, `operations`, `_adapt` |
| `fp.effects.async_runtime` and `.protocols` | Pure-Mojo async `IO`, structured ownership, cooperative host driving and extension contracts | Public exports over canonical `_async` owners; [state-machine architecture](async-state-machines.md) |
| `fp.matching` | `match` over data values, `Optional` and tuples, `rewrite` over `Node` values, `when` guards and `Next` | `matcher`, `clauses`, `_engine`, `_inline` |

`fp._internal.errors` checks error compatibility and propagates errors without
changing their types. Helpers used by only one domain stay in that domain's
package; iterator step bridges, for example, live in `fp.iteration`.

In matching, `matcher` holds the public entry points and their generated
overloads; `_engine` owns clause sets, admission and the loop that matches one
`Node`; `_inline` matches any other subject, and several subjects, with the
same clause sets; `clauses` holds `Next`, `Guarded` and `when`.

## Layers and dependency direction

Each layer builds only on the layers below it:

```text
Layer  Modules                         Builds on
  0    Mojo language and std           —
  1    fp._internal                    Mojo
       fp.adt (Data, Node, Choice)     Mojo
  2    fp.callables                    _internal
  3    functions (composition, etc.)   callables
       fp.data (Result, ControlFlow)   callables, adt, composition
       data.non_empty_list             std.List, std.iter
       fp.matching                     adt, _internal
  4    fp.iteration                    callables, data.control
       iteration.chaining              iteration adapters and folds
  5    fp.control                      iteration, adt
       fp.algebra                      data, functions (Identity), iteration
  6    functions.pipeline              callables, iteration, algebra
       fp.effects                      algebra, data
       data.result (integration)       algebra (collect_results)
  7    fp.effects.async_runtime        effects, algebra, _internal
```

Dependencies are tracked by module. For example, the Result carrier
(`data._result`) sits below algebra, while the public `data.result` module
implements `collect_results` by delegating to algebra's collection kernel.
Algebra conveniences (`map2`, `product`, `ap`, `map_n`, `product_n`,
`par_map_n`, `par_product_n`, `if_effect`) belong to `pipeline(result)`.
Result itself retains native branch transformations, folds and error bridges.
The dependency checks in `tests/tooling/test_module_layers.py` verify both the
whole import DAG and the transitive leaf boundaries.

The following rules keep the dependency graph acyclic:

- `adt.data` depends only on Mojo itself. `Result` and `ControlFlow` build on
  it, and can be used without importing any matching machinery.
- Function application is independent of matching.
- Matching builds on `adt.data` and the error helpers, and on nothing else in
  the library; it recognizes `Result` and `ControlFlow` through the data core.
- Algebra does not import effects. Transformer dictionaries supply concrete
  deferred operations to algebra through its operation descriptors instead.
- Package initializers contain only re-exports; private package initializers
  are empty.

## Shared mechanisms

Each concept has one implementation at the lowest layer that can own it.
Higher packages compose that implementation and add only their own behavior.

| Mechanism | Owner | Consumers |
|---|---|---|
| Exact error compatibility, native error propagation and a callback's normalized error (`_NativeError`, `_forward`) | `_internal.errors` | Invocation, Result folds, match clauses and `when` |
| Core algebraic and inductive contracts (`Data`, `Cases`, `SumView`, `ChildHandle`, `Identifiable`, `InductiveUnion`, `LayeredInductive`) | `adt.protocols` | `adt.data`, `adt.indirect`, `adt.algorithms`, matching, `Result`, `ControlFlow`, `Ior`, user code |
| Shared child-shape classification, atomic reference counting and iterative worklist release | `adt._reclaim` | `Node`, `Indirect`, `Owned`, `adt.algorithms`, matching |
| Fixed-arity child enumeration and leaf tags | `adt._fields._FoldFields` | `adt.algorithms`, `matching._engine` |
| Pinned aligned storage and initialized-slot lifetime | `adt._stack._PinnedStack` | Growing ADT and graph traversals, height-bounded matching |
| Total lane predicate admission | `iteration._selection._check_predicate` | Both selection rule constructors |
| Known counts, eligible searches and traversal preference | `iteration._count_dispatch`, `_indexed_count`, `_count_policy` | Equality counting and default selection strategies, with explicit strategies retaining their own choices |
| Lossless value representation | `_fp_gpu._value_codec` and `_tagged` | Independent transport, reduction bindings and segmented prefixes |
| Device row storage and checked word counts | `_fp_gpu._rows` | Reduction, prefix execution and workspace allocation |
| Physical record axes | `_fp_gpu._batch` | The packed and columnar fixtures in `tests/device/test_record_fields.mojo` use ordinary batch pairing |
| Typed continuation invocation and program installation | `effects._async.engine._install_continuation` | Bind, recovery and masked factories |
| Append-only Fibonacci-hashed pointer memo table and out-of-line lazy memo handle | `adt._memo` | `matching._engine`, `adt.algorithms` |
| Compact shared `Node` and inline `Choice` representations | `adt.data` | Matching, rewriting, `Result`, `ControlFlow`, `Ior`, user code |
| Recognizable recursive handles (`Indirect` shared, `Owned` move-only) | `adt.indirect` | Non-`Layer[R]` recursive structs and sums |
| Generic borrowed flat-frame algorithms (`borrowed_visit`, `bottom_up_fold`, `bottom_up_fold_mut`, `bottom_up_fold_memoized`, `bottom_up_fold_memoized_mut`, `structural_eq`) | `adt.algorithms` | Any `InductiveUnion` (`Node`, `Indirect` sums, or move-only `Owned` trees) |
| Clause sets, admission and the loop that matches a `Node` | `matching._engine` | `match` on a `Node`, with or without a context, and `rewrite`; the matcher for other subjects reuses its clause sets and calls |
| Subjects that are not recursive `Node`s: unified `SumView` projection, `Optional`, values and tuples | `matching._inline` | `match` on a `Choice`, `Result`, `ControlFlow`, `Ior`, raw `Node`, user `SumView`, `Optional` or other value, and on several values |
| Fixed-arity callback invocation mode | `Unary`/`Binary`/`Thunk` with `call_once` and `call_repeated`; error-adapting helpers in `callables._receiver` | Algebra instances, deferred effects, traversal, iteration and control callbacks, Result transformations, compositions |
| Sequential consuming terminal loop | `iteration._terminal._consume`, `_pull` and `_LiveAccumulator` | Folds, reductions, `collect_list`, `find`, `any`, `all`, algebra's `_map_accumulate` |
| Iteration sources (an iterator as it is, or a consumed owned collection) | `iteration._advance` (`_Source`, `_source`) | Every public iteration entry point, and `flatten` for inner values |
| Shared pipeline execution | `functions._pipeline` (`_PipelineRunner`, `_pipe_at`) | Composition and immediate pipelines; composition never imports pipeline integration |
| Borrowing and retaining an owned payload | `callables._retention._Retain` with a finishing callback | Result adapters and `algebra._sequencing._EffectRetain` |
| Result combination and error policies | `algebra._result_accumulation` | ResultFamily and ValidationFamily |
| Non-empty shape | `data.non_empty_list` over native List storage | `algebra.non_empty` mapping, traversal, filtering and concatenation |
| Native functions as library values | `callables.native` (`NativeUnary` through `as_unary`, `_NativeUnaryRef`, `_ThinFunction`, `_NativeBorrow`, one native call in `_call_native`) | Pipelines and compositions, algebra and effect callbacks, Result methods |
| First-present and monoid accumulation policies | `algebra._accumulation` (`_FirstPresent`, `_Combine`) | Pure reductions, effectful searches and `fold_map_effect` |
| Eager payload traversal and accumulation | `algebra.protocols._map_accumulate` and `_Accumulate` | Identity, Optional and Result traversal, List mapping, native collection adapters |
| Native container mapping | Existing algebra instances and `algebra.collections` | `Pipeline.map`; explicit families retain their own semantics |
| Result transformations | `data._result` (`_transform_result_owned` and the four methods) | `ResultFamily.map` and `flat_map`, generic Result code |
| Algebra operations and their result types | `algebra.protocols` (static methods and associated aliases) | Native and third-party instances, transformers |
| Runtime-sized owned traversal | `algebra.protocols._loop` with an accumulation policy (`_Accumulate`) | `collect`; one loop per family; OptionalT, ResultT and WriterT wrap the policy and delegate to their base |
| Choice between two carriers of one family | `Monad._Joined`, `_join_left`, `_join_right` | OptionalT/ResultT bind and map2 steps, Writer, Reader and State choices |
| Lazy right operand, produced once | `algebra.protocols._Lazy` | State, OptionalT and ResultT map2 steps |
| Owned scan carry replacement | `callables._scan` (`_Carry`) | `scan_left`, `scan_map`, `control.scan` |
| Owned pair split | Native tuple pattern, e.g. `var (value, state) = pair^` | State and Writer steps, `scan` |

Borrowed and owned results stay separate because Mojo gives them different
contracts. Flattening owns an outer/inner state machine; scans own an initial-snapshot
phase. Merging these into one erased callback or an unconstrained origin
conversion would hide the rules their correctness depends on.

The independent read contracts remain separate from ordered iterator pulls.
Count eligibility stays in the logical plan, cost preference stays in an execution
adapter, and the native binding validates physical extents. Value encoding alone
does not admit an operation to parallel reduction. Its algebra witness supplies
that guarantee. Native tensor descriptors retain their types and origins through
MAX's launch encoding.

The submission experiment composes the existing resource and IO boundaries. Its
completion report makes uncertain completion visible to the storage owner.
That owner remains responsible for any further wait after a device failure.
The append-only memo table and reusable generation-stamped table also retain
separate policies because stale-value lifetime differs between them.

## Explanation of behaviors

The [API reference](../reference/index.md) states each operation's contract.
The architecture chapters explain its implementation and the reasons for the
design:

- [Callables and invocation](callables.md): the call boundary every
  higher-order operation shares.
- [Functions and partial application](functions.md): pipelines, composition,
  `flip` and `partial`.
- [Iteration](iteration.md): lazy adapters, folds and the terminal driver.
- [Result, Optional and ControlFlow](data.md): typed outcomes and error bridges.
- [Algebraic data and matching](matching.md): declared data, shared and
  in-place values, and matching.
- [Algebra and effects](algebra.md): algebraic interfaces, instance dictionaries,
  and monad transformers.
- [Async state machines](async-state-machines.md): pure-Mojo suspension, cancellation,
  and scoped resource lifecycles.
- [Async composition](async-composition.md): iterative run loop, frame stack, and child
  lifecycles.
- [Wake-driven execution](async-scheduler.md): task registries, cooperative queues,
  and host driver loops.
- [Async fibers](async-fibers.md): concurrent child tasks, join claims, and zero-allocation
  frame loops.
- [Resumable coordination](async-coordination.md): `Ref`, `Deferred`, `Queue`, and `Semaphore`.
- [Structured races and timeouts](async-racing.md): first-terminal and cancellation-aware racing.
- [Async finalization and lexical masking](async-finalization.md): `guarantee`, `on_cancel`,
  `uncancelable`, and `Poll`.
- [Async payload thread safety](async-thread-safety.md): work-stealing pool transferability
  and shared state.
- [Async overnight qualification](async-qualification.md): sustained stress protocols,
  RSS memory plateaus, and verification evidence.
- [Laws](laws.md), [performance](performance.md),
  [native Mojo boundaries](native-boundaries.md) and
  [verification](verification.md).
