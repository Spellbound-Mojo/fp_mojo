# Compositional traversal and accumulation

## Objective and baseline

Make an improvement to a low-level operation reach the clients that use
its semantics. Use the code at `20308cb` as the baseline for passes 173–188.
The plan below records the proposed derivations. The
[verification record](#verification-record) describes the implemented
changes, counterexamples and final measurements.

Consider mapping each item to a list and concatenating those lists.
For inputs `[2, 0, 1]` and a function that returns that many copies of
its argument, the answer is `[2, 2, 1]`. There are three producer calls,
including one that returns an empty list. A consumer can move each
produced list into the result, in order. The source driver can handle
exhaustion, a producer error and the unread suffix. The monoid can handle
list concatenation. A separate loop in the List family buys us little if
this composition has the same costs and observable behavior.

The source audit found 252 explicit runtime loop sites in 245 Mojo files
under `src`, excluding documentation and compile-time loops. Of these, 35
were in iteration, algebra, arrays and control. The count includes 169 in
effects and internal infrastructure, many implementing synchronization.
It measures source sites. Use generated code and measurements to judge
execution. Generated overloads can have a large source footprint while
already calling a single algorithm.

## Execution contracts

| Work | Canonical owner | Callers may supply | Invariant |
|---|---|---|---|
| Normalize an owned source | `iteration._advance` | An iterator at its current position or an owned iterable | Never restart a cursor. Keep the owning Array cursor in place when its transfer would invalidate slots. |
| Drive an ordered source | `iteration._terminal` | A step, typed context and live accumulator | Test demand before pulling, including on empty and already settled inputs. A consumer throwing `StopIteration` still fails. |
| Transform and accumulate | `algebra.protocols._map_accumulate` with `iteration._accumulation` | A repeatable transformation and an accumulation policy | Invoke once per input, in order. Preserve exact native error and ownership of partial output. |
| Sequence effects | `Applicative._loop` and `Monad._fold` | A family, a producer or dependent step, and a policy | The family controls branching, deferral and failure. Preserve lazy right operands and custom overrides. |
| Advance a counted recurrence | `_internal.loops._indexed`, `callables._scan` | Bounds, carry transition, input read and output destination | Preserve static bounds, unrolling, ordering, move-only state and destruction on error. |
| Read independent positions | `iteration._sources`, `_views` and `_packs` | A view, legal width and consumer | A known length alone confers no right to reread, reorder or speculate. |
| Plan a selection | `iteration._selection_plan` and `_count_dispatch` | Current view facts, rule and terminal demand | Guard partial operations. Count ignores the final projection. Validate slices and destinations even for a known answer. |
| Execute on a device | MAX, NuMax and their existing FP bindings | Typed logical operations, resident inputs and explicit output or workspace | Preserve residency, launch effects, synchronization, stream and ownership. No new transfer, fallback or Python runtime. |
| Traverse recursive data | `adt` and the matching engine | A field selection rule, visitor or suspended fold | Preserve native stack bounds, child order, pruning, memo identity, origins and cleanup. |

Intermediate move counts are an implementation detail. A user-defined
move initializer can run a different number of times when values cross
a different set of native function boundaries. Do not depend on this
count. Transfers still preserve ownership, origins, callback and
destruction order, results and the exact native error channel.

Use existing native types and the smallest applicable private contract.
A shared step can be a compile-time function. Introduce a trait only
when distinct implementations actually need to be used through the
same set of operations. Keep generated overloads thin. No new numeric
type switch, public protocol, scheduler, compatibility alias or
dependency from the host library to MAX or NuMax is planned.

A change to callback admission, a public declaration, calling convention,
observable destruction, errors, allocation promises or execution timing
needs separate review. In particular, earlier destruction can be
observable even when the returned values are equal. Preserve existing
behavior while that review is pending. Stop a proposed rewrite if it
requires erased origins, additional copying, weaker errors, an extra
allocation or a new implementation of an existing primitive.

## Integration order

Each pass owns a focused change, its regression tests and its evidence.
Use the immediately preceding integrated revision for the comparison and
retain the original baseline for the overall comparison. Work on disjoint
parts can proceed concurrently in isolated source snapshots. The shared
checkout receives reviewed changes in pass order.

| Passes | Dependencies and safe work in parallel |
|---|---|
| 173 | Freeze the baseline and characterize contracts before changing code. |
| 174–176 | Establish the dependency direction before deriving List bind. The two small policy deletions in 175 can be prepared independently. |
| 177–178 | Review collection settings and dictionary ownership separately. Integrate changes to `collections.mojo` serially. |
| 179–181 | Review eager folding against 175–178. Test traversal fusion after the List and effect contracts are fixed. |
| 182–184 | Row recurrence and SIMD work can be investigated independently. Integrate changes to `arrays/terminals.mojo` serially. Review selection after packing. |
| 185–186 | Structural metadata and coordination are independent of the collection work. Test the integrated tree again before accepting either. |
| 187–188 | Reconcile all consumers, generators and guides. Freeze a single candidate for qualification. |

A reviewer should try to invalidate each derivation with a minimal
counterexample. Each handoff identifies the original owner, callers
migrated, obsolete implementation removed, new constraints if any,
tested revision, commands, measurements and unresolved risks. If a
candidate fails, retain the existing implementation and record the
counterexample. Avoid shipping alternate implementations for comparison.
Keep temporary clients, isolation directories and raw logs under
`.cache`. Record durable decisions and evidence here.

## Collection and iterator foundations

### Pass 173 — Establish the baseline and check dictionary predicates

1. Record the compiler, target, locks and revision. Capture the host module
   graph with the existing module-layer tooling. Identify clients of
   `_consume`, `_map_accumulate`, `_indexed`, `_Carry` and the pack readers.
   Distinguish a direct call from a transitive import.
2. Trace `pipeline_values` through `generate_context.py`, `_FoldSource`
   and the target fold. The generator currently selects `BOUND` for
   library borrowing predicates and `FOLD` for native predicates. Check
   `any_effect`, `all_effect` and `find_effect` with both forms and a
   borrowed callable view. Keep the already bound seeded fold separate.
3. Use a Dict with different key and value types to detect admission
   differences. Then use equal types with disjoint contents, such as
   keys 1 and 2 with values 10 and 20. With a predicate accepting values
   above 5, expect true, true and the first value 10 for a value traversal.
   Repeat with StringDict, empty input, early failure and a trace of
   predicate calls. Compare native dictionary iteration separately.
4. Reconcile the code, the dictionary tests, the functions architecture
   guide and the combinator reference. Report a confirmed public mismatch
   before changing it. Test both the accepted and rejected shapes.
5. Preserve runnable baselines for list concatenation, dictionary
   reductions, effectful stopping, row scans and packed consumers. Reuse
   the iterator experiments and allocation tools where they cover the case.

Acceptance requires a reproducible characterization, including any
diagnostic that blocks a client. A compiler crash or unrelated type error
does not demonstrate key or value selection.

### Pass 174 — Remove the reverse algebra dependency

- Compare `algebra.instances._ListElement` with
  `iteration._advance._OwnedElement`. Both project the owning iterable
  element. Keep the separate `_Source` projection for an iterator that
  would restart when passed through `iter`.
- Make `algebra.monoids` use the lower owner directly. Use the lower
  projection inside `instances` as well. Audit generators, dependent
  contracts, aliases in signatures and the public inventory before
  removing the old spelling. Preserve guards on non-iterable types.
- Check that `monoids` cannot reach `instances` transitively, and that
  `instances` can use `ListMonoid` without a cycle. Verify inference of
  List, Optional, String, a declared custom family and a non-carrier.
  Include validation, nonempty lists and unsupported monoids.

Acceptance requires a single element projection implementation, the
acyclic import graph and unchanged unapproved declarations and diagnostics.

### Pass 175 — Compose existing accumulator policies

- Replace `_CollectFold[M]` with `_Keep[_Combine[M]]` from
  `algebra._selection` and `algebra._accumulation`. The transformation
  produces an Optional. Absence skips combination and a present zero is
  still an item. The monoid supplies the initial value and typed errors.
- Replace `_ContinueLive[B, A]` with `_Continuing[A, B]`. Check the
  parameter order with distinct break and carry types. Keep the unit
  iterator and branch-specific result extraction in `tail_rec_m`.
- Exercise empty and all-absent cases, a noncommutative monoid, failures
  in initialization, projection and combination, and a move-only payload.
  Check immediate break, long recursion and mixed live and settled branches.

Acceptance requires deletion of both duplicate policy bodies with no
new hot loop, allocation or callback wrapper.

### Pass 176 — Derive List bind from transformation and concatenation

1. Keep `ListFamily.flat_map` admission for repeatable callbacks, input
   shape, returned List and exact error channel. Express the work through
   `_map_accumulate`, `_Combine[ListMonoid[U]]` and the monoid identity.
   The public fold facade sits above this layer.
2. Remove the independent iterator and source loop. Use native consuming
   list extension. Never construct a singleton list per element to
   implement ordinary `map`.
3. Test direct bind, Pipeline, `flatten`, a nested traversal and a List
   target in a dependent fold. Check empty outer and inner lists,
   left-to-right order, mutable producers, borrowed captures, move-only
   elements and a producer failure after a nonempty prefix.
4. Compare small and large inputs with empty, singleton and uneven chunks.
   Inspect optimized code for an extra copy, tag check, temporary list or
   indirect dispatch. Measure both a direct bind and a derived consumer.

Acceptance requires the same calls and cleanup, one outer traversal
and no extra output materialization.

### Pass 177 — Share collection derivations

- Trace `filter` to `filter_map(_Select(...))` across Deque, LinkedList,
  Dict and StringDict. Share construction and admission where native
  signatures agree. Keep a single predicate invocation per visited value.
- Compare the append policies for List, Deque and LinkedList. Reuse a
  common append operation where the native receiver permits it. Keep
  `_empty_deque_like` and `_empty_dict_like` responsible for bounds,
  storage settings and hasher state. Retain key extraction and insert
  semantics for dictionary transformations.
- Review `DictMonoid.combine` as a consumer of ordered entry traversal.
  Preserve the left allocation, order of duplicate combination, moved
  keys and exact errors. Reject a refactor that costs another lookup or
  builds an entry list.
- Check `test_context_collection_families`,
  `test_context_collection_storage`, `test_context_dictionary_values`
  and their nearby rejection cases. Include a bounded deque and a
  non-default hasher.

Acceptance requires fewer independent algorithms across the affected
modules. A forwarding layer that only hides two native calls is insufficient.

### Pass 178 — Consume dictionary values at the terminal boundary

1. Measure the existing `_dict_values` list construction for Dict and
   StringDict at zero, one and many entries. Count extraction separately
   from predicate calls and destruction of unread storage.
2. Test the owning capabilities of `take_items()` and `reap_value()`.
   Prefer the existing lazy map and source driver when the cursor can
   safely move. If the cursor borrows, run an eager consumer inside the
   dictionary lifetime. Keep the StringDict conversion with its native
   storage owner. Never return a pointer into a local dictionary.
3. Separate eager terminals from computations that store a source.
   Check when keys are released, when deferred execution opens the
   source and how partial failure destroys unread entries. Retain
   materialization where the lifetime or destruction contract requires it.
4. Exercise fold, sum, extrema, first match, no match and effectful
   reductions. Compare native, owned and borrowed adapters. Confirm
   insertion order and no key or value copies with probes.

Acceptance requires measured removal of the extra values list on
eligible paths or a documented lifetime counterexample. A first match
can stop value extraction while the dictionary still owes cleanup.

## Extending the reach of shared traversal

### Pass 179 — Route dependent eager folds through ordered consumption

- Trace `algebra.protocols._bind_loop` before editing. Record the order
  of opening the source, constructing the initial carrier, probing for a
  live branch, pulling, preparing once and binding across live branches.
  Probe an empty source as well as a settled initial value.
- Try an accumulator containing the carrier and the result of its
  liveness probe. Let the typed step perform any raising probe. Keep
  `live` a non-raising borrowed observation. Reuse `_consume` for
  source advancement where this preserves the trace and array lifetime.
- Leave the lazy right operand of generic Applicative traversal intact.
  Reader, State and deferred IO must continue to choose when a source
  opens. Keep custom `_fold` implementations and the asynchronous frame
  stack authoritative.
- Check `test_iteration_effect_search`, `test_tail_rec_effects`,
  `test_algebra_external_branching`, `test_algebra_deferred_traversal`
  and State over a branching base. Include a partially consumed iterator
  that would restart, a producer raising `StopIteration`, failure before
  a pull and a callback mutating its capture.

Acceptance requires an identical event trace, bounded stack, exact
error types and no extra source buffer. Keep the separate driver if
those guarantees cannot be represented through the shared owner.

### Pass 180 — Account for live branches without rebuilding carriers

1. Measure `_Probe` and `_Step` for zero, one and many live branches.
   Identify temporary list construction separately from unavoidable
   user output. Check whether the compiler eliminates the probe.
2. For an eager family that can observe a branch by borrow, compare a
   read-only liveness check with the existing probe. First look for
   an operation already used by `ListFamily._loop`. Use a capability
   only if it has a clear consumer and preserves all family effects.
3. Preserve Cartesian order. Prepare each input once, keep inactive
   branches unchanged and copy only values required by repeated uses.
   A missing branch and a settled branch have different meanings.
4. Check empty choices, all settled, mixed liveness, duplicate results,
   lazy right-thunk call count, branching failure and an external family
   with observable mapping. Count callback and copy operations.

Acceptance requires a measured reduction in temporary work or a
documented reason to retain the existing probe. Avoid family-name
dispatch and speculative source pulls.

### Pass 181 — Accumulate the final traversal shape directly

| Operation | Candidate accumulator for a list-shaped result | Comparison |
|---|---|---|
| `traverse_filter` | `_Keep[_Append[T]]` | Traverse Optional payloads, then compact |
| `filter_effect` | The existing retention adapter with the same policy | Keep the original value only for a successful true predicate |
| `flat_traverse` | `_Combine[ListMonoid[T]]` | Traverse lists, then flatten |
| `flat_sequence` | The same concatenation with identity | Sequence lists, then flatten |
| `traverse_void` | Existing `_Discard` | Control case with no retained list |

Preserve the source's traversal and the target's ability to skip or
defer postprocessing. The current `_traverse_then` intentionally maps
the finishing operation inside the target. A custom `collect`, a
different result type, observable copies, a stored failure or a changed
cleanup order can require that composition. Keep the generic semantics
in one place. Avoid a second set of user-facing overloads.

Check `test_traversal_expansion`, the external traversal tests,
Optional, Result, accumulating validation, List branches and deferred
actions. Compare successful allocation counts and failure paths. Accept
fusion only when a real intermediate disappears without changing target
admission, callback timing or the concrete carrier.

### Pass 182 — Share the counted row recurrence

- Trace `arrays.terminals.run` for Prefix and Scan alongside
  `control.scan`, `iteration.scans` and `_fp_gpu._scan`. Separate input
  indexing, carry movement, output storage and row scheduling.
- Reuse `_indexed`, `_position` and `_Carry`. A prefix starts at the
  monoid identity. Store the incoming carry for exclusive output and
  the outgoing carry for inclusive output. Reverse traversal must also
  put the new operand on the correct side for noncommutative operations.
- Preserve one seed and one final carry per row, including zero-width
  rows. Keep the general scan's input, carry and emission types independent.
  The writing boundary owns origins, capacity checks and untouched suffixes.
  Validate dimensions before mutating any destination.
- Keep MAX batch scheduling and associative parallel prefix collectives
  separate from the order-dependent recurrence. Compare
  `test_array_terminals`, `test_control_scan_owned`, `test_map_accumulate`,
  `test_iteration_scan_map`, `test_scan_native` and `test_prefix`.
  Include unequal row sizes, short buffers, bad seeds and reversed rows.

Acceptance requires a single sequential row traversal where the contracts
coincide, no temporary row list and preserved device launch behavior.

### Pass 183 — Share complete-pack and remainder scheduling

1. Inspect the pinned standard library vectorization entry points. Check
   legal widths, scalar and masked remainder conventions, alignment,
   early exit and the representation of state. Reuse a suitable native
   operation before introducing a local mechanism.
2. Compare `iteration._cpu_lanes`, `_rank`, `_view_terminals` and
   `_masked`. Reuse `_pack_width`, `_can_pack`, `_load`, `_load_one`
   and `_pack_policy`. Express common bounds once. Keep complete batches
   free of padding checks. Share a loop only if its optimized form keeps
   the consumer's required work.
3. Dense writes can store a complete pack. Rank accumulates per-lane
   counts and reduces once. Ordered reductions must combine each lane
   left to right. Stable compaction emits accepted positions in order.
   Never project a rejected lane through a partial operation.
4. Use lengths 0, 1, width minus one, width, width plus one, several
   complete packs and a final partial pack. Cover scalar-only layouts,
   strided views, zipped views, widening results, every mask density
   and forced scalar and SIMD choices. Check early exit and suffixes.
5. Inspect emitted code for redundant loads, scalarization, branches
   and spills. Compare `bench_array_packs`, `bench_masked`,
   `bench_selection` and a derived mapped reduction on the same target.

Acceptance requires reduced duplication and preserved hot-loop quality.
Retain distinct scalar and masked tails when they carry different
semantics. A named dtype or benchmark-specific exception is out of scope.

### Pass 184 — Prepare selection facts once

- Follow `_Evaluate.invoke`, `_Select.needs`, `_SelectionPlan`,
  `_SelectionStrategy._count` and `_compact`. Establish where the same
  membership proof is rebuilt. Check optimized code before assuming the
  cost survives compilation.
- Let the borrowed and reusable entry points share preparation. Pass
  only the validated information used by execution. Keep it scoped to
  the exact view and rule. An answer cannot be cached across mutation.
- Preserve the order of binding, capacity and shape validation, forcing
  a backend and answering known counts. A count can skip the unused
  final projection. A later guard may still require that projection.
  A known empty compact still validates its destination.
- Compare `explain` and execution for uniform proofs, ordered ranges,
  unique inputs, negated tests, unknown values and invalid slices.
  Include empty selections, mixed masks, CPU-only final projections
  and device workspaces. Inspect copies of predicates and projections.

Acceptance requires one preparation per invocation where possible,
identical diagnostics and no extra proof construction on unrelated jobs.

## Structural algorithms and effects

### Pass 185 — Share structural facts without changing recursive storage

- Compare `adt.algorithms` and `matching._engine` for child arity,
  ordinal-to-field lookup, leaf masks and large tag sets. Supply the
  field-selection predicate separately. An unfolded recursive field
  is a child for a structural fold but may be data for a match.
- Share only the common enumeration or mask computation. Preserve each
  caller's invalid-tag behavior and the fallback beyond 64 constructors.
  Keep fixed-arity and general frame layouts while their stack and
  allocation requirements differ.
- Review ordinary `_MemoTable` lookup and insertion for a shared probing
  operation. Preserve key zero, reservation, replacement, growth and
  destruction. The two-word generation table owns stale entries until
  reuse or cleanup. Do not merge those lifetimes by assumption.
- Check graph pruning, repeated DAG children, deep skewed trees, list
  and Optional children, memo collisions and replacement, callback
  failure, partial rewriting and the small-stack tests. Exercise
  matching clients on device when shared metadata reaches them.

Acceptance requires unchanged visitation and drop traces, bounded native
stack, no new per-node allocation and a smaller common implementation.

### Pass 186 — Consolidate coordination and transformer execution

1. Compare `_RefModify.run` and `_RefInspect.run` in
   `effects.coordination`. Both wait for a guard, observe cancellation
   and delegate to `_locked`. Share the waiting boundary if it can borrow
   the cell without adding a reference-count operation.
2. Preserve exclusive mutation versus borrowed inspection, notification
   after mutation, unlocking before settlement and typed failures.
   The asynchronous single-attempt path must stay nonblocking.
3. Check Reader, State, Writer and nested layer forwarding for duplicated
   behavior beyond required native receiver signatures. Continue to
   delegate to the base family. Keep scheduling, retry, polling,
   cancellation and finalizer state machines with their current owners.
4. Exercise coordination, cancellation before acquisition, contention,
   wakeups, failure cleanup and the traversal layer tests. For runtime
   changes run targeted async clients on the current-thread and pool
   profiles with their existing timeouts.

Acceptance requires identical acquisition and notification behavior,
no added waits or heap objects and retained custom family support.

## Integration and qualification

### Pass 187 — Audit generators and remaining consumers

- Reconcile free, Pipeline and Iter entry points with the operation
  descriptors. Select a source once, adapt only the native callback
  representation and delegate to the same owner. Regenerate at the
  generator. A second generation must produce an empty diff.
- Inventory removed symbols across source, tests, generators, examples
  and experiments. Identify experimental masked searches, totals and
  scans by actual consumers. Preserve private device clients and their
  rejection coverage. Move helpers only when they have no production
  consumer and the move removes a real dependency.
- Update the iteration, functions, algebra and array guides to describe
  the resulting ownership and costs. Run module, signature, export and
  documentation checks. Review any changed inferred declaration before
  updating its inventory. Keep unrelated generated changes out of scope.

Acceptance requires an acyclic import graph, deterministic generation,
consistent callback selection and a documented owner for each remaining
independent implementation.

### Pass 188 — Verify propagation and qualify the integrated revision

Record the candidate commit, lockfile hashes, compiler, target, optimization
level, source or package route, results and any failures or omissions.
Use [the development gates](../contributing/development.md#verification-gates)
for current commands and [the verification contract](verification.md)
for evidence and diagnostics.

| Area | Required evidence |
|---|---|
| Per pass | Focused source and fresh package clients at O0 and O3 with warnings as errors. Pair intended diagnostics with nearby valid clients. Run invalid programs only through the rejection harness. |
| Linux integration | Fresh package build, complete runtime suite, compile-failure diagnostics, module-layer and tooling tests, API inventory, documentation examples and strict site checks. Verify the affected native binaries with Python unavailable. |
| GPU preparation | Cross-compile the affected MAX and NuMax clients locally for Apple GPU and SM 75. Distinguish emitted IR from hardware execution. Include ordered reductions, scans, selection and matching where affected. |
| Apple silicon | Run the affected ARM CPU and Metal clients against the same sources and locks, normally and with Python access denied. Include a Python-dependent negative control. |
| NVIDIA | Use a verified High-RAM T4. Verify transferred inputs and binaries, then run CUDA clients normally and with Python unavailable. Check the negative control and release the session. |
| Performance | Pair each changed primitive with at least one public derived consumer. Compare equivalent work and validate results before comparing timings. |

Run focused clients while developing. Keep timing runs isolated from
concurrent builds. Alternate baseline and candidate, use warmups and
multiple paired rounds, report distributions and inspect any systematic
slowdown. Compare allocations, peak live values, callbacks and drops with
independent counters. For compilation use fresh compiler caches and
record wall time and executable size. Separate GPU submission,
synchronization and transfers. Recheck surprising results for
[loop placement effects](architecture-consolidation.md#frequency-counting-and-loop-placement).

| Changed owner | Direct check | Downstream check |
|---|---|---|
| `_consume`, `_map_accumulate` | Fold a partially consumed source | List bind, filtered fold and failing Result traversal |
| `_fold_source` | Move dictionary entries | `pipeline_values` search and reduction |
| `_bind_loop` | Live and settled branches | `tail_rec_m`, State traversal and effectful search |
| `_indexed`, `_Carry` | Counted recurrence | Batched prefix and heterogeneous scan |
| Pack scheduling | Dense write with a tail | Guarded count, compact and mapped zip reduction |
| Structural metadata | Leaf detection and case dispatch | Shared DAG fold and selective match |
| Coordination | Uncontended acquisition | Cancellation, notification and resource cleanup |

The final report separates deleted implementations, shared execution
paths, measured improvements and candidates declined for a concrete
reason. Claim a propagated speedup only when the consumer measurements
support it. List any remaining limitations in the same report.

## Verification record

The baseline is `20308cb`. The initial static graph has 221 host modules.
The import graph remains acyclic when the sole `monoids` import from
`instances` is replaced by the owning element projection in
`iteration._advance` and `instances` imports `monoids`. This graph
calculation is checked against compilation and client tests below.

### Pass 173 — Align dictionary predicate sources and record the traversal plan

On Linux with Mojo 1.3.0 (`421b1046`), six baseline programs passed
from source and a fresh package at O0 and O3, including 24 reruns
with Python denied. The 31 module checks passed. The baseline import
graph has 29 direct importers of `_advance`, ten of `_terminal` and
four of `_accumulation`. These counts measure dependencies, not speed.

With keys 1 and 2, values 10 and 20, and a predicate accepting numbers
above 5, native any, all and find produced true, true and 10.
Library and borrowed callbacks produced false, false and no match.
Different key and value types exposed the same error at compile time.
The generator now selects the terminal source before choosing the
callback representation. Only the six approved declarations changed.
Key predicates for ordinary dictionary iteration remain valid.

Six focused programs passed all 24 source and package runs. The
integrated predicate and contract clients also passed 12 runs with
Python denied. The rejection harness matched 292 intended diagnostics.
Generator, inventory, documentation and strict site checks passed.

### Pass 174 — Move element projection below collection instances

The monoid and family implementations now read `_OwnedElement` from
`iteration._advance`. The former `_ListElement` definition is gone.
Four importing modules retain a local import spelling used in existing
signatures. A new graph test guards the dependency direction. A client
compiled and ran against a package with the proposed forward edge.

All 32 layer checks, 13 generator checks, 11 documentation checks,
60 client runs and 20 diagnostic checks passed in the isolated change.
After integration, post-traversal, dictionary predicate and collection
family clients passed from source and package at O0 and O3, including
12 reruns with Python denied.

### Pass 175 — Compose filtered folds and branch liveness from existing policies

Filtered folds now use `_Keep[_Combine[M]]`. Tail recursion delegates
the continue test to `_Continuing`, with different break and continue
types in the regression. The isolated change passed 44 client runs,
32 diagnostics and four additional runs with a 1 MiB native stack.
The three integrated clients passed 12 source and package runs and
their Python-denied reruns. The optimized tail recursion client kept
23,668 bytes of text. The sink client grew by 80 bytes from 32,837,
with the same number of static allocation calls.

### Pass 176 — Share List bind concatenation while preserving native cleanup

The initial List bind change obtained its identity and combination from
`_Combine[ListMonoid[U]]`. It initially retained the native cursor. On a
producer error the baseline drops the callback, partial result and
unread suffix in that order. Direct `_map_accumulate` dropped the
callback last. An inline owner slot added two observable moves before
the first call. Carrying the callback in the accumulator added moves
between calls. Borrowed driving changed the argument move count from
six to three. See the follow-up below for the accepted design.

All 44 isolated runtime and 20 diagnostic checks passed. Direct
methods, bind lifetime and traversal expansion passed 12 integrated
runs and their Python-denied reruns. With chunks cycling through
lengths zero to three, allocation and free counts and requested bytes
matched at 8 and 32,768 inputs. Ten alternating O3 rounds on one
Linux core gave median times of 452 and 453 µs for direct bind, 451
and 452 µs for Pipeline, and 449 µs for both flatten runs. Each round
used a warmup and nine samples. These differences show no speedup.

### Pass 176b — Derive List bind through the shared consuming traversal

With the intermediate-move contract clarified, List bind now delegates
to `_map_accumulate`. A throwing producer with observable destruction
is held in an inline Optional. Clearing the slot on producer failure
releases it before the traversal unwinds the partial result and unread
input. Other producers use their original callback type. Both use
the same ordered traversal, list identity and concatenation.

Bind lifetime, tail recursion, direct methods and traversal expansion
passed all 16 integrated runs and Python-denied reruns. Both sizes of
the three List workloads retained their baseline allocation counts
and requested bytes. The consolidated measurements below cover this
version.

### Pass 177 — Derive collection filters and share append and merge traversal

Deque, LinkedList, Dict and StringDict derive `filter` in one private
trait from their respective `filter_map`. List, Deque and LinkedList
supply their own native construction and append operations to
`_AppendTo`. Existing capacity, bound and hasher helpers still prepare
runtime storage. Deque needs a nullary factory because its native
initializer takes keyword arguments.

Dictionary combination drives the right entries through `_drive` while
borrowing the left table. A new collision test observes left-to-right
arguments, a typed `StopIteration` escaping the consumer, and unread
right entries dropping before the remaining left value. All 16
integrated collection and monoid runs passed with warnings as errors
and again with Python denied.

### Pass 178 — Collect owned dictionary values through the shared traversal

The pass 177 matrix covered 96 isolated checks, including the
original collision trace. Dictionary value extraction now feeds
`_ReapValue` to `_map_accumulate` with the shared List append policy.
The cursor borrows its dictionary. A native use after consuming the
owner was rejected at O0 and O3. Scoped lazy extraction changed key
drops at the first match from three to one. We retain eager draining
for early searches as well as for deferred targets.

For Dict and StringDict at zero, one and 4,096 Int elements, extraction,
sum and first match retained zero, one and one temporary allocations
respectively, requesting 0, 8 and 32,768 bytes. A custom mover observed
24 transfers before and 30 after for three values. No payload was copied.
All 16 isolated client runs, 12 diagnostics and 12 integrated client
runs passed. Both client matrices passed again with Python denied.

### Pass 179 — Drive dependent folds through ordered pulls

`_bind_loop` opens the source before constructing the initial carrier.
The initial version stored both the carrier and demand in the
accumulator. Pass 179b below revises that ownership boundary. `_pull` now
controls exhaustion and checks demand before every pull. The family's
probe still runs on an empty source, after each successful bind and
before a settled carrier can stop the loop.

The isolated change passed 72 runtime checks, 120 diagnostics and
four 1 MiB stack runs. The combined Identity, Optional and List probe
kept 300,002 allocations and frees at 100,000 items. The integrated
error, tail recursion, search and ownership clients passed all 16
source and package routes with Python denied. An Identity probe with
three inputs recorded 77 accumulator moves before and 91 after, and
51 input moves before and 42 after. Copy, callback and destruction
traces matched.

### Pass 180 — Inspect List branch demand without rebuilding the carrier

A family can now implement its private demand probe. The default still
maps the probe, including for an external family backed by List.
ListFamily shares a borrowed liveness scan with its Applicative loop.
A final identity map runs only when spare slots would change the
returned List's observable capacity. Three, five and nine branches
previously exposed the difference between exact and geometric growth.
The corrected capacities matched for all lengths from one through 13.

The isolated candidate passed 48 runtime and ownership checks and
120 diagnostics. The integrated effect, external error and recursion
clients passed 12 runs and their Python-denied reruns. The two
100,000-input List fold and search workloads together went from
1,599,994 to 1,399,992 allocations, all freed. Requested bytes fell
from 13,499,991 to 9,899,982. See the integrated timing comparison below.

### Pass 181 — Accumulate eligible List traversal results directly

A source that delegates List traversal to collection and an eager
linear target can select the final accumulation policy directly.
Compaction retains the two-stage form for elements with observable
destruction. Direct concatenation additionally requires a nonraising
bare result. In a deliberately rejected prototype, expanding a large
prefix before a late failure increased requested bytes from 196,584
to 524,224. Failed and deferred targets must be able to skip or defer
the finishing operation.

At 4,096 inputs, successful Optional compaction fell from 25 allocations
and 163,816 bytes to 12 and 32,760. Late failure fell from 13 and
131,056 to 12 and 32,760. Identity flattening went from 4,110 to
4,109 allocations. The isolated matrix passed 48 client runs and
66 diagnostics. All 16 integrated traversal, error and custom-family
client runs passed and passed again with Python denied.

### Pass 182 — Run prefix and scan through one counted row recurrence

Both host requests now use `_scan_rows`. A native initializer writes
each row's `_Carry` in place. The counted loop passes a pointer to that
slot, reads in the requested direction and writes each emission at its
source position. Only the prefix transition copies a snapshot. Row
validation and the device implementations remain separate.

A first-nonzero monoid checks operand order. A heterogeneous reverse
scan checks move-only emissions and untouched suffixes. The three
integrated array clients passed 12 runs and their Python-denied reruns.
At 32,768 elements, prefix still allocated three lists totaling 278,528
bytes and scan four totaling 229,376, including inputs and destinations.

### Pass 183 — Delegate dense writes and rank scheduling to native vectorize

On the pinned Mojo compiler, `std.algorithm.vectorize[8]` visits a
length of 19 with widths 8, 8, 1, 1, 1. Dense writes and unit counts
use that schedule. Rank reduces full-pack lane counts once. A non-unit
stride still requires a scalar load unless the view proves otherwise.
The native closure rejected consuming the captured reduction carry.
Ordered reductions keep their counted tail. Stable compaction and
masked scans still handle explicit validity bits.

The three integrated clients passed 12 source and package runs and
their Python-denied reruns. Dense, masked and selection benchmarks
completed their correctness checks on both revisions. The four-operation
mapped zip benchmark shrank from 52,924 to 52,704 bytes of text. Both
disassemblies had 274 instructions mentioning YMM or ZMM registers,
20 such stack references and eight widening sign extensions. These
static counts check emitted shape, not runtime throughput.

### Pass 184 — Reuse selection evidence within a host invocation

A host action now prepares the bound expression once. A selection
pairs its exact borrowed positions with the membership facts needed
by an unresolved count. Compact needs only the validated positions.
Other terminals carry their existing expression. The action checks
forced placement before skipping reads, even when a report suppresses
its known answer. No fact survives to the next invocation.

The O3 probe observed two predicate tests per unresolved request before
and one after. Predicate and compact projection copies fell from three
to two. Count still copied no final projection. The ordered search
read fewer than 24 of 1,024 positions. All 12 integrated runs and four
expanded regression runs passed, including short output and unavailable
SIMD diagnostics. Each also passed with Python denied.

### Pass 185 — Share fixed-field metadata and memo table probing

Structural folds and fixed-arity matches now select fields through
`adt._fields._FoldFields`. They share child ordinal lookup, fixed-frame
eligibility, suspension counts and leaf classification. Each caller
chooses fields and handles invalid tags. The ordinary memo table has one
probe loop. Generation ownership and variable-arity frames stay distinct.

The isolated change passed 48 client checks, 100 rejection checks,
20 checks with a 1 MiB stack and 20 with Python denied. The integrated
graph, matching and inductive clients passed 12 runs plus Python-denied
reruns. Allocation counts and bytes were unchanged for the inductive
client (701,893 allocations) and matching benchmark (220,854).

### Pass 186 — Share cancelable acquisition between Ref actions

Synchronous inspection and modification now borrow the cell for one
cancelable wait through `_RefAction._run_ref`. The successful guard
takes the retained owner. The async adapter still attempts once per
poll. A direct run on a canceled context leaves the state and change
revision untouched. A successful modification advances the revision
and inspection leaves it alone.

The integrated coordination, finalization and IO clients passed 12 runs
and their Python-denied reruns. The async qualification harness passed
36 checks across coordination, family, origin, ownership and queue
clients on their supported profiles. Reader and Writer already forward
to the base loop. State uses dependent binding. Layer-specific environment,
log, state and error adaptations remain with those owners.

### Pass 179b — Keep fold callback cleanup ahead of the accumulator on failure

A preparation error exposed a difference after the first version of
pass 179. Moving the carrier through the pull step destroyed it before
the callbacks. The corrected driver keeps that carrier beside the
callbacks and borrows the cursor from the enclosing fold. Only the
demand flag advances through `_pull`. On preparation failure, step,
producer, accumulator and cursor are released in that order. The
callback's `StopIteration` reaches its caller.

The regression failed on the first integrated version and passed
on the baseline and correction. The five empty, settled, ordinary
and failure traces matched at O0 and O3. All four integrated source
and package ownership runs passed with Python denied.

### Pass 187 — Remove dead generator and masked weight options and reconcile guides

The source-selection audit covered 175 Pipeline fold routes, 58
traversal routes, 147 free functions and 106 Iter declarations. The
folds project the source once. Traversal keeps the original carrier
for its family. Two overwritten generator conditions are gone. Two
successive generations in an isolated tree matched the checked-in
sources. API documentation is current. Only the six authorized
dictionary overloads changed in the export inventory.

Counts use unit contributions directly, so the masked weights view no
longer takes a rank flag. Masked scans, projected totals and searches
still have experimental consumers and origin tests. Twelve integrated
client runs passed, also with Python denied. All 32 layer checks passed.
The acyclic host graph has 222 modules. Direct dependents of
`_terminal` rose from ten to 14. The counted loop now has four direct
importers and the field selector has two.

### Pass 187b — Avoid shadowing generic Monad payload parameters

The first full suite at `4122b05` rejected the existing
`TypedList[A]` client. A new default finish method introduced a generic
parameter named `A`, conflicting with that native declaration. The
method now uses the fold's existing accumulator policy `K` and derives
the payload from `K.Acc`. The generic error-mapping and branching
clients passed all eight focused source and package runs and their
Python-denied reruns.

The initial Linux batch was stopped after the compile error. Its
partial runs do not count as completed gates. The first MacBook
matrix passed all 72 builds and both execution modes. The CUDA
upload was deferred to the corrected revision.

### Pass 188 — Qualify the integrated implementation

The candidate is `c3f700247dc293d24c10139a89aae302e85ffa3d` on
`main`. The baseline is `20308cb`. The checks use Mojo 1.3.0
(`421b1046`), MAX 26.8 and NuMax 0.5. The primary lockfile SHA-256
is `b6eec9b952fb363bfeb84d430da1834ef1d2f01ab7cd566d95d8f63c815b6297`.
The NuMax experiment lockfile SHA-256 is
`833192946cc9a58990613990101d7ed100a5d8a451182425387c218e47d0d5ee`.

#### Propagation into public operations

These Linux x86-64 O3 measurements used a Ryzen 9 9950X3D with
no concurrent builds. Each pair alternated which revision ran first
on a pinned logical CPU. Times include the complete host workload.
Checksums matched. There was one warmup per process. The table
reports the median and interquartile range of ten round medians
of nine samples, in microseconds.

| Consumer | Baseline | Integrated |
|---|---:|---:|
| List bind | 454.80 (453.55–455.79) | 430.66 (429.81–433.95) |
| Pipeline flat map | 453.86 (452.52–458.51) | 431.95 (431.05–436.97) |
| Pipeline flatten | 451.12 (450.15–453.62) | 444.64 (443.84–448.48) |
| Dictionary sum | 520.24 (516.43–522.23) | 521.77 (517.00–523.43) |
| Dictionary Optional fold | 548.05 (546.29–550.99) | 508.89 (507.09–512.87) |
| Prefix | 22.94 (22.92–22.95) | 22.93 (22.92–22.95) |
| Heterogeneous scan | 24.51 (24.45–24.53) | 24.53 (24.48–24.55) |

All seven workloads construct 32,768 inputs. List chunks cycle through
lengths zero to three. The dictionary receives ascending keys. Prefix
and scan each process 4,096 rows of width eight. Allocation counts,
requested bytes and matching frees were identical between revisions.
Separate fresh-cache builds of this combined probe took 3.41 and
3.34 seconds, with 51,302 and 51,054 bytes of text. Single builds
do not establish a compilation trend.

The clearest change was in the four-branch List fold. Comparing
the pre-optimization driver in `5a1d69c` with the integrated candidate,
the median of 12 alternating pairs at 100,000 inputs fell from
10.62 to 9.22 ms. The corresponding search with two settled branches
fell from 10.78 to 9.43 ms. Each pair used five measured samples per
revision after warmup. Both consumers were faster in 11 of 12 pairs.
One slower candidate round took 16.12 ms and 17.01 ms respectively.
The final result retained its exact capacity.

The pack comparison used 65,541 inputs, a widening mapped zip and a
scalar tail. Comparing the adjacent revisions for pass 183, the median
dense write took 3.20 and 3.22 µs. Ordered reduction took 4.75 and
4.72 µs, rank took 1.66 µs for each and compact took 129.23 and
129.24 µs. The median paired changes were all within one percent.
These results support reuse of the native scheduler without a claim
of faster execution.

For 8,192 uncontended operations, inspection took 242 µs on both
revisions and modification took 377 µs on both, comparing `6135566`
with the candidate. The 32,768-operation allocation check counted
four allocations totaling 352 bytes, including setup, for either
operation on both revisions. No sustained-load claim follows from
these checks.

#### Independent implementations and remaining costs

Using the baseline source count, explicit runtime loop sites fell from
252 to 240 across `src`, and from 35 to 24 in iteration, algebra, arrays
and control. The count excludes docstrings and compile-time loops.
The production diff grew by 82 lines. The added code includes the
private contracts for applying a list finish, carrying a validated
selection and preserving observable cleanup. These are the costs of
sharing the execution paths while keeping native contracts.

The dictionary adapter still reserves a values list. A list-valued
fold can still need one final capacity adjustment. Custom, deferred
and effectful finishing operations keep their composition. Ordered
reductions and masked tails retain different traversal requirements.
The generation-aware memo table and asynchronous state machines keep
their own lifetime and scheduling rules.

#### Verification on the corrected candidate

The Linux precompiled package passed its native smoke test.
The full package suite passed 1,164 tests with zero audit failures.
All 2,948 negative fixtures produced the declared diagnostics at O3.
The full tooling suite passed 119 tests, the API inventory was current
and the strict site build passed. Twenty focused O3 package clients
also ran in the Linux Python-denied environment. Python was used for
test orchestration and documentation. The library execution path
remains native.

On Linux, all nine device clients emitted Apple GPU IR for the M2
target. The SM 75 builds covered native MAX and NuMax with source
and package imports at O0 and O3. Hardware checks covered managed
storage, expressions, ordered reductions, prefixes, native scans,
matching, count and selection workspaces, and NuMax execution.

On an Apple M2 Max with macOS 26.6.2, all 72 executions passed, then
passed again under a sandbox denying Python reads. This comprises
nine host and nine device programs, each in four configurations.
The Python-dependent control was rejected. The temporary directory
was removed after comparing the two result sets.

Colab returned HTTP 503 twice before assigning a High-RAM Tesla T4
with 51 GiB of host memory. After an initial connection loss, the
worker verified the uploaded checksums and ran all 36 CUDA binaries.
The first isolation script still listed only three groups. Its count
assertion failed before it could certify the larger matrix. After
checking the exact set of binary names, all 36 ran in a filesystem
without Python and the control failed on `PyRun_SimpleString`. The
session was terminated and the session list checked. This is hardware
correctness evidence. No GPU speedup or transfer timing is claimed.

Both documentation example profiles passed all 588 checks each
(147 examples with source and package imports at O0 and O3).
The corrected revision passed all 36 focused async qualification
checks and its report audit. The earlier optional query run was
stopped for isolated timings. It is excluded from the totals.

#### Retained reports

The following SHA-256 digests identify the results under the local
`.cache/p188b` directory for the tested source revision. This final
documentation update is checked separately with the strict site build.

| Evidence | SHA-256 |
|---|---|
| `build/report.json` | `b559aa416a9f0bf3dee0fee5d0e5f83c456712866a3498869ea24ca8c4b68cc5` |
| `suite/report.json` | `68ad10c6b0ac479a7a801d11e4f4fab5aaaa30d99d6dd3319e3953aac3beafb0` |
| `reject/report.json` | `6db899a4dca8d979403cc34a7afc64b61dd8863f93a4788c9a0d40713e8085df` |
| `example/report.json` | `52e45c84169070b9094e402e65359843fab430c1f726ee2f025c992099ad2418` |
| `example-ct/report.json` | `0ada3fab27bdbcb667c2eb2d54fa51ceb69a3a96c66ea80ec57352fca0597521` |
| `async/report.json` | `1bf0800890021151ddd4fc0bc6fb9fa30c51bc808b9dddf45621d0374e0531dd` |
| `tooling.log` | `6f9f334585723cf49e3d81241c856953f98c84a2fd15746a46688b17a1333b4f` |
| `site.log` | `bd5759a9c20fa0682dc4a68c2cab5d0075e36ad64858bd22f64767623e461de9` |
| `mac.log` | `a428952d0ee07037aa12d3a845d6702b7a2c440fd63fce75fd2cd16ccd694b89` |
| `mac-restricted.log` | `5c792bb0f4e3a48ea619ad5aaf1ea56947ffa004d40f79c7edc293ad261179e3` |
| `final/run-result.log` | `25f363d6f95e1b2c1da5a53e5e334996c05f18be12dd6490105bf3b742ca0e3f` |
| `final/native-result.log` | `735c0ec7f395d84c08b5e458dda94e7582469337cac0bcfab63b679f53a8dd02` |
