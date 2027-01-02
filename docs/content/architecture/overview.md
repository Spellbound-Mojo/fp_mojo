# Architecture overview

FP Mojo builds functional programming abstractions on Mojo's native types,
ownership and error handling. Its packages cover function composition, partial
application, folds and lazy iteration, typed results, algebraic and inductive
data types, exhaustive pattern matching, monad transformers, and structured
asynchronous concurrency.

Shared mechanisms have one implementation: packages delegate invocation, data
storage, iteration and error propagation to their respective owners. This page
maps those dependencies; the [design principles](principles.md) explain the
rules behind them, and [laws](laws.md) records the algebraic contracts.

## Packages

Each core package under `fp` has an `__init__.mojo` that re-exports its supported names
and contains nothing else. Import a name from the package that owns it, for
example `from fp.data import Result`, or import everyday names from the root
`fp` prelude (see the [API reference](../reference/index.md#root-fp-prelude)).

| Package | Responsibility | Modules |
|---|---|---|
| `fp.callables` | Fixed-arity callable protocols, borrowed endpoints, receiver dispatch and native functions as library values (`as_unary`) | `protocols`, `invoke`, `native`, `products`, `_receiver` |
| `fp.functions` | Eager pipelines, function composition, argument flipping and partial application | `pipeline`, `_stages`, `composition`, `flipped`, `partial` |
| `fp.iteration` | Lazy adapters, scans, folds, reductions and predicate terminals over native iterators and owned collections | `adapters`, `folds`, `_terminal`, `_advance`, `_callbacks` |
| `fp.control` | Functional `while_loop`, `fori_loop` and carry/output `scan` | `loops`, `scan`, `_loops` |
| [`fp.arrays`](../reference/arrays.md) | Reusable independent indexed jobs, borrowed spans, host SIMD execution, and shared terminals | `_plan`, `_jobs`, `_expression`, `_execution`, `_stages`, `_terminals`, `_math`, `indexed`, `terminals` |
| [`fp.numax`](../reference/numax.md) (optional) | Extend the same jobs to NuMax tensors on their input context | `_binding`, `_operand`, `_read`, `_placement`, `_ordered`, `_scan`, `_selection`, `_results`, `_segments`, `_shapes` |
| `fp.adt` | Algebraic and inductive data types: pure structural protocols (`SumView`, `ChildHandle`, `MutChildHandle`, `OwnedChildHandle`, `InductiveUnion`, `MutInductiveUnion`, `ConsumableInductive`, `LayeredInductive`, `Reclaimable`, `ReclaimQueue`, `Cases.project_payload`, `Cases.project_payload_mut`), compact `Node`s, uniquely-owned `OwnedNode`s (`freeze` / `to_owned`), inline `Choice`s, `Indirect` and `Owned` handles, aligned allocation (`_alloc`), heterogeneous small-stack worklist reclamation, pointer- and generation-keyed memo tables, borrowed/stateful flat-frame algorithms (`borrowed_visit`, `bottom_up_fold*`, `stateful_fold*`, `structural_eq`, `structural_hash`), unique-ownership walks (`mut_visit`, `mut_rewrite`, `consume_fold*`), and arena-backed `GraphView`/`GraphScratch` DAG traversals | `protocols`, `_alloc`, `reclaim`, `_fields`, `_stack`, `_memo`, `data`, `indirect`, `algorithms`, `unique`, `graph` |
| `fp.data` | `Result`, `Ior`, `ControlFlow`, `NonEmptyList` and native-error bridges | `_result`, `result`, `control`, `non_empty_list`, `ior` |
| `fp.algebra` | Functor, Filterable, Applicative, Monad, Traversable and Monoid interfaces with native instances | `protocols`, `operations`, `filtering`, `instances`, `collections`, `_derived`, `monoids` |
| `fp.algebra.contracts` | Operation contracts (`MapContract` and others) for generic wrappers | Re-exports from the algebra modules that own each operation |
| `fp.effects` | Reader, State and Writer computations and the OptionalT, ResultT, ReaderT, StateT and WriterT transformers | `protocols`, `reader`, `state`, `writer`, `layers`, `operations`, `_adapt` |
| `fp.effects.async_runtime` and `.protocols` | Pure-Mojo async `IO`, structured ownership, cooperative host driving and extension contracts | Public exports over canonical `_async` owners |
| `fp.matching` | `match` over data values (`Node`, `OwnedNode`, `LayeredInductive`, `Choice`, `SumView`), `Optional` and tuples, `rewrite` over `Node` and `OwnedNode` values, `when` / `when_owned` guards and `Next` | `matcher`, `clauses`, `_engine`, `_layered`, `_inline` |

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
`accumulate_errors()`, `if_effect`) belong to `pipeline(result)`.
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
- In the core, package initializers contain only re-exports and private package initializers
  are empty.

## Shared mechanisms

Each concept has one implementation at the lowest layer that can own it.
Higher packages compose that implementation and add only their own behavior.

| Mechanism | Owner | Consumers |
|---|---|---|
| Exact error compatibility, native error propagation and a callback's normalized error (`_NativeError`, `_forward`) | `_internal.errors` | Invocation, Result folds, match clauses and `when` |
| Core algebraic and inductive contracts (`Data`, `Cases`, `SumView`, `ChildHandle`, `Identifiable`, `InductiveUnion`, `LayeredInductive`) | `adt.protocols` | `adt.data`, `adt.indirect`, `adt.algorithms`, matching, `Result`, `ControlFlow`, `Ior`, user code |
| Shared child-shape classification, atomic reference counting and iterative worklist release | `adt.reclaim` | `Node`, `OwnedNode`, `Indirect`, `Owned`, `adt.algorithms`, `adt.unique`, matching |
| Aligned typed heap allocation (`_alloc_aligned` / `_dealloc_aligned`) | `adt._alloc` | `Node`, `OwnedNode`, `Indirect`, `Owned`, `adt._stack`, `adt._memo` |
| Fixed-arity child enumeration and leaf tags | `adt._fields._FoldFields` | `adt.algorithms`, `matching._engine` |
| Pinned aligned storage and initialized-slot lifetime | `adt._stack._PinnedStack` | Growing ADT and graph traversals, height-bounded matching |
| Total lane predicate admission | `iteration._selection._check_predicate` | Both selection rule constructors |
| Known counts, eligible searches and traversal preference | `iteration._count_dispatch`, `_indexed_count`, `_count_policy` | Equality counting and default selection strategies, with explicit strategies retaining their own choices |
| Tensor placement and context validation | `fp.numax._placement` | Numerical maps, reductions, prefixes, scans and selection |
| Ordered transition and reverse visits | `fp.arrays.terminals._scan_row` | Host rows, tensor axes and packed segments |
| Logical tensor coordinates | `fp.numax._matrix._Coordinates` | Axis broadcasts, permutations, reversal and axis slicing |
| Tensor column form | `fp.numax._results` | Typed inputs, projections, folds, selection and scan state |
| Stable tensor indices and mask counts | NuMax `nonzero` and `reduce_all` | `fp.numax._selection` |
| Typed continuation invocation and program installation | `effects._async.engine._install_continuation` | Bind, recovery and masked factories |
| Append-only Fibonacci-hashed pointer memo table and out-of-line lazy memo handle | `adt._memo` | `matching._engine`, `adt.algorithms` |
| Compact shared `Node` and inline `Choice` representations | `adt.data` | Matching, rewriting, `Result`, `ControlFlow`, `Ior`, user code |
| Recognizable recursive handles (`Indirect` shared, `Owned` move-only) | `adt.indirect` | Non-`Layer[R]` recursive structs and sums |
| Generic borrowed flat-frame algorithms (`borrowed_visit`, `bottom_up_fold`, `bottom_up_fold_mut`, `bottom_up_fold_memoized`, `bottom_up_fold_memoized_mut`, `structural_eq`) | `adt.algorithms` | Any `InductiveUnion` (`Node`, `Indirect` sums, or move-only `Owned` trees) |
| Clause sets, canonical `LayeredInductive` match planning, admission, argument assembly, and the `Node` matching loop | `matching._engine` | `match` on a `Node` or any `LayeredInductive` (`matching._layered`), with or without a context, and `rewrite`; `_inline` reuses its clause sets and calls |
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

The append-only memo table and reusable generation-stamped table also retain
separate policies because stale-value lifetime differs between them.

## Tensor execution

The optional `fp.numax` module extends `fp.arrays` jobs. The core library
has no NuMax, MAX or Python dependency. The input tensor determines the
execution context. Device operands must share that context. Unsupported
operations fail without moving computation to the CPU.

The Forge recipe installs one source package under `lib/mojo/fp`. Mojo
loads the tensor integration only when imported. The repository keeps
`src/optional/fp/numax` separate so core precompilation works without
NuMax or MAX. Mojo 1.3 reserves `--namespace` for namespace directories.
It rejects adding a separate `fp/numax.mojoc` under an existing
`fp.mojoc`. Precompiling the combined tree would make even core clients
resolve NuMax, so the distributed package keeps its Mojo sources.

NuMax owns tensor storage, numerical maps, mapped floating sums and stable
index packing. FP supplies the predicate and applies the projection only
at accepted positions. A count can skip the final projection entirely.
The [typed tensor path](tensor-producers.md) binds each input as a
borrowed indexed view. The same plan checks slices and computes zip
lengths on both targets. MAX receives the prepared view with its tile
and native fields, including bound parameter records. Inputs, typed
column reads, maps and positional zips preserve coordinates. The
[coordinate view](composable-views.md#results) translates each new
position to a position in that plan. NuMax can gather a padded tensor
before a multidimensional read. The binding retains the gathered
storage through completion.
A stateless operation travels with its source, so it needs no
zero-byte argument.

For user-defined ordered monoids, FP uses `LevelLayout` to group adjacent
intervals in input order. MAX distributes independent groups and rows.
Seeded scans use the same FP transition within each fixed or packed range.
A row fold feeds the same lazy indexed reads into an ordinary `Fold`.
The consumer controls when its row stops reading.
These jobs and guarded selections complete before temporary tensors go
out of scope. A generic unary numerical map can return a queued tensor. See
[`fp.numax`](../reference/numax.md) for the supported scalar types, residency,
completion, and Metal optimization rules.

## GPU compatibility audit

Apply the [CPU and GPU design rule](principles.md#cpu-and-gpu-compatibility)
to one operation with concrete inputs. For [composed operations](tensor-producers.md#composition-and-device-compatibility),
check the stages that actually run and the representation that carries
them. Ask two separate questions.

1. **Can a GPU thread call this code?** A thread can fold a local range in
   order. Its accumulator, callbacks and captured values all have to work on
   the device. No other thread needs to participate.
2. **Can the library run this job over a tensor?** This also requires a
   supported tensor representation and an execution strategy. For example,
   a seeded scan runs independent rows in parallel and preserves the order
   of steps within each row.

### Where the host boundary falls

| Area | Computation exercised on a GPU | What stays on the host today |
|---|---|---|
| `fp.callables` and `fp.functions` | Composition, pipelines, partial application and closures capturing scalars | Reading a host pointer or growing a captured host collection requires access to host memory. |
| `fp.iteration` | Range mapping, filtering, zipping, `scan_left`, sequential folds and paired consumers | `to_list()` allocates the output. `group_by` keeps a dictionary of consumers and accumulators. |
| `fp.algebra` | Mapping over identity, `Optional` and `Result`, optional bind and ordered scalar monoid combination | Building lists and dictionaries or concatenating string logs requires dynamic storage. |
| `fp.effects` | Local `Reader`, `State` and `Writer` with scalar state and logs, plus a nested transformer example | Driving `IO`, scheduling fibers, managing resources and waiting on clocks or other threads require host services. |
| `fp.data`, `fp.adt` and `fp.matching` | Folding an integer `Result`, matching an inline `Choice` and testing guarded alternatives | `Node`, `Indirect` and `Owned` manage heap allocations. Recursive traversals can grow a work stack or memo table. |
| `fp.control` | `fori_loop`, `while_loop` and ordered scan steps | The public `scan` checks lengths, can raise `ScanLengthError` even for a pure step and collects outputs in a list. |
| `fp.arrays` and `fp.numax` | Tensor maps, zips, reductions, prefixes, scans and guarded selection | The host validates operands, allocates outputs and submits work. The list and span executor runs on the CPU. |

Follow the calls that actually execute. A `Result` carrying an integer
error is an ordinary local value. Raising a native error from a tensor
scan step violates its contract. Conversely, a filtered count can omit
the final projection, so a host-only projection is harmless there. If a
later predicate needs its result, the projection must run on the device.

With direct callback storage, all 24 original audit cases passed on the
A18 Pro and the T4 at `-O3`. Both [direct kernel examples](../tutorial/gpu.md#path-2-call-pure-fp-functions-inside-your-own-max-gpu-kernels)
also passed with Xcode 27.3 on the A18 Pro. The results below explain
what changed and [when to use a static stage](#when-a-metal-kernel-needs-a-static-stage).

### Device checks before changing callback storage

With Mojo 1.3 at `-O3`, all 24 audit cases passed on an NVIDIA T4.
On an A18 Pro using the [explicit `apple-m2` target](../contributing/development.md#checking-a-gpu-target)
and the in-tree Metal toolchain, 16 passed and eight failed at pipeline
creation. Those eight included both [direct kernel examples](../tutorial/gpu.md#path-2-call-pure-fp-functions-inside-your-own-max-gpu-kernels).
The NuMax tensor client passed on both devices.

The smaller checks used the same input integers from −32 through 32 and
compared each result with a host calculation. The callback representation
changed the outcome even when the arithmetic stayed the same.

| Operation | Passed on both GPUs | Passed on T4, failed at Metal pipeline creation |
|---|---|---|
| Double a scalar | Call `twice(x)` directly or through a local function variable | `as_unary(twice).call(x)` |
| Increment an identity value | Pass a `Unary` struct to `map[IdentityFamily]` | Pass the plain `increment` function |
| Add a range into a running total | Pass a `Binary` struct to `scan_left` | Pass the plain `add` function |

Replacing each plain function in the failing column with a noncapturing
lambda reproduced the other three failures. Both GPUs passed
`as_unary` with a closure capturing a scalar, `fold_left` with a plain
function and guarded `Result` matching.

Two further checks extended the regular `scripts/verify_device.py` clients.
Both GPUs produced the expected results.

- A range fold paired `accumulating` with `count()`, and another paired
  `any` with `all`. A partition limited its even branch to two values and
  continued counting odd values.
- `ReaderT` over `WriterT[OptionalFamily, IntSumMonoid]` combined an
  environment read with a lifted writer. The check compared the integer
  log and the returned value separately.

### How callback storage affects Metal

A second set of 32 checks isolated callback storage. All passed on the
Linux CPU and T4. On the A18 Pro, the outcome tracked whether the
compiled kernel stored a function address in memory. We inspected the
Apple intermediate representation (AIR) emitted on Linux for `apple-m2`.
For seven representative cases we also compiled on the Mac and confirmed
that the instructions matched.

| What the kernel did with a function address | A18 Pro result |
|---|---|
| Stored it in memory (`store ptr @…` in AIR) | All 13 failed at pipeline creation |
| No such store remained | All 19 passed |

Only four failing kernels contained an indirect call. The smallest
reproduction used no FP imports. It put `twice` into
`Optional[def(var Int) thin -> Int]` and tested only whether the optional
held a value. Metal rejected the kernel even though it never called
`twice`. A numeric optional passed, as did the same function in a local
variable, a direct struct field and a tuple. This isolates a storage
pattern on the tested configuration. It does not establish a general
Metal restriction on functions or optionals.

Three paths used the same `callables.products._OptionalCell` alias for
native `Optional`, with different lifetime requirements.

| Path | Where the callback lives | What the storage must preserve |
|---|---|---|
| `as_unary`, `as_binary`, algebraic `map` and `Pipeline.then` with plain functions | `NativeUnary` or `NativeBinary` in `callables.native` | Borrow the exact function with its original lifetime, or move it out once via `into_function()`. |
| Lazy `map` and `scan_left` | An iterator field in `iteration.adapters` | Keep the callback and its state alive across pulls. Each adapter borrows its callback on every pull. |
| `flow` and `compose` | A tuple of stages in `Composition` | A one-shot stage can move out independently. Other stages must still be destroyed correctly on early exit. |

The first two paths now store the native callback directly. The optional
was a workaround for Mojo 1.2. On 1.3 an ordinary field retains the exact
callback type and ownership. A borrow through `function()` refers to that
field, and `into_function()` moves it out of the consumed adapter.
The iterator driver inlines its forwarding closures so the compiler can
see the callback through the loop. Without that step, `scan_left` still
emitted an indirect call after the function-address store disappeared.

`flow` and `compose` store each stage directly in a tuple. A composition
is copyable exactly when every stage is copyable. Shared and mutable calls
borrow the stages in place. A consuming call also uses the mutable path
unless a stage implements a consuming receiver. In that case,
`callables.products._owned_cells` gives each stage a temporary slot so
the call can move out one stage at a time. If a stage raises, the tuple
still owns every remaining stage and releases it on exit.

For a known pure function, `fp.arrays.stage` delegates to the stateless
unary and binary adapters in `fp.callables._static`. They keep the
function in a compile-time parameter and implement the ordinary `Unary`
and `Binary` protocols. The same values work in an algebraic map, an
iterator and a composition. A separate static callable trait would duplicate
those protocols. The `_WithValue` stage holds one copyable parameter
and keeps the operation static. It lives with array range analysis
because its integer bounds depend on facts from `fp.iteration`, which
already depends on `fp.callables`.

Mojo 1.3 rejected extending a re-exported `stage` with the scalar overload
in `fp.arrays`. Private factories in `fp.callables` let the iterator
and array methods share construction while `fp.arrays` keeps
its public overloads together.

### How Mojo infers a callback

`iterated(xs^).map(twice)` and `iterated(xs^).map(stage[twice]())` can
produce the same values with different storage. In Mojo 1.3 the first
call selected a thin pointer overload. Two functions with the same
signature produced the same iterator type. In the second call, the
function is part of the stage type. A stateless stage occupied zero bytes
on the Linux host. A stage bound to an `Int64` occupied eight bytes.

A generic parameter `F: def(var A) -> R` also preserved a named function
as a zero-size closure in an isolated factory. That factory rejected a
stored thin pointer. Passing a runtime parameter to `stage[f]()` failed
even in an always-inlined function. Keep explicit support for runtime
pointers, captured state and typed errors.

For functions known at compile time, use `it.map[twice]()`,
`it.scan_left[add](seed)` or `it.zip_with[sub](other)`. Each method
constructs the same stage as `stage[fn]()` and forwards to the usual
callable overload. The iterator types, pull order, ownership and
lifetimes match the explicit forms. See the
[static callable API](static-callables.md) for the checks and examples.

### When a Metal kernel needs a static stage

For custom kernels on an A18 Pro, use `-O3` with Mojo 1.3, the
[`apple-m2` target](../contributing/development.md#checking-a-gpu-target)
and Xcode 27.3. At this level the compiler eliminated the function
addresses in all six checks below. The same plain functions passed on a
T4 at `-O3`. At lower levels, Apple's linker crashed in some cases.

| Plain function passed to | `-O0` | `-O1` | `-O2` | `-O3` |
|---|---|---|---|---|
| `as_unary`, `as_binary`, `map[IdentityFamily]`, `Pipeline.then` | Link failed | Passed | Passed | Passed |
| Lazy `map` | Link failed | Link failed | Passed | Passed |
| Lazy `scan_left` | Link failed | Link failed | Link failed | Passed |

For a known pure function you can use
`iterated(range(4)).scan_left[add](x).sum()` even at `-O0`.
All six checks passed at that level with static stages, as did
`flow(stage[twice](), stage[increment]())`. A separate Mojo control that
stored a function in an `Optional` still crashed the linker at `-O3`.
These observations concern kernel-local calls. The
[NuMax tensor rules](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules)
cover the separate case of submitting work over a tensor.

### Where a composition crosses the device boundary

**Inside a kernel**, `flow`, `compose`, `flip`, iterator mapping, scanning
and zipping all accepted static stages on the A18 Pro and T4 at `-O0`.
For repeated use, name the factory with `comptime Double = stage[twice]`
and call `Double()` wherever a fresh stage is needed. On the Linux host
`flow(flip(stage[sub]()), Double())` occupied zero bytes and supported
both shared and consuming calls.

The choice matters at each step. On the A18 Pro, `flow(twice, inc)`,
`flow(stage[twice](), inc)` and `partial(sub, x)` failed to link at
`-O0`. All three passed at `-O3` and on the T4 at both levels. For
a runtime scalar, `stage[times](factor)` binds the **second** argument.
`partial(sub, x)` binds the **first**. Preserve argument order when
adapting a function, especially for subtraction or division. The existing
private `_BindFirst` also worked with `stage[sub]()` in both kernels at
`-O0`. It supports mutable and consuming calls. A guarded projection
requires a shared call, so this binder cannot directly replace a scalar
stage.

An indirect call alone does not predict a link failure. A kernel that
chose between two functions at runtime passed on the A18 Pro at `-O3`
even though the emitted Apple intermediate representation still contained
an indirect call. Check the result on the device.

**At tensor submission**, `fp.numax` also needs to encode the stage as
a kernel argument. The native field encoder rejects the tuple inside
`Composition`. For a composed GPU stage, the integration reads
each stage in execution order and uses the same pairwise construction
as consecutive maps. The resulting `_After` stores each field separately.
Both projections and predicates borrow those fields through
`iteration._views._apply_independent`.

This borrowing boundary matters on Metal. On the A18 Pro at `-O0`,
constructing a `flow` over pointers to the two fields inside the kernel
lost a runtime offset. Both consecutive maps and a stored composition
returned `[120, 40, 17]` where the offset of three required
`[123, 43, 20]`. Invoking the shared stages directly through the indexed
helper preserved positive and negative offsets at `-O0` and `-O3` without
copying the stages per item.

The conversion happens only when preparing a GPU operand. It leaves
the original job reusable and preserves each `_And` short circuit.
Counting skips the final projection entirely. If a later filter depends
on the projection, the transformation stays inside that filter's guard.
See [guarded tensor selection](../reference/numax.md#guarded-selection-and-counts).

### What to verify next

- **Callbacks.** Recheck the native optional, direct field and static
  stage on the available Apple silicon GPU. Compare the completed
  outputs as well as compilation.
- **Traversal.** Check a fixed-size array and a resumable iterator against
  the same range fold. Compare pull counts when one branch finishes early.
  Keep the shared traversal in `iteration._terminal`.
- **Algebra and effects.** Check an absent optional and a failing
  `Result` inside a transformer stack. Verify that skipped callbacks stay
  skipped and that the remaining log and state match the host result.
- **Data and matching.** Exercise inline `Ior`, `ControlFlow` and tuple
  guards before considering recursive data. A kernel reading prebuilt
  index tables cannot establish support for heap-owned trees.
- **Control.** Compare the same transition over empty, forward and
  reversed inputs. The host scan and tensor row scan already share
  `fp._internal.loops._indexed`. Keep storage and length validation with
  their respective callers.

## Further reading

- [Design principles](principles.md): native Mojo rules, Python-free execution, ownership and scope.
- [Laws](laws.md): algebraic equations, assumptions and law test locations.
- [API reference](../reference/index.md): public contracts, signatures and examples for every package.
- [Async runtime guide](../guides/async-runtime.md): cooperative state machines, work-stealing scheduling, thread safety and extension protocols.
