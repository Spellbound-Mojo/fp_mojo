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
| `chained_pipeline.mojo` | Ten-stage pipeline mixing plain functions, closures, and `partial`s | [fp.functions](../reference/functions.md#chain-ten-stages-with-pipeline) |
| `selected_workflow.mojo` | Checkout with typed handlers for validation and transport errors | [fp.functions](../reference/functions.md#handle-checkout-errors) |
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
| `callable_pipeline.mojo` | Fixed-stage `pipe` over a consumed `List` | [fp.functions](../reference/functions.md#other-pipeline-entry-points) |
| `callable_pipeline_generic.mojo` | Forwarding `pipe` through a generic helper | [fp.functions](../reference/functions.md#other-pipeline-entry-points) |

## Lazy iteration, folds & loops

| Example | What it shows | Where it's explained |
|---|---|---|
| `iteration.mojo` | Lazy filter/map, ordered fold, and `scan_left` snapshots | [2. Folds and lazy iteration](../tutorial/iteration.md) |
| `iteration_chaining.mojo` | Lambda inference in a lazy fold, `to_list`, and `enumerate` | [2. Folds and lazy iteration](../tutorial/iteration.md#chain-operations-with-methods) |
| `iteration_expansion.mojo` | Lazy prefixes, `zip`, `map_with_index`, and consuming terminals | [fp.iteration](../reference/iteration.md#prefixes-indexed-mapping-and-consuming-terminals) |
| `generic_fold.mojo` | One `fold_left` over scalars, SIMD vectors, and move-only structs | [fp.iteration](../reference/iteration.md#fold-scalars-simd-vectors-and-documents-with-one-function) |
| `non_empty_reductions.mojo` | Non-empty reductions returning values directly (no `Optional`) | [fp.iteration](../reference/iteration.md#use-a-non-empty-source-guarantee) |
| `effectful_reductions.mojo` | Effectful folds, predicates, and `if_effect` | [Combinators](../reference/combinators.md#fold-and-choose-effects) |
| `iteration_generic.mojo` | Returning `map` and `scan_left` adapters from generic functions | [2. Folds and lazy iteration](../tutorial/iteration.md#return-adapters-from-generic-functions) |
| `iteration_filtering_generic.mojo` | Returning filtering adapters from generic functions | [2. Folds and lazy iteration](../tutorial/iteration.md#return-filtering-adapters) |
| `terminal_generic.mojo` | Generic terminal wrappers keeping exact callback errors | [2. Folds and lazy iteration](../tutorial/iteration.md#generic-terminal-calls) |
| `scan_errors.mojo` | Handle scan failures | [fp.control](../reference/control-flow.md#handle-scan-failures) |
| `control_flow.mojo` | `while_loop`, `fori_loop`, and carry/output `scan` | [fp.control](../reference/control-flow.md#write-loops-and-a-scan-as-expressions) |

## Independent array jobs

| Example | What it shows | Where it’s explained |
|---|---|---|
| `array_job.mojo` | Run a filter followed by a map | [Array jobs](../reference/arrays.md) |
| `array_counts.mojo` | Skip a header and count readings above a limit | [Named predicates](../reference/arrays.md#supply-static-functions) |
| `array_compare.mojo` | Zip lists, count matches and reuse the plan | [Array jobs](../reference/arrays.md) |
| `array_rows.mojo` | Reduction, suffix totals and seeded scans | [Row requests](../reference/arrays.md#multiple-inputs-and-terminal-results) |
| `indexed_arrays.mojo` | Borrow spans and write matching projections into a list | [Bound inputs](../reference/arrays.md#work-with-bound-inputs) |

## Results, validation & native capture

| Example | What it shows | Where it's explained |
|---|---|---|
| `results.mojo` | Stored domain errors (`Err`) vs. raised callback exceptions | [3. Results and recovery](../tutorial/results.md#transform-only-the-active-branch) |
| `result_constructors.mojo` | Construct `Result[T, E]` with one type argument (`ok[E]`, `err[T]`) | [3. Results and recovery](../tutorial/results.md#construct-a-result-with-one-type-argument) |
| `optional_result.mojo` | Convert absent `Optional` into a lazy `Result` error | [3. Results and recovery](../tutorial/results.md#turn-optional-input-into-a-result) |
| `selective_recovery.mojo` | Observe errors and recover only matching cases | [3. Results and recovery](../tutorial/results.md#recover-selected-errors) |
| `result_outcomes.mojo` | Map, observe, and continue either `Result` branch | [3. Results and recovery](../tutorial/results.md#compose-either-outcome) |
| `result_once.mojo` | Consuming and mutable handlers in `Result` folds | [fp.data](../reference/data.md#Result.fold_once) |
| `result_transform_generic.mojo` | Generic `Result` transformations | [3. Results and recovery](../tutorial/results.md#generic-transformations) |
| `capture_arguments.mojo` | Bind owned arguments before `.run(callback)` with `Capture` | [3. Results and recovery](../tutorial/results.md#bind-arguments-before-the-callback) |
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
| `graph_traversal.mojo` | Count shared children | [fp.adt](../reference/adt.md#count-shared-children) |
| `expression.mojo` | Structural recursion, `Next` short-circuiting, and bottom-up `fp.rewrite` | [6. Inductive data types](../tutorial/recursion.md#evaluate-render-and-simplify-an-expression) |
| `file_tree.mojo` | Recursive `List` and `Optional` children in `Node` | [6. Inductive data types](../tutorial/recursion.md#lists-and-optional-children) |

## Algebra, effects & resources

| Example | What it shows | Where it's explained |
|---|---|---|
| `algebra_core.mojo` | `pure`, `map`, `flat_map`, and `traverse` over four native carriers | [fp.algebra](../reference/algebra.md#use-one-set-of-operations-over-four-carriers) |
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
| `borrowed_projections.mojo` | Zero-copy `asks` and `inspect` over move-only inputs | [fp.effects](../reference/effects.md#project-without-copying-an-environment-or-state) |
| `state_result.mojo` | How transformer stacking order affects state on failure | [fp.effects](../reference/effects.md#choose-whether-a-failure-keeps-its-state) |
| `capabilities_checkout.mojo` | Checkout logic written once against `Ask` and `Stateful` | [11. Programming against capabilities](../tutorial/capabilities.md#write-each-step-once-and-choose-its-layer) |
| `resource_scopes.mojo` | Lazy native `Resource` scopes releasing in reverse order | [fp.effects](../reference/effects.md#composable-native-resources) |
| `io_execution.mojo` | Sync `IO` outcomes, cancellation, and `guarantee` cleanup | [fp.effects](../reference/effects.md#io-cancellation-and-finalization) |
| `coordination.mojo` | `Ref`, `Deferred`, `Semaphore`, and `Queue` through `IO` | [fp.effects](../reference/effects.md#shared-state-and-coordination) |

## Structured async concurrency

| Example | What it shows | Where it's explained |
|---|---|---|
| `io_program_first.mojo` | Deferred `IO` construction vs. execution | [12. Programs with IO](../tutorial/io.md#describe-a-program-before-running-it) |
| `io_program_cleanup.mojo` | Finalization on success, failure, and cancellation | [12. Programs with IO](../tutorial/io.md#run-cleanup-whatever-the-outcome) |
| `async_machine.mojo` | Yield and release a resource | [fp.effects.async_runtime.protocols](../reference/effects.async_runtime.protocols.md#yield-and-release-a-resource) |
| `async_iteration.mojo` | Stack-safe `tail_rec_m` loop inside async `IO` | [12. Programs with IO](../tutorial/io.md#iterate-with-an-asynchronous-step) |
| `async_callback_timeout.mojo` | Bridge callback APIs with `IO.async` and cancellation withdrawal | [12. Programs with IO](../tutorial/io.md#wrap-a-callback-based-api) |
| `fibers_unjoined.mojo` | Unjoined fiber failure reporting | [13. Concurrency with fibers](../tutorial/fibers.md#report-a-failure-that-nobody-joins) |
| `fibers_timeout.mojo` | `timeout` and `timeout_to` deadlines | [13. Concurrency with fibers](../tutorial/fibers.md#bound-a-program-with-a-timeout) |
| `async_capabilities.mojo` | Generic `Spawn`, `Concurrent`, `Timing`, and `Temporal` over `Async[E]` | [13. Concurrency with fibers](../tutorial/fibers.md#write-concurrent-code-generic-over-the-family) |
| `running_contexts.mojo` | `eval_on`, `start_on`, `background_on`, and `execution_context` | [14. Running and testing async programs](../tutorial/running.md#run-part-of-a-program-somewhere-else) |

## End-to-end applications

| Example | What it shows | Where it's explained |
|---|---|---|
| `config_parser.mojo` | Lazy parsing, `Result` collection, and early-stopping validation | [7. A configuration processor](../tutorial/application.md#parse-and-validate-configuration) |
| `job_router.mojo` | Command routing with guarded raising clauses, `context=`, and `Capture` | [7. A configuration processor](../tutorial/application.md#route-commands-with-guarded-clauses) |
