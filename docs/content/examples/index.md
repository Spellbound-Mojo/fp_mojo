# Example gallery

Every example is a complete, runnable Mojo program under `docs/examples/`.
Run any file from the repository root with the following command.

```sh
pixi run mojo run -I src docs/examples/<name>.mojo
```

The documentation test suite compiles every program from both source and
precompiled packages at `-O0` and `-O3` with `--Werror` and checks its exact
standard output against `docs/examples.json`.

## Pipelines & composition

| Example | What it shows | Where it's explained |
|---|---|---|
| `everyday.mojo` | Reuse a square function across indexed and eager work, then stop early | [Choose an API](../start/choosing-api.md) |
| `pipeline_quickstart.mojo` | First fluent pipeline on Mojo 1.3 | [Welcome](../index.md#run-a-first-program) |
| `quickstart.mojo` | Check a locally precompiled package with `pipe` | [Installation](../start/installation.md#install-the-package) |
| `combinators.mojo` | Shared collection operations in eager and lazy chains | [1. Eager pipelines](../tutorial/pipelines.md#use-combinators-for-collection-stages) |
| `collection_families.mojo` | Select element mapping explicitly for fixed- and variable-length sequences | [1. Eager pipelines](../tutorial/pipelines.md#map-sequence-elements) |
| `composition_reuse.mojo` | Reuse ordinary function chains across selected pipeline operations | [1. Eager pipelines](../tutorial/pipelines.md#reuse-and-generic-code) |
| `dictionary_values.mojo` | Transform `Dict` values in place while keeping keys and order | [fp.functions](../reference/functions.md#transform-dictionary-values-in-place) |
| `chained_pipeline.mojo` | Ten-stage pipeline mixing plain functions, closures, and `partial`s | [fp.functions](../reference/functions.md#chain-ten-stages-with-pipeline) |
| `selected_pipeline.mojo` | Select native errors once while keeping stored `Result` errors independent | [fp.functions](../reference/functions.md#inference-for-effect-recipes) |
| `selected_workflow.mojo` | Checkout with typed handlers for validation and transport errors | [fp.functions](../reference/functions.md#handle-checkout-errors) |
| `selected_error_mapping.mojo` | Map stored errors while retaining the destination family's policy | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `selected_recovery.mojo` | Recover within a selected family and continue the fluent pipeline | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `selected_conditional_recovery.mojo` | Recover matching stored errors without leaving the selected family | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `selected_error_observation.mojo` | Observe selected failures while preserving deferred and accumulating policies | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `mapping_error_observation.mojo` | Observe errors in a `State` action whose state is move-only | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `selected_validation_workflow.mojo` | Validate, observe, and recover inside one deferred selected family | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `selected_outcomes.mojo` | Handle either outcome while preserving the selected family | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `selected_outcome_observation.mojo` | Observe success or failure without leaving a deferred selected family | [fp.functions](../reference/functions.md#selected-error-mapping-recovery-and-observation) |
| `optional_default.mojo` | Finish an `Optional` with `.get_or_else` | [1. Eager pipelines](../tutorial/pipelines.md#finish-an-optional-with-a-lazy-default) |
| `value_defaults.mojo` | Eager `.get_or` vs. lazy `.get_or_else` defaults | [1. Eager pipelines](../tutorial/pipelines.md#choose-a-constant-or-lazy-default) |
| `inferred_traversal.mojo` | Gather `Optional`, `Result`, or `List` effects without family brackets | [1. Eager pipelines](../tutorial/pipelines.md#gather-effects-without-family-annotations) |
| `inferred_queries.mojo` | Short-circuiting `any_effect`, `all_effect`, `find_effect` | [1. Eager pipelines](../tutorial/pipelines.md#search-with-effects) |
| `effectful_sums.mojo` | Parse and sum effects in one pass with inferred numeric types | [1. Eager pipelines](../tutorial/pipelines.md#sum-effectful-values) |
| `combine_effects.mojo` | Combine existing effects with `combine_all_effect` | [1. Eager pipelines](../tutorial/pipelines.md#combine-effectful-values) |
| `inferred_monoid_fold.mojo` | Infer effect families with `fold_map_effect` | [1. Eager pipelines](../tutorial/pipelines.md#combine-effectful-values) |
| `inferred_fold.mojo` | Bind an initial seed before an effectful step with `fold_effect` | [1. Eager pipelines](../tutorial/pipelines.md#fold-with-effects) |
| `kleisli.mojo` | Reusable effectful chains across `Pipeline`, `Iter`, and `Result` | [fp.functions](../reference/functions.md#compose-effectful-functions) |
| `partial.mojo` | Binding leading arguments with `partial` vs. keywords with a closure | [fp.functions](../reference/functions.md#bind-leading-arguments-with-partial) |
| `callback_reuse.mojo` | Borrow callbacks by name across eager & lazy chains, then move | [Ownership and errors](../start/ownership.md#reuse-callbacks-by-name) |
| `native_callback_reuse.mojo` | Keep an owned native closure reusable as a library callable | [fp.callables](../reference/callables.md#reuse-native-and-stateful-callbacks-by-name) |
| `callable_pipeline.mojo` | Fixed-stage `pipe` over a consumed `List` | [fp.functions](../reference/functions.md#other-pipeline-entry-points) |
| `callable_pipeline_generic.mojo` | Forwarding `pipe` through a generic helper | [fp.functions](../reference/functions.md#other-pipeline-entry-points) |

## Lazy iteration, folds & loops

| Example | What it shows | Where it's explained |
|---|---|---|
| `iteration.mojo` | Lazy filter/map, ordered fold, and `scan_left` snapshots | [2. Folds and lazy iteration](../tutorial/iteration.md) |
| `iteration_chaining.mojo` | Lambda inference in a lazy fold, `to_list`, and `enumerate` | [2. Folds and lazy iteration](../tutorial/iteration.md#chain-operations-with-methods) |
| `composable_folds.mojo` | Combine independent consumers (`sum`, `count`, `group_by`, `partition`, `&`) in one pass | [2. Folds and lazy iteration](../tutorial/iteration.md#get-several-answers-from-one-stream) |
| `iteration_expansion.mojo` | Lazy prefixes, `zip`, `map_with_index`, and consuming terminals | [fp.iteration](../reference/iteration.md#prefixes-indexed-mapping-and-consuming-terminals) |
| `iteration_run_lengths.mojo` | Count consecutive equal values while preserving order | [fp.iteration](../reference/iteration.md#count-consecutive-runs) |
| `iteration_branching.mojo` | Independent lazy consumers with explicit buffering policies | [fp.iteration](../reference/iteration.md#lazy-branches-alignment-and-separate-carryoutput) |
| `iteration_alignment.mojo` | Align unequal streams without truncating either side | [fp.iteration](../reference/iteration.md#lazy-branches-alignment-and-separate-carryoutput) |
| `iteration_scan_map.mojo` | Move-only running carry with independent mapped outputs | [fp.iteration](../reference/iteration.md#lazy-branches-alignment-and-separate-carryoutput) |
| `iteration_effect_search.mojo` | Effectful search, mapped reduction, and `Optional` filtering | [fp.iteration](../reference/iteration.md#traverse-into-an-effect) |
| `reusable_projections.mojo` | Reuse projections across reductions and lazy `Optional` mapping | [fp.iteration](../reference/iteration.md#reuse-projections-in-reductions) |
| `generic_fold.mojo` | One `fold_left` over scalars, SIMD vectors, and move-only structs | [fp.iteration](../reference/iteration.md#fold-scalars-simd-vectors-and-documents-with-one-function) |
| `non_empty_reductions.mojo` | Non-empty reductions returning values directly (no `Optional`) | [fp.iteration](../reference/iteration.md#use-a-non-empty-source-guarantee) |
| `effectful_reductions.mojo` | Effectful folds, predicates, and `if_effect` | [Combinators](../reference/combinators.md#fold-and-choose-effects) |
| `iteration_generic.mojo` | Returning `map` and `scan_left` adapters from generic functions | [2. Folds and lazy iteration](../tutorial/iteration.md#return-adapters-from-generic-functions) |
| `iteration_filtering_generic.mojo` | Returning filtering adapters from generic functions | [2. Folds and lazy iteration](../tutorial/iteration.md#return-filtering-adapters) |
| `terminal_generic.mojo` | Generic terminal wrappers keeping exact callback errors | [2. Folds and lazy iteration](../tutorial/iteration.md#generic-terminal-calls) |
| `control_flow.mojo` | `while_loop`, `fori_loop`, and carry/output `scan` | [fp.control](../reference/control-flow.md#write-loops-and-a-scan-as-expressions) |
| `scan_errors.mojo` | Handle `scan` length and callback step failures | [fp.control](../reference/control-flow.md#handle-scan-failures) |

## Independent array jobs

| Example | What it shows | Where it's explained |
|---|---|---|
| `array_job.mojo` | Run a filter followed by a map | [fp.arrays](../reference/arrays.md) |
| `array_counts.mojo` | Skip a header and count readings above a limit | [fp.arrays](../reference/arrays.md#supply-static-functions) |
| `array_compare.mojo` | Zip lists, count matches and reuse the plan | [fp.arrays](../reference/arrays.md) |
| `array_rows.mojo` | Reduction, suffix totals and seeded scans | [fp.arrays](../reference/arrays.md#multiple-inputs-and-terminal-results) |
| `indexed_arrays.mojo` | Borrow spans and write matching projections into a list | [fp.arrays](../reference/arrays.md#work-with-bound-inputs) |

## Results, validation & native capture

| Example | What it shows | Where it's explained |
|---|---|---|
| `results.mojo` | Stored domain errors (`Err`) vs. raised callback exceptions | [3. Results and recovery](../tutorial/results.md#transform-only-the-active-branch) |
| `result_constructors.mojo` | Construct `Result[T, E]` with one type argument (`ok[E]`, `err[T]`) | [3. Results and recovery](../tutorial/results.md#construct-a-result-with-one-type-argument) |
| `optional_result.mojo` | Convert absent `Optional` into a lazy `Result` error | [3. Results and recovery](../tutorial/results.md#turn-optional-input-into-a-result) |
| `result_values.mojo` | Return a plain value, compute a lazy default, or keep only a success | [3. Results and recovery](../tutorial/results.md#finish-with-a-value) |
| `result_combinators.mojo` | Validate, bind, observe, and recover in a selected `Result` pipeline | [3. Results and recovery](../tutorial/results.md#compose-validation-and-recovery) |
| `selective_recovery.mojo` | Observe errors and recover only matching cases | [3. Results and recovery](../tutorial/results.md#recover-selected-errors) |
| `result_outcomes.mojo` | Map, observe, and continue either `Result` branch | [3. Results and recovery](../tutorial/results.md#compose-either-outcome) |
| `reusable_result_handlers.mojo` | Reuse a borrowed predicate and observer across direct `Result` methods | [fp.data](../reference/data.md#reuse-result-predicates-and-observers) |
| `result_once.mojo` | Consuming and mutable handlers in `Result` folds | [fp.data](../reference/data.md#fold-a-result-and-choose-what-to-keep) |
| `result_transform_generic.mojo` | Generic `Result` transformations | [3. Results and recovery](../tutorial/results.md#generic-transformations) |
| `capture_native.mojo` | Bind argument ownership before selecting a native callback | [3. Results and recovery](../tutorial/results.md#bind-arguments-before-the-callback) |
| `capture_arguments.mojo` | Bind owned arguments before `.run(callback)` with `Capture` | [3. Results and recovery](../tutorial/results.md#bind-arguments-before-the-callback) |
| `attempt_selectors.mojo` | Select native argument conventions (`borrow`, `mutable`, `take`, `kwargs`) | [fp.data](../reference/data.md#select-a-native-argument-convention) |
| `capture_context.mojo` | Reuse one `Capture[E]` context across ordinary and stateful native calls | [fp.data](../reference/data.md#reuse-an-error-context) |
| `attempt_generic.mojo` | Generic transaction helper built on `Capture` with forwarded kwargs | [3. Results and recovery](../tutorial/results.md#generic-transaction-helpers) |
| `attempt_once.mojo` | Catch a library thunk's outcome with `Capture().run` | [fp.data](../reference/data.md#capture-a-thunks-outcome) |
| `non_empty_validation.mojo` | Guaranteed non-empty error accumulation with `NonEmptyList` | [fp.data](../reference/data.md#non-empty-collections-and-validation) |
| `ior_validation.mojo` | Carry values alongside non-fatal warnings with `Ior` | [fp.data](../reference/data.md#success-with-warnings) |
| `accumulate_signup.mojo` | Fail-fast `map_n` vs. accumulating `accumulate_errors().map_n` | [10. Accumulating errors](../tutorial/accumulation.md#report-the-first-error-or-every-error) |
| `accumulate_warnings.mojo` | Accumulate warnings across independent `Ior` checks | [10. Accumulating errors](../tutorial/accumulation.md#keep-a-value-with-its-warnings) |
| `parallel_validation.mojo` | Accumulate independent errors across `Result`, `Pipeline`, and `Iter` | [Combinators](../reference/combinators.md#accumulate-independent-validation-errors) |

## Algebraic data types & pattern matching

| Example | What it shows | Where it's explained |
|---|---|---|
| `shapes.mojo` | Sum type matched with clauses, guards, context, and pairs | [4. Algebraic data and pattern matching](../tutorial/matching.md) |
| `traffic_light.mojo` | Compare native tuple patterns with guards and multi-subject `fp.match` | [4. Algebraic data and pattern matching](../tutorial/matching.md#several-values-at-once) |
| `foundations.mojo` | Callbacks, folds, typed errors, and stack-allocated `Choice` | [5. Algebraic data types stored in place](../tutorial/choices.md#store-a-value-in-a-choice) |
| `optional.mojo` | Exhaustive matching over `Optional` and `Result` with guards | [5. Algebraic data types stored in place](../tutorial/choices.md#match-result-optional-and-controlflow) |
| `graph_traversal.mojo` | Count shared children in an arena-backed DAG | [fp.adt](../reference/adt.md#count-shared-children) |
| `expression.mojo` | Structural recursion, `Next` short-circuiting, and bottom-up `fp.rewrite` | [6. Inductive data types](../tutorial/recursion.md#evaluate-render-and-simplify-an-expression) |
| `file_tree.mojo` | Recursive `List` and `Optional` children in `Node` | [6. Inductive data types](../tutorial/recursion.md#lists-and-optional-children) |

## Algebra, effects & resources

| Example | What it shows | Where it's explained |
|---|---|---|
| `algebra_core.mojo` | `pure`, `map`, `flat_map`, and `traverse` over four native carriers | [fp.algebra](../reference/algebra.md#use-one-set-of-operations-over-four-carriers) |
| `pure_construction.mojo` | Generic `pure[I]` construction across transformer stacks | [fp.algebra](../reference/algebra.md#generic-pure-and-single-value-traversals) |
| `single_value_traversal.mojo` | Single-value traversal returning move-only `List` payloads | [fp.algebra](../reference/algebra.md#generic-pure-and-single-value-traversals) |
| `single_value_deferred.mojo` | Single-value traversal into a deferred `Reader` target | [fp.algebra](../reference/algebra.md#generic-pure-and-single-value-traversals) |
| `algebra_choices.mojo` | Choosing between `map`, `map2`, `ap`, and `flat_map` | [8. Functors, applicatives and monads](../tutorial/algebra.md#choose-the-operation-by-what-the-next-step-needs) |
| `algebra_traversal.mojo` | `traverse` and `sequence`, short-circuiting, and empty inputs | [8. Functors, applicatives and monads](../tutorial/algebra.md#collect-results-with-traverse-and-sequence) |
| `absence_and_looping.mojo` | Lazy absence fallbacks and stack-safe `tail_rec_m` loops | [fp.algebra](../reference/algebra.md#fill-absence-and-repeat-effectful-steps) |
| `composable_monoids.mojo` | `ProductMonoid`, `OptionalMonoid`, and `DictMonoid` | [fp.algebra](../reference/algebra.md#accumulate-several-outputs-together) |
| `fluent_effects.mojo` | Fluent combination, observation, and `traverse_void` | [Combinators](../reference/combinators.md#combine-and-inspect-effects) |
| `monad_sequencing.mojo` | `flat_tap`, `flat_pair_with`, `before`, and `followed_by` | [Combinators](../reference/combinators.md#sequence-dependent-effects) |
| `traversal_composition.mojo` | `flat_traverse`, `traverse_filter`, and `filter_effect` | [Combinators](../reference/combinators.md#flatten-and-filter-effects) |
| `error_recovery.mojo` | Recover `Result` and selected `ResultT` error layers | [Combinators](../reference/combinators.md#recover-a-selected-error-layer) |
| `transformer_recovery.mojo` | Compare state rollback under `StateT` vs. kept state under `ResultT` | [Combinators](../reference/combinators.md#recover-a-selected-error-layer) |
| `shared_outcomes.mojo` | Validate, observe, and redeem outcomes across families | [Combinators](../reference/combinators.md#validate-and-observe-outcomes) |
| `effects_reader.mojo` | Configuration with `Reader`, `ask`, and `local` | [9. Reader, State and Writer](../tutorial/effects.md#read-configuration-with-reader) |
| `effects_state.mojo` | Evolving state with `State`, `get`, `modify`, and `put` | [9. Reader, State and Writer](../tutorial/effects.md#pass-an-evolving-counter-through-state) |
| `effects_writer.mojo` | Ordered logs with `Writer`, `tell`, `listen`, and `censor` | [9. Reader, State and Writer](../tutorial/effects.md#accumulate-output-with-writer) |
| `state_outputs.mojo` | Choose `(value, state)`, value only, or state only from `State` | [fp.effects](../reference/effects.md#choose-a-state-execution-output) |
| `writer_outputs.mojo` | Choose `(log, value)`, value only, or log only from `Writer` | [fp.effects](../reference/effects.md#choose-a-writer-output) |
| `borrowed_projections.mojo` | Zero-copy `asks` and `inspect` over move-only inputs | [fp.effects](../reference/effects.md#project-without-copying-an-environment-or-state) |
| `state_result.mojo` | How transformer stacking order affects state on failure | [fp.effects](../reference/effects.md#choose-whether-a-failure-keeps-its-state) |
| `selected_layer_error_mapping.mojo` | Change a selected inner error while preserving outer effects | [fp.effects](../reference/effects.md#map-and-recover-stored-errors-through-transformers) |
| `selected_transport_error_mapping.mojo` | Rebind stored errors while preserving deferred state and logs | [fp.effects](../reference/effects.md#map-and-recover-stored-errors-through-transformers) |
| `capabilities_checkout.mojo` | Checkout logic written once against `Ask` and `Stateful` | [11. Programming against capabilities](../tutorial/capabilities.md#write-each-step-once-and-choose-its-layer) |
| `environment_capabilities.mojo` | One generic `Reader` program run across different transformer stacks | [fp.effects](../reference/effects.md#program-against-environment-capabilities) |
| `stateful_capabilities.mojo` | Select a `State` layer once and reuse a generic update across stacks | [fp.effects](../reference/effects.md#program-against-a-selected-state) |
| `writer_capabilities.mojo` | Select a `Writer` log once and reuse scoped logging across stacks | [fp.effects](../reference/effects.md#program-against-a-selected-log) |
| `resource_scopes.mojo` | Lazy native `Resource` scopes releasing in reverse order | [fp.effects](../reference/effects.md#composable-native-resources) |
| `io_execution.mojo` | Sync `IO` outcomes, cancellation, and `guarantee` cleanup | [fp.effects](../reference/effects.md#io-cancellation-and-finalization) |
| `io_finalization.mojo` | Select effectful cleanup from success, failure, or cancellation | [fp.effects](../reference/effects.md#io-cancellation-and-finalization) |
| `io_resources.mojo` | Compose effectful `IOResource` scopes with exit-aware release | [fp.effects](../reference/effects.md#effectful-resources) |
| `coordination.mojo` | `Ref`, `Deferred`, `Semaphore`, and `Queue` through sync `IO` | [fp.effects](../reference/effects.md#shared-state-and-coordination) |

## Generic wrappers & operation contracts

| Example | What it shows | Where it's explained |
|---|---|---|
| `operation_contracts.mojo` | Forward `MapContract` and `TraverseContract` in a generic wrapper | [Generic wrappers](../guides/generic-wrappers.md#forward-one-operation-contract) |
| `recovery_contract.mojo` | Forward `OrElseContract`, `RedeemContract`, and `RedeemWithContract` | [Generic wrappers](../guides/generic-wrappers.md#forward-recovery-and-error-observation) |
| `selection_contracts.mojo` | Forward filter, map, and selection contracts cleanly | [fp.algebra.contracts](../reference/algebra.contracts.md#mapping-filtering-and-fluent-continuation) |
| `fluent_contracts.mojo` | Name the output family for fluent `Pipeline` continuation | [fp.algebra.contracts](../reference/algebra.contracts.md#mapping-filtering-and-fluent-continuation) |
| `map2_contracts.mojo` | Forward `Map2Contract` in a generic wrapper | [fp.algebra.contracts](../reference/algebra.contracts.md#combining-sequencing-and-conditionals) |
| `product_contracts.mojo` | Forward `ProductContract` in a generic wrapper | [fp.algebra.contracts](../reference/algebra.contracts.md#combining-sequencing-and-conditionals) |
| `ap_contracts.mojo` | Forward `ApContract` in a generic wrapper | [fp.algebra.contracts](../reference/algebra.contracts.md#combining-sequencing-and-conditionals) |
| `sequencing_contracts.mojo` | Forward `FlatTapContract`, `BeforeContract`, and `FollowedByContract` | [fp.algebra.contracts](../reference/algebra.contracts.md#combining-sequencing-and-conditionals) |
| `if_contracts.mojo` | Forward `IfContract` for effectful branching | [fp.algebra.contracts](../reference/algebra.contracts.md#combining-sequencing-and-conditionals) |
| `fold_contracts.mojo` | Forward `FoldContract` for effectful folds | [fp.algebra.contracts](../reference/algebra.contracts.md#effectful-folds-and-searches) |
| `fold_map_contracts.mojo` | Forward `FoldMapContract` for monoidal effectful folds | [fp.algebra.contracts](../reference/algebra.contracts.md#effectful-folds-and-searches) |
| `find_contracts.mojo` | Forward `FindContract` for effectful search | [fp.algebra.contracts](../reference/algebra.contracts.md#effectful-folds-and-searches) |
| `find_map_contracts.mojo` | Forward `FindMapContract` for mapped effectful search | [fp.algebra.contracts](../reference/algebra.contracts.md#effectful-folds-and-searches) |
| `boolean_contracts.mojo` | Forward `AnyContract` and `AllContract` for effectful predicates | [fp.algebra.contracts](../reference/algebra.contracts.md#effectful-folds-and-searches) |

## Structured async concurrency

| Example | What it shows | Where it's explained |
|---|---|---|
| `io_program_first.mojo` | Deferred `IO` construction vs. execution | [12. Programs with IO](../tutorial/io.md#describe-a-program-before-running-it) |
| `async_sequencing.mojo` | Sequence deferred native callbacks with `IO` and `Pipeline` | [fp.effects.async_runtime](../reference/effects.async_runtime.md#sequence-async-steps-and-inspect-the-outcome) |
| `async_error_recovery.mojo` | Handle noncanceled failures with `handle_error_with` and `attempt` | [12. Programs with IO](../tutorial/io.md#fail-with-a-domain-error-and-recover) |
| `io_program_cleanup.mojo` | Finalization on success, failure, and cancellation | [12. Programs with IO](../tutorial/io.md#run-cleanup-whatever-the-outcome) |
| `async_resources.mojo` | Compose async `Resource` scopes releasing in reverse order | [12. Programs with IO](../tutorial/io.md#acquire-and-release-resources) |
| `async_machine.mojo` | Implement a cooperative `Machine` and release a resource | [fp.effects.async_runtime.protocols](../reference/effects.async_runtime.protocols.md#yield-and-release-a-resource) |
| `async_iteration.mojo` | Stack-safe `tail_rec_m` loop inside async `IO` | [12. Programs with IO](../tutorial/io.md#iterate-with-an-asynchronous-step) |
| `async_callback_timeout.mojo` | Bridge callback APIs with `IO.async` and cancellation withdrawal | [12. Programs with IO](../tutorial/io.md#wrap-a-callback-based-api) |
| `async_fibers.mojo` | Start, join, and cancel fibers; combine with `both`, `race`, and `Supervisor` | [13. Concurrency with fibers](../tutorial/fibers.md#start-a-fiber-then-join-or-cancel-it) |
| `fibers_unjoined.mojo` | Unjoined fiber failure reporting | [13. Concurrency with fibers](../tutorial/fibers.md#report-a-failure-that-nobody-joins) |
| `fibers_timeout.mojo` | `timeout` and `timeout_to` deadlines | [13. Concurrency with fibers](../tutorial/fibers.md#bound-a-program-with-a-timeout) |
| `async_coordination.mojo` | Coordinate fibers with `Ref`, `Deferred`, `Queue`, and `Semaphore` | [13. Concurrency with fibers](../tutorial/fibers.md#share-state-between-fibers) |
| `async_par_traverse.mojo` | Concurrent `par_traverse` beside validation's `par_traverse` | [13. Concurrency with fibers](../tutorial/fibers.md#process-a-collection-concurrently) |
| `async_thread_safety.mojo` | Share mutable state safely across threads with `Ref` and `ThreadTransferable` | [13. Concurrency with fibers](../tutorial/fibers.md#share-only-what-may-cross-threads) |
| `async_capabilities.mojo` | Generic `Spawn`, `Concurrent`, `Timing`, and `Temporal` over `Async[E]` | [13. Concurrency with fibers](../tutorial/fibers.md#write-concurrent-code-generic-over-the-family) |
| `async_runtime.mojo` | Run multiple programs on one work-stealing `Runtime` | [14. Running and testing async programs](../tutorial/running.md#keep-a-runtime-for-many-programs) |
| `async_blocking.mojo` | Offload blocking and interruptible calls to a `BlockingPool` | [14. Running and testing async programs](../tutorial/running.md#call-blocking-code-without-stalling-other-fibers) |
| `running_contexts.mojo` | `eval_on`, `start_on`, `background_on`, and `execution_context` | [14. Running and testing async programs](../tutorial/running.md#run-part-of-a-program-somewhere-else) |
| `async_host_cancel.mojo` | Request cancellation from a host `Driver` and wait for cleanup | [14. Running and testing async programs](../tutorial/running.md#cancel-a-program-from-the-host-and-wait-for-its-cleanup) |
| `async_descriptors.mojo` | Wait for file descriptor readiness with `await_readable` | [14. Running and testing async programs](../tutorial/running.md#wait-for-a-file-descriptor) |
| `async_test_control.mojo` | Test timeouts instantaneously on virtual time with `TestControl` | [14. Running and testing async programs](../tutorial/running.md#test-timeouts-on-virtual-time) |

## End-to-end applications

| Example | What it shows | Where it's explained |
|---|---|---|
| `config_parser.mojo` | Lazy parsing, `Result` collection, and early-stopping validation | [7. A configuration processor](../tutorial/application.md#parse-and-validate-configuration) |
| `job_router.mojo` | Command routing with guarded raising clauses, `context=`, and `Capture` | [7. A configuration processor](../tutorial/application.md#route-commands-with-guarded-clauses) |
