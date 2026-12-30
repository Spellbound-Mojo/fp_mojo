# GPU execution and MAX compatibility plan

**15 of 15 phases complete · starting revision `16f4ca6` on `main`.**
The guarded projection ran on scalar CPU, SIMD and native MAX, and in
a separate MAX Graph experiment. Pass 147 retired that experiment.
See the [current execution contract](principles.md#python-free-execution).
The [support review](#support-and-ownership-review)
summarizes which operations can share execution and what each caller must supply.
All new interfaces below are proposals. Existing host calls keep their
current behavior and dependencies.

| Stage | Phases | Decision at the end |
|---|---|---|
| [Generic computation](#stage-a-generic-computation) | 1–5 | Can a new operation, element type or accumulator use existing executors without editing an algorithm? |
| [Parallel algorithms and control flow](#stage-b-parallel-algorithms-and-control-flow) | 6–10 | Which independent loops, prefixes and segments benefit from parallel execution or fusion? |
| [Data and effects](#stage-c-data-and-effects) | 11–15 | Which representations and lifetime guarantees are safe to expose, and on which tested targets? |

## What MAX compatibility means

The [previous validation](architecture-consolidation.md#generic-execution-after-consolidation)
covered 176 host and 40 device checks against library revision `50cd58e`
with Mojo 1.3.0 (`421b1046`) and a Tesla T4 running MAX 26.8.0. That evidence
covers selected native kernels. [Phase 4](#phase-4-run-one-pointwise-computation-through-max-graph)
adds evidence for a fixed-shape MAX Graph operation.
Track three separate results for every supported operation.

| Environment | Required evidence | Failure policy |
|---|---|---|
| Ordinary `fp` with locked Mojo 1.3.0 | Host clients build and run without MAX. Check transitive imports as well as package contents. | A device dependency entering the host package blocks the change. |
| Native Mojo with the optional `device` environment | Run with `max-core ==26.8.0`, caller-owned context, device buffers, native layouts and explicit completion. | Reject invalid bindings before launch. Report unsupported device targets explicitly. |
| Optional MAX Graph client | Load a registered Mojo extension in a compatible, reproducible MAX 26.8 environment. Execute it between two built-in ops on the requested device. | A missing package, incompatible version or CPU fallback leaves GPU Graph support unqualified. Record the blocker separately. |

Start from the repository lock and the [MAX 26.8 release](https://max.modular.com/releases/v26.8/).
Check available Python packages, Python version, registration API and extension
loader against the installed release in Phase 1. Keep any additional Graph
dependencies isolated. Review a proposed lock or version change separately.
The [MAX custom operation guide](https://max.modular.com/stable/develop/custom-ops/)
and [GPU example](https://max.modular.com/stable/develop/build-custom-ops/)
describe the integration pattern. The pinned build decides which calls work.

Use built-in MAX operations when they express the whole computation well.
Use a custom operation to exercise the boundary or supply a missing operation
or a measured fusion benefit. MAX owns graph scheduling, output allocation
and device placement. The adapter checks the declared input and output
types, shapes, layouts and extents against what its kernel reads and writes.
It uses the execution context supplied by MAX. A graph invocation must
never create a second context, stage data through the host or wait on the
whole device. Record any synchronization a caller explicitly requests.

## Design rules

Follow [Parrot's property propagation](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L109-L261)
and [masked reduction](https://github.com/NVlabs/parrot/blob/d2321dadaf62a24aaca3d0d20ddb1351703bb9d3/parrot.hpp#L2216-L2245).
Keep a lazy source, its index mapping, selection and known facts separate.
Drop facts a transformation cannot justify. Test membership before reading
a value defined only on matches. A count can consume the mask alone.
A stable compacted output needs ranks and storage.

Borrow JAX's explicit rules for [mapped axes](https://docs.jax.dev/en/latest/_autosummary/jax.vmap.html),
[fixed loop carries](https://docs.jax.dev/en/latest/_autosummary/jax.lax.scan.html)
and [associative prefixes](https://docs.jax.dev/en/latest/_autosummary/jax.lax.associative_scan.html).
Represent them with typed Mojo operations, views and native loops. Keep
the scope to library code. Neither a tracing compiler nor a second graph
runtime is required.

| Concern | Existing starting point | Responsibility |
|---|---|---|
| Invocation and meaning | `fp.callables`, `fp.functions`, `fp.algebra`, `fp.control` | Own callback order, arguments, error types, operations and identities. |
| Lazy expression | `_IndexedView`, `_Pointwise`, `_Reindexed`, selection rules | Describe what a position means and when it may be read. Preserve origins. |
| Simplification and legality | `_properties`, `_Membership`, `_SelectionPlan`, `ParallelMonoid` | Prove equivalence, required reads, bounds and legal regroupings without scheduling work. |
| Cost and execution | CPU traversal policy, `WarpPlan` and `_fp_gpu` executors | Choose among legal strategies on the requested target. Own widths, launch geometry, scratch and synchronization requirements. |
| Storage and lifetime | `_DeviceBinding`, `_ReductionCodec`, `Workspace`, host resource owners | Validate operands, adapt native representations and keep owners alive through completion. |

Keep the source element, projected value, accumulator, index and transport
types independent. Put numeric bounds in algebra or proof code, native
encoding restrictions at the binding, and cost thresholds in the backend.
An unsupported proof means fewer optimizations. An unsupported device
representation means the explicit device request cannot run. Neither
condition permits silent narrowing, a host transfer or a weaker error type.

Before introducing a shared mechanism, identify its owner and two consumers.
Demonstrate the change with a second operation or representation. If only
one consumer needs it, keep it local. Preserve the [module dependency
rules](overview.md#layers-and-dependency-direction) and test them transitively.

## Workloads to carry through the phases

Start with these small reference cases. Extend each across input sizes,
representations and supported targets. The examples specify expected
values independently of a particular kernel or element width.

| Workload | Reference case | What it detects |
|---|---|---|
| Guarded projection | For `[0, 2, 4, 0, 3]`, select positive entries and divide 12 by each selected value. Fill rejected positions with zero for the fixed-shape result `[0, 6, 3, 0, 4]`. Stable compaction gives `[6, 3, 4]` and length 3. | Evaluating a partial projection on zero, conflating positions with ranks, or forcing a compact output for a pointwise consumer. |
| Product reduction | For `[5, 2, 5, 1]`, compute sum 13, count 4 and first maximum at index 0. Repeat with the tied maxima on different sides of a reduction boundary. | Lost ties, reordered segments, or a codec that assumes all fields have the same type. |
| Batched recurrence | With initial values `[1, 2, 3]`, trip counts `[0, 2, 1]` and shared increment 3, repeated addition gives `[1, 8, 6]`. | Mixing shared and mapped inputs, running a zero-trip body, or letting one lane's termination affect another. |

For the first Graph test, feed `[-1, 1, 3, -1, 2]` through a built-in
increment, the guarded projection and a built-in sum. Check the intermediate
tensor in a diagnostic run and the final result 13 in the composed graph.
Use bounded inputs and exact arithmetic for this test. Count reads separately
on the host so a correct final sum cannot hide an invalid projection.

## Stage A. Generic computation

### Phase 1. Audit capabilities and establish baselines

Start with the [existing consolidation results](architecture-consolidation.md)
and `tests/tooling/test_module_layers.py`. Inventory callable receivers,
composition, partial application, algebra, iteration, loops, data, matching
and effects. For each consumer record its owner, a real call site, effects,
required reads, capture lifetime, storage, eligible targets and a case that
must stay ordered. Distinguish exact length, independent reads, contiguous
access, repeatability, totality and device transport.

**Exit.** Publish the inventory here with links to passing and rejecting
fixtures. Reproduce the affected host and native T4 baselines and record
the Graph environment check, including any missing prerequisites. Map the
three reference workloads to available tests and list gaps. Keep this
phase to the audit and baseline measurements.

#### Capability inventory at `16f4ca6`

The links identify clients and counterexamples in the baseline tree.
Here **host** means the ordered implementation keeps its current contract.
**Independent** describes reads and evaluation only. Device execution
still needs a successful binding and a target-specific check.

| Owner and consumer | What can move | What stays ordered or requires validation |
|---|---|---|
| `fp.callables.invoke` and `_receiver` → [pipeline][pipeline] | A repeated shared call can borrow the same receiver on the host. | A shared receiver can refer to mutable state. Preserve typed errors and reject a [consumed receiver][consumed]. |
| `fp.functions._stages` and `_pipeline` → [composition][composition] | `_Plan` fixes stage types and error compatibility. `_pipe_at` forwards native arguments in execution order. | Receiver mode, stage order, short circuit and drops are observable. A [mutable stage][receiver] needs exclusive access. |
| `fp.functions.partial` → [partial application][partial] | The host owns copies of the bound prefix and borrows remaining arguments. | Check [arity][arity] and lifetimes. Copyability does not make a captured pointer a device operand. |
| `_advance` and `_sources` → [indexed clients][indexed] | `_Remaining` can size storage. `_IndexedView` permits repeatable independent reads. `_ContiguousView` adds physical access. | A [stream cursor][stream] owns progress even when its suffix is contiguous. A view retains the source origin. |
| `_selection` and `_selection_views` → [typed projections][projection] | A lane operation can run at different widths. Total projections permit speculation. | A [partial map][totality] requires a guard. Integer facts and exact addition impose separate numeric bounds. |
| `fp.algebra.monoids` and `_parallel` → [indexed fold][fold] | Pure associative combination admits adjacent regrouping over a proved domain. | Keep floating-point order and the first error. Reject [raising combination][algebra]. A lane codec transports values independently of the algebra. |
| `fp.control._loops` and `_internal.loops` → [loop and scan][control] | A fixed carry can stay in one thread in principle. Separate independent instances can form a batch. | Each step depends on the previous carry. A [once-only body][once] cannot repeat. The host owns scan output allocation. |
| `fp.data._result` and `ResultFamily.collect` → [collection][result] | Individual branches may have device-compatible payloads. | Pull only through the first failure. Destroy the owned prefix and rest exactly once. |
| `fp.matching._inline` and `_engine` → [matching][match] | Flat tags can select borrowed fields locally. | Keep guard order and `Next`, check [coverage][optional] and read only active fields. |
| `fp.adt.algorithms` and `_memo` → [shared traversal][dag] | Indexed immutable storage is a candidate for a separate representation. | Keep pointer identity, [memoized output requirements][memo] and reclamation with the host owner. |
| `fp.effects` resources and `_async.engine` → [resource use][release] | Host effects may submit work and retain owners. | Acquisition, cancellation, failure and [single consumption][reuse] have an order. The existing host tests establish no device completion guarantee. |
| `_fp_gpu._binding` and `Workspace` → [bound sources][tensor] | MAX encodes typed operands before enqueue. Independent reads can use the native tensor view. | Validate domain and [output type][mismatch], keep writes disjoint and retain device storage through completion. |

[pipeline]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_callable_pipeline_errors.mojo
[consumed]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/callable_pipeline_consumed.mojo
[composition]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_composition.mojo
[receiver]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/composition_mutable_shared.mojo
[partial]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_partial.mojo
[arity]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/partial_borrow_arity.mojo
[stream]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/iteration_selection_cpu_stream.mojo
[indexed]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_iteration_indexed.mojo
[projection]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_iteration_selection_types.mojo
[totality]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/iteration_lane_map_partial.mojo
[fold]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_parallel_contract.mojo
[algebra]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/parallel_raising.mojo
[control]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_control_flow.mojo
[once]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/control_flow_once.mojo
[result]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_result_collection.mojo
[match]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_match_inline.mojo
[optional]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/match_optional_missing.mojo
[dag]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_inductive_protocol.mojo
[memo]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/inductive_memoized_non_copyable.mojo
[release]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/runtime/test_io_resources.mojo
[reuse]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/compile_fail/resource_consumed.mojo
[tensor]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/device/test_bound_sources.mojo
[mismatch]: https://github.com/Spellbound-Mojo/fp_mojo/blob/16f4ca6e8cc52ef0bd8fadc01495ae63a22100cf/tests/device/rejections/selection_output_mismatch.mojo

**Three gaps at the baseline.** The guarded projection already has
partial-lane and compaction tests. Its fixed-shape Graph path is missing.
The reduction experiment combines sum, count and stable extrema using a
handwritten codec. General product transport is missing. Host control tests
exercise loop dependencies and errors. Neither per-thread loop execution
nor batched recurrence has a corresponding device test in this baseline.

**Graph environment.** The locked `device` environment provides the
Mojo libraries through `max-core`. Python 3.14.7 there could not import
`max`. A separate Linux Pixi environment with `max ==26.8.0`, `mojo ==1.3.0`
and `python = 3.14.*` resolved Python 3.14.11 and the same compiler.
On the T4, `Accelerator()` selected GPU 0. Inspection confirmed
`max.graph.ops.custom` accepts explicit output types and that `Graph`
and `InferenceSession.load` accept `custom_extensions`. This checks
prerequisites only. Registration and execution belong to Phase 4.

**Baseline result.** All 316 [recorded checks](gpu-compatibility-validation.json)
passed on High-RAM Colab. The CPU ran 124 programs and checked 152
expected rejections. The T4 ran 32 programs and checked eight rejections.
Both used source and precompiled imports at O0 and O3 and produced the
same `fp.mojoc`. All 103 tooling tests passed. A dropped Colab connection
required restarting the T4 submission before the checks began. These are
functional results. The runs shared compute with other checks and provide
no latency baseline.

### Phase 2. Share operation contracts and composition

After Phase 1, compare `fp.functions.Composition`, `_Plan` and `_PipelineRunner`
with `_LaneOp` and `_Then`. Reuse invocation and stage order wherever the
native signatures permit it. Express independent evaluation and safe
speculation separately. A non-raising callback can still mutate state.
Keep width-polymorphic calls distinct where a fixed argument type would
erase that capability.

**Exit.** Exercise the same composition through an indexed map and a
selection. Verify width changes, an intermediate type change and a partial
projection. Keep shared, mutable, consuming and raising callbacks on their
legal paths, with exact call counts, errors and destruction order.

**Result.** `_lanes` owns width-polymorphic operations, composition
and their optional proof methods. `_selection` owns testing and guarded
projection. In `_lanes`, `_AtWidth` fixes the argument and result
types for `Unary`. This lets ordinary `flow` own stage order and invocation.
The indexed map uses the same adapter at width one. Selection retains the
ability to call at multiple widths, including scalar calls only on matches.

The original map required integer evidence for both endpoints. It now
requires a total operation and exact source type agreement. Noninteger and
wide unsigned paths execute with unknown integer facts. The tests use one
integer-to-float composition for a map, a selection and a stored pipeline
at widths one and four. General host callbacks gain no speculation rights.

Mojo resolves the view alias before the caller's constraint is available.
The fixed-width constructor therefore checks totality. The new rejection
fixture initially matched the source spelling `Self.F.Total` instead of
the compiler's reported `F.Total`. After pinning the call site and reported
constraint, a clean run passed all 60 host checks, 16 T4 checks and 104
tooling tests. The [validation record](gpu-compatibility-validation.json)
also identifies the final downloaded Phase 1 device archive after a
connection retry repacked the same report.

### Phase 3. Bind captured operands and validate MAX inputs

After Phase 2, extend `_DeviceBinding` for a captured scalar and a borrowed
tensor used by two operations. Separate compile-time operation structure
from run-time operands. Reuse `_LaunchPair`, `_LaunchRef` and native MAX
encoding. A host borrow used during encoding ends there. Referenced device
storage must outlive queued work. Specify the corresponding graph inputs,
outputs, placement, legal aliasing and shape constraints before writing an adapter.

**Exit.** Extend `tests/device/test_bound_sources.mojo`. Rebind the same
operation with different arguments and reject invalid extents, unsupported
layouts and unsafe captures. Check the existing distinction between a
native `Int` buffer and a by-value launch operand. Require a lossless
encoding over the entire admitted domain or decline that operand.

#### Contract for the first Graph client

Use one dense, rank-one input tensor and an equally sized output on the same
accelerator. Allow signed integer element widths supported by both the rule
and the MAX graph. The operation uses a positive divisor only on selected
positions. Its scalar numerator must fit the element type. The result has
the same dtype and extent as the input. Set rejected positions to zero.
MAX supplies distinct output storage and its execution context. The native
caller supplies disjoint buffers, validated lengths and the same lifetime
guarantees. This contract permits a graph addition before the operation and
a graph sum afterwards without any data-dependent shape.

Check equal extents and dtype at the adapter, and validate the active
domain before launch. Refuse unsupported ranks and incompatible operands.
Use a host-side empty guard where supported. Respect each native tensor's
layout and origin. The launch borrows last through encoding. The owners
of the referenced device allocations remain live through execution.

**Result.** `_MappedBinding` replaces the reduction-specific capture
adapter. It borrows source and argument descriptors during encoding,
delegates source validation, and builds `_Pointwise` from the encoded
source and a pure capture. It has no dependency on a lane operation,
selection or reduction. The native callback keeps its declared argument
type, including the existing cases with a distinct device representation.

The bound-source client now varies both the tensor contents and the
captured cap, then consumes the same view through reduction and compaction.
It rejects a short source even when a predicate proves all positions
absent. Compile-failure clients reject a rank-two input and a host-only
owner. The first probe exposed a conditional output type and imprecise
diagnostic markers in the new fixtures. After correcting those fixtures,
all 12 host checks, 32 T4 checks and 104 tooling tests passed. The
[validation record](gpu-compatibility-validation.json) lists the clients.

### Phase 4. Run one pointwise computation through MAX Graph

After Phase 3, use a composed comparison and projection with a fixed output
shape. Share the operation and indexed expression across scalar, packed
and GPU execution. Let each backend choose traversal. Build a minimal
separate MAX Graph client with graph input → built-in transform → FP Mojo
custom operation → built-in consumer. Use the same device implementation
as the native path wherever MAX's invocation contract permits.

**Exit.** Compare all four paths to an independent scalar reference for
two element types, multiple capture values and lengths around pack and warp
boundaries. Check the declared shape and dtype, execution device, repeated
calls, output bounds and ordering on the supplied stream. Reject inconsistent
declarations before writes. Verify no hidden transfers or waits. Record a
separate Graph result even if the native path passes. Resolve any Graph
blocker before claiming compatibility or extending the adapter.

#### Reproduce the MAX Graph client

These commands record the historical Graph experiment. The last tree
containing `experiments/max-graph` was `fd86438`. Current native clients
use the root `device` environment and live in `experiments/native`.

The Graph experiment used the isolated Linux lock on a High-RAM T4.
Run the following commands from the repository root. All four precompiled
packages must be visible to MAX's kernel loader. The include path used
while compiling the extension alone does not establish that visibility.

```sh
cd experiments/max-graph
pixi install --locked
pixi run --locked bash -ec '
    build=$(mktemp -d)
    mojo precompile --Werror -I ../../src ../../src/fp -o "$build/fp.mojoc"
    mojo precompile --Werror -I "$build" ../../src/_fp_gpu -o "$build/_fp_gpu.mojoc"
    mojo precompile --Werror -I "$build" ../../src/fp_gpu -o "$build/fp_gpu.mojoc"
    mojo precompile --Werror -I "$build" -I . kernels -o "$build/fp_guarded.mojoc"
    python check.py "$build/fp_guarded.mojoc"
    python scan.py "$build/fp_guarded.mojoc"
    python composed.py "$build/fp_guarded.mojoc"
'
```

**Where the code lives.** `_MaskedProjection` delegates to the rule's
guarded projection. The resulting total operation feeds a scalar or packed
`_write_map` traversal and the existing `_MappedBinding`. The new device
writer `_enqueue_into` takes any compatible independent source. It uses
the supplied context and tensor. `launch.mojo` is shared by the direct
MAX client and the registered kernel. This keeps the divide example,
its test inputs and the MAX registration outside the library.

The direct client initially worked with the default tensor engine.
Graph supplied a different engine parameter. The binding and writer now
preserve each engine, layout and origin through the native tensor types.
Register arguments get local descriptors for the duration of encoding.
The tensor data stays in place.

**Trace.** A separate Nsight Systems run of the sum-only graph with
`Int32` and numerator 12 recorded nine groups of three launches on CUDA
stream 13. Each group ran the increment, `_fp_gpu._materialize._store`
and the reduction in order. No CUDA copy or synchronization occurred
between these launches. Nine host-to-device copies and nine device-to-host
copies carried test inputs and answers. The trace covers that graph,
device and version. It does not establish a speedup or a general fusion
policy.

**Result.** All 20 host checks, 16 native T4 checks and 104 tooling
tests passed. The clean MAX Graph run compiled eight models and verified
72 executions across `Int16` and `Int32`, two numerator values, two
output configurations and nine calls per model. A mismatched output dtype
failed at the kernel's compile-time constraint. A native mismatched extent
failed before changing a sentinel. The [validation record](gpu-compatibility-validation.json)
identifies the test log and the separate CUDA trace. This qualifies the
fixed-shape example on a T4 with the isolated MAX 26.8.0 lock. Dynamic
compaction and other GPU architectures remain outside this result.

### Phase 5. Generalize reduction and accumulator transport

After Phase 4, reuse the algebra's identity and combination. Require
`ParallelMonoid` to justify adjacent regrouping with every intermediate
defined. Keep permutation a separate question. Compose lossless
`_ReductionCodec` implementations for a scalar and a product. Compare
against the hand-written summary in `experiments/iterator-fusion/consumers_gpu.mojo`.
Retain a specialized encoding only with an explicit invariant and measured
benefit. The [shared-contract refactor](abstraction-refactors.md) separates
value encoding from its reduction binding.

**Exit.** Test identity padding, codec round trips, first-on-tie extrema,
a noncommutative associative operation and a multi-level reduction. Reject
overflowing partial sums and unsupported reassociation, including ordinary
floating-point addition without an appropriate contract. A new product
must leave traversal and reduction scheduling unchanged.

**Decision.** Use `_ParallelProduct` to combine the permissions of two
algebras on the same domain. `ProductMonoid` still owns identity, order
and combination. `_ProductCodec` binds that algebra to `_ProductWords`, which
concatenates two encodings and requires a common shuffle word. This constraint concerns transport.
The component values can have different types, as in the Boolean and
unsigned count test. A product with different word types fails to compile.
No product needs a separate reader, launch schedule or scratch allocator.

For the indexed experiment, `Inputs.view` bounds each input by `2^20`.
Every XOR fits in 23 signed bits, so every partial sum fits in `Int64`.
Selection retains its own `_ExactAddition` admission checks. These proofs
do not extend to arbitrary integer sums. A raising operation and an
ordinary floating-point monoid without an explicit witness still fail
parallel admission. The ordered fold retains its original answer.

The previous summary encoded both extrema as present exactly when count
was positive. Its six words saved two presence tags, but could not
represent a low and high field with independent absence. The composed
summary uses eight words per row, including two separate tags. At
1,048,576 positions the same 33,824 intermediate rows require
2,164,736 bytes instead of 1,623,552. First-on-tie extrema exercise
noncommutative ordered combination across warp boundaries.

Expanding five copies of the merge at compile time exceeded the 4 GiB
compiler limit for the nested product at `-O0`. A runtime loop over the
same five merge distances reduced the source probe's compiler peak to
1.89 GiB. The number of launches, adjacent operand order and identity
padding stayed the same.

**Cost.** On the T4, run the three `-O3` source binaries in shuffled
order per round (seed 4105), discard the first round and retain eleven.
The last workload XORs two identical ranges of length 1,048,576. This
stresses ties. `reduce_ns` includes plan checks, submission and completion
before readback. Each binary runs its smaller cases first.

| Experiment | Median | Interquartile range |
|---|---:|---:|
| Six correlated words, expanded merges (`p1device`) | 237 µs | 162–247 µs |
| Eight independent words, expanded merges (`p5device`) | 228 µs | 177–320 µs |
| Eight independent words, rolled merges (`p5final`) | 278 µs | 183–306 µs |

The final experiment was slower than the six-word baseline in nine
of eleven paired rounds (median ratio 1.22). Dispersion is substantial.
Keep the independent representation for general products. Preserve
the specialized baseline at `419e4e7` for the Phase 10 comparison.
Investigate whether word count or merge expansion explains the
difference before choosing a faster schedule. The expanded eight-word
variant fails the compiler memory gate at `-O0`.

**Result.** Against `419e4e7`, all 28 host checks, 20 device checks
and 104 tooling tests passed. The [record](gpu-compatibility-validation.json)
includes the individual timings, compiler, hardware and artifact digests.

## Stage B. Parallel algorithms and control flow

### Phase 6. Run independent sequential loops on a device

Use the operation and binding results of Phases 2–4. Audit `fp.control`'s
`_while` and `_for_step` and the shared `_indexed` driver. Run one ordered
`fori_loop` or `while_loop` per thread with a device-compatible, fixed
representation for the carry. Keep loop dependencies sequential. Document
termination requirements without introducing a silent iteration limit.

**Exit.** Compare zero trips, nonzero lower bounds, early termination and
different trip counts within a warp to host results. Check condition and
body order. Reject unsupported captures and effects. Inspect generated
code for a runtime loop whose size is independent of the trip count.

**Decision.** Keep the existing loop drivers. In `test_loop_mapping.mojo`
the shared lower bound is an encoded scalar. Each independent position
reads its upper bound from a tensor. The `_MappedBinding` operation calls
the public `fori_loop` or `while_loop` before `_enqueue_into` stores its
answer. Neither driver allocates per step. `_for_step` forwards the index
and moves the carry through `_indexed` with its default unroll of one.
`_while` borrows the state for each condition, including the last one,
then moves the state only on a true condition.

The caller must establish termination for every active position. There
is no implicit trip limit or promise of equal work within a warp. Here
the index increases to the input bound unless the checksum first becomes
divisible by eleven. A different workload needs its own termination
argument. The fixed-size scalar and pair carries stay local to the
thread. The mapping requires a non-raising callback. A typed raising step
is still valid in an ordinary host loop.

**Generated code.** Four `sm_75` PTX entries at `-O3` each contain one
conditional backward branch between the input load and output store.
The same entry handles reversed bounds, zero trips and a range of up to
1,028 steps. The [assembly record](gpu-compatibility-validation.json)
contains the command and four hashes. No custom MLIR lowering was needed.

**Result.** Starting at `7207b0d`, 24 host checks, 12 T4 checks and
104 tooling tests passed. For both `Int16` and `Int32`, all 129 positions
per call matched an independent imperative reference and the same host
loop across four lower bounds. The output guard remained intact.
Compilation rejected a typed raising callback and a host-only owner.
The native predicate captures the upper bound explicitly with `{upper}`.

### Phase 7. Batch independent computations

After Phase 6, give each input an explicit mapped axis or mark it shared,
as in [JAX `vmap`](https://docs.jax.dev/en/latest/_autosummary/jax.vmap.html).
Specify output axes and require equal mapped lengths. Start with one batch
axis over indexed views. Compose index transformations for different strides.
Use the same boundary for a pointwise operation and a recurrence. Preserve
the shortest-input rule of `zip_with` and ordered pulls of streams.

**Exit.** Compare each result with an outer host loop. Cover shared and
mapped operands, empty batches, a partial warp, noncontiguous reads and
per-item termination. Reject disagreeing lengths and overlapping writes
before execution. Verify the batch needs no host loop over kernel launches.

**Decision.** A mapped operand is an `_OnAxis` binding. Its `_Axis`
describes a positive-stride, half-open slice. The host checks the slice
and verifies its length against the batch, then asks the underlying
binding to validate the source prefix. The device composes the existing
`_Reindexed` view with the bound source. There is no staging copy.
`_ZipBinding` checks both operands before using `_ZipView`.
A shared scalar uses `_MappedBinding` and occupies one launch argument.
A stream has no independent index and cannot supply this binding.

Output position `i` writes logical slot `i * step` in the supplied
one-dimensional tensor. A positive compile-time step prevents duplicate
indices. Validation counts writable positions before launch. Physical
tensor positions must be distinct and output storage must be disjoint
from the inputs, as required by `_enqueue_into`. This cannot establish
alias freedom for arbitrary external tensor descriptors.

**Result.** Against `5b1b8f4`, all 24 host checks, 20 T4 checks and
104 tooling tests passed. `test_batch.mojo` verifies mixed `Int16`
and `Int32` inputs at strides two and three, shared and mapped lower
bounds, early termination and untouched gaps. A shorter or longer axis,
an invalid slice and a short output failed before writes. A zero output
step failed at compile time. Host tests retain the unmatched left pull
of `zip_with`. The [CUDA trace](gpu-compatibility-validation.json)
from a fresh source build on a second High-RAM T4 recorded exactly
15 launches. Each of three operations used one launch for each length
1, 31, 32, 33 and 129. Empty batches and rejected calls launched nothing.

### Phase 8. Compute associative prefixes

Build on Phases 5 and 7. Define inclusive and exclusive prefixes, identity,
direction and output position before choosing a schedule. Reuse ordered
combination, codecs and prefix storage in `WarpPlan`. Specify operand order
for reverse traversal with a noncommutative example. Keep the general
carry/output `fp.control.scan` and lazy `fp.iteration.scan_left` contracts
intact. Their arbitrary steps need no associativity and may have observable
effects.

**Exit.** Check every prefix against an ordered reference, including empty
and singleton inputs, tail lanes and multiple levels. Use bounded affine
composition to detect swapped operands. Test independent batches and
insufficient scratch. Verify the existing ordered scans retain early exit,
snapshot ownership, typed length and step errors, and drop order.

**Contract.** In a batch of length `n`, output slot `i` holds the
ordered combination of a half-open range. Empty ranges use the identity.
Each batch's answer is the combination of its whole input, including the
identity for an empty batch.

| Traversal | Inclusive | Exclusive |
|---|---|---|
| Forward | `[0, i + 1)` | `[0, i)` |
| Reverse | `[i, n)` | `[i + 1, n)` |

Suffixes retain input order. For example, with affine functions `a`,
`b` and `c` applied left to right, the inclusive reverse result at
position one applies `b` and then `c`. Swapping those operands would
change the result. A parallel witness must admit all adjacent groupings.

**Implementation.** `_prefix` uses the same `WarpPlan`, row transport,
identity and `_combine_words` as ordered reduction. A warp emits local
inclusive prefixes. The next level reads the last active lane of each
group. On the way down, each group combines with the preceding parent.
Only the final write shifts for an exclusive result. Each batch has a
separate scratch region and uses the second grid dimension. The executor
admits up to 65,535 batches and at most `2^30` total positions. A positive
workspace capacity still applies to the existing selection adapter.

A writer either stores the packed result at its input position or uses
the inclusive count to scatter a selected value. The selection adapter
retains its validation order, arithmetic bounds, no-read decisions and
typed output. The compiler needs the codec and conditional output types
restated at the kernel boundary. The host `scan` and `scan_left` drivers
retain their sequential contracts.

**Result.** Against `1823f7b`, 32 host checks, 32 T4 checks and 104
tooling tests passed. `test_prefix.mojo` checks affine composition modulo
251 for all four direction and inclusion combinations, three independent
batches and eleven lengths from zero through 1,025. It checks every
coefficient, every batch total, boundary sentinels and rejection of a
scratch buffer one word short. The existing selection, ordered product,
typed scan failure, ownership and origin cases also passed. See the
[run records](gpu-compatibility-validation.json) for the exact clients.

### Phase 9. Share segment boundaries and stable compaction

After Phase 8, use `tests/support/segments.mojo`, `_SelectionPlan`, the device workspace and
the [consecutive-run experiments](array-fusion.md#adjacent-pairs-and-consecutive-runs).
Specify how a head flag resets a segment and how a selected position receives
its output rank. Let reduction consume a mask directly when possible.
For compacted device results, start with a capacity-sized output and a
device-resident valid length. Only downstream consumers that respect the
length may read it. Keep dynamic Graph shapes a separate decision.

**Exit.** Check no matches, all matches, alternating flags, one long run
and segments crossing warp and block boundaries. Verify stable order, first
ties, no evaluation of rejected partial projections, untouched suffixes and
validation before writes. Feed the length to a second device operation
without reading it back to the host.

**Boundaries.** The first position starts a run. Every later position
compares its key with the immediately preceding key using `_same_run`.
Both the sparse `_RunHeads` reader and the new `_Flagged` reader delegate
to `_starts_run`. The segmented monoid summarizes an interval by a Boolean
and the aggregate since its most recent head. If the right interval
contains a head, its aggregate wins. Otherwise the two payloads combine
in input order. This rule works across any number of group boundaries.
The parallel witness requires the underlying operation to admit every
ordered partial aggregate. The pair codec can now carry that algebra
without changing the scheduler. Its Boolean leaf uses the other field's
word type.

**Stable compaction.** A match at input `i` writes slot `count[0..i] - 1`
with an inclusive count. Only a match can invoke the partial projection.
A reduction that needs only the masked sum reads the original source
directly. A downstream `_ValidPrefix` binding consumes the compacted
storage and the count on the producing stream. It returns an absent
value beyond the count without reading that slot. The producer must
establish that count and storage belong together, retain the owners
and keep both unchanged until completion. The binding checks descriptor
capacity. It cannot validate an arbitrary external device count on the
host without waiting.

The native client `experiments/native/compact.mojo` uses the Graph
example's guarded division. It covers rejected zero divisors, no matches,
all matches, alternating and periodic runs. A [CUDA trace](gpu-compatibility-validation.json)
records 24 consecutive scatter and consumer pairs on one stream, with
no intervening copy or synchronization. This is a fixed-capacity device
protocol. It makes no claim about dynamic Graph result shapes.

**Result.** Against `de5a774`, 24 host checks, 32 T4 checks and 104
tooling tests passed. `segment_prefixes.mojo` checks the position and
value of the first minimum at every prefix, including repeated keys,
a 4,097-element run and batches of up to 1,048,576 items. The sparse
head experiment, ownership tests, workspace guards, mismatched words
and both routes for masked results also passed.

### Phase 10. Measure fusion across operations

Use Phases 4–9 to compare a mapped product reduction, a masked compaction
and a batched recurrence followed by a reduction. First simplify the lazy
expression, then enumerate legal materialization points. Keep cost decisions
in the target backend. Compare a fused implementation with staged execution
and an equivalent built-in MAX graph where available. Include a shared
intermediate whose recomputation would be expensive.

**Exit.** Preserve read sets, branch guards, output order, alias rules and
validation even when a proof eliminates all reads. Report launches,
intermediate bytes, scratch, register pressure, spills and end-to-end time.
Keep the simpler path when the difference falls within measurement noise.
Record where a custom op prevents useful MAX optimization across its boundary.

#### Which intermediates to keep

**Decision.** First eliminate unnecessary work using the existing plan.
Keep its extent, domain, arithmetic and output checks even for a proven
empty selection. Preserve guards around partial projections. Only a
repeatable independent read with disjoint writes can be recomputed.
For a cheap single-use map, feed the binding directly to the consumer.
For an expensive shared recurrence, make materialization an explicit
backend choice. No measured crossover justifies a universal threshold.

The following measurements use the T4, MAX 26.8.0 and Mojo 1.3 `-O3`.
Run `tests/device/test_device_fusion.mojo` with arguments `262144 21`
and `129 21`. The input at `i` is `(37 * i) % 64`, in native `Int32`.
After a cold round, the client rotates the operation order and shuffles
the two paths within each pair (seed 379). It validates each result.
The product computes the sum and sum of squares after adding one.
Compaction keeps incremented values at least 32. The recurrence uses
the same counted loop as Phase 6, with lower bound one. The last case
sends it to both a masked sum and the product. Staging executes the loop
once. Direct execution repeats the loop for the two consumers.

Each cell with two measurements lists the direct path first, then the
staged path. Times are medians in microseconds for 262,144 inputs.
Completion includes submission and a stream wait. The last timing starts
before upload and ends when the result can be read on the host. It
excludes allocation, validation of returned values and buffer teardown.

| Operation | Submit | Complete | Through readback | Paired completion ratio (p10–p90) | Launches | Peak registers per thread |
|---|---:|---:|---:|---:|---:|---:|
| Product | 14.9 / 17.9 | 37.8 / 43.9 | 144.6 / 150.8 | 0.86 (0.85–0.87) | 4 / 5 | 26 / 26 |
| Compact | 26.3 / 28.0 | 52.3 / 56.7 | 259.8 / 262.0 | 0.92 (0.84–0.95) | 7 / 8 | 24 / 24 |
| Recurrence | 17.6 / 18.5 | 96.5 / 99.3 | 204.1 / 207.1 | 0.97 (0.93–0.99) | 4 / 5 | 22 / 20 |
| Shared recurrence | 29.0 / 30.3 | 181.7 / 129.0 | 306.2 / 253.0 | 1.41 (1.40–1.42) | 8 / 9 | 28 / 26 |

Direct execution avoids a 1,048,576-byte intermediate write and the
corresponding reads. The experiment reserves that buffer for both paths.
Scratch used by the product, compaction and masked reduction is 135,296,
2,164,800 and 67,648 bytes respectively. The shared case uses both
reduction workspaces. `ptxas -arch=sm_75 -v` reported zero spill loads
and stores for all 16 PTX entries. A separate Nsight Systems trace
provided the launch and register counts. At 129 items the shared
recurrence ratio was 1.01 (0.71–1.15). Keep the simpler direct path
when the measurements overlap this much.

**MAX boundary.** In the isolated Graph environment run
`python moments.py 262144 21`. The built-in product returned the same
two `Int64` values. Three kernels used up to 34 registers per thread.
The Python driver measured 182.4 µs to submit, 189.4 µs to completion
and 622.6 µs through readback. It returns two buffers and has a different
host boundary. The three numbers cannot isolate the cost of device
arithmetic. Internal MAX scratch and spills were not measured.
The Phase 4 trace shows the guarded custom operation separated the
built-in increment from the terminal sum. Neither neighbor fused across
that boundary. Dynamic compaction and the per-item conditional loop have
no equivalent Graph experiment here.

**Host controls.** The shared-layout `scripts/compare_iterators.py`
run at 262,144 items passed its audit over five shuffled rounds. Median
source `map_sum` times were 176.3 µs for the library and 173.2 µs for
the native loop. `filter_map_sum` measured 329.3 and 198.1 µs respectively.
That gap remains a host optimization opportunity. The
[measurements](gpu-compatibility-validation.json) include the package
results, cold and warm times, transfers, traces and checksums.

**Phase 5 control.** Cross the six-word and eight-word encodings with
rolled and expanded merges on the current executor. For the same
1,048,576-item tie case, shuffle the four builds across five rounds and
measure 21 warm repetitions per process. Median process times in
microseconds were 167.8 and 172.0 for rolled merges, 214.7 and 168.6
for expanded merges, in order of increasing width. Individual process
medians ranged from 132.4 to 272.7 µs. These runs did not reproduce a
consistent 22% penalty for independent fields or establish an advantage
for expanding the loop. Retain the rolled implementation that passed
the compiler budget, and account for its two extra words of storage.

**Result.** Against `c0d6ad8`, all 20 host checks, 12 T4 checks and
104 tooling tests passed. The timing clients are experiments. No public
API or automatic scheduling heuristic changed.

## Stage C. Data and effects

### Phase 11. Represent optional values, results and products

Use Phases 3 and 5 to test native `Optional`, `fp.data.Result` and product
values as local device values, launch operands and reduction payloads
separately. Prefer the native representation wherever it works. Introduce
an explicit tag and payload at a transport boundary only when necessary.
Preserve the exact error value. A per-element result does not authorize
running later callbacks after `collect_results` would stop.

**Exit.** Round-trip every branch, nested products and independent absent
fields. Never inspect an inactive payload or copy padding as data. Compare
the product codec from Phase 5 with a generic composition. Reject host
references and unsupported owning payloads before submission.

**Decision.** Keep `Optional[UInt32]` native for launch. The tested pair
and `Result[(UInt32, UInt32), UInt32]` are native lane values but do
not implement `DevicePassable`. Pass the former through `_LaunchPair`
and the latter through tagged words. `_OptionalWords` and `_ResultWords`
compose the existing payload codecs and copy only active words. Absent
and present zero remain distinct. The generic optional product replaces
the custom extrema encoding with the same eight-word layout.

**Result.** Against `c9827a3`, 24 host checks, 20 T4 checks and 104
tooling tests passed. Tests covered inactive sentinel data, independent
absent extrema, exact first errors across tile boundaries and rejection
of host owners including an optional reference-counted payload. Combining
independently stored results uses the ordered first-error policy. It
does not permit speculative calls in `collect_results`. These internal
codecs assume valid tags from their encoders.

### Phase 12. Compose storage layouts for structured data

After Phases 7 and 11, borrow the distinction between structure and leaves
from [JAX pytrees](https://docs.jax.dev/en/latest/pytrees.html). Derive field
order, leaf types, mapped axes and reconstruction from one description.
Adapt native interleaved records and separate field tensors through views.
Keep shape, stride, alignment, origins and ownership with each binding.
Represent supported Graph structures with explicit tensor inputs and outputs.

**Exit.** Run the same projection and batched reduction over both layouts
without changing the algorithms. Check reconstruction, mixed leaf types,
unequal extents, misalignment and aliasing. Measure transferred bytes and
temporary storage. Require an explicit conversion for any physical repacking.

**Decision.** The fixtures in `tests/device/test_record_fields.mojo`
derive both axes from one count
and an aligned start. `_PackedFields` takes a single immutable tensor of
unpadded records and uses a native `TileTensor.bitcast` for the second
view. Both fields have equal widths, compatible alignment and the same
origin. The start must be a whole record offset. `_Columns` takes two
descriptors with independent origins and potentially different widths.
`_ZipBinding` validates the axes and applies the reconstruction function.
Neither route infers alignment from an arbitrary byte pointer. Read-only
aliasing is intentional. Writes still require distinct disjoint storage.

**Storage.** The test reconstructs `(Int32, UInt32)` in registers and
computes `7 * signed + unsigned` in `Int64`. Every partial sum in each
33-item batch fits. For three batches the explicit copies specify 792
input bytes per layout, 792 bytes each for projections and prefixes
and 24 for totals. The prefix schedule needs 840 scratch bytes. No
repacking buffer is allocated by the view. Graph uses explicit columns
and returns projections and totals only. A caller starting with packed
data must split it explicitly for this graph.

**Verification.** Against `8abbc25`, all 20 host checks and 104 tooling
tests passed. In the isolated MAX lock, `python records.py --cpu` verified
the projection and batch totals with 792 input bytes and 816 output bytes.
The four `sm_75` builds and four expected width rejections passed after
removing redundant tensor moves in the rejection fixture. The
[record](gpu-compatibility-validation.json) separates cross-compilation
from GPU execution. After T4 capacity became available, the Phase 15
matrix passed all four native executions and all four width rejections.
The clean Graph run verified both tensor outputs on GPU 0.

### Phase 13. Evaluate matching and indexed algebraic data

After Phase 12, start with flat tagged alternatives and reuse `fp.matching`
clause order, guards and `Next`. Compare a native match with the shared
dispatch. Explore an explicitly indexed, immutable node table only for a
workload that benefits from it. Define root and child bounds, cycle policy,
sharing and traversal order before admitting a table. Keep `Node` ownership,
host addresses, memoization and reclamation on the host.

**Exit.** Verify only the selected branch reads its payload. Test guards,
`Next`, invalid tags at an external boundary and, for node tables, invalid
edges and shared children. Compare work and results with the host traversal.
Stop at flat matching if preserving shared evaluation needs disproportionate
storage or changes observable behavior. Document that limit.

**Decision.** Use the existing inline `fp.match` on stored `Result`
values, with `fp.when` for ordered guards. The native control matches
a union. The test puts overlapping guards on a successful value, checks
the fallback and compares both implementations to native host dispatch.
For 131 rows, the trace records one logical payload read per valid tag
and zero for negative and unknown tags. Invalid tags are rejected before
construction. The trace does not count speculative hardware loads.

`Next` requires a smaller `Node`. Flat matching correctly rejects it.
Host cases exercise the continuation and its short circuit. Keep traversal
and shared DAG memoization on the host. No workload here needs a device
node table, and independently expanding each path would repeat shared
work. No table or new dispatcher was introduced.

**Verification.** The Phase 12 library passed 32 host checks and 104
tooling tests. All four `sm_75` builds contain two kernel entries.
In the Phase 15 T4 matrix, all four executions agreed on the selected
payloads for 52 valid tags and zero logical reads for 79 invalid tags.
The existing host `match_inline_next` diagnostic remains required.

### Phase 14. Tie asynchronous submission to host resources

Use the lifetime rules from Phase 3 and workloads from Phases 9–12.
Keep `IO`, `Resource` and cancellation in the host runtime. Model ownership
from validation through enqueue, device completion and final release.
Cancellation after submission may stop a waiter while work remains queued.
Retain input, output and scratch owners until completion is established.
Use MAX's completion mechanism and preserve Graph ownership of its stream.

**Exit.** Exercise cancellation before and after enqueue, failed submission,
partial submission of multiple kernels, device failure and concurrent
waiters. Check exactly-once release, no premature workspace reuse, typed
failure propagation and progress of unrelated host fibers. If safe
completion cannot be established, keep an explicit wait boundary.

**Decision.** Keep an explicit wait. The shared host implementation in
`fp.effects._submission` borrows the caller's job for the duration of
`submit_and_wait`. Native `Resource` validation acquires the borrow
without enqueueing. Its masked release attempts completion once even if
the body was canceled, submitted nothing or submitted a prefix. `IO`
preserves exact submission and wait errors in order. The caller still
owns all storage. A failed wait is insufficient evidence to reuse or
free it. Resolve completion separately before releasing the owner.
No automatic reclamation or cancellation of GPU work is implied.

The experiment returns a `SubmissionReport` with the exact typed outcome
and independent completion knowledge. Validation rejection or cancellation
before acquisition leaves it `unsubmitted`. Acquiring the protected scope
makes it `unconfirmed`, including an attempt that fails after queuing a
prefix. Only a successful native wait makes it `completed`.
`quiescent()` concerns work from this scope. It makes no claim about work
that a caller previously queued on the same stream. After an inconclusive
wait the caller retains the owners until it establishes completion.
One native `ArcPointer` cell records the state across acquisition and release.
Only the synchronous host run accesses that cell. This adds one allocation per
submission scope and avoids sharing a mutable origin across resource callbacks.

`submission_host.mojo` injects validation, submission, partial submission
and wait failures. A blocked owner retains its workspace while an unrelated
fiber progresses, a waiter cancels and two others await the same
`Deferred`. The owner is destroyed once. Blocking a cooperative executor
can still stall unrelated work. Use a dedicated host thread for a
blocking wait. Graph owns its stream and does not use this adapter.

**Verification.** With the same library as `4f41d37`, 24 host checks
and 104 tooling tests passed. All four `sm_75` builds of
`submission_gpu.mojo` passed. The native test queued a 1,025-item prefix,
requested cancellation or rejected a second operation, synchronized
and checked reuse. All four executions passed on the T4 in Phase 15.
Device failure was simulated on the host only.

### Phase 15. Review architecture, performance and public contracts

Review the evidence from Phases 1–14. Trace each workload from its public
or experimental entry point through simplification, validation, execution
and release. Remove duplicate paths. Demonstrate a new operation, a new
element representation and a new storage layout by changing only their
owners. Recheck that ordinary `fp` has no transitive MAX dependency.

**Exit.** Publish a support table per operation, environment, dtype domain,
layout and effect contract. Include rejected cases, measured limits, retained
experiments and the exact revisions tested. Repeat the Graph integration
from a clean environment. Review which private mechanisms should remain
private. Present public proposals with ownership, inference, error and
migration examples for approval. Keep release qualification a separate
decision with its own frozen inputs.

#### Support and ownership review

This table describes tested cases. A T4 entry means native MAX 26.8.0
on the High-RAM Tesla T4 with Mojo 1.3.0 (`421b1046`). Graph entries
require the separate full MAX lock. The ordinary host package has no
MAX dependency. The current public submissions and experimental boundaries
are documented in [portable indexed execution](gpu-execution.md).

| Workload | Target and representation | Work, validation and ownership |
|---|---|---|
| Ordered `Iter` and effectful folds | Host, generic elements including move-only values and streams | Pull in source order. Preserve first error, short circuit and destruction order. No speculative reads. |
| Guarded map | Scalar CPU, SIMD, T4 and custom Graph op. Rank-one `Int16` and `Int32` tensors, scalar capture | Compose the predicate and projection, guard the division and validate matching extents. The caller or Graph supplies distinct output and the stream. |
| Mask, compact and consume | T4, signed and unsigned 8-, 16- and 32-bit tensors. Compaction also covers `Float32`, `UInt64` and `Int` | Keep the selection plan's checks even for a proven empty result. Scan ranks, scatter in order and guard downstream reads by the live count. Caller retains the workspace through completion. |
| Product and extrema reduction | T4 independent inputs, common word type. Built-in Graph control for two `Int64` moments | Require a parallel witness, total combination and bounded partial sums. Reject mixed shuffle words and unproved floating sums. Preserve first ties. |
| Counted and conditional loops | T4, `Int16` and `Int32` bounds, scalar or pair carry | Run the sequential loop per independent index. A caller proves termination. Raising or dependent iterations stay ordered on the host. |
| Batch and prefix | T4, positive-stride inputs, tested modular affine `UInt32` pairs and bounded `Int64` totals | Validate equal mapped lengths before pairing. Preserve order for forward, reverse, inclusive and exclusive scans. Empty batches get the identity. |
| Segmented prefix | T4, head flag and common-word product on adjacent runs | Derive heads before ordered merging. Reset at each run, including at warp boundaries. This does not group nonadjacent equal keys. |
| Optional and stored results | T4, `UInt32` leaves, nested products and same-word errors | Keep local values native. Transport only active fields across the boundaries in Phase 11. No parallel collection of effectful callbacks. |
| Record projection and totals | T4 packed or separate `Int32` and `UInt32` fields. Built-in Graph on CPU and T4 with columns | Derive axes at binding, reconstruct locally and use the same projection and batch consumer. Require explicit physical conversion for Graph. |
| Flat matching | Host and T4, two `Int32` alternatives | Reject invalid tags before reading payloads. Try guarded clauses in order. Keep `Node`, `Next` and DAG traversal on the host. |
| Submission | Linux host with a caller-owned T4 stream and bounded `Int64` prefix | Validate before entering the body. Wait once on exit, including partial submissions. Do not recycle on an inconclusive wait. Graph retains control of its own stream. |

The ordinary import boundary, logical selection rules and executor
dependencies are checked in `tests/tooling/test_module_layers.py`.
The three extension examples change only their owners. `Divide` adds
an operation to the Graph client. `_OptionalWords` changes payload
representation without changing the warp merge. `_RecordLayout`
changes storage access without editing projection or scan. The audit
also moved `_SumCodec` from selection to `_reduction`. Record batches,
the submission experiment and selection now share the same exact-sum
witness. Each consumer remains responsible for proving its bound.

**Measured limits.** Keep the 32-lane assumption and `1 << 30` position
limit in the warp executors. Independent scans use 1–65,535 batches
within the same total limit. Selection workspaces require a positive
capacity. Consider explicit materialization for expensive shared work and
retain the direct path when timings overlap. See the
[paired measurements](#which-intermediates-to-keep) for sizes and
dispersion. The host filtered-map gap remains open.

#### Final verification

The [validation record](gpu-compatibility-validation.json) identifies
the implementation revisions, Git trees, clients, package hashes and
local archives. The final library tree is `e51c65597091a3e5fb2e8f7de13c6ae3018fcb80`
under `src/`, based on `bebf64f`. Each Colab host had 51 GiB of RAM.
The final checks used source and package imports at O0 and O3. All 40
host checks and 64 T4 checks passed, including eight and 24 expected
rejections respectively. Both produced the same `fp.mojoc`. Another
28 cross-compilation checks targeted `sm_75` without running kernels.

The first tooling run misplaced an existing import assertion inside a
new test. The isolated retry also needed its temporary directory created.
After restoring the assertion to its original test, the clean run passed
all 105 tooling tests. The recorded `p15tools.log` supersedes the earlier
tooling result in the CPU archive. The Mojo sources were unchanged.

Fresh full MAX environments built the three packages with warnings as
errors. The T4 repeated all 72 guarded executions and the expected type
rejection, then passed three built-in moments calls and the columnar
record graph. The CPU ran the record graph independently. To repeat
these controls, follow the [Graph build](#reproduce-the-max-graph-client)
and run `pixi run --locked python moments.py 129 2` and
`pixi run --locked python records.py` in `experiments/max-graph`.
Pass `--cpu` to `records.py` for the host control.

Across all phases the archived matrices contain 568 executions and 408
expected rejections, with repeated clients across revisions. These counts
exclude compile-only runs, tooling and Graph checks. They describe the
plan's targeted checks and provide no release qualification.

#### Decisions requiring separate approval

1. **A native enqueue API.** A possible call is
   `enqueue_into(ctx, source, operation, output)`. Infer element type,
   layout and origins from native operands. Require a total operation
   with a compatible output type. Reject a short output before enqueue.
   The caller owns disjoint writes and keeps all buffers alive through
   explicit completion, including after partial failure. Existing host
   pipelines would keep working unchanged. Opt in by binding independent
   storage and supplying an output and context.
2. **An ordered parallel prefix API.** A possible call is
   `enqueue_prefix[policy](ctx, source, workspace, output)`. Infer the
   input type from the source. Select the algebra and arithmetic policy
   explicitly. Reject an unsupported algebra during compilation and
   insufficient scratch before launch. Users would migrate only
   associative, independent scans with a valid partial-result domain.
   General `scan` would retain its sequential carry and error contract.

Keep launch encoding, axes, transport codecs, plan internals and the
resource experiment private. Keep the Graph extension as a reference
client until a workload warrants a maintained operation. The later
[execution plan](gpu-execution.md) records the approved public surface.
Release qualification requires a separate freeze.

## Verification and progress

After each phase, update the status above and add a short result under
that phase. Record the revision, decision, owners changed, tests and
counterexamples, target versions, evidence location and unresolved limits.
Distinguish a verified result, a documented decision to defer, and a
blocked test. Independent work may proceed while Graph is blocked. A
blocked check cannot count toward a compatibility claim.

- Use locked stable Mojo. Run Linux x86-64 Mojo builds and executions
  on Google Colab with `--high-mem` and at least 40 GiB of verified host
  memory. Use a High-RAM CPU for host work and a High-RAM T4 for device work.
  Keep the current 32-lane assumption and `WarpPlan` limit of `1 << 30`
  positions local to their executors. Handle empty inputs at the owning
  boundary. Preserve the workspace's positive-size requirement.
- Run affected source and packaged clients at `-O0` and `-O3` with warnings
  as errors. Include runtime, ownership, origin and diagnostic cases, device
  rejections, module dependency tests and strict documentation checks.
  Follow the [verification gates](../contributing/development.md#verification-gates)
  without relaxing assertions, stack limits or timeouts. Record Graph
  packaging and execution separately for each supported configuration.
- Reuse `scripts/compare_iterators.py` and the existing GPU experiments.
  Shuffle paired runs, compare absolute latency and native-loop ratios,
  and inspect generated code for regressions sensitive to placement.
  Separate cold build and load, warm submission, completed device time,
  transfers and end-to-end latency. Follow the [JAX timing guidance](https://docs.jax.dev/en/latest/async_dispatch.html)
  and wait for completion when measuring execution. Record hardware,
  input distributions, sizes, repetitions and dispersion. Estimate
  multi-hour runs before starting them.
- Obtain design agreement before prototyping and separate approval for
  public signatures or behavior changes. Keep this page and its linked
  evidence current as each decision is made.
