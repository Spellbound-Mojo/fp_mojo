# Operation index

Use the tables to follow a public call to the rule that determines its
result. For example, `pipeline(r).raise_on_err()` delegates to
`Result.raise_on_err`, which uses `value_or`. Its owned fold invokes
identity on success or propagates the stored error on failure. Changing
the payload type can change the calling convention without changing
this decision.

The [composition audit](composition-audit.md#a-small-basis-for-portable-computation)
describes the six shared responsibilities. They are invocation, product
and alternative handling, indexed reads, ordered state transitions,
combination and placement. A route may use several. Native arithmetic,
storage, resource lifetime and scheduling are assumptions to check at
their implementation boundaries.

## Reading a row

* **Module** means a free function in the named package. Each operation
  applies to each listed owner. **Signatures** counts overloads across
  the whole row, including protocol requirements.
* **Local** means the rule can use kernel-local values and native calls.
  Types, callbacks and emitted instructions must suit the target.
* **Conditional** means the implementation depends on a selected family,
  store, source or backend. For example, a range and a fixed-size state
  can stay local. Collecting into a host list requires a host.
* **Host** marks a dependency on host storage, OS services, runtime
  coordination or submission. A host executor may launch device work.
* **Protocol** identifies behavior supplied by an implementation.
  A protocol alone provides no executable semantics or device guarantee.

A single name can select a direct carrier, a family or a native adapter.
The tables identify the shared decisions. The [API reference](../reference/index.md)
gives the exact overloads. The docs check compares each fully qualified
name and each row's signature count with the declarations. It cannot
check the derivation in prose, prove a law or certify a specialization.

## `fp.callables`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Unary`, `Binary`, `Thunk` | `call` | 3 | Supply a shared call with the native arity. | Protocol |
| `MutableUnary`, `MutableBinary`, `MutableThunk` | `call_mut` | 3 | Supply an exclusive reusable call. | Protocol |
| `OnceUnary`, `OnceBinary`, `OnceThunk` | `call_once` | 3 | Supply a consuming call. | Protocol |
| `BorrowCallable` | `invoke` | 1 | Supply a shared handler for a borrowed payload. | Protocol |
| `BorrowMutableCallable` | `invoke_mut` | 1 | Supply a mutable handler for a borrowed payload. | Protocol |
| `BorrowOnceCallable` | `invoke_once` | 1 | Consume the handler while borrowing the payload. | Protocol |
| Module | `call_once`, `call_repeated` | 6 | Choose the consuming receiver when available for one call. Repetition selects mutable then shared access. | Local |
| Module | `invoke_borrowed`, `invoke_borrowed_once`, `invoke_borrowed_repeated` | 3 | Select the corresponding receiver while borrowing the argument. Forward the admitted error without erasing it. | Local |
| Module | `shared_ref`, `mut_ref` | 2 | Capture a pointer with the original immutable or exclusive origin. | Local |
| Module | `as_binary`, `as_unary` | 30 | Adapt a native function to the specified argument and error convention. | Local |
| `SharedRef` | `call`, `invoke` | 4 | Read the original receiver through the pointer and invoke its shared method. | Local |
| `MutableRef` | `call_mut`, `call_once`, `invoke_mut`, `invoke_once` | 8 | Invoke the repeatable receiver through its exclusive pointer. A consuming call consumes only the view. | Local |
| `BinarySignature`, `BorrowSignature` | `capture` | 30 | Build the matching native adapter with the selected signature. | Local |
| `NativeBinary`, `NativeUnary` | `call` | 2 | Invoke the native binary or unary function under its argument convention. | Local |
| `NativeBorrow` | `invoke` | 1 | Call the native function with a borrowed payload. | Local |
| `NativeUnary`, `NativeBinary`, `NativeBorrow` | `function`, `into_function` | 6 | Borrow or move the original function out of the adapter. | Local |

## `fp.functions`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Identity` | `call` | 1 | Return the owned argument. | Local |
| Module | `identity` | 1 | Transfer the argument unchanged. | Local |
| Module | `as_unary`, `as_binary` | 30 | Use the re-exported native callback adapter. | Local |
| Module | `pipe`, `flow`, `compose` | 170 | Apply immediately or build an ordered composition. Compose reverses the stage order. An empty chain is identity. | Local |
| `Composition` | `call`, `call_mut`, `call_once`, `compose`, `then` | 55 | Extend the stage tuple or apply it left to right with a shared, mutable or consuming receiver. | Local |
| Module | `kleisli` | 3 | Create a leaf for a function returning a family value. | Local |
| `Kleisli` | `call`, `call_mut`, `call_once`, `compose`, `contramap`, `map`, `then` | 17 | Join leaves before or after the program. Use family mapping for a pure stage and binding for an effectful one. | Conditional |
| Module | `flip`, `tupled`, `untupled` | 32 | Adapt the argument order or build and destructure a pair before the call. | Local |
| `Flipped`, `Tupled` | `call`, `call_mut`, `call_once` | 6 | Select receiver mode, reverse or split arguments and invoke the binary function. | Local |
| `FlippedFunction` | `call` | 1 | Call the native function with the opposite argument order. | Local |
| Module | `first`, `second`, `split`, `merge` | 264 | Map a selected field, compose the field maps, or explicitly duplicate before splitting. | Local |
| `MappedPair` | `call`, `call_mut`, `call_once` | 3 | Move out the selected field, invoke one projection and reconstruct in original field order. | Local |
| Module | `partial` | 9 | Store a function and its bound arguments. | Local |
| `Partial` | `call`, `invoke` | 4 | Supply the remaining argument or borrow at the native call boundary. | Local |
| Module | `pipeline` | 2 | Move a value into a typed pipeline. | Local |
| `Pipeline` | `elements`, `values`, `raising`, `accumulate_errors` | 5 | Choose a view, native error or accumulation policy for later operations. | Local |
| `Pipeline` | `get`, `then`, `tap` | 20 | Release the carried value or call once, retaining the input for tap. | Local |
| `Pipeline` | `run`, `run_value`, `run_state`, `run_log` | 7 | Run the selected carrier and optionally extract a component. | Conditional |
| `Pipeline` | `run_io`, `guarantee`, `guarantee_case`, `on_cancel` | 16 | Run an IO or wrap it with an exit-dependent finalizer. | Host |
| `Pipeline` | `local`, `censor`, `tell`, `listen` | 21 | Delegate environment and log changes to the selected effect layer. | Conditional |
| `Pipeline` | `map`, `tap_each`, `pair_with`, `fill`, `replace`, `void`, `tuple_left`, `tuple_right` | 35 | Call family map with a projection, observer, substitution or pairing callback. | Conditional |
| `Pipeline` | `flat_map`, `flatten`, `flat_pair_with`, `flat_tap`, `followed_by`, `before`, `if_effect` | 96 | Bind with the callback, identity or a continuation that retains, selects or replaces a payload. | Conditional |
| `Pipeline` | `filter`, `filter_map`, `filter_not`, `compact` | 35 | Use family filtering or partial projection, optionally negating a predicate or dropping absence. | Conditional |
| `Pipeline` | `ap`, `map2`, `product`, `product_l`, `product_r`, `product_n`, `map_n`, `par_product_n`, `par_map_n` | 127 | Use the binary lazy product and projection. Extend tuples in order and select a parallel family when requested. | Conditional |
| `Pipeline` | `traverse`, `traverse_filter`, `traverse_tap`, `traverse_void`, `sequence`, `sequence_filter`, `sequence_void`, `filter_effect`, `flat_sequence`, `flat_traverse`, `par_traverse`, `par_sequence` | 85 | Select traversal and its collection rule. Compose a final compact or flatten when needed. Sequence supplies identity. | Conditional |
| `Pipeline` | `fold`, `fold_left`, `fold_until`, `reduce_optional`, `find_map` | 154 | Select the borrowed branch fold, consumer or ordered accumulator according to carrier and arguments. | Conditional |
| `Pipeline` | `fold_map`, `sum_by`, `combine_all`, `sum`, `min_by`, `max_by` | 49 | Accumulate projected values with the chosen monoid or compare stored keys. | Conditional |
| `Pipeline` | `fold_effect`, `fold_map_effect`, `combine_all_effect`, `sum_effect`, `sum_by_effect`, `all_effect`, `any_effect`, `find_effect`, `find_map_effect` | 86 | Fold under the effect family with a summary or a short-circuiting predicate or search accumulator. | Conditional |
| `Pipeline` | `ensure`, `recover_if`, `or_else_if` | 486 | Delegate to the carrier or bind and apply a borrowed guard before transferring the input. | Conditional |
| `Pipeline` | `or_else`, `handle_error_with`, `recover`, `tap_err`, `flat_tap_err`, `attempt_tap`, `attempt` | 118 | Select error recovery, observation or materialization under the carrier policy. | Conditional |
| `Pipeline` | `map_err`, `map_both`, `redeem`, `redeem_with` | 392 | Transform the selected branch directly or through the chosen family. Respect whether the handler returns another effect. | Conditional |
| `Pipeline` | `fold_owned`, `value_or`, `get_or`, `get_or_else`, `to_optional`, `to_result`, `raise_on_err`, `swap` | 101 | Eliminate an owned Result or Optional with the selected projection, fallback or error construction. | Conditional |

## `fp.data`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Both`, `Break`, `Continue`, `Err`, `Left`, `Ok`, `Right` | `into_payload` | 7 | Move out the selected payload. Both returns a pair. | Local |
| Module | `ok`, `err` | 2 | Inject a payload into the corresponding Result case. | Local |
| Module | `raise_on_err` | 1 | Call the consuming Result method. | Local |
| Module | `collect_results` | 1 | Collect identity callbacks with ResultFamily and return the accumulated list or first failure. | Host |
| `Result` | `__init__`, `get`, `tag`, `is_ok`, `is_err` | 6 | Inject, inspect or project the active native variant. | Local |
| `Result` | `fold`, `fold_once` | 41 | Borrow the selected payload and invoke one handler through fold_once. | Local |
| `Result` | `fold_owned`, `fold_owned_once` | 25 | Move the active payload to one handler through `_fold_result_owned`. Destroy the unused context. | Local |
| `Result` | `value_or`, `get_or`, `get_or_else`, `raise_on_err` | 16 | Fold with identity on success and a recovery callback, a default or exact error propagation on failure. | Local |
| `Result` | `swap`, `to_optional` | 2 | Fold with exchanged constructors or convert success to presence and failure to absence. | Local |
| `Result` | `map`, `map_err`, `flat_map`, `or_else`, `recover` | 20 | Transform the selected payload. Map injects its output, bind and fallback return a replacement result. | Local |
| `Result` | `map_both`, `redeem`, `redeem_with` | 48 | Use `_result_both` to select one handler and inject, return or flatten its output. | Local |
| `Result` | `ensure`, `recover_if`, `or_else_if` | 48 | Use `_conditional_result` to test one borrowed payload before retaining it or transferring it to a handler. | Local |
| `Result` | `fill`, `void`, `tuple_left`, `tuple_right`, `flatten` | 5 | Map substitution, unit or pairing, or bind identity. | Local |
| `Result` | `flat_pair_with`, `flat_tap`, `flat_tap_err`, `before`, `followed_by` | 20 | Sequence through bind or fallback, retaining, pairing or dropping the original. | Local |
| `Result` | `tap_err`, `attempt_tap` | 8 | Observe the error through map_err or pass the complete result to a retaining callback. | Local |
| `Capture` | `args`, `kwargs`, `take`, `borrow`, `mutable`, `stateful` | 25 | Collect values, references or state under the selected ownership convention. | Conditional |
| `Capture` | `run` | 16 | Invoke with the bound arguments and turn native success or failure into a Result. | Conditional |
| `NonEmptyList` | `__init__`, `from_list` | 4 | Build from a head or validate existing storage. The optional form captures a failed check. | Host |
| `NonEmptyList` | `__iter__`, `__len__`, `first`, `into_list` | 4 | Read the head or length, or move the underlying list into its consumer or iterator. | Host |

## `fp.matching`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| Module | `when`, `when_owned` | 4 | Build a guarded clause that tests a borrow or transfers ownership to a consuming handler. | Local |
| `Guarded` | `accepted`, `take` | 2 | Inspect the decision or transfer the accepted value. | Local |
| `GuardedMove` | `accepted`, `take`, `take_declined` | 3 | Read the decision or move out the accepted value or declined input. | Local |
| Module | `match`, `rewrite` | 96 | Select a reachable clause in declaration order. Respect guard decline and apply the match or rewrite fallback. Recursive nodes require host storage. | Conditional |

## `fp.algebra`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Semigroup` | `combine` | 1 | Supply an associative combination with the declared effect. | Protocol |
| `Monoid` | `empty` | 1 | Supply the neutral value for that combination. | Protocol |
| `BoolAllMonoid`, `BoolAnyMonoid`, `IntProductMonoid`, `IntSumMonoid`, `SIMDSumMonoid` | `combine`, `empty` | 10 | Choose the scalar or lane identity and native logical or arithmetic operator. | Local |
| `OptionalMonoid`, `ProductMonoid` | `combine`, `empty` | 4 | Eliminate absence or split fields before invoking component algebras. | Conditional |
| `DictMonoid`, `ListMonoid`, `StringMonoid` | `combine`, `empty` | 6 | Build empty storage or merge entries in order. Resolve common keys with the selected value algebra. | Host |
| `NonEmptyListSemigroup` | `combine` | 1 | Concatenate while retaining non-empty evidence. | Host |
| `Functor` | `map` | 1 | Supply a payload transformation. | Protocol |
| `Applicative` | `collect`, `map2_lazy`, `pure` | 3 | Supply construction and lazy pairing. The collection traversal uses the family accumulator. | Protocol |
| `ApplicativeError` | `fail` | 1 | Supply failure injection. | Protocol |
| `ErrorMapping` | `bimap` | 1 | Supply a transformation on both alternatives. | Protocol |
| `ErrorRecovery` | `or_else` | 1 | Supply an error continuation. | Protocol |
| `Filterable` | `filter` | 1 | Supply a membership test. | Protocol |
| `FunctorFilter` | `filter_map` | 1 | Supply partial mapping. | Protocol |
| `Monad` | `flat_map` | 1 | Supply dependent sequencing. | Protocol |
| `Traversable` | `traverse` | 1 | Supply the source-order traversal into another family. | Protocol |
| `IdentityFamily` | `flat_map`, `map`, `map2_lazy`, `pure`, `traverse` | 5 | Pass through a value or invoke once. Bind uses map and pairing evaluates the right thunk. | Local |
| `OptionalFamily` | `filter_map`, `flat_map`, `lift`, `map`, `map2_lazy`, `pure`, `traverse` | 7 | Inject presence or eliminate one optional through `_optional_choose`. Preserve absence without running the next effect. | Local |
| `ResultFamily` | `bimap`, `fail`, `flat_map`, `lift`, `map`, `map2_lazy`, `or_else`, `pure`, `traverse` | 9 | Construct a case or delegate to the Result branch operations. A failed left stops a sequential product. | Local |
| `IorFamily` | `flat_map` | 1 | Select the payload and combine diagnostics of evaluated branches. | Conditional |
| `ListFamily` | `filter_map`, `flat_map`, `map`, `map2_lazy`, `pure`, `traverse` | 6 | Seed a singleton, traverse or bind in order, or extend each branch by the right list. Map uses traversal. Cartesian pairs use nested `_each_index` calls. | Host |
| `NonEmptyListFamily` | `filter`, `filter_map`, `map`, `traverse` | 4 | Operate on the underlying list. Re-establish non-emptiness only when the operation preserves it. | Host |
| `ValidationFamily` | `bimap`, `fail`, `map`, `map2_lazy`, `or_else`, `pure` | 6 | Use the result cases with the chosen validation policy. A product evaluates both sides and combines failures. | Conditional |
| `Accumulate` | `collect`, `map`, `map2_lazy`, `pure` | 4 | Adapt failure accumulation to the selected collection and combination policy. | Conditional |
| Module | `empty`, `combine` | 2 | Use the selected monoid identity or semigroup combination. | Conditional |
| Module | `pure`, `fail`, `map`, `flat_map`, `flatten` | 17 | Select family injection, failure, mapping or binding. Flatten binds identity. | Conditional |
| Module | `ap`, `product`, `product_l`, `product_r`, `map2`, `map2_lazy` | 6 | Use the family binary product with application, pair construction, projection or a combining function. | Conditional |
| Module | `filter`, `filter_map`, `filter_not`, `compact` | 12 | Select filtering or partial mapping. Negate a test or discard absent values for the derived forms. | Conditional |
| Module | `if_effect`, `get_or_else_effect`, `or_else_absent` | 30 | Bind a condition or inspect absence before evaluating the chosen branch or fallback. | Conditional |
| Module | `traverse`, `sequence` | 8 | Traverse in source order with the selected family and collector. Sequence uses identity. | Conditional |
| Module | `par_traverse`, `par_sequence`, `par_traverse_n`, `par_sequence_n`, `par_traverse_void_n` | 23 | Choose parallel traversal, optionally validate a concurrency bound and discard results. The selected scheduler owns suspension. | Conditional |
| Module | `tail_rec_m` | 3 | Advance the family loop until the returned alternative signals completion. | Conditional |

## `fp.control`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| Module | `fori_loop`, `fori_loop_mut` | 10 | Invoke the selected binary body over counted indices with shared or mutable receiver access. | Local |
| Module | `while_loop`, `while_loop_mut` | 17 | Borrow the carry for each test, transfer it to the next body only on success. | Local |
| Module | `scan` | 12 | Run the counted or iterator transition with a carry and an output sink. Collecting into a List needs host storage. | Conditional |

## `fp.iteration`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Fold` | `start`, `step`, `finish` | 3 | Supply initial state and a stopping transition. Default finish returns the accumulator when its type is the result. | Protocol |
| `Fold` | `take`, `map`, `contramap`, `filter`, `filter_map` | 13 | Wrap a consumer to bound demand, project its result or transform, test or omit inputs before stepping. | Conditional |
| `ReductionStepError` | `into_error` | 1 | Move the underlying failure out of a reduction step. | Conditional |
| Module | `accumulating` | 1 | Package a seed with a state transition. | Conditional |
| Module | `iterated` | 1 | Choose the native owned source adapter and retain its cursor. | Conditional |
| `Iter` | `bounds` | 1 | Project the cursor bounds. | Conditional |
| `Iter` | `chain`, `drop`, `enumerate`, `take`, `zip` | 5 | Adapt native iterators for concatenation, count bounds, numbering or paired pulls. | Conditional |
| Module, `Iter` | `map`, `map_with_index`, `filter`, `filter_not`, `filter_map`, `compact`, `drop_while`, `take_while`, `tap_each` | 71 | Transform one pull. Number before mapping, negate the predicate, discard absent results or observe and retain. Prefix operations remember the stopping decision. | Conditional |
| Module, `Iter` | `map_accumulate`, `scan_left`, `scan_map`, `run_lengths` | 63 | Carry state across pulls. Emit one state, mapped output or completed run according to the adapter. | Conditional |
| Module, `Iter` | `pair_with`, `tuple_left`, `tuple_right`, `replace`, `fill`, `void` | 14 | Map a pairing or substitution callback, respecting repeated-use copies. | Conditional |
| Module, `Iter` | `flatten`, `flat_map` | 10 | Drain the current inner source before pulling another outer input. Flat map supplies the projection. | Conditional |
| `Iter` | `flat_tap`, `flat_pair_with`, `followed_by`, `before` | 8 | Sequence the inner source and retain, pair or replace the outer value according to the callback. | Conditional |
| Module, `Iter` | `align`, `align_with`, `pad_zip`, `zip_with` | 21 | Advance both cursors. Stop at the shorter input for zip, or distinguish missing sides through alignment and optionally fill them. | Conditional |
| Module, `Iter` | `fold_left`, `fold_until`, `fold`, `for_each`, `collect_fold` | 37 | Drive the live accumulator with the chosen seed, transition and finish. ControlFlow can terminate before exhaustion. | Conditional |
| Module, `Iter` | `all`, `any`, `contains`, `count`, `count_where`, `find`, `find_map`, `first`, `is_empty`, `last` | 63 | Feed the selected predicate, projection or endpoint rule to the pull driver. Use facts only where the source proves them. | Conditional |
| Module, `Iter` | `reduce`, `reduce_optional`, `combine_all`, `combine_all_optional`, `fold_map`, `sum`, `sum_by`, `max_by`, `min_by` | 67 | Choose an empty policy, optional projection and ordered combine. Selection keeps the winning element with its key. | Conditional |
| Module | `reduce_map`, `reduce_non_empty`, `combine_non_empty`, `minimum`, `maximum`, `minimum_by_non_empty`, `maximum_by_non_empty` | 15 | Seed from an actual element or build an extrema consumer. Preserve non-empty evidence through projection and comparison. | Conditional |
| Module, `Iter` | `traverse`, `traverse_filter`, `traverse_tap`, `traverse_void`, `sequence`, `sequence_filter`, `sequence_void`, `flat_traverse`, `flat_sequence` | 67 | Select the family traversal and collection rule. Sequence uses identity. The flat forms flatten the collected result. | Conditional |
| Module, `Iter` | `all_effect`, `any_effect`, `filter_effect`, `find_effect`, `find_map_effect`, `fold_effect`, `fold_map_effect` | 75 | Accumulate in the selected effect family. A live accumulator controls demand and the family controls when a callback runs. | Conditional |
| Module, `Iter` | `par_traverse`, `par_sequence` | 21 | Select the parallel family for traversal or identity sequencing. Scheduling follows that family. | Conditional |
| Module | `par_traverse_void` | 6 | Discard the results of parallel traversal through the unit accumulator. | Conditional |
| Module, `Iter` | `partition`, `partition_map`, `unzip` | 21 | Route a classified or paired input to the selected consumers or shared cursors. Independent cursors need host buffers. | Conditional |
| Module | `group_by` | 1 | Compute a key and step its consumer in a host dictionary. | Host |
| Module | `collect_list` | 1 | Move emitted items into an owned list. | Host |
| `Iter` | `to_list` | 1 | Collect emitted items in order. | Host |
| Module, `Iter` | `to_non_empty_list` | 2 | Collect and validate that at least one item was emitted. | Host |

## `fp.arrays`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `ArrayBinding` | `slice` | 1 | Supply a new binding for a restricted domain. | Protocol |
| `Expression` | `into_binding`, `map`, `select`, `slice`, `zip_with` | 6 | Move out the binding or extend its slice, pointwise map, zip or guarded selection. | Conditional |
| `Indexed` | `at`, `filter`, `map`, `slice`, `zip_with` | 6 | Read or reindex a view, apply an independent projection, pair inputs or select with an identity projection. | Conditional |
| Module | `indexed` | 3 | Borrow a source or construct a positional input for a plan. | Conditional |
| Module | `stage`, `absolute`, `add`, `convert`, `multiply`, `positive_quotient`, `square`, `square_root`, `subtract` | 14 | Build unary stages for invocation on a scalar or eligible pack. Quotient guards the denominator. | Local |
| `Plan` | `map`, `map_with_index`, `filter`, `filter_map`, `zip_with`, `align_with`, `chain`, `broadcast`, `fork` | 16 | Construct projection, guarded selection, pair, alignment, concatenation, repetition or shared-input nodes. | Conditional |
| `Plan` | `take`, `drop`, `slice`, `take_while`, `drop_while` | 7 | Restrict the domain using a range or the first declined predicate. | Conditional |
| `Plan` | `first`, `last`, `find`, `find_map`, `any`, `all`, `is_empty`, `contains`, `count_where` | 14 | Select an endpoint, guarded position or membership count. Contains tests equality through any and emptiness tests count. | Conditional |
| `Plan` | `partition`, `partition_map` | 3 | Build complementary guarded outputs. A retained projection runs only for its branch. | Conditional |
| `Plan` | `sum`, `sum_by`, `combine_all`, `fold_map`, `min_by`, `max_by`, `reduce`, `reduce_optional` | 12 | Select a summary and optional projection. Preserve the empty-domain rule before combining. | Conditional |
| `Plan` | `fold`, `fold_rows`, `prefix`, `scan` | 4 | Install a row consumer or recurrence. Whole fold selects one row. Scan emits and returns final state. | Conditional |
| `Plan` | `bind`, `run_into` | 2 | Bind arguments at the root node or delegate placement to Executor. | Conditional |
| Module | `scan` | 1 | Describe the row count and recurrence for later execution. | Conditional |
| Module | `run`, `prepare` | 8 | Select a synchronous terminal or prepare its expression for repeated evaluation. | Host |
| `Selection` | `compact`, `count` | 2 | Count qualifying positions or compact accepted projections into a supplied span. | Host |
| `Executor` | `explain`, `run`, `run_into` | 12 | Evaluate placement requirements to explain a route, compute a result or fill a destination. | Host |
| `Report` | `proven_count` | 1 | Project the optional known cardinality. | Local |

## `fp.adt`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `CaseList`, `Cases` | `borrow`, `get`, `is_case`, `make`, `project`, `project_mut`, `project_payload`, `project_payload_mut`, `tag`, `take` | 20 | Supply or implement constructor selection, projection and transfer using the native union and reflected fields. | Conditional |
| `Choice` | `get`, `isa`, `tag`, `unwrap` | 4 | Use the case list to inspect, project or consume one alternative. | Conditional |
| `SumView` | `get`, `tag` | 2 | Supply the tag and borrowed projection. | Protocol |
| `ChildHandle`, `Indirect` | `deref` | 2 | Expose a borrowed target. Indirect follows a shared pointer. | Conditional |
| `Identifiable`, `Indirect` | `identity`, `shared` | 4 | Supply identity and sharing status. Indirect reads the handle and reference count. | Host |
| `MutChildHandle` | `deref_mut` | 1 | Supply exclusive target access. | Protocol |
| `MutInductiveUnion` | `get_mut` | 1 | Supply mutable constructor projection. | Protocol |
| `ConsumableInductive` | `take_case` | 1 | Transfer the active payload. | Protocol |
| `OwnedChildHandle` | `take_target` | 1 | Transfer the child target. | Protocol |
| `Node`, `OwnedNode` | `tag`, `get`, `isa`, `deref` | 8 | Decode a tagged handle, select a constructor and borrow its payload or target. | Host |
| `Node` | `identity`, `shared` | 2 | Project the cell address or inspect sharing. | Host |
| `OwnedNode` | `deref_mut`, `get_mut`, `take_case`, `take_target`, `unwrap` | 5 | Project mutably, move the target or transfer one selected constructor through take_case. | Host |
| `Owned` | `deref`, `deref_mut`, `take`, `take_target` | 4 | Borrow the exclusive pointer or detach its target once. | Host |
| `Reclaimable` | `reclaim_children` | 1 | Supply child detachment for iterative reclamation. | Protocol |
| `ReclaimQueue` | `reclaim` | 1 | Detach a value and enqueue its children. | Host |
| `BorrowVisitor`, `MutVisitor` | `should_descend`, `should_stop`, `visit` | 6 | Supply the visit, descent and early stop decisions. | Protocol |
| `MutRewriteHandler` | `rewrite`, `should_descend` | 2 | Supply pruning and replacement decisions. | Protocol |
| `FoldHandler`, `ConsumeFoldHandler` | `enter`, `fold` | 4 | Supply the pruning decision and combine child results with the parent. | Protocol |
| `GraphFoldHandler`, `StatefulFoldHandler` | `child_state`, `enter`, `fold`, `state_key` | 8 | Supply pruning, state transfer, memo identity and the child reduction. | Protocol |
| `GraphVisitor` | `should_stop`, `visit` | 2 | Supply the visit and early stop decisions. | Protocol |
| `GraphView` | `child`, `child_count`, `node_key` | 3 | Supply node keys and indexed edge reads. | Protocol |
| `GraphScratch` | `bytes_used`, `capacity`, `clear` | 3 | Advance the memo generation or project table capacity and storage. | Host |
| Module | `borrowed_visit`, `borrowed_visit_memoized` | 3 | Drive one borrowed pre-order stack with optional identity lookup and pruning. | Host |
| Module | `bottom_up_fold`, `bottom_up_fold_mut`, `bottom_up_fold_memoized`, `bottom_up_fold_memoized_mut` | 6 | Run the bottom-up frame loop with a borrowed or owned handler and optional cached summaries. | Host |
| Module | `stateful_fold`, `stateful_fold_mut`, `stateful_fold_memoized`, `stateful_fold_memoized_mut` | 6 | Carry child state through a post-order fold. Cache by node and state when requested. | Host |
| Module | `dag_visit`, `dag_visit_memoized`, `dag_fold`, `dag_fold_memoized` | 6 | Walk indexed edges with an explicit stack. Visits stop or descend. Folds return summaries and track in-progress keys when memoized. | Host |
| Module | `mut_visit`, `mut_rewrite`, `consume_fold`, `consume_fold_mut` | 4 | Visit exclusive children, reconstruct them after rewriting, or consume each payload into a summary. Exclusivity controls which frames survive. | Host |
| Module | `structural_eq`, `structural_hash` | 2 | Compare corresponding cases and fields in pairs or fold field and child hashes. | Host |
| Module | `freeze`, `to_owned` | 2 | Traverse child fields and rebuild handles under the target ownership policy. Conversion to unique nodes duplicates shared occurrences. | Host |

## `fp.effects`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Ask`, `LiftAsk` | `ask` | 2 | Supply environment access or lift it through the layer. | Conditional |
| `Stateful`, `LiftStateful` | `get`, `modify` | 4 | Supply state observation and transition or lift the constructed action. | Conditional |
| `Project`, `LiftProject` | `project` | 2 | Supply a borrowed projection or lift the base projection. | Conditional |
| `Censor`, `LiftCensor` | `censor` | 2 | Transform a log directly or through the selected base. | Conditional |
| `Tell`, `LiftTell` | `tell` | 2 | Supply log injection or lift it through the layer. | Conditional |
| `Listen` | `listen` | 1 | Supply paired log observation. | Protocol |
| `Local` | `local` | 1 | Supply scoped environment change. | Protocol |
| `LiftLocal` | `ask`, `local` | 2 | Adapt access and scope changes to the selected base environment. | Conditional |
| `ReaderAction`, `StateAction` | `run` | 2 | Execute the supplied recipe with a borrowed environment or an owned state. | Protocol |
| `WriterFamily` | `unwrap` | 1 | Supply the writer projection. | Protocol |
| `WriterValue` | `into_base` | 1 | Transfer the base value. | Protocol |
| `ReaderT`, `StateT` | `endpoint`, `pure`, `fail`, `lift` | 8 | Package an action or defer injection, failure or lifting until it receives input. | Conditional |
| `ReaderT`, `StateT` | `map`, `flat_map`, `bimap`, `map2_lazy`, `or_else` | 10 | Run the action, then use the base family. Reader reuses its borrow and State passes the next owned state. | Conditional |
| `ReaderT` | `ask`, `project`, `local` | 3 | Project a borrowed environment, copy it for ask, or transform it inside a local scope. | Conditional |
| `StateT` | `get`, `modify`, `project` | 3 | Compute the answer and return state through the pure state recipe. Get uses a copy projection. | Conditional |
| `WriterT` | `pure`, `fail`, `lift`, `tell`, `unwrap` | 5 | Wrap or extract the base operation with a log. Choose the supplied log or the monoid identity for success. | Conditional |
| `WriterT` | `map`, `flat_map`, `bimap`, `map2_lazy`, `or_else`, `listen`, `censor` | 7 | Operate on the base carrier and payload. Combine logs in execution order or project and transform the log. | Conditional |
| Module | `action`, `run`, `lift`, `run_log`, `run_state`, `run_value`, `writer` | 10 | Choose an endpoint, lift a value or run and project the base carrier. | Conditional |
| Module | `ask`, `asks`, `get`, `inspect`, `modify`, `put`, `local`, `censor`, `listen`, `tell` | 45 | Select a capability. Use projection for borrowed reads and a replacement transition for put. | Conditional |
| `EffectFailure` | `into_errors` | 1 | Move the non-empty error sequence out of the failure. | Host |
| `ExitCase` | `failure`, `is_canceled`, `is_error`, `is_success` | 4 | Inspect the recorded exit and borrow the optional failure. | Host |
| Module | `fold_outcome` | 9 | Distinguish cancellation by absence, then select the success or failure handler. | Conditional |
| `Resource`, `IOResource` | `flat_map`, `product`, `map` | 14 | Join two scopes. Product supplies a constant second scope and map constructs a pure one. | Host |
| `Resource` | `use`, `use_void` | 4 | Open a scope, invoke a borrower and finish with its release outcome. Unit use ignores the value. | Conditional |
| `IOResource` | `use`, `use_void`, `surround` | 14 | Run scoped IO, optionally ignoring the input or using pure unit. Settle cleanup after the body. | Host |
| `IOResource` | `eval_map`, `eval_tap` | 24 | Extend the acquisition with a scoped computation and select the new or original value. | Host |
| Module | `resource`, `pure_resource` | 10 | Construct an acquisition and release recipe or a constant scope. | Conditional |
| Module | `resource_io`, `resource_io_case`, `resource_io_full`, `resource_io_case_full`, `eval_resource`, `lift_resource`, `use_resource` | 29 | Adapt acquisition with or without a poll, choose plain or exit-aware release, or evaluate, lift or use a recipe. | Host |
| `ScopedIO` | `build` | 1 | Supply the scoped body at the acquired value's origin. | Protocol |
| Module | `scoped_io` | 11 | Adapt a borrowing callback to a scoped factory. | Host |
| `CancellationToken` | `cancel`, `requested` | 2 | Update or inspect shared cancellation state. | Host |
| `IOContext` | `canceled`, `now`, `request_cancel` | 3 | Use the token under the mask or read the attached clock. | Host |
| `Poll` | `apply` | 1 | Package a restoration for the captured mask region. | Host |
| `Fiber` | `cancel`, `done`, `join`, `join_io`, `request_cancel` | 5 | Inspect or cancel a native task and join it directly or through a deferred action. | Host |
| `Interruption` | `await_readable`, `await_writable`, `requested`, `sleep` | 4 | Read a request or wait on the host timer or descriptor with interruption. | Host |
| `Ref` | `inspect`, `get` | 4 | Borrow the protected state, using a copy projection for get. | Host |
| `Ref` | `get_and_set`, `get_and_update`, `modify`, `set`, `update`, `update_and_get` | 10 | Construct a modification with the selected replacement or update and retain unit, old state or next state. | Host |
| `Deferred` | `complete`, `get`, `try_get` | 3 | Modify or inspect an optional cell. Get waits for a successful read. | Host |
| `Semaphore` | `acquire`, `available`, `with_permit` | 3 | Inspect or reserve a count. Scope the acquired permit around the body to release it. | Host |
| `Queue` | `offer`, `size`, `take`, `try_offer`, `try_take` | 5 | Inspect or update a bounded deque. Retrying operations wait for capacity or an item. | Host |
| `Blocking`, `LiftBlocking` | `blocking`, `interruptible` | 4 | Supply or lift a blocking call with the selected interruption policy. | Host |
| `Defer`, `LiftDefer` | `defer`, `delay` | 4 | Supply or lift deferred construction and invocation. | Conditional |
| `Raise`, `LiftRaise` | `raise_error` | 2 | Supply or lift a failure using the selected error type. | Conditional |
| `Cancel`, `LiftCancel` | `canceled`, `guarantee`, `guarantee_case`, `on_cancel`, `restore`, `uncancelable` | 12 | Supply cancellation, finalization and masking or adapt the program and finalizers to the selected base. | Host |
| `Concurrent` | `complete_deferred`, `get_deferred`, `get_ref`, `make_deferred`, `make_ref`, `modify_ref`, `set_ref`, `update_ref` | 8 | Supply cell and deferred operations for the executing family. | Protocol |
| `EvalOn`, `LiftEvalOn` | `background_on`, `eval_on`, `execution_context`, `start_on` | 8 | Supply or lift context selection, evaluation and child placement. | Host |
| `Spawn`, `LiftSpawn` | `background`, `cancel`, `cede`, `join`, `never`, `start` | 12 | Supply or lift child creation, joining and suspension. | Host |
| `LiftSpawn` | `canceled`, `guarantee`, `guarantee_case`, `on_cancel`, `restore`, `uncancelable` | 6 | Reuse the lifted cancellation capability. | Host |
| `Timing`, `LiftTiming` | `monotonic`, `real_time`, `timed` | 6 | Supply or lift clock reads and elapsed-time measurement. | Host |
| `Temporal`, `LiftTemporal` | `and_wait`, `delay_by`, `sleep`, `timeout`, `timeout_after`, `timeout_to` | 12 | Supply or lift sleeps, sequencing and timeout policies. | Host |
| `LiftTemporal` | `monotonic`, `real_time`, `timed` | 3 | Use the lifted clock source for reads and elapsed time. | Host |
| `SyncIO` | `blocking`, `canceled`, `defer`, `delay`, `guarantee`, `guarantee_case`, `interruptible`, `monotonic`, `on_cancel`, `raise_error`, `real_time`, `restore`, `timed`, `uncancelable` | 14 | Select synchronous delay, failure, masks, release, clocks or blocking. A plain blocking call runs as a delay. | Host |
| Module | `assert_thread_transferable` | 1 | Check the native representation and reject thread-bound captures at specialization. | Host |
| Module | `run_io`, `capture_io`, `unsafe_start`, `sleep_io` | 5 | Run a synchronous recipe, capture its outcome, start it on a thread or validate and delay a host sleep. | Host |
| Module | `delay`, `defer`, `raise_error` | 6 | Construct a delayed call or select a family constructor. | Conditional |
| Module | `guarantee`, `guarantee_case`, `on_cancel`, `canceled`, `restore`, `uncancelable`, `uncancelable_with` | 14 | Select the cancellation family or install the synchronous finalizer, mask, poll or cancellation request. | Host |
| Module | `start`, `start_on`, `background`, `background_on`, `eval_on`, `execution_context`, `join`, `cancel`, `cede`, `never` | 10 | Request the corresponding spawn or execution-context capability. | Host |
| Module | `make_ref`, `get_ref`, `set_ref`, `update_ref`, `modify_ref`, `make_deferred`, `complete_deferred`, `get_deferred` | 10 | Delegate to the concurrent family for construction, access or update. | Host |
| Module | `monotonic`, `real_time`, `timed`, `sleep`, `timeout`, `timeout_after`, `timeout_to`, `delay_by`, `and_wait`, `blocking`, `interruptible` | 15 | Select the family clock, temporal or blocking capability. | Host |

## `fp.effects.async_runtime`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `IO` | `pure`, `raise_error` | 2 | Install a value or a single failure as a program head. | Host |
| `IO` | `lift`, `eval_io`, `canceled`, `cede`, `never`, `execution_context`, `sleep`, `monotonic`, `real_time` | 9 | Lift one machine into the loop. A synchronous action runs in its current IO context. | Host |
| `IO` | `delay`, `defer` | 10 | Install a deferred factory. Delay wraps the callback so it produces the next program. | Host |
| `IO` | `map`, `flat_map`, `handle_error_with`, `attempt` | 12 | Push a success or recovery frame, or materialize failure as data. Map installs a value directly, bind installs a continuation. | Host |
| `IO` | `guarantee`, `guarantee_case`, `on_cancel` | 3 | Push a finalizer with its exit policy and optional release factory. | Host |
| `IO` | `uncancelable`, `restore` | 3 | Install a mask or a scoped restoration of its prior state. | Host |
| `IO` | `async`, `async_`, `blocking`, `interruptible` | 14 | Lift a registration and withdrawal pair or submit work to a blocking worker. The short registration form uses unit cleanup. | Host |
| `IO` | `start`, `eval_on`, `start_on`, `background`, `background_on` | 5 | Start a child, shift context or scope its handle as a resource. Targeted variants compose the shift first. | Host |
| `IO` | `both`, `race`, `race_first`, `race_pair` | 4 | Start the first child, bind the second start and select the join, winner and loser cleanup policy. | Host |
| `IO` | `timed`, `delay_by`, `and_wait` | 3 | Sequence clock reads or a sleep with the program, keeping its value. | Host |
| `IO` | `timeout`, `timeout_to`, `timeout_after` | 3 | Start a child and race its deadline with the chosen fallback and cancellation policy. Timeout supplies a raise. | Host |
| `IO` | `poll` | 1 | Enter the program once, then resume its frame loop until it yields a step. | Host |
| `Async` | `pure`, `raise_error`, `map`, `flat_map`, `or_else`, `map2_lazy` | 6 | Select the corresponding IO constructor or frame. Sequential product binds the left before demanding the right. | Host |
| `Async` | `make_ref`, `make_deferred`, `get_ref`, `set_ref`, `update_ref`, `modify_ref`, `complete_deferred`, `get_deferred` | 8 | Delay creation or call the selected coordination handle. | Host |
| `Async` | `and_wait`, `background`, `background_on`, `blocking`, `cancel`, `canceled`, `cede`, `defer`, `delay`, `delay_by`, `eval_on`, `execution_context`, `guarantee`, `guarantee_case`, `interruptible`, `join`, `monotonic`, `never`, `on_cancel`, `real_time`, `restore`, `sleep`, `start`, `start_on`, `timed`, `timeout`, `timeout_after`, `timeout_to`, `uncancelable` | 29 | Adapt the family signature to the IO, poll or fiber operation with the same capability. | Host |
| `AsyncPar` | `pure`, `map`, `map2_lazy` | 3 | Reuse IO injection and mapping. Defer parallel pair construction and join both child outcomes. | Host |
| `Ref` | `get`, `get_and_set`, `get_and_update`, `inspect`, `modify`, `set`, `update`, `update_and_get` | 14 | Adapt the synchronous Ref operation to one bounded lock attempt. | Host |
| `Queue` | `offer`, `size`, `take`, `try_offer`, `try_take` | 5 | Inspect or attempt a deque transition. Blocking forms suspend on a change when the transition cannot proceed. | Host |
| `Deferred` | `complete`, `get`, `try_get` | 3 | Lift one completion or inspection, or await a present value. | Host |
| `Semaphore` | `acquire`, `available`, `with_permit` | 3 | Attempt a reservation, inspect count or install a release around use. | Host |
| `Fiber` | `join`, `join_with`, `join_with_never`, `join_with_unit` | 4 | Wait for the claimed outcome and optionally bind a fallback for cancellation. | Host |
| `Fiber` | `cancel`, `request_cancel` | 2 | Lift a cancellation request with or without draining. | Host |
| `Background` | `cancel`, `join` | 2 | Delegate through the scoped child handle. | Host |
| `RaceWinner` | `into_loser`, `take_outcome` | 2 | Transfer the selected outcome or the claim on the other child. | Host |
| `Resource` | `make`, `make_case`, `pure` | 4 | Build an acquisition plan with a release factory or a constant scope. | Host |
| `Resource` | `use`, `use_scoped`, `flat_map`, `map` | 7 | Run a scoped body, or join a nested plan. Mapping builds a pure inner scope. | Host |
| `Supervisor` | `scoped`, `supervise` | 3 | Acquire the supervisor and bind its scope, or register a child on that scope. | Host |
| `Poll` | `apply` | 1 | Restore the program under the captured cancellation region. | Host |
| `Completion` | `complete` | 1 | Submit a single callback outcome to the registration. | Host |
| `Interruption` | `await_readable`, `await_writable`, `requested`, `sleep` | 4 | Read cancellation or wait with an interruptible timer or descriptor. | Host |
| `Driver` | `fibers`, `finish`, `park`, `poll`, `request_cancel` | 6 | Forward to the root driver for cancellation, bounded polling, parking, a fiber snapshot or consuming completion. | Host |
| Module | `run` | 4 | Drive a root until it and its cleanup finish. | Host |
| `Runtime` | `fibers`, `run` | 3 | Choose a local drive or a worker pool and collect snapshots of live roots. | Host |
| `Clock` | `advance_to`, `manual`, `now` | 3 | Construct, read or advance the selected clock with host validation. | Host |
| `TestControl` | `tick`, `tick_one`, `tick_for`, `tick_all`, `advance_and_tick` | 5 | Drain work by polling. Timed loops share deadline stepping and differ in the final clock position. | Host |
| `TestControl` | `advance`, `is_completed`, `is_deadlocked`, `next_interval`, `now`, `request_cancel`, `results`, `trace` | 8 | Read driver state, request cancellation, advance the manual clock or consume the completed root. | Host |
| `Profile` | `current_thread`, `is_work_stealing`, `work_stealing`, `workers`, `write_to` | 6 | Select a worker count, resolve defaults and inspect or format that selection. | Host |
| `ScheduleTrace` | `choices`, `parse`, `seed`, `write_to` | 4 | Project or copy recorded decisions, parse or write them in order. | Host |
| `ExecutionContext` | `blocking_pool`, `runtime`, `write_to` | 3 | Select or format a runtime or blocking pool. | Host |
| `FiberStatus` | `runnable`, `suspended`, `draining` | 3 | Construct a status tag. | Local |
| `FiberStatus` | `write_to` | 1 | Inspect the tag to emit a label. | Host |
| `Duration` | `milliseconds`, `nanoseconds`, `seconds`, `to_nanoseconds` | 4 | Scale into nanoseconds or project the count. | Conditional |
| `Instant` | `after`, `since` | 2 | Advance or compute elapsed time with monotonic bounds. | Conditional |
| `SystemTime` | `write_to` | 1 | Decompose a wall time and write its calendar representation. | Host |
| `SystemTime` | `after`, `before`, `nanoseconds`, `seconds`, `since`, `to_nanoseconds`, `to_seconds` | 7 | Convert, compare or shift signed nanoseconds, preserving overflow and reversed-time behavior. | Conditional |
| `OSError` | `is_again`, `last`, `write_to` | 3 | Read host errno, compare it or write the stored call and code. | Host |

## `fp.effects.async_runtime.protocols`

| Owner | Operations | Signatures | Derivation | Scope |
|---|---|---:|---|---|
| `Machine`, `CleanupMachine`, `ScopedMachine` | `poll` | 3 | Supply one scheduler step with the permitted context, lifetime and cleanup capabilities. | Host |
| `Signal` | `notify`, `revision` | 2 | Read or advance a change counter and wake registered waiters. | Host |
| `Step` | `pending`, `ready` | 2 | Construct a suspended step with a wait or a completed step with an outcome. | Host |
| `Wait` | `changed`, `never`, `until` | 3 | Construct a signal, indefinite or deadline wait for the driver. | Host |
| Module | `await_readable`, `await_writable` | 2 | Register the corresponding descriptor event with the host poller. | Host |

## Optional tensor operations

The [NuMax extension](../reference/numax.md) adds methods to existing
types when the optional module is imported. These routes sit outside
the core declaration inventory. The [tensor audit](composition-audit.md#results-of-passes-506545)
describes the shared writers and the remaining type inference boundary.

* `indexed`, `specialize`, `map`, `zip_with`, `broadcast` and `columns`
  build input or projection nodes. Generic floating-point stages can
  fuse into native NuMax kernels. Typed stages use indexed reads.
* `flatten`, `transpose`, `reverse`, `permute` and axis `slice` compute
  source coordinates. `filter`, `count`, `compact` and `fill` use
  membership and destination rules. A declined guard skips its projection.
* `first`, `last`, `find`, `all` and `any` select an endpoint, guarded
  position or logical reduction. `sum`, `product`, `minimum`, `maximum`,
  `mean` and `mean_variance` select a numerical summary, axis and
  finalization. Empty inputs and allowed regrouping depend on that choice.
* `combine_all`, `fold_rows`, `prefix` and `scan` select an ordered
  combination, fold or recurrence per interval. Prefix groups use the
  [shared prefix step](composition-audit.md#one-prefix-step-across-storage-layouts).
  `run_lengths`, `group_by` and `flat_map` introduce run boundaries,
  groups or expansion offsets before reducing or placing results.
* `run`, `run_into` and `run_resident` select an allocated answer, a
  supplied destination or a resident answer. Host validation and launch
  require compatible contexts, layout and storage. Preserve the
  completion contract of the selected operation.
