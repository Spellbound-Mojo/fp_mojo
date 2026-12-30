# Architecture consolidation plan

**December 26, 2026.** This plan combines the two audits of the recent
iteration, array fusion, CPU and GPU work. It aims to make each semantic
contract have one owner and make sources, operations and consumers easier
to extend independently. All eight phases are complete.

The starting tree is `main` at `4f1324e`, including the existing uncommitted
[Phase 16 changes](array-fusion-refactor.md#phase-16). Preserve that work
and its evidence. These phase numbers belong to this consolidation plan
and are separate from the sixteen completed array fusion phases.

The audits inspected source, consumers and dependency tests. They did not
rerun Mojo compilation or performance measurements. Ten module layer tests
passed during the first audit. The findings cover the recent iteration
and CPU/GPU architecture, with its shared algebra and callable boundaries.
A complete review of unrelated library subsystems remains outside this scope.

| Phase | Deliverable | Depends on | Status |
|---|---|---|---|
| 1 | Independent traversal capabilities and inlining policy | Existing Phase 16 tree | Complete |
| 2 | Separate count proofs, strategy choice and reusable execution | Phase 1 | Complete |
| 3 | Reproducible performance and compilation comparisons | Phases 1–2 | Complete |
| 4 | Independent selection input, output and accumulator contracts | Phase 2, contract review | Complete |
| 5 | Reusable parallel reduction using existing algebra | Phases 3–4, contract review | Complete |
| 6 | Reusable GPU bindings for independent sources | Phases 4–5, contract review | Complete |
| 7 | Consolidate module ownership and extension checks | Phases 4–6 | Complete |
| 8 | Performance review and release qualification | Phases 1–7 | Complete |

Each phase includes focused verification before moving
on. Keep the numerical and device contract decisions visible before editing
their implementations. A plan to broaden a contract does not authorize
silently changing its existing admission rules or rejection tests.

## Findings and intended ownership

| Finding | Existing owner and consumers | Intended change |
|---|---|---|
| `_InlineNext` inherits `_Resumable` | `iteration/adapters.mojo`, `chaining.mojo` and `_terminal.mojo` | Declare semantic resumability explicitly and keep the inlining marker independent. |
| `_Query.count` chooses and performs indexed reads before strategy dispatch | `_queries.mojo`, `_view_terminals.mojo`, `_cpu_selection.mojo` and `_masked.mojo` | Keep constant membership proofs separate from algorithm eligibility, cost choice and execution. |
| Counting pulls public terminals into the indexed query dependency graph | `_view_terminals.mojo` imports `_CountAccepted` from `terminals.mojo` | Find a suitable lower shared owner for the counting policy and migrate both consumers without duplicating it. |
| Generic views import selection machinery | `_views.mojo` owns `_Pointwise`, `_Reindexed`, selection bindings and `_IntegerProfile` | Separate composition, selection binding and inspected storage after their contracts settle. |
| Selection couples source and projected types | `_SelectionRule`, `_Rule`, `_Membership` and `_SelectionPlan` | Distinguish input, projected output and accumulator types. Admit proofs and reductions by their own requirements. |
| Optimized reductions specialize integer addition | `_masked.mojo`, `_fp_gpu/selection.mojo` and `experiments/iterator-fusion/consumers_gpu.mojo` | Reuse existing algebraic combination through explicit parallel execution admission. |
| GPU view binding remains in experiments | `_fp_gpu/selection.mojo`, `indexed_gpu.mojo` and `consumers_gpu.mojo` | Bind existing independent views to reusable device executors with explicit owners and launch operands. |
| Performance comparisons rely on run-specific orchestration | `scripts/fp_tools`, `measure_compilation.py` and iterator fusion benchmarks | Add one checked-in comparison runner that delegates to the existing execution and measurement helpers. |
| Import checks alone cannot establish extensibility | `tests/tooling/test_module_layers.py` and iteration runtime tests | Check both dependency direction and representative extensions through existing consumers. |

The first audit's static graph contained 52 reachable module entries from
`_queries`. Removing its `_view_terminals` edge in the graph left eight.
This identifies coupling. It does not measure compiled code, runtime cost
or the build-time benefit of a future refactor.

The indexed counting algorithm is already used inside the GPU properties
experiment through `indexed_properties.frequency`. Preserve a shared owner
that both targets can use. CPU strategy choice can delegate to it without
making the algorithm belong exclusively to the CPU backend.

## Contracts to preserve

Ordered cursors retain their progress, native element types and origins.
Callbacks retain their borrowing or consuming conventions, observable order,
typed errors, early exit and destruction behavior. Only source exhaustion
ends iteration. A callback raising `StopIteration` remains a callback failure.

Independent indexed reads require a stable domain and repeatable operations.
Contiguous loading requires its own storage capability. Exact remaining
length can guide allocation but cannot authorize skipped callbacks or
speculative execution. Property evidence must stay valid for the lifetime
of the current view, including through reindexing and borrowed aliases.

Logical positions, match ranks and physical packs retain distinct meanings.
Count, any and all need membership alone. Find projects its selected value.
Partial projections run only where their preconditions hold. Scans retain
positional output and compaction retains stable order. Validation order,
required output capacity and untouched suffixes remain part of the contract,
including when a proof eliminates all input reads.

Continue using `_Pointwise`, `_Reindexed`, the shared ordered driver, native
callable bridges and existing algebraic operations where their contracts fit.
Preserve native types at each invocation boundary and explain unavoidable
native-signature differences beside the implementation. Generated forwarding
overloads remain useful adapters. Similar text alone does not justify merging
distinct ownership or error policies.

## Phase 1. Separate resumability from inlining

Make `_InlineNext` an independent marker. Declare `_Resumable` explicitly
on `_Map`, `_Filter` and `_ScanDriver`, retaining their existing implementations
and the current inlining choices in `Iter.__next__`. `_terminal` remains the
owner of traversal and resumption semantics.

Verify that the adapters keep the same capabilities with or without the
tuning marker. Exercise manual pulls followed by consuming terminals,
interleaved cursors sharing callback types, captured writes, typed failures,
exhaustion and move-only cleanup. Extend the existing expansion and scan
tests only where they leave a concrete gap.

Compare representative generated loops and focused timings with the starting
tree. A marker change must not silently select a different traversal or lose
the measured Phase 16 gains. Keep the documented captured-List native zip
regression visible as an existing baseline limitation.

**Completion requires** unchanged public calls and observable behavior,
explicit semantic conformance, and focused source/package checks at both
optimization levels.

### Phase 1 results

`_InlineNext` now has no inherited traversal requirements. `_Map`, `_Filter`
and `_ScanDriver` declare `_Resumable` explicitly. Their existing wrapper
inlining choices, execution methods and fields are unchanged. The expansion
test includes an ordinary native cursor that requests inlining and can yield
again after `StopIteration`, without advertising push traversal. It also
checks the resumability of wrapped map and filter adapters alongside the
existing scan check.

Verification used stable Mojo 1.3.0 (`421b1046`) on a High-RAM Colab Intel
Xeon CPU with 50.99 GiB of memory. All 108 focused source/package checks
passed at `-O0` and `-O3` with warnings treated as errors. They cover 19
runtime, ownership and integration clients and eight rejection fixtures.
Six existing clients also passed at both levels against a temporary source
copy with all three adapter inlining markers removed. Twelve additional
runs of the normal source builds passed with a 1 MiB stack. Full-package
precompilation and its native core example passed.

The [measurement record](resumability-measurements.json) retains the source
hashes, coverage, code sizes, timings and evidence digest. The baseline
includes the uncommitted Phase 16 work. All 107 inspected benchmark functions
have identical disassembly before and after the source refactor. Projection
and stateful benchmark executables are byte-for-byte identical across both
source versions and the updated package. All 65 timed zip functions also
match between separately compiled old and new packages. Two source/package
register-allocation differences were present in both versions.

Five shuffled rounds compared nine optimized executables on one CPU core
with a 1 MiB stack. The following values are medians of process medians in
microseconds for 1,048,576 inputs. These observations check preservation of
the existing behavior and cost. They do not establish a speedup.

| Workload | Before | After | Updated package |
|---|---:|---:|---:|
| Manual dense filter and map | 1,341.50 | 1,360.12 | 1,337.02 |
| Manual dense filter and indexed map | 2,095.02 | 2,094.80 | 2,079.35 |
| Manual zip of dense filters | 2,488.74 | 2,529.04 | 2,489.71 |
| Native zip of captured List filters | 2,557.93 | 2,539.68 | 2,567.21 |
| Manual scan snapshots | 1,609.40 | 1,595.08 | 1,585.13 |
| Manual scan outputs | 1,546.85 | 1,543.81 | 1,520.73 |

All 36 benchmark runs at lengths 0, 1, 7 and 4,097 passed. Code sizes are
unchanged. The nine cold benchmark builds took 7.59–10.76 seconds each and
used less than 332 MiB peak memory under the existing 180-second and 4 GiB
limits. These are single cold-build observations per configuration. Ten
module layer tests and the strict documentation and policy checks passed.
The initial environment and benchmark-launch setup errors were corrected
and their logs retained. No library checks failed. Full release qualification
remains in Phase 8.

## Phase 2. Separate counting decisions and execution

Keep `_Membership` responsible for conservative facts and counts decidable
without reading elements. Define the boundary where an unresolved count
reaches an execution strategy. Distinguish whether an algorithm is valid
from whether its estimated cost makes it preferable.

Retain one implementation of ordered edge search and the unique-value count.
Both `_count_equal` and selection counting must delegate to those mechanisms.
CPU policy chooses among eligible indexed, scalar and packed approaches.
The GPU properties client must continue using the same indexed algorithm.
Preserve the existing read behavior of explicitly selected strategies during
this refactor and document any later policy change separately.

Trace `_CountAccepted` and its trait dependencies before choosing a lower
owner. Move shared counting semantics together with their real consumers.
Avoid creating a second counter solely to reduce imports. Keep ordered folds
and indexed counting independently reusable where their dependencies differ.

Extend module layer tests to express the resulting dependency boundaries.
Use instrumented reads to distinguish proof-only answers, binary searches,
unique searches and linear fallbacks. Cover ascending and descending data,
duplicates, negated tests, empty and small inputs, native integer endpoints,
unknown facts and no projection during counting. Recheck GPU frequency queries.

**Completion requires** one owner per counting mechanism, query dispatch
without hidden read strategy choice, preserved results and read contracts,
and a documented dependency graph without a claim of unmeasured build savings.

### Phase 2 ownership

`_Query.count` now consults only `_Membership.count` before dispatching an
unresolved count to the strategy. An independent strategy test chooses a linear
pass despite eligible order evidence. Empty and uniform proofs bypass that
strategy completely. The built-in strategies retain the previous read choices.

| Owner | Responsibility | Consumers |
|---|---|---|
| `_selection_plan._Membership` | Counts provable from length, bounds and the normalized predicate without reads | Query adapters and direct equality counting |
| `_count_plan._CountChoices` | Indexed algorithm eligibility, followed by the existing read-cost preference | Selection count binding and direct equality counting |
| `_indexed_count` | One ordered edge search, one unique-value search, their interval complement and the direct equality consumer | Host selection strategies and the GPU frequency client |
| `_selection_count` | Bind shared indexed policy to a strategy's rank-reduction fallback | Explicit scalar/packed controls and automatic CPU selection |
| `_accumulation` | Existing `_LiveAccumulator`, `_Accumulate` and `_CountAccepted` contracts and policy | Ordered traversal, algebra, public predicate counting and indexed equality counting |
| `_view_terminals` | Ordered indexed monoid folding | Scalar and packed reduction, and direct view folds |

The accumulator contracts moved without changing their associated types,
ownership conventions or typed errors. Existing private imports from
`algebra.protocols` and `_terminal` still refer to the same declarations.
The counter moved with its real trait dependencies, so indexed counting no
longer imports the public terminal operations or the derived algebra graph.
There is one counter implementation shared by both original consumers.

The static import graph now has eight reachable entries from `_queries`,
including itself, compared with 52 before Phase 2. `_indexed_count` reaches
ten entries and does not reach host strategies, query adapters, public
terminals or monoid folds. `_accumulation` is a leaf with no library imports.
These are dependency observations; compilation and runtime improvements
have not been established by counting imports.

The module tests enforce those boundaries and the actual consumer edges.
They also check that the device experiment continues to import the shared
frequency client. Runtime checks distinguish proofs, valid but unpreferred
searches, selected searches and fallback reads. The existing endpoint,
descending, duplicate, complement, projection and ownership assertions remain.

### Phase 2 results

Verification used stable Mojo 1.3.0 (`421b1046`) on a High-RAM Colab
Intel Xeon CPU with 50.99 GiB of memory and a Tesla T4. All 152 host checks
passed: 24 runtime, ownership and integration clients and 14 rejection
fixtures, each using source and precompiled imports at `-O0` and `-O3`.
Full-package precompilation and its native core example passed. Ten additional
runs passed with a 1 MiB stack. The source and package GPU frequency clients
passed at both optimization levels with MAX 26.8.0, including the existing
histogram comparisons and output guards.

The host's default AVX-512 width selected the scalar fallback in the
Phase 2 policy. Four additional strategy checks targeted Broadwell/AVX2
on the same CPU and asserted eight `Int32` lanes and four `Int64` lanes at
compile time. Both import modes and optimization levels passed, exercising
the automatic packed branch as well as indexed counts. Explicit packed
controls also passed at widths 1, 2, 4, 8 and 16 in the regular matrix.

All compilations used warnings as errors and retained the existing 180-second
and 4 GiB compiler limits. Executions retained the 60-second limit. Every
case passed its raw-log and artifact audit, and the bundles recorded unchanged
inputs. No compilation, runtime or expected-diagnostic checks failed. Twelve
module layer tests and the strict documentation and policy checks passed.

The [validation record](counting-validation.json) contains the changed input
hashes, coverage, environment and evidence digest. The existing Phase 1 and
Phase 16 source changes remain intact. No timing comparison was performed;
Phase 3 will make that comparison reproducible. Full release qualification
remains in Phase 8.

## Phase 3. Make comparisons reproducible

Add a checked-in iterator fusion comparison runner. Reuse
`scripts/fp_tools/cases.py`, artifact binding and resource controls, plus
`scripts/measure_compilation.py` and the existing Mojo measurement helpers.
Do not introduce another process runner or qualification limit policy.

Record source identity including local changes, compiler and package identity,
host and device details, build flags, selected cases, sample ordering and raw
results. Support source/package comparisons, shared and isolated workloads,
shuffled process runs, cold compilation, code size and generated-code artifacts.
Keep performance runs free of competing compilation. Keep correctness checks
and timing interpretation distinct in the report.

Use the Phase 16 manual projection, filtered zip, scan, collection and native
controls as initial consumers, along with the indexed counting and full-scan
controls affected by Phase 2. Include the captured-List native zip regression
and cases sensitive to code placement. Report distributions and allocation
counts without converting noisy timings into universal pass/fail thresholds.

**Completion requires** a documented command reproducing a representative
comparison from fresh output directories, reports bound to their exact inputs,
and tooling tests for report validation and failure handling.

### Phase 3 results

The maintained `scripts/compare_iterators.py` runner now binds comparisons to
source, benchmark, package and compiler identities. Its compilation profile
is shared with `measure_compilation.py`; process execution, limits, artifact
binding and audits remain in `fp_tools`. Benchmark cases delegate to their
existing workloads. Compile-time selectors isolate cases without copying
algorithms, and optional sample output leaves the ordinary benchmark output
unchanged. The existing allocation interposer runs in separate processes.

The [documented commands](../contributing/benchmarks.md#reproduce-iterator-comparisons)
cover source/package and explicit before/after libraries, shared/isolated
compilation, CPU affinity, shuffled processes and retained-report audits.
Reports contain native-reference checksums, raw samples, descriptive timing
distributions, cold compiler resources, executable and text-section sizes,
and disassembly. Performance values are observations, not acceptance gates.

Verification used Mojo 1.3.0 (`421b1046`) on a High-RAM Colab AMD EPYC 7B12
with 50.99 GiB memory. All 28 optimized source/package builds and smoke runs
passed. Three shuffled rounds completed 84 processes and 10,446 raw timing
observations with checksum and report audits passing. All compilation finished
before measurement. Runs used one CPU and a 1 MiB stack. Cold builds took
4.23–7.39 seconds and peaked below 375 MiB, within the unchanged 180-second
and 4 GiB limits. Execution limits remain 60 seconds.

All 96 tooling tests passed, including report tampering, missing samples,
checksum failures, resource limits and interrupted build handling. Additional
property-query and source/package `-O0` comparisons passed, as did the existing
compilation-measurement command using the extracted shared helper. Strict
documentation and policy checks passed. No library checks failed. Initial
local Python environment mistakes were corrected by running the tooling suite
in the pinned Colab environment.

The [validation record](comparison-validation.json) retains the configuration,
resource observations, distributions and evidence digest. The archive includes
the frozen measured checkout, raw reports, logs, binaries, generated code and
package. The exported checkout had no Git metadata; exact file digests identify
its inputs. Source/package allocation counts agree: no allocations for find,
filtered zip and array map; one for map collection and exact-length scan
collection; 22 for unknown-length scan collection. These measurements validate
the runner and preserve a baseline. They do not establish a speedup or replace
Phase 8 release qualification.

## Phase 4. Separate selection types and numerical requirements

### Approved admission contract

The user approved proceeding with this contract on December 26, 2026.
Phase 4 kept signed and unsigned 8-, 16- and 32-bit integer inputs.
[Generic membership](#pass-1-value-domains) later broadened the identity
projection path. The predicate returns a native Boolean mask and the projection takes
that same input type. A projection may produce a different native scalar lane
type when Mojo supports that operation on the selected target. No conversion
to the input type or to `Int64` is implied by selection construction.

| Consumer | Value or arithmetic contract |
|---|---|
| Positional selection and its cursor | One `Optional` of the projected type per input position |
| `count`, `any`, `all` | Membership only; never evaluate the projection |
| `find` | The first projected match, retaining its native type |
| Stable compaction | Write the projected type in input order; preserve output guards and the required capacity of one slot per input |
| Existing `total` and positional `scan` | Exact `Int64` addition admitted only for projected signed/unsigned 8-, 16- or 32-bit integers |

The exact addition limit comes from the projected type's full range, before
any input reads or proof shortcut. Its present bound remains `2**31` inputs
for `UInt32` output and `2**32` for the other admitted integer outputs. These
are the existing conservative bounds. Floating-point, Boolean and wide-integer
outputs can be selected and compacted but cannot call these integer-specific
sum or scan consumers. General parallel reduction belongs to Phase 5 and
requires its own numerical contract.

The shared rule declares input and output types separately. Source capability
checks refer to the input; return values and compaction storage refer to the
output. Existing concrete rule aliases can retain `dtype` as the input alias,
but custom implementations of the private strategy/rule contracts must adopt
the independent type declarations. This is an internal contract migration;
existing type-preserving user calls keep their behavior.

The optional GPU workspace gains a defaulted projected-output parameter, so
existing `Workspace[operation, input_dtype]` calls retain their meaning.
For example, `Workspace[.compact, .int32, .float32]` owns `Float32` output
storage while reading `Int32` input. Scratch and answer storage continue to
hold `Int64` ranks. The existing nonempty GPU admission, buffer ownership,
context, lifetime and synchronization requirements remain unchanged.

Integer evidence describes the input predicate independently of the projected
type. Unsupported proof transfer declines conservatively. Partial projections
still execute only on accepted real inputs unless their existing totality
contract permits speculation. The implementation must demonstrate an
`Int32`-to-`Float32` projection on scalar, packed and GPU compaction paths,
plus native Boolean/wide-integer result checks and rejection of unsupported
sum/scan arithmetic. Existing mismatched-input, origin and capacity tests stay.

First write the complete proposed contract for source elements, projected
values, accumulator values and supported consumers. The initial integer-only,
type-preserving selection contract was documented and had rejection tests.
Identify exactly which admissions would change before implementation.

Use a projection from `Int32` to `Float32` as a representative design case.
Membership queries need no projected values. Find and stable compaction can
return the projected type. Sum and scan require their own declared arithmetic
policy. A type-changing projection must not implicitly authorize floating-point
reassociation or conversion of every result to `Int64`.

Keep unsupported integer facts conservative. Declining a proof must leave
an eligible execution path available. Retain the current exact integer
addition checks as a named consumer policy with its validation order intact.
Decide which additional types and consumers this phase actually admits.

After review of the affected contract, generalize the existing operation and
selection representations. Migrate consumers through them. Update a rejection
fixture only when its formerly rejected call is explicitly admitted, then add
positive coverage and retain checks for genuinely incompatible types and
origins. Keep separate coverage for partial projections and accepted zeroes.

**Completion requires** independent input, output and accumulator contracts,
representative type-changing execution, conservative proof fallback, and
explicitly documented supported and rejected numerical combinations.

### Phase 4 results

Selection rules now declare input and projected output types independently.
The positional view, query result and compaction buffer preserve the projected
native type. Membership proofs and input loading refer only to the input.
The shared `_ExactAddition` policy owns integer admission, widening and the
exact addition limit; pure selection rules do not depend on this consumer
policy. CPU and GPU consumers use it without copying its validation.

`Workspace[operation, input_dtype, output_dtype=input_dtype]` separates device
input and output buffers while keeping scratch, ranks and exact sums in
`Int64`. Existing calls retain their behavior. The native thin-function and
query-construction boundaries infer the output payload independently, then
check equality with the rule's output. This avoids a Mojo 1.3 associated-type
inference failure without converting values or weakening origins.

The [validation record](selection-types-validation.json) binds the completed
checks to their source and package identities. On High-RAM Colab with 50.99 GiB
memory, an Intel Xeon CPU, Tesla T4, Mojo 1.3.0 (`421b1046`) and MAX 26.8.0,
all 136 host and 24 device configurations passed their final raw-evidence audits.
They include source and package imports at both optimization levels, eight
Broadwell/AVX2 controls, 84 expected rejections, full host/device precompilation
and the native core example. The 60 successful host executions used a 1 MiB
stack. All 97 tooling tests and strict documentation checks passed.

Coverage includes partial and total `Int32`-to-`Float32` projections, automatic
and explicit packed execution, positional cursors, conservative proof fallback,
Boolean and wide-integer outputs, mixed and full packs, selected zeroes, output
guards and unchanged ownership checks. GPU tests reuse Float32 compaction
buffers across warp boundaries and changed operands. UInt32 sum/scan output
from signed inputs confirms projection precedes exact widening. Unsupported
arithmetic and mismatched workspace output types remain compile-time errors.

Initial targeted checks exposed the native inference boundary, fixture
construction errors and a stale test import. Launcher arguments/include paths
and the new device assertion marker also needed corrections. The archive keeps
those failed attempts and the passing reruns. Production sources stayed
unchanged through the broad matrix and corrective runs. No assertions or
limits were relaxed: compilation retained 180 seconds, 4 GiB and two threads,
and execution retained 60 seconds. This phase did not perform a timing comparison
or replace Phase 8 release qualification.

## Phase 5. Reuse algebra in parallel reductions

### Execution contract

Keep the existing public calls, numerical admissions and GPU nonempty-input
requirement unchanged. Generalization is internal. `Monoid` remains the owner
of identity and ordered combination; conformance alone does not admit parallel
execution. Add an explicit internal execution witness for pure, repeatable,
non-raising combination that is associative on its admitted concrete values.
The caller's existing domain validation must establish that every intermediate
result is representable. Do not infer this from a fixed-width integer type.

Regroup adjacent segments while preserving their left-to-right order. Do not
require commutativity or permit permutation. This preserves first-key extrema
on ties. The selected exact integer domains produce the same value across
legal groupings; the witness does not authorize floating-point reassociation.
An unsupported or raising monoid retains the existing ordered fold and native
error type. No error is replaced with a status code.

Keep device transport separate from algebra. A backend codec must encode and
decode every admitted value, including the identity, without loss. Its fixed
words serve shuffles and storage; they do not replace the monoid's native value
inside combination. The existing product's optional extrema must still use its
count to represent absence, without reserving a valid key or position.

The first shared device mechanism combines adjacent lane segments using the
existing monoid. Selection totals/counts and the ordered product delegate to
it. Retain the shared `WarpPlan` for launch levels. Input decoding, native
kernel operands and row storage remain backend adapters; Phase 6 generalizes
source binding rather than inventing a dummy input buffer or a second view
model here. CPU packed addition continues to use its existing SIMD monoid and
exact-addition admission. The ordinary indexed fold stays the ordered reference.

Identity padding covers inactive lanes, including an entirely inactive group.
An empty host fold returns its monoid identity. Existing GPU workspaces still
reject an empty submission, and the product experiment retains its host-side
empty handling. Test exact sums and counts, the ordered product, equal keys
across pack/warp/block boundaries, codec round trips and output guards. Add a
separate eligible monoid through the same execution contract to demonstrate
that the backend does not contain a list of recognized operations.


Start from `Semigroup`, `Monoid`, `ProductMonoid`, existing keyed extrema,
and the ordered product in `indexed_consumers.mojo`. Design the smallest
additional execution contract needed to admit a combination on each target.
Reuse their identity, combination and tie semantics through the existing
implementations.

Specify errors and effects, device compatibility, intermediate overflow,
reassociation, permutation and output reproducibility separately. Existing
Monoid conformance alone does not establish all of them. Preserve a legal
ordered path when a combination cannot use the parallel implementation.

Prove the boundary with exact integer sum/count and an ordered product that
retains the first extrema on ties. Include equal keys across pack, warp and
block boundaries, identity padding and empty input semantics. Decide the
supported empty behavior at each API boundary before changing current GPU
admission. Do not silently replace typed errors with an untyped status.

Generalize shared schedules and executors only where the implementations
have the same contract. Keep CPU lane operations and GPU transport at their
native boundaries. Replace experiment-specific execution when the reusable
owner covers it, retaining independent references in tests.

**Completion requires** a new eligible reduction using unchanged source and
element-operation definitions, reuse of existing combination semantics, and
explicit rejection or fallback for unsupported parallel behavior.

### Phase 5 results

`ParallelMonoid` names an existing algebra and states the additional laws
needed for ordered parallel regrouping. It adds no combination machinery.
The executor checks the native error type, while domain validation remains
with the consumer. The exact integer witness stays at the GPU selection
boundary so the numerical policy and count planner do not depend on ordered
traversal. A module layer test enforces that separation.

`_fp_gpu._reduction` owns fixed-word codecs and one adjacent-segment lane tree.
Selection totals and the ordered product both delegate to it. The product's
codec retains count-based absence, first extrema and native tuple values;
its local shuffle algorithm is gone. A separate Boolean conjunction uses the
same executor in four warps per block, including entirely inactive warps.
The backend contains no list of recognized reductions.

The [validation record](parallel-reduction-validation.json) binds 20 host and
20 device configurations to their sources and retained raw evidence. All
passed source/package checks at O0/O3 on the High-RAM Colab Tesla T4 with
50.99 GiB memory, Mojo 1.3.0 and MAX 26.8.0. Twelve host executions used a
1 MiB stack; eight expected rejections establish explicit witness and
non-raising admission. Twenty device executions cover the product, Boolean
extension, existing workspace, independent selection output types and masked
consumers. Full host/device precompilation and the native core example passed.
All 98 tooling tests, including 14 module layer checks, and strict documentation
checks passed. Client compilations retained 180 seconds, 4 GiB and two threads;
execution retained 60 seconds.

The codec checks include identity, extreme keys and tied observations.
Existing workloads retain equal keys across warp/block boundaries, guards,
changed operands and workspace sizes. Ordinary indexed folds still return
the ordered floating-point result and the first native typed error. No
public signature, numerical admission or empty-submission behavior changed.

Initial launcher corrections selected the original pinned Pixi environment
and its device feature. The missing-witness fixture rejected as intended;
its marker was corrected to Mojo 1.3's actual diagnostic. The transfer's
omitted fixture-directory aliases were restored before repeating the full
tooling checks. An isolated audit process avoids the notebook's cached
previous-checkout tooling. The archive retains failed attempts and corrected
runs. Production and test source files stayed unchanged throughout the final
40-configuration matrix. This phase establishes reuse and correctness;
Phase 8 still owns the fresh performance comparison and release qualification.

## Phase 6. Bind independent sources to GPU execution

### Implementation contract

Keep the existing `Workspace.enqueue` signature and behavior. Add internal
binding and execution boundaries; no new public source API is required for
this phase. A binding supplies native device-passable launch operands,
host-side validation and a pure, non-raising constructor for an existing
`_IndexedView`. The constructor describes the same validated active domain
on each device thread. It does not copy storage or introduce another view or
callback system. Composition still belongs to `_Pointwise` and `_Reindexed`.

Separate the operands from their owners. Buffers, mappings and workspace
storage must remain alive and unchanged until queued work completes. Inputs
are read-only during execution and must not alias scratch, answer or output
storage; workspace buffers must be distinct. Preserve native origins within
helpers and the explicit MAX launch lifetime contract. Do not add automatic
copies, synchronization or host reads of device values.

Validate active size, source domain, workspace capacity and physical output
storage before submitting work, including when a proof eliminates reads.
Rebind current operands on every submission. Mutable device storage supplies
no cached value facts. Generated and composed sources must validate their
own arithmetic and domains on the host. Gather validation reuses the existing
index-domain rules; device-resident mutable indices cannot become trusted
merely because their length is known. A binding that cannot validate its
indices must reject them or require a separate explicit validation operation.

The common reduction executor reads independent native values, applies the
Phase 5 algebra/codec boundary and uses `WarpPlan` for disjoint intermediate
rows. Native operand binding, row transport and host capacity checks each
have one owner. Selection totals and the product experiment should use this
executor; scan and compaction retain their different prefix contract while
sharing source binding. Do not manufacture an unused buffer for a generated
source. Keep existing GPU nonempty admission and host empty handling.

Exercise contiguous, generated and composed mapped/gathered inputs, including
changed operands and sizes, invalid domains, short storage, stable order,
tails and guards. Device package checks must not import benchmarks; host
package checks must still run without MAX.

Generalize device input binding from the existing contiguous selection backend
and the indexed GPU experiment. Reuse `_IndexedView`, `_Pointwise`, `_Reindexed`
and typed operations when they are valid in device code. Keep device-compatible
launch operands separate from the owners that keep their storage alive.

Define capacity checks, alias rules, gather validation, empty input behavior,
scratch requirements, output ownership and completion lifetime before editing.
Transfers and synchronization stay explicit. Workspace reuse must bind current
operands and facts on every submission. A read-only view of mutable storage
cannot justify cached value observations.

Exercise contiguous input, a generated source and a composed mapped or gathered
source through reusable executors. Include changed runtime operands, tails,
guard regions, repeated workspace use and short buffers. Preserve native
origins within helpers and the explicit lifetime contract across queued work.
Validate optional host packaging without MAX and independent device packaging
without benchmark imports.

**Completion requires** several source families feeding common device
execution, one owner for each reused rule and algorithm, and documented
ownership and completion obligations. This phase does not introduce automatic
transfers, a runtime expression graph or a second callback system.

### Phase 6 results

`_DeviceBinding` now validates native launch operands and constructs existing
independent views. `_TensorBinding` adapts contiguous device storage. Generated
and gathered test sources, and the product's existing observation view, use the
same binding boundary. `_Pointwise` and `_Reindexed` remain the composition
owners. Selection totals and both indexed reduction experiments delegate row
transport, storage checks and multilevel launches to `_indexed_reduction`.
Scans and compaction retain their positional prefix algorithm while sharing
source binding. `Workspace.enqueue` keeps its existing signature.

The native launch adapter preserves each device field's actual copy, move and
destruction capabilities. Its constrained constructor avoids imposing host
construction requirements on arbitrary device representations. `_LaunchRef`
borrows during synchronous encoding and introduces no owner copies. Tests cover
an owned host operand encoding to a scalar and callback operands encoding to
both scalars and non-copyable native records. A separate compatibility probe
accepted the latter on both the previous and current backend.

On the High-RAM Colab T4 with 50.99 GiB memory, Mojo 1.3.0 and MAX 26.8.0,
all **24 host** and **36 device** source/package configurations passed at
`-O0` and `-O3`. These comprise 16 host executions with a 1 MiB stack,
28 device executions and 16 expected rejections. Core and optional device
packages passed; device package tests use no benchmark include paths.
All 99 tooling checks, including 15 layer checks, and strict documentation
checks passed.

Coverage includes generated, contiguous and composed sources; changed operands
and active lengths; descending gather positions; invalid domains; no-read
proofs; capacity failures; stable compaction; tails; untouched guards; and
workspace reuse. The indexed single-sum client now checks the scratch suffix
as well as its existing output assertions. Numerical domain validation remains
separate from source-domain validation.

Initial probes exposed native generic-array indexing and tuple-encoding
limitations. The final adapters use native argument boundaries and delegate
field layout to `DeviceTypeEncoder`. Initial new-test type-resolution errors
were corrected without weakening assertions. The full device matrix was
repeated after removing an unnecessary native-type trait cast; host sources
and the core package were unchanged. All attempts and the independent raw-log
and binary audit are retained in the [validation record](device-binding-validation.json)
and its local archive. Original assertions, diagnostics and qualification
limits remain intact.

No new performance claim is made here. The shared ordered schedule uses more
rows and launches than the indexed client's former capped strided sum. Phase 8
measures that tradeoff along with the remaining workloads and performs release
qualification.

## Phase 7. Consolidate owners and prove extensibility

### Implementation contract

Keep this phase private: move declarations and migrate all repository
consumers without changing their native signatures, ownership, effects or
admission. Do not leave compatibility forwarding implementations at the old
owner. Keep the existing view mechanisms and separate their dependencies:

| Owner | Responsibility | Allowed lower dependencies |
|---|---|---|
| `_sources` | Source capabilities, borrowed spans, inline-array owners and their native cursor bridge | Native collections and existing cursor capabilities |
| `_view_facts` | Retrieve conservative facts without evaluating callbacks; convert an independently read integer losslessly | `_sources`, `_properties` |
| `_views` | Generic pointwise and positional composition, generated domains and cursor adapters | Source capabilities and view facts; no selection rules or inspected storage |
| `_selection_views` | Bind typed lane operations and selection rules to generic pointwise composition | `_views`, `_selection`, `_view_facts` |
| `_profile` | Own the inspected List and the observations valid for that owner | `_sources`, `_properties`; no query or execution policy |

`_forget` remains the pointwise default for an operation without a transfer
rule. `_IntegerProfile` retains exclusive ownership of its inspected values.
Move its sole inspection loop, `_inspect_ints`, alongside that owner so the
logical `_properties` module no longer owns a storage traversal.
Move `_ArrayView` and `_array_cursor` to the existing source owner; retain
their trivial-element admission and borrowed-origin checks unchanged.
Move `_facts` and `_int_at` together to avoid making direct counting depend
on generic composition. Update imports, documentation and dependency tests
for every consumer, including the optional GPU clients and rejection fixtures.

Reuse earlier extension checks instead of duplicating their cases. Extend
the existing Boolean reduction test through the shared multilevel executor,
using generated positions and pointwise projection. Keep its original
lane-tree tests. Re-run source/projection extensions, strategy equivalence,
conservative facts, mutable gathers, ownership and native rejection tests.
Enforce dependency reachability, including indirect paths to selection,
queries, host allocation strategies, MAX and benchmarks.

Use the final contracts to organize generic view composition, selection binding
and inspected storage into coherent private modules. Move `_facts` and related
helpers only after identifying all consumers. Keep `_IntegerProfile` responsible
for the owned values that make its observations valid. Preserve `_Pointwise`
and `_Reindexed` as the canonical composition mechanisms.

Migrate every affected consumer and remove superseded implementations. Update
the module layer tests so logical rules and plans cannot acquire host output,
MAX, benchmark or executor dependencies through an indirect import. Keep
legitimate native adapters explicit instead of forcing unlike signatures into
one erased interface.

Collect representative extension checks built during the earlier phases.
A test-defined source and projection should work with existing consumers.
A new eligible reduction should leave sources and element operations unchanged.
Equivalent strategies should preserve the consumer's required results, writes,
errors and permitted evaluation behavior. Disabling optimization must preserve
ownership and semantic capabilities. Extend existing tests rather than copying
their cases into a second suite.

**Completion requires** a current ownership map, enforced dependency direction,
representative extension evidence and removal of obsolete parallel mechanisms.
File size or import count alone is not an acceptance criterion.

### Results

The [ownership map](array-fusion.md) now separates source capabilities,
generic composition, fact lookup, selection binding and inspected storage.
The old owners have no forwarding declarations. The logical property rules
no longer traverse storage. Forty consumers moved to the new owners, including
the expected rejection cases. Only source line references moved in their
diagnostic expectations.

The module tests follow imports across both packages. They check that an
indexed count does not depend on generic composition, that selection rules
remain independent of executors, and that generic device bindings and
reductions cannot pull in a selection implementation. A test-defined Boolean
monoid binding now reduces generated positions through the same multilevel
executor as the indexed sum and product. It checks warp boundaries, invalid
sizes, insufficient scratch and unwritten suffixes through 32,769 positions.

The [validation record](view-ownership-validation.json) binds the changes
relative to `74bf72d` to the inputs, packages and raw archive. Stable Mojo
1.3.0 with MAX 26.8.0 on a High-RAM T4 passed 176 host and 40 device checks
across both import routes and optimization levels. These include 72 host
runs with a 1 MiB stack, 32 device runs and 112 expected rejections.
All 102 tooling tests passed, including 18 dependency checks.

The original session expired before its report was retrieved. The replacement
run initially passed 33 as a repeat count to `bench_masked`, which accepts
1–9. All four routes correctly rejected it. All four passed with one repeat
on the same inputs and package. The archive retains both attempts.

## Phase 8. Review performance and qualify the result

Use the Phase 3 runner to compare the final tree with the recorded starting
tree. Review manual and terminal consumption, native controls, allocations,
code size, compilation time and peak memory. Measure GPU computation and
transfers separately. Investigate regressions with isolated workloads and
generated code before changing architecture or tuning policy.

Record resolved and remaining performance gaps, including baseline regressions.
Then prepare an immutable release freeze and run the applicable full
[verification matrix](../contributing/development.md#verification-gates).
Estimate duration from retained results before starting a multi-hour run and
use available independent hosts for suitable concurrent correctness jobs.
Focused results from this plan do not substitute for release qualification.

**Completion requires** retained performance evidence, an explicit disposition
for regressions, and qualification results tied to the final frozen source.
State failures and skipped configurations plainly.

### CPU results

The [performance record](consolidation-performance.json) binds the Phase 1
archive to the candidate at `65be9ce`. All 198 starting source files and 210
final source files match their respective snapshots. The public cases used
one benchmark harness and interleaved both libraries and both import routes.
The property benchmarks used the same bodies with three private imports
adapted to the original owners. No compatibility code was added to the
library.

The Phase 3 runner built 72 optimized executables on a High-RAM AMD EPYC
7B12 CPU. Five shuffled rounds yielded 360 processes, 36,260 timed samples
and 220 allocation records. Each timed process ran on one CPU with a 1 MiB
stack. The table compares median process times for **isolated** cases at
1,048,576 elements, divided by each build's native control. Lower is faster.

| Workload | Source before | Source after | Package before | Package after |
|---|---:|---:|---:|---:|
| Filtered zip sum | 0.99× | 0.97× | 0.99× | 1.00× |
| Array map | 1.32× | 1.20× | 1.14× | 1.27× |
| Map and collect | 1.22× | 1.19× | 1.20× | 1.25× |
| Captured List zip sum | 1.03× | 1.03× | 0.95× | 1.01× |
| Dense projection, manual pulls | 1.86× | 1.85× | 1.87× | 1.85× |
| Scan, manual pulls | 1.46× | 1.45× | 1.47× | 1.46× |
| Scan, `sum(scan^)` | 0.97× | 0.98× | 1.00× | 1.00× |
| Scan, `scan.sum()` | 0.98× | 0.99× | 1.00× | 0.98× |

The range `map_find` took 30 ns in both versions. The isolated library
function computes a candidate directly, while the reference still contains a
backward branch. The [List search control](array-fusion-refactor.md#phase-14)
illustrates why this result cannot predict a search over stored data.
Allocation counts, frees and requested bytes matched across versions. Search,
zip sum and array map allocated nothing. Map collection and an exact-length
scan each allocated once. The unknown-length scan allocated 22 times.

The 32 public build pairs match in instruction addresses and mnemonics.
Twenty also match byte for byte. The remaining pairs differ in relative
addresses and immediate operands. In the isolated array case the package
ratio worsened even though library time fell from 664 to 659 µs, because
the reference got faster. Map collection went from 273 to 261 µs with
source imports and 259 to 281 µs with package imports. These observations
do not establish a consistent change across routes. Dense projection and
manual scan remain opportunities for shared traversal improvements.

| Build measure across 18 executables per import route | Source before | Source after | Package before | Package after |
|---|---:|---:|---:|---:|
| Total cold compile time (s) | 101.0 | 102.3 | 91.4 | 91.6 |
| Largest sampled compiler process tree (MiB) | 379.9 | 387.9 | 370.4 | 391.6 |
| Combined executable text (bytes) | 716,106 | 716,538 | 716,106 | 716,538 |

Only the two property builds grew, by 256 and 176 bytes per route. Package
precompilation took 47.4 and 47.1 seconds respectively. These are individual
cold builds, so the small differences are descriptive.

### Follow-up on slower CPU cases

After the host became idle, 16 additional isolated builds and 80 timed
processes tested the largest shifts in the shared zip and collection cases.
With unequal lengths, the isolated `zip` times were within 7% of native in
both versions. The short-side terminal sums still cost 1.53–1.76× native
in the final builds. The sparse/dense sum stayed close to 0.97× native.
All six corresponding pairs of zip binaries have byte-identical text.
The shared source build's slower short-side results did not reproduce in
isolation or in the package build. Keep the existing pull order.

Hiding the length of one input costs 4.37–4.44× the preallocated native
collection in the isolated final builds. The earlier builds cost
3.87–4.14×. Absolute library time fell on one route and rose on the other.
The exact-length case stays near 1.05×. Reserving from an unproven length
or probing a stream would change the contract. Investigate allocation
growth independently of iterator fusion.

#### Frequency counting and loop placement

**Loop placement explains the 22% slowdown on the tested CPUs.** Nine
additional shuffled rounds interleaved the eight existing binaries in
72 processes.
The shared 32-query scan over an unprofiled span took 17.4 ms before and
21.3 ms after on both import routes. Its ratio to native rose from 1.00×
to 1.22×. The absolute slowdown repeated in isolation, where the native
control slowed too and both ratios stayed near 1.00×. With a prebuilt
profile, isolated query batches took 26 µs after and 29 µs before.
Those timings exclude building the profile.

The plain scan's machine code through its last return is identical in all
eight binaries. Its 23-byte inner loop moved from `0x1490` to `0x19f0` as
the profiled specialization changed position. That moved the first byte
from offset 16 to 48 within a 64-byte block of instructions. The native
loop started at offset 0 in both shared builds. In the final isolated
build it also started at 48, which explains why the ratio hid the slowdown.

The [placement experiment](frequency-count-placement.json) used two High-RAM
Colab instances with AMD EPYC 7B12 CPUs and Mojo 1.3.0 at `-O3`. On each
instance, seven shuffled rounds interleaved the eight retained binaries
with 32 builds that varied the two functions' positions independently.
Each loop retained its original instruction bytes. Each cell below is the
median of 28 process medians in milliseconds for 32 queries over 1,048,576
integers, grouped by the plain loop's starting offset.

| Instance and source | Byte 0 | Byte 16 | Byte 32 | Byte 48 |
|---|---:|---:|---:|---:|
| A before | 17.47 | 17.52 | 17.50 | 21.49 |
| A after | 17.49 | 17.63 | 17.44 | 21.40 |
| B before | 17.71 | 17.83 | 17.77 | 21.80 |
| B after | 17.90 | 17.89 | 17.82 | 21.84 |

At matching offsets, the two versions differed by at most 1.1%. Moving
either version from offset 16 to 48 cost 21–23%. The native loop showed
the same sensitivity when moved independently.

A second experiment moved only the final plain loop on A and only the
final native loop on B, one byte at a time. Each build split 64 bytes of
padding around the loop, outside the repeated instructions. The function
entry and all code outside that window stayed fixed. Across five shuffled
rounds, every offset from 0 through 41 had a faster median than every
offset from 42 through 63. At 41 the last byte fits exactly in the block.
At 42 it crosses into the next block.

Keep the current separation of facts and execution. Adding padding or
reordering library functions would depend on the caller's final layout.
Compare absolute times alongside native ratios and check loop placement
when identical code changes speed. Both instances used the same CPU
model. These measurements leave the processor mechanism and behavior on
other CPU families open.

### T4 results

The four device experiments ran against their original and final sources.
Seven shuffled rounds produced 56 measured processes after compilation.
Each experiment checks its answers, including any output guards. The table
shows median microseconds at 1,048,576 elements. Compute includes submission
and synchronization. Readback measures time to map the result for host
access. Input preparation, where applicable, is separate.

| Operation | Compute before | Compute after | Readback before | Readback after |
|---|---:|---:|---:|---:|
| Projection | 51.7 | 51.4 | 698.5 | 698.3 |
| Indexed sum | 68.7 | 74.0 | 12.3 | 12.6 |
| Gather | 78.2 | 77.6 | 677.8 | 690.7 |
| Product reduction, first full input | 138.6 | 125.3 | 11.6 | 9.1 |
| Product reduction, tied input | 138.2 | 126.5 | 10.5 | 9.4 |
| Sparse compaction | 149.2 | 150.4 | 358.5 | 359.7 |
| Dense total | 68.9 | 69.8 | 9.8 | 9.7 |
| Dense scan | 157.2 | 158.6 | 694.2 | 698.9 |

Gather preparation took 2,970 and 2,950 µs. The dense scan input copy took
377 and 378 µs. At 32,768 positions, the two plain frequency workloads with
1,025 queries fell from about 5.11 to 4.05 ms. The corresponding indexed
queries took 15–21 µs in both versions.

The larger sum is a real storage tradeoff. The initial sum capped scratch
at 1,024 words and made two launches. The ordered tree issues four launches
and uses 33,824 scratch words, excluding the experiment's guard. Its median
time rose 7.7%. The 10th–90th percentile intervals overlap at 62–72 and
71–108 µs. For 32 elements, one launch sufficed and the median fell from
14.4 to 10.4 µs. The retained PTX shows the former strided loop and the new
single-level kernel, both with ten 32-bit shuffles per 64-bit warp reduction.
The comparison changes both the schedule and input binding, so it cannot
assign the timing difference to either alone.

Keep the shared ordered tree. A strided accumulation can change the order
of a noncommutative operation. A future schedule should reduce contiguous
tiles in order, or require a separate proof that permutation is legal.
Compare scratch, launches, small inputs and the product and Boolean consumers
before changing the default. The result does not justify a separate sum
implementation.

### Release qualification

The [frozen Linux matrix](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64)
passed all 24,694 checks on `65be9ce`. The [coverage index](consolidation-qualification.json)
binds the results to that commit. No library sources changed after the freeze.
The 40 device checks in Phase 7 and the timing runs above are separate from
the CPU total. This work leaves macOS arm64 and overnight stress unqualified.

## Generic execution after consolidation

The [loop placement experiment](#frequency-counting-and-loop-placement)
motivated a separate review of how a backend chooses a traversal. The
frozen qualification above applies to `65be9ce`. The following work is
private and has its own focused checks.

| Pass | Objective | Evidence required |
|---|---|---|
| 1 | Separate lane execution, integer proofs and exact addition. | Membership on inputs without integer facts, unchanged arithmetic and diagnostic checks. |
| 2 | Derive SIMD widths from the source and target. | Observe full loads, scalar tails and reads from noncontiguous views. |
| 3 | Share the counting and selection mechanisms. | Compare direct frequency, predicate counts, searches and exact totals to independent references. |
| 4 | Separate target cost decisions from eligibility. | Compare scalar and packed execution across lengths, widths and tails. |
| 5 | Check host and device behavior. | Compare source and precompiled imports at both optimization levels, including ownership and rejection cases. |

### Pass 1. Value domains

A predicate with an identity projection can search, count and compact
any compatible lane input. The paired integer rule retains its existing
constructor checks. When a value has no lossless integer proof, the
membership planner declines the proof and evaluates the actual predicate.
This preserves floating-point comparisons and avoids narrowing wide
unsigned values. A vector of values cannot stand in for a scalar.

Mojo 1.3 cannot evaluate target-dependent `size_of` in a `where` clause.
The profile signature therefore keeps its explicit integer domain.
At specialization, the native dtype, size and signedness establish
lossless conversion and the exact addition limit. Only the projected
value determines that limit. Counts never evaluate a projection, and
arbitrary iterator callbacks retain their ordered execution.

### Pass 2. SIMD capabilities

The input dtype determines the native lane count. Only a contiguous
view can load a complete pack, and the existing explicit limit of 16
lanes also bounds automatic packs. A projected store respects the output
width. A partial projection runs one item at a time under automatic
dispatch, while search and count can still use complete packs. Device
threads and noncontiguous sources retain independent scalar reads.

High-RAM CPU checks passed for both passes with source imports at O0 and
O3. The first 24 checks covered value domains and rejections. The next
16 covered dispatch, ownership and layouts. Instrumented views checked
the actual load widths, final partial groups and output guards across
six native dtypes, including floating-point values and native `Int`.

### Pass 3. Shared membership counts

Direct integer frequency and selection counts share the same preference
for indexed searches. A direct key outside the element range returns zero
before conversion. For linear work both clients use `_rank._count_matches`.
It adds unit contributions across complete packs, combines the lanes once
and uses the ordinary scalar counting policy for any suffix. No projection
or padding enters the count. Search and compaction continue to use the same
pack loads, and exact projected totals still use the indexed monoid fold.

The 16 focused source checks passed across O0 and O3, including both
optimization levels of the unchanged frequency benchmark. An initial
generic test could not prove the signature constraint for direct counting.
Separate instrumented examples now check native integer endpoints and
out-of-range unsigned keys. Both passed on rerun.

### Pass 4. Cost policy

`_pack_policy` chooses whether a legal pack is worthwhile. It knows the
lane counts and input size, with no dtype switch or dependency on query
execution. On 32-byte vector targets, use complete packs from 128 values
and allow a partial pack from 256. For other vector sizes or projected
results spanning more than two registers, use a conservative 1,024-value
threshold. Counts consume masks directly. A partial projection and a
dependent prefix retain their existing scalar policy.

The High-RAM EPYC 7B12 experiment rotated scalar, explicit packed and
automatic traversal seven times at twelve sizes from 31 to 65,539.
All 2,268 timed batches per run checked their answers. Across six input
types, explicit packed counts at 1,027 values took 0.225–0.300× scalar
time in the final run. Automatic counts took 0.226–0.370× scalar time.
For three exact totals the packed ratios at 129 values were
1.13–1.50×, falling to 0.38–0.43× at 1,027. The thresholds preserve
existing short-input choices. Other vector sizes remain unmeasured.

Nine shuffled rounds compared the frozen and current source builds of
the same shared property benchmark at O3, with three samples per process.
For 32 queries over 1,048,576 native integers, median plain count time
fell from 21.73 to 6.48 ms. Native controls measured 17.66 and 17.78 ms.
The new loop used four-lane comparisons. The frozen scalar loop had the
unfavorable placement reported above, so the speedup over that binary
includes its placement cost. Six focused source checks passed at O0 and O3.

### Pass 5. Cross-backend validation

The [validation record](generic-execution-validation.json) covers 44 host
clients and ten device clients against the library at `50cd58e`. Each
client ran with source and precompiled imports at O0 and O3 on High-RAM
Colab. Both environments used Mojo 1.3.0 (421b1046), and the Tesla T4
used MAX 26.8.0.

| Matrix | Executions | Expected rejections | Checks passed |
|---|---:|---:|---:|
| Linux x86-64 CPU | 72 | 104 | 176 |
| T4 device environment | 32 | 8 | 40 |

Host executions used a 1 MiB stack. Checks covered earlier read and
projection guarantees, NaN comparisons, signed zero, unsigned values
above `Int.max`, partial packs and unchanged error diagnostics. All 103
tooling tests passed, including 19 module dependency checks.

The existing device workspace also compacted `Float32`, `UInt64` and
native `Int` buffers. Mojo rejected a native `Int` launch operand by
value. The test now transports its original `UInt32` cutoff bits and
binds them to the element type in the same rule on host and device.
The buffer, predicate and workspace remain generic. The fixed-width
operand represents the complete domain of this test's cutoffs.

The first CPU transfer skipped fixture directory symlinks, so four
ownership configurations could not import their support module. The
full replacement transfer restored the tracked links. Only the clean
rerun contributes to the table. The archives retain raw logs, executable
hashes, packages and timing inputs. These focused checks leave the
earlier release freeze unchanged.

## Removing obsolete implementation paths

The baseline for passes 119–128 is `1678a2c`. Keep observable ownership,
callback order, typed errors, borrowed origins, output suffixes and
asynchronous completion intact. The core remains independent of NuMax.
Both native GPU routes must run without Python.

| Pass | Scope | Acceptance criterion |
|---|---|---|
| 119 | Async forwarding modules and unused declarations | Clients import the implementation or public contract directly. |
| 120 | Generated invocation functions | Each native argument shape has one consuming call boundary. |
| 121 | Capture construction and exception handling | Each argument moves once. Preserve native errors and cleanup on failure. |
| 122 | Experimental algorithms | Keep fixtures outside shipped packages and preserve rejection coverage. |
| 123 | Selection execution | Share count and compact operations. Preserve predicate-only counting and guarded projections. |
| 124 | Runtime instrumentation | Keep test drivers and process measurements with the async experiments. |
| 125 | Capability delegation | Share spawn forwarding only if package imports retain every associated type and effect. |
| 126 | Native primitives | Adopt an upstream operation when ownership, arithmetic limits and measured costs permit it. |
| 127 | Compatibility names | Migrate reviewed public aliases while retaining the free collection function. |
| 128 | Qualification | Compare production and fixture sizes separately. Verify compilation, host behavior and actual devices. |

Pass 119 removed the resource and cleanup aliases, a stale one-shot
pointer accessor and a callback error probe with no generated uses.
The experimental package remains the home of exploration helpers.
The runtime itself owns scheduling and cleanup.

Pass 120 removed 85 generated invocation functions. The bound thunk
calls the bundle's consuming method through `_NativeArguments`. In
Mojo 1.3 a free function with a `var` argument could not destroy the
partially moved bundle. A `deinit self` receiver keeps that ownership
rule explicit and preserves the callback's borrowed origin.

Pass 121 replaced 85 custom capture constructors with fieldwise
construction. The thunk's consuming call now owns the single typed
error boundary, preserving the callback's result and error origins.

Pass 122 moved contiguous run probes, adjacent views, inspected owners
and borrowed equality benchmarks to `tests/support`. Their clients add
`-I tests`. Record layouts live beside the device fixtures that exercise
them. Production code retains the indexed views, ordering proofs, pack
readers and native axis bindings that those clients test.

Pass 123 removed the private raw-buffer submission overload. Device
clients use `resident` to borrow a MAX buffer and submit its binding.
The bound executor owns the extent and workspace checks. Host arrays
call the strategy's checked count and compact operations directly.
Only experimental clients keep an owning query or request a fixed width.

Pass 124 moved the two-root polling driver into the test that owns it.
`state_machine.measurement` now owns descriptor inspection, process and
thread measurements. It reuses the runtime's clock and descriptor calls.
The POSIX layer still owns production polling, timer and thread behavior.

Pass 125 gives `LiftConcurrent` and `LiftEvalOn` a single implementation
of the twelve inherited spawn and cancellation methods. Both select
`LiftSpawn` for the same layer and base. The export inventory records
the new inheritance. The method signatures refer to the selected
capability's associated types so generic code retains the same handles,
poll tokens, results and error types.

Pass 126 uses Mojo's `List.pop()` for tree reclamation and matching.
In fourteen alternating runs per implementation on a pinned Linux
core at `-O3`, all eight median times in `bench_node` and `bench_match`
were within 1% of the previous implementation. Memo keys and generation
stamps share an allocation helper using `unsafe_memset_zero` with an
element count. Batch counts use `std.math.ceildiv`, checked at zero,
partial batches and the largest representable `Int`.

Pass 127 removes two compatibility names. Replace
`stream^.collect_list()` with `stream^.to_list()`. The free
`collect_list(source)` is unchanged. Import `run` from `fp.effects`
and replace `run_writer[W](value^)` with `run[W](value^)`.
Removing a Writer layer preserves the exact base carrier, including
its origins. A deferred base stays deferred.

### Pass 128 qualification

Compared with `1678a2c`, shipped Mojo source fell from 117,257 to
115,765 lines. The files that received the experimental code grew
by 669 lines in total. That count includes `tests/support`, the device
record test, `state_machine` and its foundation test. It excludes unrelated
clients, generated documentation and the export inventory.

Three paired Linux builds of `fp` with Mojo 1.3.0 produced packages of
8,539,870 bytes before and 8,442,845 bytes after. With concurrent
compilations, wall times ranged from 44 to 62 seconds before and 47 to
66 seconds after. These timings do not establish a speedup.

| Linux check | Result |
|---|---|
| Host suite at `-O3` | 1,160 passed with source imports and 1,160 with the precompiled package |
| Expected compiler errors | 2,945 matched at each of `-O0` and `-O3` |
| Documentation examples | 148 examples passed in all four source, package and optimization configurations |
| Async experiments | 180 selected checks passed and audited. Another 32 clients passed with package imports at `-O3`. |
| Device checks on the host | 24 host controls, 68 SM 7.5 rejections and 20 Apple AIR builds passed |
| Repository tooling | All 118 tests passed. The API inventory has 571 exports. |

The device inventory requires an executable client for every Mojo file
in its directory. `test_record_fields.mojo` now owns the layouts shared by
the batched and nested tests. The module check follows the production
batch binding's dependencies. Five async rejection markers moved with
their source lines and retain the same expected diagnostics.

The Apple silicon matrix passed 84 ARM and Metal checks, covering
21 clients with both import routes and optimization levels. Both
additional device benchmarks ran. The High-RAM Tesla T4 passed 48
CUDA checks across 12 clients in the same four configurations.
The two matrices passed again with access to Python denied on macOS
and with Python absent from the isolated filesystem on the T4.
A control program that imports Python ran in the Linux workstation
and MacBook development environments and failed under both restrictions. Both matrices exercised
the record and workspace clients. These runs cover the selected
native paths and do not qualify every optional backend.

## Generalizing operations and removing special cases (passes 129–137)

The goal is for a user-defined operation to participate in the same
planning, measurement and execution rules as a built-in operation.
FP Mojo owns the logical job and placement. Native Mojo and the selected
backend own execution. Keep the execution path Python-free.

| Pass | Change | Check |
| --- | --- | --- |
| 129 | Move experiment and test helpers out of production packages. | Exercise their consumers against source and package imports. |
| 130 | Give all native capture shapes one invocation path. | Preserve ownership, effects and native call signatures. |
| 131 | Share spawn forwarding with temporal lifting. | Check associated types and async clients. |
| 132 | Give both inclusive-or families one applicative implementation. | Preserve sequential short-circuiting and validation accumulation. |
| 133 | Let operations supply calibration identity, including named user stages and compositions. | Check distinct names, opaque fallback and identity maps. |
| 134 | Remove unobserved final projections from guarded counts before placement. | Preserve validation and every projection used by a later predicate. |
| 135 | Share input demand traversal across slots. | Preserve access order, repeated reads and interval accounting. |
| 136 | Share destination handling for owned and borrowed dense output. | Check capacity, prefixes, ownership and queue behavior. |
| 137 | Qualify the changes locally and on available Metal and CUDA hosts. | Record scope, failures and skipped checks. |

### Pass 129 — qualification helpers

The experimental views, lane operations and composite reduction witnesses
now live in `tests/support`. Standalone clients using those fixtures include
`-I tests`. The production modules keep the indexed, selection and codec
contracts. The old closure bridge stays with the Mojo 1.2 experiment.
All 20 affected rejection cases passed with source and package imports at
both optimization levels. The targeted host clients and module checks passed.

### Pass 130 — native capture

All 85 argument shapes use `_attempt_bound` to borrow a function and
consume its native bundle. The generated overloads retain native signature
admission. Stateful calls build the same bundle directly, so an owned field
is never moved out of a live wrapper. The four runtime and six ownership
clients and six targeted diagnostics passed through both import routes at
`-O0` and `-O3`.

### Pass 131 — temporal lifting

`LiftTemporal`, `LiftConcurrent` and `LiftEvalOn` inherit the same spawn
methods and associated types. The temporal lift still delegates cell and
deferred operations to its concurrent capability. Five async clients
passed at both optimization levels with both import routes.

### Pass 132 — inclusive-or policies

One applicative trait now owns mapping, pure values, lazy combination,
traversal and admission. Mojo requires concrete overrides for defaults
on `Applicative`. Both families forward those checks and the pull loop
to the shared policy. Only the sequential family supports dependent bind.
The Ior runtime, error and ownership cases and all 18 Ior rejections
passed through both routes and optimization levels.

### Pass 133 — calibrating a custom operation

Use `stage[boost, name="scores.boost"](Int32(5))` for a function taking
a value and a right-hand scalar. The same optional `name` works on
`stage[transform, name="scores.transform"]()` and
`stage[combine, name="scores.combine"]()` in a map or zip.
The [calibration example](../reference/arrays.md#calibrate-automatic-placement) demonstrates a named
operation with an executor supplied by the caller.

A name identifies the operation for measurement in this executable.
Give different functions different names, even when they take and return
the same types. Runtime scalar values remain operands. Reuse a name only
when measurements may be shared. Library operations reserve the `fp.`
prefix and the planner reserves `?` for missing identity. An anonymous
thin function can still run. Its cost remains unknown even inside a
composed predicate, projection or guarded reduction.

The operation supplies its symbol at compile time. A name carries no
device data and grants no placement or speculative execution permission.
The built-in factories use private aliases carrying the same metadata.
The planner removes recognized identities from the workload key while
retaining the original input-type check at binding. The six targeted
array clients and 12 rejection cases passed through both import routes
at both optimization levels.

### Pass 134 — membership before placement

Both forms of guarded count select the bare filter action after checking
the original predicate and projection. A final host-only projection no
longer excludes a GPU count. A later predicate that reads its value
keeps the projection and its placement constraints. The queued path
uses the same action and preserves its count workspace and stream.
Five array clients and 13 rejections passed with both import routes and
optimization levels. The updated device client cross-compiled for SM75.

One validation limit predates this change. With a final
`.map(add(Int32(5))).map(as_unary(fail)).count()` after a filter,
both `41f2975` and `2f8d376` accepted a raising `fail` buried in the
discarded composition. The composition exposes a non-raising outer
signature and Mojo never instantiates its call body. A directly supplied
raising projection is rejected. Callers must still supply non-raising
stages throughout. Rejecting the nested case would tighten admission.

### Pass 135 — input demand

The planner walks the validated plan once for all slots. Each leaf records
its affine access, then merges its covering interval into the slot's upload
range. The private log follows left-to-right leaf order. The normalized
plan type fixes each slot, including unused gaps and repeated reads.
Evidence stays local to the executable.

Mojo defers equality between thin functions in some generic return types.
A static identity therefore retains a concrete pass-through view at native
binding. Logical visits and measurements still omit it. The packed-view
regression, sparse-slot case and five other array clients passed through
both routes and optimization levels, as did all 13 array rejections.

### Pass 136 — destinations

Dense `run` and `run_into` now use one write action and one MAX adapter.
The borrowed form alone carries a mutable span and its origin. Guarded
compaction uses the same destination representation and keeps its valid
prefix count. The checks covered oversized and short destinations, empty
input, alias rejection and queued device writes. Nine host clients and
13 array rejection cases passed in all four configurations. The chained
device client cross-compiled for SM75 at both optimization levels.

### Pass 137 — qualification

On the Linux workstation with locked Mojo 1.3.0 (`421b1046`), the change
from `41f2975` to `2f8d376` took the shipped Mojo source from 115,765
to 114,825 lines. This includes moving fixtures out of the shipped
packages. The four new test support files contain 411 lines. Three clean
precompilations per revision produced `fp.mojoc` files of 8,443,556
and 8,399,749 bytes respectively. These measurements describe size only.

| Linux check | Passed |
| --- | ---: |
| Host suite at `-O3`, source and package | 1,160 per route |
| Expected compiler errors, package at `-O0` and `-O3` | 2,947 per level |
| Documentation examples across both import routes and optimization levels | 592 |
| Tooling tests | 118 |
| CUDA SM75 builds, native host checks and device rejections | 56, 8 and 68 |
| Apple M2 AIR builds | 28 |
| Optional NuMax 0.5.0 host checks without Python and SM75 builds | 4 each |

A separate client calibrated a guarded reduction with a named
projection. It checked that opaque projections, differently named
functions and differently grouped names containing slashes could
not reuse the same evidence. All four Linux configurations passed.

The High-RAM Tesla T4 passed all 56 CUDA configurations and all
four optional NuMax configurations. The same binaries passed again in
a filesystem without Python, where a control program importing Python
failed. The first regular NuMax launch omitted the NVIDIA driver library
directory. All four passed on a fresh High-RAM T4 with the correct
library path. Both sessions were released.

The Apple silicon host passed 92 ARM and Metal checks across 23 clients,
including the custom-stage and count cases. The runner checked each
process for Python library loads. The last available logs also confirm
all four NuMax host checks and the optimized NuMax device client with
source imports. The MacBook disconnected before the remaining optional
results, the second benchmark and the sandbox reruns could be verified.

## Verification and change control

Use locked stable Mojo 1.3.0 and follow the
[development machine selection guide](../contributing/development.md).
Routine host checks and cross-compilation run on the Linux workstation.
Run Metal checks on Apple silicon and NVIDIA checks on a High-RAM T4.

For each implementation phase, run the affected runtime, ownership, origin
and diagnostic cases against source and package imports at `-O0` and `-O3`
with warnings treated as errors. Reuse the repository's runners and preserve
its assertions, diagnostic expectations and qualification resource limits.
Broaden checks when the changed boundary or a failure warrants it. Update the
strict MkDocs site as contracts and evidence change.

Under `AGENTS.md`, discuss designs before
prototyping and obtain approval for public signature or behavior changes.
Keep private implementation refactors distinct from the contract expansion
in Phases 4–6. Commit or push only when requested, using `main` and integrating
remote `main` before an authorized push.

The phase results above identify the affected files, frozen inputs,
verification reports and remaining limits.
