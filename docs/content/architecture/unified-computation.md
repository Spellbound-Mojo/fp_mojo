# Unified computation and backend selection plan

Write a lazy computation once. Use the **same expression, callbacks and
terminal** when its inputs live in a host span or a MAX tensor. FP simplifies
the job and chooses a legal execution path. Mojo provides native CPU
operations. MAX owns physical GPU execution, including kernel fusion.

This is an implementation plan starting at `94c9b73`. The
[current array API](../reference/arrays.md) and
[MAX integration contract](max-integration.md) remain in force. Review the
proposed public signatures and any observable behavior changes before
implementing them.

## First job to qualify

Use the computation in `tests/device/test_expressions.mojo`. Take every
other element of the left input, shift it, subtract a shorter right input,
then keep the positive differences. Count the matches or compact the
quotients of a captured numerator divided by those differences.

For differences of `[3, 0, -2, 5]` and a numerator of `60`, counting
returns `2` without dividing. Compaction writes `[20, 12]` in that order,
leaves the destination suffix untouched and never divides by zero.

Put that computation in **one generic Mojo function** shared by the host
and device tests. Only input binding, destination, execution resources and
completion may differ. The body must contain no target branches, launch
builders, device imports, lane widths, storage codecs or workspace plumbing.
Use a second, contiguous input case to exercise SIMD independently of
strided access. Verify which path ran. Equal results alone cannot distinguish
a working backend from a scalar fallback.

## Boundaries to preserve

| Owner | Responsibility |
|---|---|
| FP logical computation | Typed values, captures, origins, domains, demand, guards, order, algebraic permissions and requested results |
| FP selection policy | Eligibility, placement and estimated cost of completing the requested job |
| Native Mojo and CPU adapters | Scalar and SIMD operations, native iteration and host storage |
| Optional MAX integration | Bind operands, validate existing storage obligations and lower supported operations to MAX |
| MAX | Tensor layouts, device memory, streams, native traversal, collectives, physical scheduling and kernel fusion |
| Host effects | Acquisition, submission, cancellation, completion, typed failures and release |

Keep ordinary `fp` imports independent of MAX. Retain native origins and
receiver modes throughout the job. A stored computation may own captures
that immediate submission only borrows. Preserve that distinction at the
binding boundary. A shared, non-raising callback can still mutate external
state. Only explicitly independent computations permit skipped or repeated
reads.

Keep consuming iterators ordered. Exact length does not permit replay or
speculative pulls. Preserve short circuit, first failure and destruction
order. A pure finite loop may still execute locally within one GPU thread.
Keep IO, structured concurrency, recursive ownership and general memoized
traversal on the host.

## Unified selection policy

Define one decision procedure for the entire job. Separate compile-time
capabilities from runtime facts so a host-only build never has to instantiate
an unavailable device implementation.

1. **Validate the contract.** Check domains, extents, arithmetic bounds,
   destination capacity and aliasing as required by the operation. Preserve
   validation order even when a proof determines the answer.
2. **Simplify demand.** Use facts about this exact view to remove unnecessary
   reads and projections. Retain required writes. A known zero count, an
   empty compaction and a positional scan of zeroes have different outputs.
3. **Exclude illegal executions.** Check purity, repeatability, effects,
   operand order, intermediate numeric ranges, capture encoding, layout,
   target support and available storage. Distinguish adjacent regrouping
   from arbitrary permutation. Only consider placements compatible with
   the requested destination and completion contract.
4. **Compare eligible executions.** Account for input and result residency,
   bytes transferred, launch and synchronization costs, useful work, stride,
   reuse and temporary storage. Compare the cost through the requested
   result. Keep device-resident continuations on the device when possible.
   Use measurements by target and operation class. Avoid a universal size
   threshold or a rule keyed to a benchmark.
5. **Choose before submission.** With insufficient evidence, prefer an
   eligible path that preserves residency and avoids extra transfers. Use
   the existing CPU pack policy for eligible host work. Report an unavailable
   required target before execution. Never replay a partially submitted job
   on another backend. Preserve the existing completion and lifetime rules.

Test the decision separately from execution using controlled capabilities
and costs. Record the eligible paths, rejection reasons and choice in tests.
Changing a cost estimate must never admit an illegal execution.

| Case | Required decision |
|---|---|
| Known count from valid bounds | Skip input traversal and projection after required validation |
| Contiguous host input, supported lanes, no accelerator | Compare scalar and SIMD using the native target width |
| Partial projection with rejected positions | Exclude speculative projection even when vector execution is cheaper |
| Device input and a device consumer | Include the cost of both transfers if host execution is allowed |
| Noncommutative associative combine | Permit adjacent regrouping and reject permutation |
| Dependent carry with independent rows | Keep each row ordered and consider parallel execution across rows |
| No legal placement or failed completion | Preserve the declared failure channel and retain any outstanding owners |

## Implementation sequence

### 1. Share the indexed expression

Trace `fp.arrays.Indexed` and `fp_gpu.TensorExpr` through their consumers.
Reuse `_IndexedView`, `_Pointwise`, `_ZipView`, `_Reindexed` and the shared
callable machinery. Separate the typed operations from span or tensor
binding. Move the early `_CPU` choice out of logical selection construction.
Keep native launch encoding inside the optional adapter.

**Acceptance.** One function describes slice, type-changing map, shorter
zip and guarded selection for both bindings. Construction performs no reads
or launches. Test borrowed origins, owned captures, observable copies,
invalid bounds and unsupported effects.

#### Implemented in the working tree

`fp.arrays.Expression` supplies one construction interface. The
[generic job](../reference/arrays.md#one-job-over-spans-and-tensors)
takes two typed bindings. Each transformation preserves the concrete
type of its result. The bindings adapt the existing `Indexed` and
`TensorExpr` operations, including checked slice bounds, pair construction
and the shorter zip. Mojo 1.3 cannot express the matching `where` clauses
on trait methods. Each binding checks the common callable constraints when
the job is specialized.

Span selection retains the guarded positions. The synchronous consumer
borrows them and chooses the CPU strategy at `count` or `compact`. Tensor
selection retains the descriptor and two native launch operands. The
adapter invokes the existing MAX submission path. A stored stage may be
rebuilt from a borrowed operand only when its copy and destruction are
unobservable. Shorter-lived immediate submissions keep their original
borrowing contract. The choice of storage is explicit in this pass.
Terminal descriptions are shared in the next pass.

On December 29, 2026, the working tree based on `94c9b73` passed the
shared job on Linux x86-64 spans and on M2 Max spans and tensors with
Mojo 1.3.0 and MAX 26.8.0. The Mac ran the tensor job at O0 and O3 from
both source and precompiled packages. Checks cover the device count,
stable output, sentinel suffixes and comparison with scalar arithmetic.
Linux cross-compiled the same client for `nvidia:sm_75`. These results
do not establish NVIDIA execution of the new job, automatic placement
or kernel fusion. See the [Metal checks](../contributing/development.md#checking-a-gpu-target)
for an independent limitation on plain function composition.

### 2. Share terminal descriptions

Start with count, stable compaction and dense materialization. Then cover
reduction, inclusive and exclusive prefix, and ordered carry with emission.
Share logical result shapes and validation through existing query, selection,
algebra and scan owners. Keep synchronous return and queued completion
distinct at execution. Check zero-length behavior explicitly. Today host
selection accepts empty input while device compaction requires positive
length. Review the unified behavior before exposing it.

**Acceptance.** Run the first job against an independent scalar reference.
Check empty and unequal inputs, stable order, rejected divisors, output
suffixes, short buffers and the device-resident count. Compare every prefix,
emission and final carry in both directions.

#### Implementation

[Six result descriptions](../reference/arrays.md#shared-terminals) carry
the result shape and algebra independently of the storage. `run` and
`enqueue` retain synchronous and queued completion respectively. The
device count reuses rank contributions and ordered reduction. A count can
borrow compaction storage without running scatter. The shared empty case
validates storage and queues a bounded zero. Existing positive-length
submission remains available unchanged.

The M2 Max scan check caught an O0 write that left the first sentinel
untouched. Keeping the output in its native device address space through
the stored recurrence fixed the emission. The same address-space decision
now covers stored input and output descriptors. Both shared clients pass
from source and packages at O0 and O3 on Metal. The larger internal
`test_selection_workspace` passed at O3. Apple’s `air-lld` crashed at
O0, including on the previous revision and on an isolated capped rule.
The [launch review](#7-retire-redundant-gpu-execution) resolves this O0 failure.

### 3. Simplify logical plans once

Reuse `_IntFacts`, `_Membership`, `_SelectionPlan`, the count policy and
`_Evaluation`. Propagate bounds, order and uniqueness only through operations
that prove them. Invalidate facts across unknown callbacks or changed inputs.
Describe reuse and required values without specifying GPU kernel boundaries.

**Acceptance.** Compare simplified and unsimplified results. Check read,
projection and write counts for known answers, sparse selections, expensive
shared work and one-use intermediates. Preserve failures on invalid storage.

#### Implementation

`_Membership` can count the intersection of a test interval with a fully
populated integer domain, including its complement. Distinct elements and
an enclosing interval with exactly as many possible integers as positions
prove coverage. Neither order nor a scan is needed. A loose bound or lost
uniqueness disables that proof. Arbitrary maps drop evidence. Indexed
subsequences keep only the evidence that their positions justify.

`Above` and `AtLeast` reuse the existing lane comparisons and their tests.
Device inputs retain only facts justified by their dtype at each submission.
A known count writes one device word after validation. Empty compaction
skips all projections. Nonempty compaction still reads matching values.
The existing `_Evaluation` contract stages expensive repeated expressions
in caller storage and leaves single-use or cheap expressions lazy.
The M2 Max checks cover scratch and output sentinels for both decisions
at O0 and O3 through both import routes.

### 4. Lower supported work to MAX

For each operation, compare the pinned native MAX contract with the logical
one. Prefer standard operations visible to MAX Graph when equivalent. Use
native callbacks for compatible opaque Mojo functions. Keep the
[Graph experiment](gpu-execution.md#6-max-graph-adapters) separate from
ordinary Mojo imports. Document where a custom operation limits graph
visibility. Leave fusion decisions to MAX.

**Acceptance.** Exercise a chain of standard operations and a guarded
callback on real hardware. Inspect the lowering and compare against native
MAX and scalar references. Check placement and intermediate transfers.
Do not infer fusion from matching output or assume a fixed kernel count.

#### Implementation

In the isolated Graph experiment, `guarded` now emits standard MAX
comparisons, selection and integer floor division. This is possible for
the documented positive-numerator expression because a rejected input
can be replaced with one **before** division, followed by a zero result.
Selecting between the original division and zero could evaluate division
by zero. There is no such rewrite for an arbitrary callback.

`check.py --cpu` in the experiment’s locked environment ran eight
configurations, each with nine dynamic lengths, on Linux. The check
also builds a GPU graph and inspects its pre-optimization form. The first
select precedes division and inputs, constants and results stay on the
requested device. No custom projection or intermediate transfer appears.
Supplying the kernel extension on a GPU also runs `guarded_callback`
as a control. Its interior remains opaque to Graph, as does the ordered
recurrence in `composed.py`.

The native guarded traversal and the widened composition ran on M2 Max
at both optimization levels and with both import routes. Linux built
the native T4 clients. The accelerator Graph itself has only been
inspected in this pass. These checks establish no fusion or kernel count.

### 5. Extend scalar and SIMD coverage

Reuse native loads, lane operations, pack selection and scalar tails.
Retain contiguous access through transformations when it can be proven.
Check which terminals admit packed membership, projection and accumulation
separately. A partial projection must stay guarded on mixed packs and tails.

**Acceptance.** Compare forced eligible paths with the scalar reference
around vector boundaries, including widening, striding and partial packs.
Check generated code for representative packed operations and measure
completed host work on each tested CPU architecture.

#### Implementation

The host checks the actual stride through nested slices and maps before
a full load. Reverse, non-unit and unchecked gather positions have no
such permission. An independent scalar map can process each real lane in
a complete pack. Tails read only live elements. Dense scalar output reuses
the lane writer. Compaction can pack the membership test and still guard
the projection on mixed masks. Dependent carries remain ordered.

`experiments/iterator-fusion/bench_array_packs.mojo` measured the following
O3 medians over three sets of 256 completed writes into a reused list.
Each write widens 131,071 adjacent Int16 values to Int32 and adds an
offset. The first source value is skipped. The probe checks the result
and the untouched suffix.

| CPU | Scalar path | Automatic | Observed instructions |
|---|---:|---:|---|
| Ryzen 9 9950X3D | 31.94 µs | 4.55 µs | `vpmovsxwd`, `vpaddd` |
| M2 Max | 53.36 µs | 10.21 µs | `saddw.4s` |

These local timings cover that particular working set. They do not
determine a general placement threshold. The read instrumentation also
checks the chosen widths on stride-two and unaligned inputs.

### 6. Connect the selection policy

Use the decision procedure above for the shared terminals. Reuse existing
algorithm and pack preferences within their valid domains. Bind only the
selected execution resources. Keep test controls separate from the public
API. Review any implicit allocation, transfer, blocking or fallback behavior.

**Acceptance.** Exercise the policy with and without MAX, with host and
device destinations, and with single and repeated consumers. Compare
automatic choices with eligible forced executions. Measure transfer,
submission, execution and synchronization separately and report end-to-end
time. Keep performance measurements separate from correctness assertions.

#### Implementation

`_Placement` first intersects the typed capabilities with input and output
residence and the completion contract. Synchronous host consumers reuse
the indexed count preference and pack cost policy. Queued tensor consumers
require an accelerator. Neither entry point authorizes a transfer or a
wait. The current host and device bindings each permit a single residence.
For an explicitly mobile job the policy can compare two supplied estimates,
counting transfer in each direction, repeated work and completion. The
controlled-cost tests cover this case. No public entry point moves a job
between memories on the basis of those estimates.

The M2 Max probe `experiments/max-graph/placement.mojo` uses 65,537
Int32 inputs and Int64 outputs, with a guarded division and a shift.
Medians over three groups of 32 calls at O3, in µs per operation, were
163.72 for a completed upload, 19.38 for submission, 12.31 for the final
wait amortized over the queued group, 31.69 for completed resident work,
165.81 for a completed download and 109.09 for an idle synchronization.
A separately measured upload, compute, download and wait took 171.00 µs
together. The standalone transfers each include their own wait, so these
figures are not additive. Device execution can overlap submission.
The native timing interface brackets work with synchronization and a
host clock. These measurements do not isolate GPU-only execution time.

### 7. Retire redundant GPU execution

Revisit the five explicit launches in `_materialize`, `_indexed_reduction`,
`_prefix` and `_scan`, along with `_collectives`, level planning and
selection scatter. Use the [MAX delegation results](max-delegation.md)
to check earlier constraints. For each path, identify a native replacement
or document the precise semantic gap. Review any change to observable
scratch writes, ordering, typed failures or capture lifetimes separately.
Keep existing clients working while migrating them.

**Acceptance.** Account for every remaining launch and migrate all consumers
before removing a path. Recheck intermediate rows, guarded projections,
device counts, alias rejection and memory limits. Compare compilation time,
binary size, workspace and completed execution with the baseline.

#### Implementation

The five launch sites from the [delegation inventory](max-delegation.md#1-launch-inventory)
still have callers. The accepted paths now use more MAX operations.

| Site | Native route and remaining constraint |
|---|---|
| `_store` | Bounded copies or MAX elementwise, now including native two-lane SIMD operands. An arbitrary encoder or noncopyable device value requires the encoded launch. |
| `_reduce_groups` | MAX rowwise handles permitted sums on supported platforms. Stored levels can use it even after an encoded leaf. Ordered products, adjacent-only laws and the Metal issue below retain warp collectives. |
| `_local_prefixes` | MAX warp prefixes implement scalar sums. The public result includes ordered inclusive summaries and totals in caller storage. Generic products need ordered joins of all their words. |
| `_distribute` | All dense writes now use MAX elementwise with scratch alone. A guarded scatter still needs the original operands for projection. Only captures requiring native encoding need an explicit launch. |
| `_scan_batches` | MAX elementwise handles independent rows with value captures. Ordered carry and emission over encoded inputs or seeds still need the encoded launch. |

Level offsets and required capacities belong to the observable workspace
contract. No replacement may permute values under an adjacent-only law,
read a rejected divisor or drop an intermediate row.

With the pinned tools, Apple’s AIR reader reported a call type mismatch in
the O0 MAX rowwise kernels. The macOS host now selects MAX warp collectives
for these sums. The previously failing workspace and shared expression,
along with bound sources, prefix and ordered reduction, passed on M2 Max
at O0 and O3 from both source and packages. Linux passed 144 checks
including T4 cross-builds, host controls and compiler rejections.

The separate `scan_native.mojo` experiment intermittently exited with
signal 11 under `mojo run` at O0 on the M2 Max. Running standalone O0
executables from `mojo build` passed ten times per import route, including
short-output rejection. The cause of the runner failure is unresolved.

For the placement probe, alternating two builds per version on the Mac
gave 1.95 s and 117,968 bytes before this change, then 1.89 s and 119,536
bytes after it. Both used the same input and output and no FP scratch.
Across 12 groups of 32 operations per version, median completed resident
times were 41.42 and 37.02 µs. Round trips were 185.58 and 189.14 µs.
Variability and the different directions of those measurements preclude
a general speedup claim.

### 8. Qualify additional pure computations

Extend direct device coverage for flat matching, structured values and
pure algebra. Evaluate fixed-size Reader, State and Writer computations
using their existing implementations. Keep immutable indexed DAGs a
separate experiment until their contract and measured benefit justify
promotion.

**Acceptance.** Identify the exact supported specializations, captures and
targets. Pair each new device case with a host reference and relevant
rejection tests. Keep resource and asynchronous lifecycle tests on the host.

#### Implementation

The [fixed-size client](../reference/arrays.md#fixed-size-local-computations)
uses the existing `Reader[Int32]` with `ask` and `map`, `State[Int32]`
with `modify`, and `Writer[SIMDSumMonoid[.int32, 1]]` with `map2`.
Only a scalar offset is captured. Each invocation constructs its own
values and returns two pairs. `Dense()` delegates structured output to
the existing MAX row writer. Three offsets and 131 input positions exercise
all four words, with an independent arithmetic reference, a sentinel,
short-buffer rejection and a compiler rejection for a scalar codec.

On December 29, 2026, Linux x86-64 and Apple silicon ran the host control.
The M2 Max executed the tensor job from source and packages at O0 and O3
using Mojo 1.3.0 and MAX 26.8.0. Linux compiled it for `nvidia:sm_75`.
The separate guarded `fp.match` client on `Result[Int32, Int32]` passed
at O3 on Metal. Apple’s linker crashed at O0 with the two guarded clauses.
This specialization is outside the verified O0 set. The CUDA builds do
not establish hardware execution.

This coverage does not extend to arbitrary closures, IO, resource scopes,
scheduling, cancellation, recursive matching or general memoization.
Keep structured concurrency and async lifetimes on the host. Immutable
indexed DAGs remain in the separate experiment.

## Verification and review

Run targeted checks during each pass. Before claiming support, repeat the
affected source and precompiled imports at O0 and O3 with warnings as errors.
Use the [development gates](../contributing/development.md) and
[device matrix](max-integration.md#8-qualification). Check MAX Graph with
its separate lock when lowering changes. Report host execution, accelerator
cross-compilation, actual device execution and expected rejections separately.
Record the revision, toolchain, target, input residency and any skipped cases.

The first design review covers the common expression and terminal signatures,
how callers bind resources, and which transfers and waits they authorize.
Keep the existing public entry points available during migration. Update this
page with decisions and evidence as each pass lands.
