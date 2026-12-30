# GPU programming model and MAX integration plan

This plan turns the six GPU compatibility priorities into implementation phases.
It starts from `main` at `623058c`, after the completed
[GPU execution plan](gpu-compatibility.md) and
[shared contracts refactor](abstraction-refactors.md).
The table tracks implementation and the results below record targeted checks.

The goal is a common programming model for CPU and native MAX devices.
Phase 6 tested the same operations in a separate Python MAX Graph client.
Pass 147 retired that experiment. The [Python-free library](principles.md#python-free-execution)
keeps the native clients and scan checks.

## Scope and dependencies

| Phase | Deliverable | Depends on | Status |
|---|---|---|---|
| 1 | Shared device-compatible callable and composition contracts | Existing invocation and lane contracts | Complete |
| 2 | Public indexed array programming API | Phase 1 and public API review | Complete |
| 3 | Composable structured-value representations and layouts | Phase 1 and Phase 2 view contracts | Complete |
| 4 | Batched control flow with structured carries and device `scan` | Phases 1–3 | Complete |
| 5 | Immutable indexed ADTs for a measured tree or DAG workload | Phases 1–3 and a workload decision | Experiment complete, public API deferred |
| 6 | Reusable MAX Graph integration | Phases 1–4, with Phase 5 integration if justified | Experiment complete for fixed shapes |

Proceed in this order. Phase 5 can conclude with documented deferral if the
workload does not justify a new representation. That decision does not block
Phase 6. Complete the contract and consumer inventory before each implementation
pass. Public API or behavior changes require the review specified in `AGENTS.md`.
The signatures and ownership examples must be concrete before that review.

This plan covers library changes. Compiler and standard-library development are
outside its scope. Existing host effects, arbitrary streams, recursive ownership
and general errorful callbacks retain their established execution contracts.

## Architecture carried through every phase

Logical operations own meaning, composition and legal simplifications.
Capabilities establish which transformations are valid. Target strategies choose
traversal and scheduling. Bindings describe native storage and validate extents.
Storage owners govern allocation and lifetime. Executors consume those decisions.
MAX Graph integration adapts the same operations to Graph-owned execution.

Algorithms remain generic over element and carry types. Add a type through its
operation, representation or native binding contract. Algorithm bodies must not
dispatch on names such as `Int32`. Specialization belongs at a measured target
boundary with a generic path and an explicit supported domain.

Separate repeatable indexed access, known length, contiguity, device transport,
totality and associative reduction. None implies the others. Preserve native
origins, ownership, typed errors, ordering and short circuiting. A partial
projection may run only after its guard succeeds. Parallel reductions require
an explicit algebra and a valid domain for intermediate values.

Generalization needs independent consumers. For each new shared mechanism,
exercise two consumers and show that a new operation or layout can use it
without duplicating execution, validation or lifetime handling. Extend the
module-layer tests as dependencies change. Keep ordinary `import fp` independent
of the optional MAX packages.

## Phase 1. Share callable and composition contracts

Make suitable pure computations reusable by ordinary callbacks, indexed views
and device execution. Start with the existing owners in `fp.callables.invoke`,
`fp.callables._receiver`, `fp.functions._stages` and `fp.iteration._lanes`.

1. Inventory native functions, lambdas, callable structs and compositions.
   Record capture lifetime, invocation effects, totality and device requirements.
   Keep general callable contracts usable without implementing SIMD machinery.
2. Share invocation and composition through the lowest suitable existing owner.
   Use thin native-signature adapters where ownership or function forms differ.
   Document those boundaries in code.
3. Bind captured scalars and tensor operands through the existing device binding
   mechanism. Preserve the distinction between operation code and runtime data.
   Reject host-owned captures that cannot cross the launch boundary.
4. Exercise a captured, type-changing transform on CPU and T4. Exercise guarded
   division through the same composition machinery to prove that rejected values
   never reach the partial operation.

Completion requires shared semantics across both consumers, preserved typed
failures and invocation counts on host, intended rejection of unsupported
captures, and optimized code inspection for added dispatch or allocation.
Existing predicate totality and padding tests remain part of the targeted gate.

## Phase 2. Expose indexed array programming

Provide a small public route to the existing repeatable indexed computations.
Begin with `_IndexedView`, `_ContiguousView`, `_views`, `_selection_views` and
the shared query and count dispatchers. General `Iter` traversal keeps its
ordered pull semantics.

1. Draft public names, imports and ownership examples for borrowed indexed
   sources, map, slice, zip, guarded selection and terminals. Specify extent,
   aliasing, output capacity and error behavior. Review this API before edits.
2. Make approved public operations delegate to the existing logical nodes.
   Propagate valid length and access facts through transformations, and discard
   facts that a transformation cannot preserve.
3. Connect CPU evaluation and explicit device submission to the same plan.
   Reuse checked bindings and storage requirements. Device context, buffers and
   completion remain explicit.
4. Add public examples for slice → map → guarded selection → count and stable
   compaction into caller-owned storage. Keep the compacted valid count tied to
   its output so later consumers cannot read unused capacity.

Completion requires examples with supported imports, CPU/T4 agreement, exact
ordering and stopping behavior where promised, and rejection before writes for
invalid storage. Verify streams and stateful callbacks continue through their
existing paths. Benchmark the public facade against the private implementation
and an equivalent native loop, including empty and boundary extents.

## Phase 3. Compose structured values and storage layouts

Support nested products, records, optional values and tagged alternatives through
typed structural decomposition. Reuse `_ValueCodec`, product and tagged codecs,
`_RecordLayout`, packed and column bindings, `_ZipBinding` and checked row storage.
Value encoding, launch argument transport, memory layout and reduction algebra
retain separate contracts.

1. Extend the current product composition to nested structures and a record
   with at least three mixed-width fields. Derive traversal and reconstruction
   from the shared structure description.
2. Bind packed and separate-column storage through existing native descriptors.
   Define field order, strides, alignment, extent and active-payload access.
   Allow explicit conversion when required by a chosen layout.
3. Use one structured value in projection and reduction, with more than one
   algebra using the same representation. Prepare the same structure for the
   batched carry work in Phase 4.

Completion requires round trips and computations over multiple element types,
inactive-payload checks, invalid tag and extent rejection, and preserved origins.
Inspect allocation and transfer behavior for implicit repacking. A new record
layout must integrate through its layout contract without edits to reduction
or materialization algorithms. Review any new public representation API first.

## Phase 4. Generalize batched control flow

Extend independent device loops to structured carries and carry/output `scan`.
Reuse the owners of `fori_loop`, `while_loop`, scan stepping and batch axis
mapping. Preserve sequential dependence inside each recurrence while distributing
independent sequences across the device.

1. Define carries, input axes, output axes, final state, output capacity and
   zero-length behavior. Support a carry type that differs from the output type.
   State any native restriction before selecting the representation.
2. Implement through the existing loop bodies and Phase 3 layouts. Keep
   workspace allocation outside individual steps and make capacity explicit.
3. Add a batched state recurrence that emits a projection at each step and an
   independent `while_loop` whose iteration count varies by input. Cover
   forward and reverse traversal where the existing scan contract supports it.
4. Retain associative prefix execution as a separately justified algorithm
   using the existing parallel algebra and prefix implementation.

Completion requires comparison of every output and final carry with ordered CPU
references, empty and unequal lengths, divergent termination, and sizes around
warp boundaries. Reject overlapping or undersized outputs before submission.
Test raising callbacks at the documented boundary and inspect device allocation
and launch counts. Changes to public loop signatures receive their own review.

## Phase 5. Evaluate immutable indexed ADTs

Select a workload with reusable topology, such as evaluating one expression DAG
over many input vectors. Compare against the existing `fp.adt.graph` memoized
CPU algorithms before committing to a public representation.

1. Define immutable node, edge, tag and payload tables with native indices.
   Specify roots, reachable nodes, stable child order, sharing and cycle checks.
   Choose a validated topological order or explicit dependency schedule.
2. Reuse structured layouts and inline matching for payload access. Keep each
   shared node's result reusable, evaluating it once per input when required by
   the memoized contract. Retain storage owners until device completion.
3. Compare chains, branching trees and diamond DAGs. Include duplicate edges,
   multiple roots, invalid indices, cycles and inactive alternatives.
4. Measure preparation, transfers, intermediate storage, launches and completed
   execution. Record the reuse and batch sizes at which device execution helps.

Completion is either a justified internal representation with two representative
workloads, or a documented deferral explaining its cost. Preserve host `Node`,
deep recursive ownership, rewrite and `Next` behavior. Review any new public
index-based API before promotion. Avoid introducing a second host reclamation
or memoization implementation.

## Phase 6. Integrate reusable operations with MAX Graph

Extend `experiments/max-graph` from the existing pointwise client to operations
using Phases 1–4. Use the pinned full MAX environment and existing Graph launch
adapters. Graph owns scheduling, placement and output allocation.

1. Choose a structured, batched recurrence returning final state and outputs,
   plus a second consumer of the shared representation. Compare equivalent
   built-in Graph operations where available.
2. Specify ranks, dtypes, shape inference, output buffers and error behavior.
   Start with validated fixed shapes. Represent variable valid extents through
   explicit counts where needed, with documented capacity limits.
3. Reuse native operation semantics, bindings and validators. Connect the same
   implementation to Graph-provided execution without a second device context,
   hidden host readback or implicit synchronization.
4. Demonstrate composition with surrounding Graph operations and verify stream
   ordering and owner lifetime. Measure custom and built-in alternatives with
   equivalent inputs and completed outputs.

Completion requires native CPU, native T4 and Graph results to agree within the
declared numeric contract, intended shape and dtype rejection, and a documented
integration example. Keep unsupported dynamic shapes explicit. Review public
Graph wrappers separately after the shared implementation is demonstrated.

## Verification and completion records

All Mojo compilation and execution use Google Colab High-RAM instances with at
least 40 GiB RAM. Use CPU instances for host checks and High-RAM T4 instances
for device checks. Retry T4 availability under the current agreement. Keep live
environments on VM-local disk and use the locked Mojo 1.3.0 and MAX environments.
Documentation and Python tooling checks may run locally.

For each phase, run targeted positive, ownership and intended-rejection checks
as changes land. Cover affected source and package imports at O0 and O3, plus
the relevant T4 clients. Preserve existing assertions and qualification limits.
Estimate duration before multi-hour runs and use independent parallel runs where
appropriate. Targeted phase checks precede a separate release qualification.

Performance evidence must compare equivalent workloads on the same instance.
Record compilation separately from steady execution, and include preparation,
transfers, submission, completion, allocations and peak workspace where relevant.
Report distributions and regressions, including cases where fusion or GPU
execution costs more. Do not add special cases solely to improve one benchmark.

Update this page after each phase with the contract decision, canonical owners,
migrated consumers, commands, environment, source revision, evidence locations,
failures and remaining limits. Run strict documentation and module-layer checks.
Commit and push only under the applicable user authorization, using `main`.

### Phase 1 results

The shared receiver in `fp.callables._receiver` now handles typed invocation for
both pipeline stages and independent maps. A named native function or captured
closure can enter a host map through `as_unary`. Shared callable structs and
`flow` compositions can enter directly. The caller promises independence and
totality on the active domain. The compiler checks the exact input, a shared
receiver and `Never` as the error type. Mutable-only, consuming-only and raising
stages keep the ordered execution path.

The lane adapter still requires a total standalone operation. It delegates
invocation to the same map and supplies its additional integer facts. The
device binding constructs a stage from explicit operands in the kernel, so
the composition itself needs no launch encoding. The MAX example uses two
runtime operands, guards division by zero and widens the result before adding
an offset. The original tensor and scalar borrows remain scoped to submission.
Callers keep the underlying storage live through completion.

The High-RAM CPU and Tesla T4 each had 51 GiB of RAM. Locked Mojo 1.3.0
source and package checks with warnings as errors at O0 and O3 passed 52 CPU
cases and 16 device-environment cases. The latter include eight GPU executions
and eight intended rejections. The CPU count includes the original and expanded
guarded client. An O3 disassembly of the isolated composed loop showed zero call
instructions. The first probe used an invalid list initializer, corrected
before measurement. After moving two existing assertions back to their test,
all 24 module-layer checks passed.

Local evidence is in `.cache/model-623058c/` under `p1a-evidence.tgz`,
`p1b-evidence.tgz` and `p1device-evidence.tgz`. Each includes the case commands,
logs and source files. The second CPU run includes the disassembly. The new
raising-stage rejection was tightened to the observed primary diagnostic at
line 11 and checked against all four logs.

### Phase 2, shared selection

The approved interface covers `fp.arrays.indexed` and optional native
`fp_gpu` submission. The first pass adapts scalar stages to the existing lane
contract. One total Boolean predicate and one guarded projection feed the
same rule on CPU and T4. The adapter converts native Boolean results to mask
lanes. It never marks the projection total. A host test aborts on any rejected
or padded input reaching the projection, and the device test compares scalar
stages and native lane operations against the same ordered output.

Initial builds exposed symbolic input type equality, ownership of the argument
and conversion of native Boolean results to SIMD masks. The corrected version
passed 24 CPU checks and eight GPU executions across both optimization levels
and import routes. See `p2d-evidence.tgz` and `p2ddevice-evidence.tgz` in the
same local evidence directory.

### Phase 3 results

The shared indexed zip needed by the host API and device records was factored
before finishing the public facade. A device zip now accepts any two validated
bindings. Axis mapping is one use, and products compose without adding axes.
The same thin adapter calls the existing pair constructor for host zip and
device record reconstruction. Packed fields and columns keep their own origins.
A scalar codec can widen an integer into a larger word of the same signedness.
The encoding of a nested product stays independent of its reduction policy.

The new T4 client combines two columns and a third native tensor, projects
`((UInt8, UInt16), UInt32)` and reduces the same rows by both sum and maximum.
It checks order, untouched suffixes and rejection of a short inner column.
The three read-only inputs remain in their native storage. Only reduction
scratch and the answer use the common word format. Optional, result and flat
matching tests cover active branches and invalid input tags. Internal encoded
words are trusted outputs of their codec.

The first matrix passed 28 of 36 cases. Two clients failed to compile in
all four configurations. The two-field client now uses the shared unary
adapter, and the three-field test decodes through its concrete encoding.
All eight replacement cases passed against the same library sources.
See `p3bdevice-evidence.tgz` and `p3cdevice-evidence.tgz`. The dependency
check caught a direct backend import of the pair constructor. Moving the
thin adapter to the indexed view owner restored all 24 checks.

### Phase 2, public imports

[Indexed arrays](../reference/arrays.md) documents the new `fp.arrays`
package and optional `fp_gpu` entry points. The former wraps existing views,
shared stages and the CPU query. Zip pairs independent inputs before applying
the existing tuple adapter. The latter borrows native launch operands and
submits to the existing executors. Its compact workspace exposes typed
references to output and count, since Mojo retains the general workspace's
conditional vector type at ordinary call sites.

The initial host zip needed explicit tuple evidence and a consuming accessor
for the second view. The first native launch needed addressable descriptor
storage for synchronous encoding. After those corrections all 24 CPU checks
and 12 GPU executions passed, including the public-only clients and precompiled
packages. The four documentation example runs matched their declared output.
The generated host API retains all previous entries and adds three. All 108
tooling tests and the strict site build passed. Local records are
`api2-evidence.tgz`, `api3device-evidence.tgz` and `tools2.log`.

A paired O3 CPU probe counted positive Int32 inputs with a guarded division
projection. It rotated execution order, checked results and timed nine samples
after three warmups. At 262,144 positions median times in microseconds were
195 for a direct loop, 558 for the private query and 538 for the public query.
The observed ranges were 188–261, 548–642 and 510–616. At 32 positions
medians were 63, 108 and 110 ns. Empty, one-element and 31/33-element cases
also agreed. The public and private timings overlap. The gap to a native loop
remains open. This probe times a host count over existing storage, excluding
compilation and allocation.

### Phase 4 implementation

`_fp_gpu._scan` uses the existing counted loop, scan carry transitions and value
codecs for one ordered recurrence per independent sequence. Initial states come
from composable bindings. Carries and emitted values have separate codecs.
Caller-owned dense outputs hold final carries and emissions, with validated
capacity and disjoint output ranges. Submission queues one kernel and allocates
no workspace or storage inside a step.

The `tests/support/recurrence.mojo` consumer supplies a bounded,
non-associative two-state recurrence with scalar emissions. Its native client
compares every output and final carry with host `scan` for signed 16-bit and
32-bit values, forward and reverse traversal, varying initial states, empty
sequences, lengths 1, 31, 32, 33 and 1025, and up to 129 batches. Each launch
uses a common sequence length. Ragged batches remain outside this contract.
Existing independent while loops retain divergent termination.

High-RAM T4 source/package checks at O0/O3 passed all 28 cases across
`p4adevice` and `p4cdevice`, including prefix, loop, row-storage, batch,
scan and native output-alias rejection. Invalid dimensions and capacity leave
sentinel outputs untouched. Strict documentation and all 24 module-layer tests
passed. The first CPU fixture run omitted its test-support include directory.
The corrected fixture is recorded with the CPU evidence. Logs reside under
`.cache/model-623058c/`.



The corrected CPU fixture passed 4/4 checks. Together with the other 20 passing
CPU checks this covers ordered control flow, owned carry transitions, native
origins and while loops across source/package imports at O0/O3.

### Phase 5 contract and decision

The private `experiments/native/dag_native.mojo` probe represents an immutable
expression table with two integer columns. A negative leaf tag selects the
payload alternative. Binary nodes contain ordered child indices. Validation
requires children before parents and every node reachable from the two final
roots. It rejects invalid tags, indices, cycles and unreachable nodes before
submission. Native branches avoid reading inactive child indices.

The later [execution plan](gpu-execution.md#8-indexed-recursion) separates
topology validation and traversal into `indexed_dag.mojo`. The client supplies
the scalar input function and node algebra. Both final root values remain
available to the consumer. One validated table and one device upload serve
both bounded expression evaluation and a longest-path computation with leaf
weights. Every root is checked against the memoized host result. Memoization
is fresh for each input and each algebra. The table must stay immutable until
all submissions complete.

The experiment borrows existing indexed views and product bindings. Both CPU
and GPU evaluation use the same scalar operation over generic element types.
The host reference uses `GraphView`, `GraphFoldHandler` and `GraphScratch`,
retaining memo entries between roots and asserting one evaluation per node.
A flat ordered traversal supplies a second host control. Cases include chains
with duplicate edges, balanced trees and overlapping diamonds. GPU execution
uses one thread per independent evaluation and a fixed local memo array.

Retain this as a measured experiment and defer a public indexed ADT API.
The current workload has a fixed, reusable topology and stateless scalar values.
Host graph algorithms additionally support context-dependent memoization,
pruning, typed errors and short circuiting. A general representation must define
which of those contracts it supports. This experiment supplies no replacement
for host ownership or reclamation.

Topology storage costs eight bytes per node. Logical per-thread memo storage
costs `nodes * sizeof(element)` before compiler allocation or spilling. The
probe generates each scalar input from its batch index, so it measures no input
vector upload. It reports allocation and topology upload separately and checks
every downloaded result. These limits must accompany any timing comparison.



The O3 source probe on the High-RAM T4 compared the same 31-node Int32
diamond with one and 4096 evaluations. One flat CPU evaluation took 0.274 us,
while warmed completed GPU submissions took 17.5–18.9 us. For 4096 evaluations,
the memoized CPU fold took 2.97 ms, flat CPU traversal 0.781 ms, and warmed
GPU submissions 19.7–21.9 us. Allocation and topology upload added 77 us in
that batch case. With 127 nodes and 4096 evaluations, the corresponding CPU
times were 11.3 ms and 3.31 ms, with warmed GPU submissions at 45.5–65.7 us
and 81 us for allocation and upload. These are diagnostic observations from
a shared Colab session, excluding result download and compiler time. They
establish a reason to pursue large reused batches, without establishing a
production crossover threshold or a public ADT contract.



All four source/package O0/O3 runs passed in `p5ndevice`, including both
value types, both table sizes, duplicate edges, multiple roots and all five
invalid-table checks. Earlier prototype builds exposed missing concrete tuple
evidence, explicit copy and origin requirements, and fixed-width launch
arguments. Those errors were corrected before the recorded passing matrix.

### Phase 6 results and reproduction

The `fp_scan` extension calls the same `recurrence.enqueue` adapter as the
native client. That adapter supplies product bindings and independent carry
and output codecs to the shared scan executor. MAX supplies the context,
placement and output storage. The extension queues work on that context,
without allocating a context, reading device values on the host or adding
synchronization. The test client synchronizes explicitly to verify completion.

The boundary accepts rank-one tensors with equal signed integral dtypes and
fixed sequence and batch dimensions. Source extent is `width * batches`,
seed extents are `batches`, final-state extent is `2 * batches`, and emitted
extent is `width * batches`. Empty sequences return their seeds. Graph-owned
contiguous output pointers retain their native origins when adapting to the
executor's dense dynamic layout. Dynamic shapes and ragged sequences have
no Graph wrapper in this pass.

`scan.py` adds a built-in input operation before the custom recurrence and
feeds both custom outputs into subsequent built-in operations. All 12 custom
cases passed for Int16 and Int32, forward and reverse, at lengths 0, 1 and
33 and batch counts 3 and 129. Rank, dtype and exact-capacity rejection also
passed. Three equivalent Int32 forward Graphs built from native operations
passed at the same shapes. The native T4 client compares these recurrence
semantics with public host `scan`, including negative input values. Graph
controls use bounded nonnegative values so signed remainder conventions agree
with NumPy. The existing guarded custom client and structured-record Graph
control passed with the new extension loaded.

Timing includes model submission and explicit device completion, excluding
input transfer, result download and compilation. For 129 sequences of length
33, the three warmed custom observations were 792, 548 and 545 us. The native
Graph control took 1282, 989 and 991 us. Other shapes and run ordering showed
variation. These four observations per configuration are a functional cost
probe. Choosing a strategy threshold needs more samples and controlled ordering.

The historical Graph checks used the pinned full MAX environment and the
[Graph build instructions](gpu-compatibility.md#reproduce-the-max-graph-client)
on a High-RAM T4. After precompilation, the additional client used the
same build directory from `experiments/max-graph`.

```sh
pixi run --locked python scan.py "$build/fp_guarded.mojoc"
```

On a machine with a compatible GPU, run the current native clients from
the repository root.

```sh
pixi run --locked -e device mojo run --Werror -I src -I tests tests/device/test_scan_native.mojo
pixi run --locked -e device mojo run --Werror -O3 -I src experiments/native/dag_native.mojo
```

The first extension build needed explicit native tensor conformance evidence.
A later harness run started outside the experiment directory and could not
resolve its helper modules. Correcting its working directory restored the
Graph checks. Local evidence is `.cache/model-623058c/modelgraph-evidence.tgz`.
All 108 tooling tests passed on the High-RAM CPU instance. The strict MkDocs
build and all 24 module-layer tests passed locally without Mojo execution.
