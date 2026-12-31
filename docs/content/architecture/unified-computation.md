# Unified computation and backend selection plan

Write a lazy computation once. Use the **same expression, callbacks and
terminal** when its inputs live in a host span or a MAX tensor. FP simplifies
the job and chooses a legal execution path. Mojo provides native CPU
operations. MAX owns physical GPU execution, including kernel fusion.

**All backends must support [Python-free execution](principles.md#python-free-execution).**

## Execution follows the inputs

Starting at `47bf085`, **residency determines placement**. A logical job
contains operations, bounds and the requested result. Changing a vector's
length, a timing sample or the availability of a faster accelerator cannot
move it. Simplify and validate the request before evaluating any element.
A known count can avoid reading values. It cannot waive input validation.

| Inputs | Execution and ownership |
|---|---|
| Native lists and spans | Borrow for the call. Produce host values. Choose a legal scalar or SIMD traversal locally. |
| NuMax tensors and views | Follow the input context. All array operands and destinations must be on the host or share one accelerator context. A scalar argument follows the array. |
| Native MAX device buffers and tiles | Submit on an explicit stream. Keep the executor, inputs and any borrowed destinations alive through completion, including after an enqueue error. |

An array result stays with its inputs. Crossing the boundary takes an
explicit upload or read. A scalar terminal can document a completion wait.
Unsupported operations fail on the selected device. FP never retries a
failed submission on another backend. The optional numerical package
delegates array traversal to NuMax. MAX owns device execution. Tooling can
measure completed jobs independently of the library.

### Minimize the numerical traits, passes 165–172

At `b0de2ce`, the optional package uses three private traits. `_Branch`
identifies an input and applies its unary maps. `_Numerical` declares
the methods on the ordinary FP plan. `_Host` specializes a numerical
job for lists and spans. The first two overlap in how they build a
binary operation. The last one repeats some host storage adaptation.

Use a trait only where a caller needs to work with different concrete
types through the same contract. Keep numerical operations open over
NuMax `FloatLike`. Use `TensorLike` for storage wherever the public
NuMax operation accepts it. Keep the optional dependency in `fp_numax`.

| Capability | Consumers and constraints |
|---|---|
| Transform one operand | A bare input and a mapped input can participate in a zip. Each retains its original position. Only the first can run alone. |
| Specialize a job | A unary map, a zip and a scalar binding must produce ordinary FP plans on host data. A zip consumes two inputs. A bound scalar retains its exact type. |
| Traverse tensors | NuMax owns width, traversal and reduction. Allocating a unary result can queue GPU work. Writes into existing static tensors complete before returning. |

Keep existing calls, ownership, diagnostics and execution contracts.
Reject changes that require a dummy operand, an erased origin, a new
transfer or wait, a named dtype case or a second implementation of
an upstream primitive. Count a deletion only if the remaining
implementation is simpler across both packages.

| Pass | Work and acceptance condition |
|---|---|
| 165 | Record owners and invariants. Compare against the verified source and package clients at `b0de2ce`. |
| 166 | Express composition through generic numerical functions. Check noncommuting maps and specialization at different widths. |
| 167 | Consolidate input branches and remove redundant construction paths. Reject the wrong input position and any discarded prior FP operation. |
| 168 | Share host input and destination handling with ordinary FP jobs. Preserve short zips, independent borrows, capacity errors and untouched suffixes. |
| 169 | Share tensor layout and residency checks across terminals. Fail before writing on mixed devices and preserve synchronous and queued results. |
| 170 | Compare remaining numerical operations against the pinned public primitives. Delegate exact matches and document essential differences. |
| 171 | Remove superseded code, review the final trait boundaries and check the public inventory and guides. |
| 172 | Verify compilation, generated traversals, diagnostics and Python-free execution on Linux, Metal and CUDA. |

#### Two independent numerical traits

The optional integration now has two private traits. Neither inherits
from the other. Each has two implementations.

| Representation | `_Branch` | `_Specializable` |
|---|---|---|
| Ordinary `Plan` | Check for a bare input at the expected position. Leave its value unchanged. | Already a concrete FP plan |
| Unary map | Keep the original position. Apply the preceding transforms and then the current function. | Specialize the entire chain as one ordinary map. |
| Binary map | A completed combination cannot serve as a single input. | Specialize as an FP zip or a scalar-bound map according to the stored operand. |

The generic function stays open over `FloatLike` until the host selects
a type or NuMax selects a lane width. Composing a unary map records
its source in its type. Calling it directly or as one side of a zip
uses the same function. The source carries no storage or callback
pointer. A binary job retains only the optional right scalar at runtime.

Mojo 1.3 requires the methods on a `Plan` extension to be defined
there for method lookup. They can delegate to the same constructor
as mapped operands without repeating their declarations in a trait.
Host jobs specialize before invoking the standard plan, so all list
and span writes share its validation and destination handling.

#### Which numerical operations belong upstream?

The shared client in `experiments/numax/jobs.mojo` passes NuMax 0.5.0’s
[generic operations](https://github.com/ehsanmok/numax/blob/v0.5.0/numax/core/functional.mojo#L205-L237)
directly to FP. It uses `add_op` in a zip and `max_op` in a scalar-bound map.
Both use exactly the same composition as a user function. There is
no FP wrapper or list of recognized function names.

| Operation | Implementation and reason |
|---|---|
| Allocate a unary result | [`map_kernel`](https://github.com/ehsanmok/numax/blob/v0.5.0/numax/core/functional.mojo#L2740-L2775) accepts the complete generic function over a contiguous floating tensor or view. The result follows the input context. |
| Write an existing tensor | The [`functional.map` overloads](https://github.com/ehsanmok/numax/blob/v0.5.0/numax/core/functional.mojo#L2435-L2630) select unary, pair or scalar arguments and synchronize GPU writes. FP preserves these three signatures, including a width-one scalar for the broadcast form. |
| Sum mapped values | [`rowwise.reduce_all`](https://github.com/ehsanmok/numax/blob/v0.5.0/numax/core/rowwise.mojo#L195-L238) accepts the transform in the reduction. Calling `stats.sum` on an already mapped result would require storing the intermediate. |

FP checks input positions, matching residency and eligibility before
dispatch. It also checks the runtime stride for a mapped sum because
the reduction takes a flat tile. NuMax's internal launch and fallback
helpers stay private. Neither `fp` nor `fp_gpu` acquires a NuMax dependency.

#### Pass 172 verification

These targeted checks used `4efb2a3`, Mojo 1.3.0 (`421b1046`),
MAX 26.8.0 and NuMax 0.5.0. The runtime clients covered source and
precompiled imports at O0 and O3.

| Check | Result |
|---|---|
| Linux CPU | 32 array runs and four NuMax runs passed with Python unavailable. |
| Compile-time diagnostics | 48 array checks and 24 additional numerical probes rejected invalid calls. The probes covered input order, discarded operations, arity, scalar precision, dtype, rank, shape and view restrictions at O0. |
| Apple M2 | Four NuMax cross-compiles passed. All 28 ARM and Metal clients passed both normally and with Python access denied. |
| High-RAM Tesla T4 | All 12 CUDA clients passed both normally and in a filesystem without Python. |
| Tooling | All 118 tests passed. The public API inventory was unchanged. |

Both remote environments rejected a Python-dependent control under
isolation. The device clients checked that mixed residency raises a
context error and leaves the destination intact.

For a 65,537-element Float32 zip with maps on both inputs and the
result, optimized host IR showed one NuMax map call. The 16-lane
loop and scalar tail each contained the complete expression. The
generated T4 kernels also combined the input transforms, zip and final
map before storing. This inspection establishes what the compiler
emitted. It does not measure runtime launches or throughput.

Four fresh-cache builds per revision on Linux at `-O3 -j2` gave the
following median wall times. Both clients ran after every build.

| Client | Before (`b0de2ce`) | After (`4efb2a3`) | Executable bytes in both revisions |
|---|---:|---:|---:|
| Mapped zip | 4.43 s | 4.38 s | 107,424 |
| 24 consecutive list maps | 3.16 s | 3.13 s | 66,632 |

### Compose custom operations, passes 157–164

Starting at `787baa3`, keep the sequence of operations independent of where
the inputs live. A concrete FP operation can change its result type. A
generic numerical function stays open over `FloatLike` and must preserve
the element type, be total, act independently on each lane and have no
effects. A binary function receives its operands in order. A captured
right scalar is copied once when building the job.

Host lists and spans borrow their inputs and zip to the shorter length.
Host writes require a disjoint initialized destination large enough for
every candidate and leave the unused suffix untouched. Dynamic counts
skip the final projection. Repeated guards test the projected value only
on earlier matches. Borrowed expressions keep their origins, including
when a prior map owns a move-only callback.

NuMax owns numerical tensor operations. Keep its queued unary allocation
and completing writes to static row-major tensors with matching shapes,
element types and residency. Reject mixed contexts before writing.
A tensor zip uses two equal shapes. Keep scalar arguments separate
from tensor operands. Do not introduce a transfer, wait, fallback,
intermediate tensor or dependency on Python to extend composition.

| Pass | Implementation and evidence |
|---|---|
| 157 | Record the contract and compare a custom zip and scalar binding against ordinary FP composition. |
| 158 | Give binary numerical jobs one way to retain and compose the operation. Preserve the native unary and binary signatures. |
| 159 | Specialize generic binary jobs for host inputs and exercise list and span execution, tails and empty domains. |
| 160 | Share guard and projection composition between borrowed and reusable expressions. Test partial projections and origins. |
| 161 | Offer job-level writes through the existing host executor, including guarded writes and numerical jobs. |
| 162 | Compose maps on either input of a numerical zip. Verify operand order, scalar captures and one NuMax traversal. |
| 163 | Audit overlapping host request forms for ownership and plan reuse, migrate equivalent callers and refresh the public inventory. |
| 164 | Qualify source and package clients, diagnostics, builds, traversal counts and Python-free execution on Linux, Metal and CUDA. |

### Composition and ownership

The [array reference](../reference/arrays.md#compose-custom-numerical-operations)
shows how to reuse a numerical job with a host list, a span or a tensor.
A map on either side of a zip records its original input position. The
binary operation applies the left transform, the right transform and
the continuation at the width selected by NuMax. A captured scalar
replaces the right input and stays a separate runtime argument. A plain
list or span specializes the same function into an ordinary FP plan.

Borrowed and reusable selections compose their predicates and projections
in the stage module. The host view moves out of the selection together
with its stages. Only a subsequent filter that needs the current projection
for membership copies that projection descriptor. Generic
`Expression.select` retains its native result type, including for queued
MAX work.

A row request passed to `Executor` borrows the plan. Attaching a row
terminal to the plan consumes it. Both use the same dispatch and seed
handling. Four executor overloads cover the former eight. Scans retain
a separate pair because a managed scan needs copyable inputs, carries
and emissions. The lower-level `Scan` type also admits move-only values.

### Pass 164 verification

The checks used the code at `3b911a4`, Mojo 1.3.0 (`421b1046`) and
NuMax 0.5.0. Each set of four configurations covered source and
precompiled imports at O0 and O3.

| Check | Result |
|---|---|
| Linux runtime, O3 with warnings as errors | 1,158 checks passed from source and 1,158 from the package |
| Linux package diagnostics | All 2,946 cases were rejected as expected at each of O0 and O3 |
| Array clients in four configurations | 32 runs and 48 rejection checks passed |
| Linux device package | 24 host runs, 68 rejection checks and 104 CUDA builds passed |
| Optional NuMax package | Four host runs and four CUDA builds passed |
| Documentation and tooling | All 147 examples passed in four configurations. All 118 tooling tests passed, including the module dependency checks. The generated API was current and the strict site build passed. |
| Apple M2 GPU target | 108 cross-compiles to Apple IR passed on Linux, including four NuMax builds |
| High-RAM Tesla T4 | All 108 CUDA clients passed, including four NuMax builds |

After the MacBook reconnected, both logs confirmed all 164 ARM and
Metal runs passed, including eight NuMax clients. The second run
denied Python access and rejected the Python-dependent control.

All 108 CUDA binaries also passed on the T4 in a filesystem without
Python. Each had a fresh home directory and cache. The isolated runtime
rejected a Python-dependent control. The CUDA builds targeted
`nvidia:sm_75` and `x86-64-v3`. Both T4 runs used `NUMAX_FALLBACK=raise`.

The eight array clients, six device package host clients and NuMax host
client passed in all four configurations in fresh Linux filesystems
containing only each executable and its native dependencies. A control
that imports Python succeeded in the development environment and failed
in isolation.

Source and package probes exercised an explicitly typed
`Selection[V, P, F]` and the generic `Expression.select`. Both builds
rejected the retired `Indexed.select` call. Five numerical probes per
import path rejected an incorrect left or right input, a drop before a
generic map, the second input alone and a scalar with the wrong precision.

#### Traversal and compile cost

The probe used two static vectors of 65,537 `Float32` values. It doubled
the left input, doubled the right input twice, combined them with
`x * x + y` and doubled the result into an existing tensor. At O3 the
host LLVM IR contained one call to NuMax `functional.map`. Both the
16-lane loop and the scalar tail computed the full expression before
storing. Each of the four emitted CUDA kernel variants contained the
two input loads, four additions, one fused multiply-add and one output
store per element. This checks the generated computation. Runtime GPU
launch counts were not measured.

At `787baa3`, a single callback expressed the arithmetic. At `3b911a4`,
the probe composed maps with `zip_with`. Both versions also built
`test_array_executor.mojo` from `787baa3`. After parallel verification
finished on Linux, each client was built four times per revision from
source with `-O3 -j2 --Werror`, alternating the order and using a fresh
compiler cache for each build. All binaries ran successfully.

| Client | Median build time, before → after | Executable bytes, before → after |
|---|---|---|
| Numerical zip | 4.23 s → 4.36 s | 107,424 → 107,424 |
| Host executor | 4.39 s → 4.45 s | 295,616 → 296,064 |

The times cover compilation on this workstation. Earlier measurements
overlapped other builds and varied considerably.

### Simplify array entry points, passes 147–156

Starting from `fd86438`, choose the entry point by the kind of access.
Use `pipeline(value)` for value composition, `iterated(source)` for
sequential consumption and `indexed` for independently readable positions.
The last form can describe reusable work before any storage is available.
An input supplied up front must retain its borrow, origin and immediate
bounds checks. A reusable job validates when bound. Keep completion explicit
at the MAX boundary and preserve the native callback and error contracts.
Migrate callers directly and leave no compatibility names.

| Pass | Implementation and verification |
|---|---|
| 147 | Retire the obsolete Python Graph bridge, its experiment environment and the plan visitor. Keep the native scan and alias rejection together in the test inventory. |
| 148 | Remove the host source wrapper and descriptor protocol. Bind lists and spans through the existing indexed representation and verify independent origins. |
| 149 | Move host execution methods onto their sole concrete executor. Exercise natural, explicit and generic jobs. |
| 150 | Use `indexed()` and `indexed[1]()` for logical inputs, including optional NuMax maps. Check that the optional package extends the same plan. |
| 151 | Simplify direct list and span construction. Keep positional access, prepared views and typed low-level terminals. |
| 152 | Share the adaptation of static unary and binary functions between reusable and bound operations. Check captures and guarded projections. |
| 153 | Remove redundant plan and host request spellings. Preserve explicit counts on reusable jobs and typed native requests. |
| 154 | Consolidate native MAX input binding. Preserve disjointness, owner lifetimes, dynamic prefixes and explicit waits. |
| 155 | Teach the three starting points, publish migration examples and update the API inventory. |
| 156 | Qualify source and package clients, diagnostics, documentation, Apple silicon and CUDA with native execution controls. |

The two forms of `indexed` retain distinct ownership guarantees. Supplying
a list or span creates a view with its original borrow. Calling `indexed()`
or `indexed[i]()` describes a reusable input position. Static functions
and scalar captures use the same stage constructors. A bound view can also
consume a move-only operation. A reusable plan needs copyable stages so it
can be bound again. The host executor resolves explicit counts through
the same request as `job^.count()`.

The optional NuMax import extends the same plan type. Native MAX queueing
borrows rank-one tiles on the caller's stream. The typed adapter preserves
layout and engine information when the inputs come from a variadic pack.
The workspace and pending-result forms share the same view of a compacted
prefix, so neither needs a host read of the count.

### Pass 156 verification

The [migration guide](../reference/arrays.md#migrating-to-indexed) covers
the changes from `fd86438` through `da21dd5`. The last change folded
tile binding into `resident` and removed the explicit dense request from
`submit`. The device checks were rebuilt after both changes. The full
Linux host suite and the ARM array tests used the same host code with
one earlier docstring in `Expression`.

The checks used Mojo 1.3.0 (`421b1046`). Each set of four configurations
covered source and precompiled imports at O0 and O3.

| Check | Result |
|---|---|
| Linux host suite at O3 with warnings as errors | 1,158 checks passed from source and 1,158 from the package |
| Linux compile-time diagnostics | 2,946 expected rejections against the package at each of O0 and O3 |
| Focused Linux array checks in four configurations | 32 runs and 48 rejection checks passed |
| Documentation and tooling | 147 examples passed in four configurations, 118 tooling tests passed, the generated API was current and the strict site build passed |
| Native device clients built on Linux | 24 host runs, 68 rejection checks, 104 CUDA builds and 44 Apple GPU cross-compiles passed |
| Optional NuMax 0.5.0 on Linux | 4 CPU runs and 4 CUDA builds passed |
| Apple M2 Max | 32 ARM array runs and 132 ARM and Metal client runs passed, including both NuMax clients |
| High-RAM Tesla T4 | 108 CUDA runs passed, including 4 NuMax runs |

All 164 Apple runs passed again with Python access denied. All 108
CUDA binaries passed again in a filesystem without Python, each with
a fresh home and cache. Both environments rejected a Python-dependent
control. The CUDA clients were built on Linux for `nvidia:sm_75` and
`x86-64-v3`. Both remote hosts ran NuMax with `NUMAX_FALLBACK=raise`.

Separate source and package probes confirmed that the compiler rejects
imports of `slot`, `source`, `ArraySource`, `Execution` and `fp_gpu.tensor`.
A call to `submit(job, Dense(), x)` failed the device input constraint in
both configurations. The corresponding `submit(job, x)` client ran on
Metal and CUDA.

### Implementation plan for passes 138–146

| Pass | Change and check |
|---|---|
| 138 | Record the placement and ownership contract. Identify the current owners of timing, storage and completion. |
| 139 | Centralize validation at the native storage boundary. Check mixed residency, mismatched destinations and CPU contexts. |
| 140 | Add `job.run(inputs...)` for the natural host result. Cover heterogeneous zips, guards, forks, counts and row operations with the same input binding. |
| 141 | Make native MAX transfers explicit. Keep device results and scratch alive through the existing stream owner. Test chaining and errors. |
| 142 | Generalize custom numerical jobs over NuMax arrays. Test user functions and captured scalars on host and accelerator. |
| 143 | Keep CPU traversal decisions local to the pack policy. Exercise widths, tails, layouts and forced CPU diagnostics. |
| 144 | Delete cost selection, calibration, interpolation, estimates and their public surface. Migrate callers and remove measurement-only identity work. |
| 145 | Remove stranded adapters, redundant paths, obsolete examples and benchmarks. Publish a migration guide and check the export inventory. |
| 146 | Qualify source and precompiled clients on Linux, Apple silicon and a High-RAM T4, including Python-free execution and rejection tests. |

### How a job reaches its inputs

The logical nodes retain their types, bounds and captures. They need no
timing keys or calibration names. A concrete host job's `run` delegates
to the same executor used for explicit requests. In a generic function
constrained by `ArrayJob`, use `executor.run(job, xs)`. Mojo 1.3 can
resolve the variadic inputs on the concrete job but loses that information
through the abstract trait. Both calls bind borrowed inputs once.
Inspection shares the validation and pack policy with execution.

The optional `fp_numax` package accepts a generic floating-point function.
For a list or span it specializes the function and reuses the host job.
For a tensor it lets NuMax dispatch on the input context. A binary or
scalar-bound job can compose further maps in the same operation and uses
the completing `run_into` interface.

Native MAX submission has a separate lifetime boundary. A raw buffer or
tile does not expose a context for comparison in the pinned API. The caller
supplies the matching stream and keeps borrowed storage live. The executor
retains queued allocations and upload snapshots until completion. A read
can reuse pinned storage once earlier transfers have completed. A fork can
therefore share intermediate device storage without a host round trip.
See the [array reference](../reference/arrays.md#migrating-to-indexed) for migration examples.

### Pass 146 verification

The Linux checks used the tree at `6eb7bbe` with Mojo 1.3.0
(`421b1046`). The accelerator runs used the same executable code.
The final edits to Mojo files after the device builds changed a comment
and the return documentation for `Report.proven_count`.

| Check | Result |
|---|---|
| Host suite at O3 with warnings as errors | 1,158 checks passed from source and 1,158 from the precompiled package |
| Compile-time rejection diagnostics | 2,946 expected rejections at each of O0 and O3 against the package |
| Array clients at O0 and O3, source and package | 32 runs and 48 rejection checks passed |
| Documentation and tooling | 147 examples in four configurations, 118 tooling tests, current API data and a strict site build |
| Linux device checks, source and package at O0 and O3 | 64 CUDA builds, 68 rejection checks, 8 native host runs and 28 Apple GPU cross-compiles |
| Optional NuMax 0.5.0 on Linux | 4 native CPU runs and 4 CUDA builds |
| Apple M2 Max | 132 ARM and Metal runs, repeated with Python access denied |
| High-RAM Tesla T4 | 68 CUDA runs, repeated in a filesystem without Python |

Each remote matrix used source and package imports at O0 and O3.
Both restricted environments rejected a separate Python-dependent control.
The CUDA clients were built on Linux for `nvidia:sm_75` and
`x86-64-v3`. An additional O3 check applied the same user-defined
`twice` job to a list and a 1,024-element NuMax `linspace` tensor on
CPU, Metal and CUDA. The tensor result preserved the input context and
the final value matched the list result after an explicit read.

The first device build caught a negative index into the upload list.
The corrected build uses the last valid offset. A guide edit during the
first full Linux run invalidated its input audit. The full Linux results come
from a fresh run on a frozen copy. Compared with `47bf085`, the library
under `src` has 1,454 fewer lines.

### Earlier implementation history

The following sections record earlier designs and their measurements.
The residency contract above supersedes all previous cost-based placement
rules. See the [array reference](../reference/arrays.md) for current usage.

[Passes 33–40](#native-execution-plan) build on the native executors.
[Passes 41–48](#architectural-consolidation) consolidate shared execution
and [repeat qualification](#48-qualify-consolidation) on Linux, Metal and CUDA.
[Passes 49–56](#placement-evidence-and-predictable-costs) add opt-in
interpolation and [measure its effect](#56-qualify-placement).
[Passes 57–64](#explicit-native-calibration) add explicit native calibration.
[Passes 65–72](#simplify-the-public-array-api) simplify public execution.
The MAX Graph results below describe separate experiments.

The first eight passes start at `94c9b73`. The follow-up starts at
`4678374`. See the [array API](../reference/arrays.md) for usage and
the [MAX integration contract](max-integration.md) for executor boundaries.

## First job to qualify

Use the computation in `tests/device/test_expressions.mojo`. Take every
other element of the left input, shift it, subtract a shorter right input,
then keep the positive differences. Count the matches or compact the
quotients of a captured numerator divided by those differences.

For differences of `[3, 0, -2, 5]` and a numerator of `60`, counting
returns `2` without dividing. Compaction writes `[20, 12]` in that order,
leaves the destination suffix untouched and never divides by zero.

Define that computation once with `slot` and bind it for both host and
device execution. The original generic function remains a host control.
Only input binding, destination, execution resources and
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

## Follow-up plan

Use `4678374` as the baseline. Keep each pass independently testable and
commit it on `main` before starting the next. Preserve the existing bound
interfaces, origins, effects, validation and explicit resource lifetimes.

### 9. Bind reusable logical computations late

Let one typed job refer to inputs by position, then bind it repeatedly to
different native spans or tensors. Keep validation with the existing bound
operators. Check heterogeneous inputs, invalid bounds and use of the same
job on both families of storage without allocating an interpreter.

#### Implementation

`slot[i]()` starts a `Plan`. Its native variadic arguments preserve distinct
types and origins, even when a slot occurs more than once. Each node
specializes the existing bound operation. No element buffer, runtime tag
dispatch or erased closure is needed. Copyable descriptors allow rebinding.
Move-only operations retain the consuming `Expression` interface.

The host control rebinds a job to short and invalid inputs and checks a
heterogeneous zip. The compiler rejects an escaping local origin. The
same guarded job executed on M2 Max at O0 and O3 and built for T4 at O3.
Before these changes, the O3 source builds of expressions, public algebra,
pure arrays and selection workspace at `4678374` passed on High-RAM T4
with Mojo 1.3.0. The placement probe reported resident times of 7.225,
6.982 and 6.987 µs and round trips of 85.923, 85.948 and 85.408 µs.

### 10. Simplify user-defined operations

Accept statically known functions and scalar parameters without requiring
users to write device encoding code. Check composition, native result
types and capture failures. Investigate the Metal failures for plain
`flow` and guarded matching. Document the verified boundary.

#### Implementation

`stage[function]()` supplies a typed unary or binary operation.
`stage[function](value)` fixes its second argument to one copied native
scalar. The function stays static. The encoding is shared with the
comparison operations. A compile-fail case rejects a dynamic host closure.

The composite expression and strided `flow` over static functions passed
from source on M2 Max at O0 and O3. The existing CUDA client continues to
exercise ordinary thin pointers. This does not enable dynamic pointer
storage inside Metal compositions. The guarded `Result` match passed at
O3. At O0, Apple's AIR reader rejected a record in the matching kernel.
Forcing the clause builders, accessors and calls inline did not cure the
failure. No such change was retained.

### 11. Simplify logical work

Normalize successive slices and exact identities, exploit known empty
domains and reuse available cardinality. Preserve guarded evaluation,
effects and overflow checks. Distinguish single-use fusion from explicit
reuse of materialized results. Check both the plan and observable results.

#### Implementation

Binding consecutive slices composes checked logical windows into one
physical slice. It validates each original interval and native index
limit before dropping empty and singleton strides. When two positions
survive, their distance fits the validated original input. Only the
library's exact typed identity disappears. An arbitrary callback is opaque.

Dense count reads the domain length. Compaction already supplies the
count, and no result is cached across changes to borrowed inputs. Host
`prepare` and tensor preparation share the same reuse decision. The host
writer takes a mutable span so the prepared prefix carries its real
origin. A call counter checks one materialization. Tests cover short
storage, untouched suffixes, `Int.max` strides, invalid outer ranges and
the resulting concrete type. M2 Max passed host arrays, expressions and
evaluation from source at O0 and O3.

### 12. Make automatic placement operational

Use the shared policy to dispatch a job where multiple implementations
are actually available. Account for capability, size, reuse, transfer and
completion costs. Make the reason inspectable, keep overrides, require
explicit authorization for transfers and waits, and never retry queued
work implicitly.

#### Implementation

`fp_gpu.execute` uses the shared placement policy for a single-input
dense plan and a synchronous host result. It checks complete packs and
storage, prices input and output separately, and uses the chosen CPU
width or the existing MAX dense terminal. A resident input saves its
upload. No unmeasured default accelerator crossover is assumed.

The M2 Max control exercises all three backends on 1,031 values including
a tail. Synthetic rates test decisions only. Missing permissions, short
device storage, invalid estimates and forced paths have separate checks.
The host policy test covers repeated uses, residence and queue constraints.
The only recovery boundary surrounds binding before any copy or launch.

### 13. Extend host SIMD coverage

Propagate proven pack access through composed maps and binary jobs.
Test tails, strides, guarded and structured inputs, and lawful reductions
against scalar references. Keep ordered and potentially unsafe operations
on the path justified by their contracts.

#### Implementation

A pair view can supply two packs only when both scalar inputs prove
native pack access. The consuming pointwise map applies the existing
pair constructor and scalar callback lane by lane. It never creates a
SIMD of tuples. Further maps, guarded terminals and the existing scalar
tail consume the projected packs. A structured output stays scalar.
Ordered reduction packs the reads and combines in the original order.

The control checks heterogeneous zips, chained maps, a shorter right
side, a partial projection, striding, a tuple result and a noncommutative
first-nonzero monoid. Linux host tests included ownership and native
error controls. M2 Max passed the zip and guard cases at O0 and O3.

A dependency test also caught the mixed dispatcher's new CPU dependency.
Its two explicit host array imports are the only exceptions. The test
continues to reject host executors reached through any other edge and
now checks that physical adapters cannot import the dispatcher.

### 14. Lower standard operations to MAX Graph

Extend the isolated graph adapter with arithmetic, comparison, conversion,
binary inputs, slicing, broadcast, reductions and safe guards. Validate
results and inspect the emitted operations. Keep opaque callbacks on
the typed execution path and leave kernel selection and fusion to MAX.

#### Implementation

The isolated Python adapter now lowers a checked static slice and
shortest-length zip into standard MAX Graph operations. The guarded
difference client takes two signed 16-bit vectors and a one-element
offset. It widens before adding or subtracting, broadcasts the offset,
and calls the existing guarded projection with a sanitized divisor.
MAX owns slicing, casts, arithmetic, comparison, selection and reduction.
The integer sum requires a nonempty domain and a representable upper
bound. The guarded vector contains zeros for rejections, so it is not a
variable-length compact result.

The CPU graph executed 12 binary cases including signed extremes and
either input shorter, alongside the eight existing guarded configurations.
The accelerator graph inspection found the expected standard operations
and no transfer or custom call. Only pre-optimization IR is inspected.
This experiment does not translate arbitrary Mojo functions or make
Python a dependency of the Mojo library. Native callbacks remain available
through the existing typed path.

### 15. Right-size terminal workspaces

Expose count-only storage backed by the existing count workspace.
Preserve compact-workspace callers. Verify required capacities, empty and
short inputs, reuse and rejection before submission.

#### Implementation

`CountWorkspace[input]` and `CompactWorkspace[input, result]` specialize
a single owner over the existing device selection workspace. Its
requirements query and allocator share the same row and vector sizes.
Counting uses the reduction schedule, one answer and no result vector.
The projection type remains part of the rule, so counting can reuse the
same allocation for distinct result types. The compiler rejects vector
access on a count workspace.

M2 Max ran the count client at O0 and O3, including zero, shrinking,
regrowing and over-capacity submissions. The previous public expression
and compaction clients still pass. A native enum constraint on the output
method initially rejected compact calls. Moving the same check to
specialization preserved those calls and the rejection diagnostic.

### 16. Calibrate and qualify

Compare the baseline and final clients on the local CPU, M2 Max and
High-RAM T4 where available. Separate compilation, resident execution,
transfers and synchronization. Test source and package imports at O0
and O3, expected rejections and documentation. Record measurements and
limits. Change defaults only when supported by the evidence.

#### Calibration

On December 29, 2026, we compared `4678374` with library revision `d40dd8c`
using Mojo 1.3.0 (`421b1046`) and MAX 26.8.0. The probes in
`experiments/max-graph/` use a guarded quotient, widening and an offset.
The host comparison uses `placement_host.mojo` with both library trees.
The device comparison uses the unchanged `placement.mojo`. Each result
below is a median of six means in microseconds over 32 calls on 65,537
items. Run order was baseline, current, current, baseline on each machine.
Allocation and reference checks are outside the timed regions.

| Machine and result | Baseline | Current |
|---|---:|---:|
| Ryzen 9 9950X3D host | 124.05 | 123.95 |
| M2 Max host | 131.81 | 143.38 |
| M2 Max resident device | 42.69 | 43.31 |
| M2 Max host round trip | 209.95 | 205.22 |
| Tesla T4 resident device | 6.39 | 4.70 |
| Tesla T4 host round trip | 86.67 | 86.52 |

On M2 Max, median current upload, submission, drain, download and idle
wait times were 177.81, 23.75, 13.45, 179.33 and 133.08 µs. On the T4
they were 30.21, 3.46, 1.23, 47.20 and 1.30 µs. These intervals have
independent waits and can overlap. They do not sum to a round trip.

One O3 build each of the local host probe took 2.16 and 2.11 seconds.
Both files were 66,176 bytes. The local T4 builds took 5.66 and 5.73
seconds and produced 111,896 bytes each. Native M2 Max device builds
took 4.60 and 4.64 seconds, both 119,680 bytes. Build load and the
spread of the samples preclude a general performance claim.

`placement_auto.mojo` separately forces each backend through `execute`
and checks every output. Here the static per-item function constructs
the composition, and each device call includes both copies and completion.
The table gives medians of three means in microseconds over 32 calls.

| Machine and length | Scalar | SIMD | GPU |
|---|---:|---:|---:|
| M2 Max, 257 | 2.91 | 2.38 | 248.06 |
| M2 Max, 65,537 | 743.19 | 621.66 | 215.22 |
| Colab T4 worker, 257 | 1.31 | 1.38 | 15.62 |
| Colab T4 worker, 65,537 | 322.24 | 335.42 | 86.98 |

The two sizes favor different routes. The host measurements also depend
on how the operation is built. These samples do not establish a universal
crossover. Keep the existing defaults and supply measured costs for the
actual job and machine.

#### Qualification

Each row counts separate O0 and O3 tests with warnings as errors,
first using source and then precompiled imports. Accelerators ran the
22 device programs in `tests/device`. The four host-only programs there
are excluded from accelerator counts.

| Check | Passed | Total |
|---|---:|---:|
| Linux host controls in the device runner | 20 | 20 |
| Linux array, iteration, ownership and example runs | 60 | 60 |
| Linux array expression rejection checks | 16 | 16 |
| Linux device rejections targeting T4 | 64 | 64 |
| Linux T4 cross-builds | 88 | 88 |
| High-RAM Tesla T4 executions | 88 | 88 |
| M2 Max host controls | 24 | 24 |
| M2 Max device executions | 82 | 88 |
| M2 Max targeted device rejections | 20 | 20 |

Linux used `x86-64-v3` and `nvidia:sm_75` for the uploaded executables.
The T4 worker had 51 GiB of RAM and driver 580.82.07. It verified the
artifact hashes and installed the locked environment. The compilations
ran on Linux locally. No independent full source build ran on Colab.

All 44 O3 Metal cases passed. The O0 failures were `flat_matching`,
`batch` and `loop_mapping` from source and packages. Apple's linker
crashed before execution. Each client also failed to link at O0 against
baseline sources on the same machine.

The initial rejection run exposed an outdated diagnostic for a mismatched
compact output. The assertion now checks the output separately from the
input. The updated test and the new count-only compaction rejection both
pass. Without an accelerator target, the local device runner reported
zero warp width before two intended diagnostics. Use the
[explicit rejection target](../contributing/development.md#building-locally-for-a-t4)
for these compile-only checks. No artificial host warp width is assumed.

The standard MAX Graph client passed with the separate lock on CPU and
T4. Each ran all 12 sliced binary inputs and eight existing guarded
configurations. These results cover standard operations. The custom
extension and the repository-wide host suite were outside this targeted
run. All 114 tooling tests passed, as did the strict documentation check.

## Execution context and placement plan

Start from `a83d051`. Keep the explicit host and queued APIs, native
origins and typed stages. Each pass gets its own tests and local commit.
The host package stays independent of MAX. MAX owns storage primitives, launches and fusion.

### 17. Separate planning from execution

Explain eligibility, exclusions, costs, transfer bytes, synchronization
and storage without allocation, submission or a wait. Have execution
consume the same planner decision. Verify forced paths and invalid input.

#### Implementation

`fp_gpu.explain` accepts the existing `execute` arguments by borrow. The
report includes candidate exclusions, optional estimates, transfer bytes,
input residency and scratch. Execution takes its decision from this same
function. Slice nodes report their original index requirement without
forming or transferring a device input. The forced denial, untouched
output and selected route checks passed on M2 Max at O0 and O3 and
cross-compiled for T4.

### 18. Manage execution resources

Offer a reusable executor for ordinary host inputs. Manage staging and
output with MAX buffers. Allocate only for a chosen device route and
define the ownership, completion and failure contracts. Preserve manual
resource control and test reuse and recovery.

#### Implementation

`Executor(ctx)` retains a native context and grows MAX buffer pairs on
demand. Its synchronous dense method owns only the reusable staging.
The result is an independent list. Failed or pending device work blocks
reuse until a successful finish. The M2 Max ran zero-staging CPU and
growing, shrinking and repeated GPU cases at O0 and O3. The explicit
buffer API remains available.

### 19. Generalize input binding

Bind multiple heterogeneous slots, account for each distinct input once,
handle shorter domains and support mixed residency. Check repeated slots,
invalid bounds and actual results on both host and device.

#### Implementation

Use `ex.run(job, Dense(), source(xs), source(ys, mirror))` for a mix of
ordinary storage and a current MAX buffer on the same stream. The caller
guarantees identical contents through completion. Slot identity determines
reuse. Each referenced slot is staged at most once, even across branches.
An unused argument contributes no transfer or device constraint. The
heterogeneous case cross-compiled for T4 and passed on M2 Max at O0
and O3 after the Mac reconnected.

### 20. Place all terminals

Extend the policy to count, compact, reduction, prefix and scan alongside
dense writes. Reuse the existing consumer, validation and workspace owners.
Test empty and guarded inputs, order, row semantics and exact capacities.

#### Implementation

The executor accepts `source(xs)` slots for all six terminals. A guarded
count returns an integer and compact returns only the valid prefix. Its
download estimate is a capacity bound. An exact count read precedes the
optional prefix download. Reduction returns a scalar. Prefix and scan
return a pair of owned lists with row totals or final states first. Pass
the seed list after the scan request. These managed methods use native
scalar words. Use explicit codecs for structured states.

The executor validates shapes before submission, and leaves empty
selection and row jobs on the host. A forced ineligible backend fails.
The arrays and selection host tests and T4 cross-builds passed. This
device module requires an accelerator target at compile time and a MAX
runtime at execution. The ordinary host package remains independent.

### 21. Chain resident computations

Allow completed or queued producers to feed later jobs on one stream.
Keep owners and intermediate counts on device where possible. Check
that only the requested result crosses the boundary. Preserve explicit
completion and never replay a partially submitted job.

#### Implementation

`ex.upload(xs)` queues a snapshot. Bind a native result again with
`resident(buffer)` and pass it to `ex.submit(job, Dense(), ...)`.
Count and compact return native workspaces. For example,
`resident(work.count())` supplies a one-element input for another dense
job. Only the counted prefix of a compact output is valid. A consumer
requiring its host length still needs an explicit count read.

`ex.read(buffer)` downloads only that buffer and finishes the stream.
`ex.finish()` alone performs no download. The executor retains submitted
outputs and upload storage through completion, including after an
interrupted enqueue. External owners must stay live and unchanged. The
queue refuses further submission after an error until finish succeeds.
The snapshot, dense, compact and device-count chain cross-compiled for T4
at O0 and O3.

### 22. Extend logical simplification

Use the existing facts and demand semantics for slices, zips, predicates,
projections, constants and shared work. Test skipped reads, validation,
partial functions and expensive reuse. Preserve ordered iterator effects.

#### Implementation

Adjacent restrictions now compose across independent maps. Binding
validates all original intervals, including the longer side of a zip
with an empty operand. Dense count observes only the validated shape.
The managed selector uses the existing membership proof to avoid all
staging for a known count or a proven empty projection. An explicit
eligible traversal override still takes precedence for guarded jobs.

The host checks cover a single normalized window, a shorter zip,
no calls on a length-only query and one evaluation per demanded item
with `prepare[2, True]`. The T4 cross-build includes a zero-transfer
proof and a count through a partial arithmetic control. No ordered
iterator or arbitrary callback is examined for equivalence.

### 23. Bridge standard operations to MAX Graph

Connect recognized typed expressions to MAX's standard graph operations.
Verify shapes, native arithmetic, guard safety and reduction contracts.
Keep opaque callbacks on the native path. Avoid a second graph interpreter
and keep the optional graph dependency isolated.

#### Implementation

The optional `experiments/max-graph/bridge.mojo` recognizes one complete
typed plan and bounded sum, including each thin function's identity.
It forwards the actual interval, shift and numerator to the existing
MAX Graph adapter. Other callbacks return no lowering. The graph keeps
the checked guard, widening and nonempty sum bound. Its dense zeros on
rejection preserve positions. The separate graph environment ran six
comparisons with the very same native plan on CPU, plus the existing
graph suite.

Build `check_bridge.mojo` with `mojo build -I src` in the locked graph
environment, then execute the binary from the repository root. An
additional `--gpu` argument selects the accelerator. Direct `mojo run`
aborted while importing MAX because LLVM registered an option twice.
A standalone executable avoids that loader conflict. No dependency
on Python or graph construction enters either library package.

### 24. Calibrate and qualify

Measure operation families at several sizes, widths, residency and reuse
levels. Keep defaults conservative where evidence is inconclusive.
Qualify source and precompiled imports on Linux, M2 Max and High-RAM T4.
Investigate the three known Metal O0 link failures inside library scope.
Record exact coverage, skips, failures and performance limits.

#### Metal diagnosis and fixes

With the pinned toolchain, the O0 Metal output contained indirect calls
through error forwarding for both device loops. Inlining that boundary
removed all eight such sites across the loop kernels and all 16 in
the batch kernels. On the M2 Max both programs then linked and ran at
O0. The predicate still borrows its carry and the step still consumes it.

Flat matching needed a second change. Clause sets contain only thin
function pointers. Passing the set by register and inlining construction,
lookup and forwarding eliminated all three indirect calls in the O0
matching kernels. The previously failing O0 binary linked.
At execution it exposed incorrect payloads
in both the native union control and the FP path. For example, the
first success returned zero instead of −7 while its read trace was
correct. Inlining the common test payload read alone fixed both results
with the original cases, sentinels and trace assertions. This is a
workaround at that call site. It gives no guarantee for general dynamic
function pointers or separately compiled payload readers on Metal.

#### Measurement contract

`experiments/max-graph/managed.mojo` forces scalar, SIMD, GPU with
upload and GPU with a current mirror. It uses 16-bit and 32-bit signed
inputs, 257, 8,193 and 65,537 positions, and groups of one and eight
completed calls. Each combination runs three times after warmup. The
program verifies every dense value, count and compacted prefix. The
dense operation emits zero for nonpositive inputs. The selection keeps
positive values and projects the same quotient. The times include
owned result construction and completion. A current mirror excludes
the initial snapshot cost. Every other GPU call pays for its own upload.

Median microseconds per completed call at 65,537 positions, measured
in groups of eight with O3. The T4 rows use the Colab worker's CPU
for the two host columns. The Mac measurements were repeated after
other compilation jobs finished.

| Machine | Input | Request | Scalar | SIMD | GPU with upload | GPU with mirror |
|---|---|---|---:|---:|---:|---:|
| M2 Max | Int16 | Dense | 59.38 | 56.62 | 247.38 | 220.12 |
| M2 Max | Int16 | Count | 21.25 | 5.00 | 301.50 | 255.50 |
| M2 Max | Int16 | Compact | 76.12 | 100.50 | 531.50 | 525.75 |
| M2 Max | Int32 | Dense | 51.25 | 56.38 | 242.62 | 227.88 |
| M2 Max | Int32 | Count | 21.12 | 9.75 | 261.62 | 260.12 |
| M2 Max | Int32 | Compact | 69.88 | 68.88 | 498.38 | 512.00 |
| T4 | Int16 | Dense | 235.77 | 244.37 | 58.76 | 43.39 |
| T4 | Int16 | Count | 47.27 | 9.72 | 57.58 | 33.69 |
| T4 | Int16 | Compact | 430.92 | 343.55 | 97.98 | 85.58 |
| T4 | Int32 | Dense | 236.53 | 248.61 | 105.60 | 62.18 |
| T4 | Int32 | Count | 51.50 | 10.69 | 75.62 | 33.49 |
| T4 | Int32 | Compact | 467.79 | 382.68 | 136.48 | 92.21 |

The smaller sizes change the decision. At 257 Int32 positions,
T4 dense execution took 16.77 µs with upload and the worker's scalar
path took 0.91 µs. At 8,193 the mirror reduced the corresponding
GPU cost from 37.24 to 20.07 µs against 27.27 µs for scalar. At
65,537 even one dense call with upload favored the T4, 108.65 µs
against 258.67 µs. SIMD remained the fastest measured count at that
size on both workers. Some small host intervals on the Mac fell below
timer resolution. Three samples per setting cannot establish stable
crossovers. No device-independent threshold or universal rates were
installed.

#### Final matrix

Each device run covers the 25 accelerator programs in `tests/device`
using source and precompiled imports at O0 and O3. Warnings were errors.
The M2 Max ran the programs directly. The Linux workstation built the
T4 binaries for `x86-64-v3` and `nvidia:sm_75`. The High-RAM Colab worker
verified the hashes and ran the binaries with the pinned environment,
Mojo 1.3.0, MAX 26.8.0 and driver 580.82.07.

| Check | Passed | Total |
|---|---:|---:|
| Linux device-runner host controls | 20 | 20 |
| Linux targeted runtime and example runs | 80 | 80 |
| Linux array, matching and device rejection checks | 160 | 160 |
| Linux T4 cross-builds | 100 | 100 |
| M2 Max host controls | 32 | 32 |
| M2 Max device executions | 100 | 100 |
| High-RAM T4 device executions | 100 | 100 |
| Python tooling | 114 | 114 |

An additional M2 Max check supplied the right input of the original
guarded job as a current mirror. Changing only the rates switched the
same plan between scalar and GPU execution. Both counted two and
returned `[20, 12]` with all four build configurations. The full host
suite, other accelerator families and custom graph extensions were
outside this targeted qualification.

The standalone graph bridge matched the native typed plan on all six
cases on both Linux CPU and T4. The existing MAX Graph checks passed
on both targets with 12 binary input combinations and eight guarded
configurations each. These comparisons verify values, output placement
and the standard operations before optimization. They do not measure
or prescribe MAX's fusion decisions.

## Portable execution and compositional lowering

Start at `d568661`. Keep all existing calls and honor original ownership,
origins, guard safety, error order and completion contracts. Each pass
gets targeted checks and a local commit on main. No change to the
compiler, standard library or ordered effectful iteration is planned.

### 25. Unify the execution interface

Expose host execution through `fp.arrays` without MAX. Use the same
logical job, requests, input slots, owned results and placement reports
with a host or accelerator executor. Exercise all six terminals. Keep
explicit storage and queue interfaces available.

#### Shared interface

A generic client takes `mut executor: E` with `E: Execution` and calls
`executor.run(job, request, source(xs), source(ys))` or `explain` with the
same arguments. Construct `fp.arrays.Executor()` on the host or
`fp_gpu.Executor(ctx)` at the application boundary. Use `fp_gpu.source`
with a current mirror when one is available. The span retains its origin.
Completed results belong to the caller. A forced unavailable placement
fails before submission. Only the MAX adapter sizes device scratch,
retains device storage and dispatches to the existing queue operations.

The Linux host client exercised all six terminals at O0 and O3 with
warnings as errors. The managed MAX client cross-compiled for SM75.
Actual device runs are covered by Pass 32.

### 26. Recognize mathematical operations

Give arithmetic, comparisons, conversions and common math functions
static identities shared by host and device. Use native operations and
the existing stages. Keep arbitrary user functions opaque. Verify
types and scalar, SIMD and device behavior.

#### Named stages

Use `add(Int32(1))` for a right-hand scalar and `add[.int32]()` for
two inputs. The same convention applies to `subtract` and `multiply`.
Use `convert[.int16, .int32]()` before arithmetic when widening is
required. The native operations determine the domains of `square`,
`square_root` and `absolute`. Existing `Above` and `AtLeast` retain their
mask semantics. `positive_quotient(Int32(60))` uses the shared guarded
projection, preserving positions and emitting zero for nonpositive inputs.
Static function identity distinguishes these operations from opaque stages.

The scalar and SIMD client passed with signed extremes, a shorter zip,
tails and float inputs on Linux. The managed device test and benchmark
cross-compiled for SM75. The benchmark also checks that optional mirrors
can still be chosen at runtime without changing the type of a GPU source.

### 27. Lower expressions compositionally

Replace the fixed whole-tree recognizer with recursive lowering of
supported slices, maps, zips, scalar broadcasts, guarded expressions
and compatible sums to standard MAX Graph operations. Verify shapes,
order and scalar semantics. Decline unsupported jobs before submission.
Keep Python isolated and leave fusion to MAX.

#### Recursive Graph adapter

The isolated bridge folds the plan twice. A typed preflight checks the
operation identities, scalar types, windows, zip lengths and sum bound
before importing MAX. The second traversal composes standard operations
within one MAX graph. Python owns the operator functions. Passing those
functions through conditional Mojo temporaries crashed during repeated
graph construction. Binding the operators in Python removed that failure.
MAX chooses fusion and scheduling.

The adapter accepts two static, nonempty Int16 inputs, including repeated
uses, widening to Int32, arithmetic, scalar broadcasts, absolute value,
squares and positive guarded quotients. Only a bounded nonnegative Int32
sum is accepted. An opaque stage, unsupported dtype, empty domain or
unproved reduction declines. Invalid slice bounds raise. Stable compaction
has different cardinality and stays on the native path.

The expanded standalone bridge passed on MAX CPU at O0 and O3 including
a repeated O3 run. The Python standard-op checks also passed. The normal
Mojo executor has no Python dependency.

### 28. Reduce data movement

Derive input demand from validated domains. Transfer only required
intervals when profitable. Handle repeated inputs, mixed residency,
strides and shorter zips. Share a completion wait for independent
outputs and avoid needless staging. Verify bytes and result values.

#### Validated intervals and completion

Host binding validates every original slice before any staging. Starting
with the result extent, each slice composes its positive stride and each
zip sends the same demand to both operands. Each nonresident slot uploads
one covering interval, including gaps between positions, with the original
accesses rebased on that interval. Current mirrors keep their original
indices. This avoids a gather kernel and a second transfer per slot.
The explicit whole-buffer API retains its original contract.

Scratch slots allocate pinned storage only on actual host access. Prefix
and scan enqueue both copies before one completion. Compact still reads
the count before requesting exactly the live values. Private counters
track staging allocations, copied bytes and successful waits.

The Linux host check passed. The mixed-residency example now predicts
four uploaded bytes instead of 2,062. The repeated strided input covers
five Int32 values. Both device clients cross-compiled for SM75. Device
assertions compare reported and observed traffic during qualification.

### 29. Share logical work

Allow consumers to reuse a lazy computation. Apply the existing
evaluation policy to direct reads and expensive repeated work.
Verify call counts, ownership, demand and validation on each path.

#### Two dense consumers

Use `producer.fork[True](left, right)` with a `Dense()` request for a
costly producer. The existing evaluation policy selects a temporary of
exactly the demanded length. `fork[False]` reads the producer directly
for each output. Both outputs have the same positions and can have
different scalar types. The consumers own separate lists. The device
path shares one upload and one final wait. This covers a pair of total
maps. No implicit common-subexpression elimination is assumed for
arbitrary callbacks or separate runs.

An instrumented Linux producer observed three reads with sharing and
six without it at O0 and O3. Inspection and invalid input made no reads.
The accelerator test cross-compiled with assertions for both paths,
including temporary allocation and absence of pinned scratch.

### 30. Generalize automatic placement

Use one decision procedure with calibrated costs by target, operation
and dtype. Account for size, complexity, layout, transfers, reuse,
scratch, submission, compilation and completion. Preserve overrides and
a conservative default. Verify predictions against execution.

#### Workload calibration

Call `ex.tuning.record(report, rates, compilation=cost, scratch=per_byte)`
with a report from the same executor. Set `ex.tuning.uses` for calls that
share one compilation. Only compilation is amortized. Each synchronous
call includes its transfers, submission, scratch charge and completion.
Set `ex.tuning.scratch_limit` in bytes to exclude oversized device work.
Explicit `costs` take precedence over measurements. `force` can choose
only an eligible backend.

Samples match the target API, typed plan and terminal, scalar type,
length, pack layout, byte counts and temporary requirements. Stage
identities distinguish operations even when Mojo prints thin functions
as unprintable. Opaque function pointers without a reliable identity
cannot be recorded. Coefficients are local to the executor. Do not move
them between devices or extrapolate to different input distributions.
Scalar captures and data-dependent hit rates are outside the key.

Linux tests verified operation and size mismatches, replacement rates,
cost components, invalid reuse and overrides. The SM75 test checks that
cold and amortized calls select different paths and uses actual waits to
verify execution. No machine-wide crossover threshold is installed.

### 31. Keep intermediates resident

Plan connected computations together, including guarded compact results
with device counts. Avoid host reads of intermediate lengths where
supported. Require explicit completion, respect live owners and never
retry a partial submission on a different backend.

#### Guarded pipelines and live device prefixes

`slot[0]().select(predicate, projection).map(next)` composes the next
operation inside the guard. Only matches reach either function. Count
can omit both. The physical adapter encodes the original scalar fields
and uses the library's shared flow when invoking them.

For a consumer requiring the result of a previous scatter, submit a
dense job with `resident(work)` where `work` is the completed submission
handle returned by `ex.submit(query, Compact(), ...)`. Each input is an
optional value. The live prefix carries values and the unused capacity
carries absence. The binding reads the associated count on the producer
stream and never reads a missing value. This representation preserves
capacity. A consumer needing exactly the compact length still requires
an explicit read. Use one stream and retain all owners through `finish`
or a successful final `read`. A failed submission blocks further work
until completion is confirmed. No fallback replays it.

The Linux host test, SM75 builds and 114 tooling tests passed. On the
M2 Max the chain, managed, executor and evaluation clients passed from
source at both O0 and O3. The chain tested zero, partial and full
prefixes without an intermediate download or completion.

### 32. Consolidate and qualify

Audit shared owners and MAX delegation. Measure build time, executable
size, allocations, transfers and completed calls. Qualify source and
package imports at O0 and O3 on Linux, M2 Max and a High-RAM T4. Record
actual results, limitations and skips in the site.

#### Ownership and qualification

This pass builds on `bcd11b5`. The visitor and calibration share the
same compile-time operation identities. The host library owns logical
demand, typed requests and the common placement decision. The MAX adapter
retains stream owners and delegates to the established device bindings
and terminal implementations. No new kernels or fusion rules were added.
The main package imports neither MAX nor Python. The Python bridge stays
under `experiments/max-graph`.

The first Metal benchmark detected a redundant pinned allocation after
warming the executor. A larger device scratch request was replacing
both sides of a staging slot. Each side now grows independently.
A final read of an external buffer needs only the host side.

The targeted checks use Mojo 1.3.0, MAX 26.8.0 and warnings as errors.
Each four-way matrix exercises source and precompiled imports at O0
and O3. The development host cross-compiles the T4 programs for
`x86-64-v3` and `nvidia:sm_75`. Linux also runs the following checks.

| Linux check | Passed | Total |
|---|---:|---:|
| Default environment, four new host clients | 16 | 16 |
| Device runner host controls | 20 | 20 |
| Array, selection, example and experiment executions | 60 | 60 |
| Expected array and device compilation rejections | 80 | 80 |
| T4 cross-builds | 100 | 100 |
| Standalone typed MAX CPU bridge | 4 | 4 |
| Python tooling | 114 | 114 |

The standard Python Graph checks covered 12 paired cases and eight
projection configurations on MAX CPU. The default environment's four
clients are also included in the broader runtime group.

#### Build measurements

The following wall times include linking. The default Linux host build
used six parallel clients. The T4 cross-builds used twelve. Each Mojo
invocation used two compilation jobs. Times depend on concurrent load.
The host package took 16.90 s to precompile and occupied 8,409,029 bytes.
Sizes in the last column were identical for both import paths.

| Client and target | Optimization | Source seconds | Package seconds | Executable bytes |
|---|---|---:|---:|---:|
| Host executor on Linux | O0 | 3.13 | 4.59 | 1,702,960 |
| Host executor on Linux | O3 | 3.99 | 3.44 | 155,632 |
| Managed terminals for T4 | O0 | 18.79 | 17.57 | 10,936,800 |
| Managed terminals for T4 | O3 | 10.51 | 11.27 | 546,248 |
| Resident chain for T4 | O0 | 11.27 | 9.80 | 3,627,320 |
| Resident chain for T4 | O3 | 8.67 | 8.38 | 264,824 |

The M2 Max built the completed-call benchmark with two compilation
jobs after the other tests finished. Source and package builds took
10.22 and 9.50 s at O0, producing 3,679,328-byte executables. At O3
they took 7.56 and 4.95 s, producing 398,656-byte executables.

#### Completed calls and traffic

`experiments/max-graph/managed.mojo` repeats the Pass 24 workload and
adds transfer, wait and allocation assertions. Counters measure MAX
buffers allocated through the executor's staging pool. They exclude
driver internals, user result lists and the initial mirror snapshot.
After warming each combination, the 1,944 timed synchronous calls
required no new staging buffers. For each device candidate the test
also fits the observed mean time for groups of eight dense calls at
that exact size and residency. It verifies the predicted backend against
the next call's actual completion. This checks dispatch consistency.
It does not measure prediction accuracy on unseen workloads.

On the High-RAM T4 with driver 580.82.07, one dense, count and compact
group at 65,537 Int32 positions uploaded 786,444 bytes for ordinary
inputs or zero with a mirror. Both downloaded 384,496 bytes and waited
four times, including two waits for the compact count and live prefix.
The first group with ordinary inputs grew four device buffers and
three pinned buffers. The equivalent Int16 group uploaded 393,222
bytes and downloaded 192,256 bytes.

Median microseconds per completed O3 call at 65,537 positions, three
groups of eight. The host columns use the Colab worker CPU.

| Input | Request | Scalar | SIMD | T4 with upload | T4 with mirror |
|---|---|---:|---:|---:|---:|
| Int16 | Dense | 248.35 | 240.66 | 60.74 | 46.73 |
| Int16 | Count | 62.66 | 10.47 | 58.25 | 33.74 |
| Int16 | Compact | 285.56 | 332.54 | 92.58 | 70.67 |
| Int32 | Dense | 240.34 | 274.76 | 110.43 | 68.01 |
| Int32 | Count | 44.02 | 10.57 | 74.19 | 39.59 |
| Int32 | Compact | 434.64 | 398.16 | 122.13 | 84.82 |

At 8,193 Int32 positions the dense calibration selected SIMD with
ordinary inputs and the T4 with a current mirror. At 257 positions
both selected scalar. These results reinforce keeping measurements
local to the job, size and target.

On the M2 Max the same O3 measurement gave the following medians
in microseconds. All four benchmark builds passed all 12 placement
checks. The O3 source calibration selected a host path at every tested
size for both input types and both input residencies. At 65,537 Int32
positions the observed transfer and wait counts matched the T4.

| Input | Request | Scalar | SIMD | Metal with upload | Metal with mirror |
|---|---|---:|---:|---:|---:|
| Int16 | Dense | 70.12 | 63.62 | 242.38 | 217.00 |
| Int16 | Count | 21.38 | 5.00 | 274.75 | 249.50 |
| Int16 | Compact | 85.25 | 104.50 | 501.50 | 466.88 |
| Int32 | Dense | 60.25 | 63.00 | 233.75 | 211.50 |
| Int32 | Count | 21.25 | 9.75 | 227.38 | 228.12 |
| Int32 | Compact | 72.62 | 73.38 | 444.62 | 435.00 |

#### Device execution record

The High-RAM Colab session reported a Tesla T4 and 54,750,392,320
bytes of host memory. The setup connection failed on the first attempt.
Retrying on the same session succeeded. The worker verified every
uploaded hash and ran all 25 accelerator programs from source-built
and package-built binaries at O0 and O3. All 100 passed. The O3 typed
bridge, standard Python Graph cases and completed-call benchmark also
passed. Colab confirmed termination and no remaining sessions.

The M2 Max temporarily lost connectivity during the matrix. The
original process resumed on reconnection. All 100 accelerator checks
and 48 host checks passed on the corrected build. These totals include
all four combinations of source and package imports at O0 and O3.
They exclude the earlier run with coupled staging capacities.

These are targeted checks. The full repository suite, custom graph
extensions and other GPU families were outside this qualification.

## Native execution plan

Passes 33–40 start at `74d8272`. Keep the expression and terminal
independent of the backend. The ordinary `fp` package must work without MAX.
The optional `fp_gpu` executor may use native MAX through `max-core`.
Neither executor depends on the Python bridge from Passes 23 and 27.
No pass requires MAX Graph.

Keep existing calls, origins, ownership, evaluation order, errors and
completion guarantees. Review any public contract change before implementing
it. Record the evidence and limitations here and make one local commit on
`main` per completed pass.

### 33. Separate eligibility from execution

Use the shared placement decision for `explain` and `run`. Check device
capture and binding requirements before instantiating a device call. A
host-valid job with a capture that cannot cross the device boundary should
still work on eligible host inputs with the accelerator executor. Keep the
existing static checks on explicit tensor submissions.

Verify the reported exclusion, the actual CPU route and rejection of a
forced GPU request before any transfer or launch. Extend the package layer
checks to reject Python interop and imports from experiments across `fp`,
`fp_gpu` and `_fp_gpu`. Add a test that runs a host client without Python
and reuse that check in Pass 40.

#### Capture checks and native host test

The plan now checks the stored stages in maps, zips, forks and guarded
queries against the same encoding rule as explicit tensor bindings. If a
capture has no device representation, the managed executor reports
`Exclusion.layout` and skips device sizing and launch specialization.
The check cannot prove device compatibility of an arbitrary callback body.

The Linux executor passed at O0 and O3. At O3 it also ran in a fresh
Bubblewrap root containing only the client and its native link dependencies.
The 28 layer tests passed. The executor and managed clients built for SM75
and the explicit tensor rejection still diagnosed `DevicePassable`.
Device execution is recorded in Pass 40.

### 34. Audit native MAX delegation

Trace each device terminal to its native Mojo or MAX operation. Document
where guard safety, order, numeric bounds or storage rules prevent direct
delegation. Remove duplicate work only when the native contract matches.

Check once whether the pinned public APIs support a fully native graph
path, including construction or ahead-of-time preparation, loading and
execution. A private compiler module or a graph exported by Python does
not qualify. If no such path exists, record that limit and continue with
native operations. Any future graph integration needs its own design review.

#### Native owners on MAX 26.8.0

| Request | Execution owner and binding constraint |
|---|---|
| Dense and fork | MAX copies identical contiguous storage and runs independent writes with `elementwise`. Borrowed operands can require MAX's encoded launch. A fork shares the existing dense path. |
| Count | A known result uses a host proof or a device fill. Otherwise the selection contributes integer hits to the existing reduction. |
| Compact | The shared prefix computes stable positions and a device count. The guarded scatter only projects hits. A list of nonzero indices would require different storage and a separate projection. |
| Reduction | MAX rowwise reductions handle permitted sums on compatible targets. Ordered combines and the Metal restriction use the existing warp path. |
| Prefix | MAX collectives and independent distribution preserve row totals, direction and exclusivity. The caller owns the scratch space. |
| Scan | MAX traverses independent rows. Each step needs the previous carry and emits a value in row order. Encoded operands keep their native launch boundary. |

See the [delegation measurements](max-delegation.md) for the arithmetic,
capture and scratch constraints. Managed reductions and counts, including
the count needed by compact, now read one scalar from completed pinned
storage. This removes a one-element list and its copy. They share the
same MAX transfer and completion logic as dense reads. The managed client
cross-compiled for SM75 at O3.

The pinned `max-core` package depends on `mojo-compiler` 1.3.0. The public
[MAX accelerator library](https://max.modular.com/api/mojo/) covers the
native operations above. Modular [deprecated the Mojo graph and engine
APIs](https://max.modular.com/releases/v25.3/). The documented
[graph builder](https://max.modular.com/stable/api/python/graph/) and
[session loader](https://max.modular.com/stable/api/python/generated/max.engine.InferenceSession/)
use Python. This audit found no supported end-to-end native graph path
in the pinned environment. We keep Graph outside both executors.

### 35. Verify one job across native backends

Use one pair of input slots for a shorter zip, widening from Int16 to Int32
and arithmetic with a captured scalar. Request dense values, then use the
same producer for a guarded count and stable compaction. Trace validation,
demand and binding through both executors. Consolidate any repeated logical
decisions in their existing owner. Leave traversal and fusion to MAX.

Compare each eligible path with the scalar result. Cover empty and uneven
inputs, SIMD tails, repeated slots and mixed residency. Check actual placement,
transfer counts and guard safety. A count must skip the projection.

#### One validated binding

Managed execution and caller-owned dense execution now reuse the host
binding inspected for the decision. The latter also checks the same
capture representation before forming its optional tensor call.

`shared_job` in `tests/device/test_expression_host.mojo` widens Int16,
adds a captured scalar and subtracts the same shorter Int32 slot twice.
It checks every dense value and the ordered quotients of positive values.
Linux passed forced scalar and SIMD with 1,031 results, plus automatic
empty input, at O0 and O3. The O3 client ran without Python. The MAX
client cross-compiled with a resident right slot and assertions for
three left uploads, the live output lengths and four waits.

### 36. Measure reuse before retaining more state

Measure preparation separately from completed execution for repeated
calls. Start with the staging buffers and mirrors already in use. Reuse
more work only for a measured benefit and within the existing ownership
contract. Leave compiled code and kernel caching to Mojo and MAX.

Vary extents, captures, input storage and mirror validity between calls.
Check for stale values, allocations after warm-up and outstanding owners
after failure. Keep the simpler implementation if reuse does not pay off.

#### Reuse measurements

Build `experiments/native/host.mojo` with `-O3 -I src -I experiments/native`.
It measures `explain` and a separate completed `run`, changing both the
input and captured offset. On Linux x86-64 without Python the median
times in nanoseconds were 25 and 104 at 257 positions (20 samples)
and 27 and 3,861 at 65,537 (10 samples). The repeated groups used
512 and 8 calls respectively. Inspection includes the placement report,
so its time is not a direct estimate of the saving from caching.

Keep binding per call. Caching a borrowed input or a capture would
need stronger invalidation guarantees than the current contract gives.
The SM75 executor client now checks alternating storage, sizes and
captures, an omitted stale mirror, a rejected length mismatch and a
fresh snapshot. It checks both staging capacities after warm-up. A
caller supplying a same-length mirror still guarantees its contents.

### 37. Prove more results from the expression

Extend the existing integer facts and selection rules for named operations.
For example, `positive_quotient(Int32(60))` returns a value in `[0, 60]`
for every Int32 input. Counting outputs strictly above 60 can return zero
after validating the original views, without reading or transferring them.

Test the boundary at 60, signed extremes, empty inputs, invalid slices and
changed captures. Keep unknown facts for opaque callbacks and unproved
arithmetic. Preserve all required writes and avoid floating-point reassociation.

#### Bounds for guarded division

The existing lane and scalar maps share one integer fact transfer
interface. A named positive quotient with dividend `n` produces values
between `min(0, n)` and `max(0, n)`. The proof needs no sign change,
including at the signed minimum. It assumes neither order nor uniqueness.
Opaque stages retain unknown bounds.

An initial test caught a missing conformance that prevented using the
proof. After correction, Linux passed both optimization levels for the
boundary, extreme dividends, changed captures and invalid domain. An
instrumented producer recorded zero reads for a proven zero count and
empty compaction. Pack and lane selection regressions passed, as did
the native guarded client. The SM75 test checks zero transfers and waits
for the same proof with a resident input.

### 38. Test automatic placement on unseen workloads

Use the same eligibility rules and cost comparison for every executor.
Measure through completion, including preparation, transfers, scratch,
reuse and waits. Compare automatic choices with eligible forced executions
on sizes, strides, hit rates and residency combinations withheld from tuning.

Report the time lost to a slower choice and cases with no matching sample.
Keep the conservative default when evidence is insufficient. A cost estimate
cannot override a capability check, a storage limit or a caller's constraint.

#### Held-out compaction requests

The native host and device clients share `experiments/native/placement.mojo`.
They train once on 4,097 contiguous host positions with roughly half the
values selected. Each trial checks ordered output and compares the median
of five batches of completed calls for each eligible route. The last
column is the chosen route's forced time minus the fastest forced time
in nanoseconds. Automatic dispatch is timed separately. A negative
backend time marks an excluded route.

On Linux x86-64 at O3, 10 of 12 trials had no matching sample. Only
the two contiguous 4,097-position trials matched. All six stride-three
trials required scalar execution. Of the six contiguous trials, automatic
placement picked the fastest measured route three times. The other
choices cost 3, 392 and 18,550 ns per call in this run. At 65,537 positions
SIMD won with 8,192 hits and scalar won with 57,344. Hit rates can change
the winner without changing the input layout. Keep the conservative
fallback and avoid extrapolating a threshold from this machine. The
device version adds mirror trials and cross-compiled for SM75.

### 39. Share a selection between connected consumers

Start with a caller that needs both the compacted values and their count.
Use the length of the completed host result or the existing device count
and live prefix. Keep a device consumer on the same stream when it accepts
that representation. A count alone must still avoid projection and compaction.

Verify zero, partial and full matches. Compared with compaction alone,
requesting both results must add no traversal, download or wait.
Preserve explicit completion when a caller needs the exact length on the
host. Never replay submitted work on another backend. Keep ordered
iteration and effects on the host.

#### Two consumers of one compact result

Use the [existing compact result](../reference/arrays.md#multiple-inputs-and-terminal-results).
A new combined terminal would duplicate information already owned by the
list or workspace. On Linux, instrumentation at O0 and O3 showed four
producer reads for four positions and exactly zero, two or four projections
when obtaining both results. A separate count made zero projections.

The synchronous SM75 client checks one upload, eight count bytes and
only the live value bytes. The queued client checks that a consumer of
`resident(work)` reads the count on the device and downloads only its final
dense result with one wait. Both clients cross-compiled. Separate calls
remain independent and an explicit host length read still needs completion.

### 40. Qualify Python-free execution

Build representative native clients from source and precompiled packages.
Run them with no accessible Python interpreter, `libpython` or Python
packages, including NumPy and the MAX Python bindings. Start with a cold
cache so preparation runs too. Check dynamic loading as well as direct
dependencies. A clean link report alone cannot rule out runtime imports.

Verify ordinary host execution without MAX, then the optional executor
with native MAX. Exercise inspection, forced and automatic placement,
completion and failure paths. Record actual scalar and SIMD runs on Linux,
Metal on the M2 Max and CUDA on a High-RAM T4. Record build time, binary
size, allocations, transfers, waits and completed timings. Mark any target
where isolation or execution could not be verified as unverified.

#### Linux qualification

The tests used the implementation at `fb0307c`, Mojo 1.3.0
(`421b1046`) and MAX 26.8.0 for the optional adapter. Each matrix
combines source and precompiled imports with O0 and O3 and treats warnings
as errors.

| Linux x86-64 check | Result |
|---|---|
| Ordinary executor, fork, math and tuning without MAX | 16 isolated runs passed |
| Array, iteration and native example clients in the device environment | 64 isolated runs passed |
| Device host controls, including native MAX CPU storage | 24 isolated runs passed |
| Expected compiler diagnostics | 80 passed |
| NVIDIA SM75 builds for x86-64-v3 | 100 passed |
| Apple M2 AIR builds for auto, chain, executor, managed and the placement benchmark | 20 passed |

The [Linux isolation check](../contributing/development.md#checking-python-free-execution)
ran all 104 host cases in fresh filesystems. Some exercise the same
client in both environments. A separate Mojo control imported Python
successfully in the development environment. It had no direct
`libpython` dependency but failed to resolve `PyRun_SimpleString` in
isolation. This distinguishes a working check from a link-only test.

MAX's CPU context has a different target type from the one required by
`fp_gpu.Executor`. The default accelerator context was unavailable on
the workstation. The new host control checks both capture decisions
at compile time, then binds a host stage to storage allocated by
`DeviceContext.cpu()`. Accelerator execution requires a separate run.

With concurrent builds the O3 ordinary executor took 4.21 s from source
and 3.57 s from a package, producing 155,600-byte binaries. The O3 SM75
managed client took 16.30 and 14.98 s respectively and produced
806,888-byte binaries. The host package took 18.08 s to precompile.
These are observed build times with shared caches.

#### Tesla T4 isolation and placement

The High-RAM T4 had 54,750,392,320 bytes of host memory and driver
580.82.07. The worker verified the binaries and lockfiles against the
local hashes. All 100 accelerator checks passed on that device.
Four clients (`auto`, `executor`, `managed` and `chain`) also
ran in a separate PRoot filesystem at both optimization levels from
both import routes. All 16 passed. The Python control failed at the same
missing symbol as on Linux. These checks cover CPU fallback with a
host-only capture, forced rejection before transfer, forced GPU execution,
stream completion and a device consumer of a counted prefix.

For reproduction, start from an empty root containing the executables,
the ELF loader and the native libraries traced with `LD_DEBUG=libs`.
Provide the NVIDIA driver and its PTX JIT, NVVM and GPU compiler libraries.
Bind the operating system's `/dev`, `/sys` and `/proc` interfaces. Use an
empty environment with only the native library path, executable path and
fresh per-client home and cache directories. No interpreter, Python
packages or Python shared library was installed in that root. The first
attempt lacked the process interfaces needed for CUDA initialization.
The second lacked the PTX compiler. Supplying those native dependencies
resolved both failures.

The O3 placement benchmark ran separately from the isolation checks.
Of 24 held-out compactions, 22 lacked a matching calibration and 13
selected a slower route than the fastest forced measurement. For
65,537 contiguous positions, 57,344 hits and a current device mirror,
the forced GPU took 93.7 µs, against 598.6 µs for the selected SIMD
route. At 257 positions with 224 hits and a mirror, scalar took 2.0 µs
and GPU took 36.2 µs. A mirror removes an upload. It does not establish
that launch, download and completion will pay off.

The separate native `managed.mojo` benchmark ran after the matrices.
For 65,537 Int32 inputs the median completed times in microseconds
over three batches of eight O3 calls were as follows.

| Route | Dense | Count | Compact |
|---|---:|---:|---:|
| Scalar | 238.1 | 43.7 | 425.7 |
| SIMD | 256.3 | 13.1 | 363.2 |
| T4 with upload | 116.4 | 66.5 | 120.3 |
| T4 with current mirror | 71.5 | 30.9 | 74.0 |

The first group of three GPU calls grew four device buffers and three
pinned buffers with ordinary inputs. Switching to the current mirror
grew two device buffers and one pinned buffer. After warm-up all 1,944
timed calls across the benchmark reused staging capacity. Each group
uploaded 786,444 bytes with ordinary inputs or zero with a mirror,
downloaded 384,496 bytes and waited four times. The initial mirror
snapshot is outside those totals. Colab confirmed session termination.

#### Qualification limits

The M2 Max was unreachable over SSH during this pass. Metal execution,
Python isolation and timings on Apple silicon remain unverified for
this revision. The AIR builds only establish cross-compilation.
The targeted test matrix excludes the full repository suite and the
Python Graph experiments.

## Architectural consolidation

This cycle keeps the same user expressions, outputs, errors and placement
decisions. The host package remains independent of MAX. Execution stays
Python-free. Adding a scalar representation must leave the logical plan,
traversal algorithms and placement policy unchanged. Native specialization
needs a documented capability and a generic route wherever one exists.

### 41. Derive representation from types

Lossless host proofs and exact selection arithmetic share a fixed-width
domain of integral representations of at most four bytes. Integer facts
also admit native `Int`. The private profile checks at
specialization because Mojo 1.3 cannot evaluate `size_of` in a `where`
clause. A lossy profile still fails at compile time. Count traffic uses
the stored Int64 word and compact output uses its projected element type.

### 42. Put proofs with operations

`positive_quotient` binds the bounds proof and the guarded operation together.
Its declared return type uses the private `_Quotient[d]` alias. Calls and
the captured scalar stay the same. The proof is a compile-time function
parameter. Arbitrary captured functions use the same conservative default
as unrecognized pointwise maps. They cannot inherit the named operation's
proof or calibration.

### 43. Share request interpretation

`arrays._actions` owns terminal construction, including the copies of fork
and selection stages and the borrow of scan seeds. Both `explain` and `run`
use it. The overloads retain the result type and individual source origins.
Dense output depends on all the bound input types. A dense count still
validates the full domain and can return its length without reading values.

### 44. Share resource requirements

Each managed call validates the full domain before projecting demand.
The transfer estimate, staging and rebasing use the same interval per
slot. A current mirror uses the original coordinate system. Its upload
cost is zero.

The optional adapter supplies its own layout type. A selection carries
the native workspace sizes, a reduction carries its scratch word count,
and row operations retain a checked batch. Submission uses these values
from the current call. Inspection reserves no buffers. Separate calls
recheck their own inputs, so changing lengths or omitting an outdated
mirror takes effect immediately. Native enqueue functions still validate
the buffers they receive.

### 45. Centralize placement

`iteration._placement` derives device eligibility and its first exclusion
from the same checks. The report and the decision share one set of costs.
A cheaper SIMD rate counts only when the job can use packs. A valid
override takes precedence. Without a decisive cost difference, the
placement policy preserves its residence preference. A mirrored input
has a current host copy and a host result still requires completion.

### 46. Consolidate MAX adapters

Caller-owned dense inspection and execution share one preparation routine.
The caller-owned, managed, forked and queued routes all use the same native
tensor write. MAX owns submission and physical computation. The pool owns
its pinned and device capacities and detaches uploaded snapshots from
reusable slots. Native host and device allocation calls remain distinct.
Caller-owned whole-buffer copies retain their explicit transfer and wait
permissions.

### 47. Guard architectural boundaries

The module tests check dependency direction, ownership of terminal actions
and common forms of dispatch on concrete numeric types. The source check
is a guard against direct comparisons. It cannot detect every indirect
specialization. A shared client runs a sliced map and stable compaction
on signed and unsigned 8-, 16- and 32-bit values, checking the tail,
order and traffic against independent expectations. Other clients cover
mixed input and output widths, opaque captures and floating-point maps.

### 48. Qualify consolidation

The checks used the implementation at `8a04919`, Mojo 1.3.0
(`421b1046`) and MAX 26.8.0. The targeted matrices combine source and
precompiled imports at O0 and O3 with warnings as errors.

| Check | Result |
|---|---|
| Linux native-only host filesystems | 108 passed across the ordinary and device environments |
| Targeted rejection diagnostics | 92 passed |
| Linux builds for SM75 with x86-64-v3 | 100 passed |
| Tesla T4 execution | 100 passed |
| Tesla T4 reruns without Python in a separate filesystem | 16 passed |
| Apple M2 AIR cross-compilation | 20 passed |
| M2 Max host and Metal execution | 44 passed, including 16 accelerator runs |
| M2 Max reruns with reads of Python paths denied | 44 passed |
| Linux precompiled O3 suite | 1,154 passed |
| Linux precompiled rejection suite | 2,938 passed |
| Executable documentation examples | 572 passed |
| Tooling tests | 117 passed |

The Linux isolation matrix comprises 16 checks without MAX, 68 ordinary
clients built in the device environment and 24 native host controls.
The M2 Max ran macOS 26.6.2 and Xcode 27.3. The Mac runs used a clean
environment and inspected loaded libraries. A second run used
`sandbox-exec` to deny reads of paths containing Python. The Python
control succeeded in development and failed in isolation on both hosts.
The missing symbols were `PyRun_SimpleString` on Linux and `Py_NewRef`
on macOS. The Mac check restricts paths on the host filesystem. Linux
uses a separate filesystem. Both native O3 benchmarks completed on the
Mac. SSH timed out during the original retrieval of their timing logs.
[Pass 56](#56-qualify-placement) recovered the Mac measurements.
The comparison below covers the T4 machine only.

The High-RAM T4 ran driver 580.82.07. The worker checked the hashes of
the executables and pinned environment files before running them. The
`auto`, `executor`, `managed` and `chain` clients also passed with fresh
caches in the PRoot filesystem described in pass 40. The Python control
failed there at `PyRun_SimpleString`. Colab confirmed session termination.

One rejection marker expected the private spelling `_ParallelMonoid`.
The compiler reported `ParallelMonoid` at the same failing call with
both revisions. The corrected marker passed against source and the
precompiled package. The separate Python Graph experiment was excluded.

#### Build comparison

On the Linux workstation, the same pass 40 clients imported source from
`5f46bf4` and `8a04919` in the device environment. Each O3 build used
two compiler jobs and a fresh Modular cache. The order was prior, current,
current, prior. Times are means of two builds per revision.

| Client | Pass 40 | Pass 48 | Pass 40 bytes | Pass 48 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 3.17 s | 3.24 s | 155,600 | 157,328 |
| Managed SM75 executor | 9.04 s | 9.18 s | 806,888 | 832,256 |

#### Completed work on the T4 machine

The native `managed.mojo` benchmark used the same revision order after
the checks finished. Each entry gives pass 40 and pass 48 microseconds
per completed call for 65,537 Int32 values. Each median uses six batches
of eight calls. The mirror snapshot precedes timing.

| Route | Dense | Count | Compact |
|---|---:|---:|---:|
| Scalar | 255.06 → 256.67 | 44.15 → 44.63 | 436.61 → 420.76 |
| SIMD | 261.49 → 258.85 | 13.07 → 10.01 | 364.07 → 371.43 |
| T4 with upload | 101.44 → 107.16 | 67.88 → 72.04 | 110.43 → 115.70 |
| T4 with current mirror | 57.23 → 57.20 | 32.82 → 33.05 | 71.31 → 68.57 |

For these inputs a group of the three terminals uploaded 786,444 bytes
or zero with a current mirror, downloaded 384,496 bytes and waited four
times on both revisions. Warm-up grew four device and three pinned
buffers with upload, then two device and one pinned buffer with the
mirror. Timed calls reused capacity throughout.

Across two widths, three lengths, four routes and three terminals, the
median of the 72 current-to-prior time ratios was 0.99. The range was
0.73 to 1.67. **Scalar count regressed** on this host for 65,537 Int16
inputs (42.04 to 70.21 µs) and 8,193 inputs (5.46 to 8.48 µs).
Both O3 binaries use a comparison and accumulation per element in the
scalar loop. The cause of the timing difference remains open.

In the separate placement benchmark, 22 of 24 held-out compactions
lacked a matching calibration and 13 chose a slower route than the
fastest forced measurement, the same totals as pass 40. For 65,537
contiguous positions with 57,344 hits and a current mirror, the chosen
SIMD route took 658.6 µs when forced and the T4 took 81.3 µs. The
shared policy still depends on the coverage of the supplied measurements.

## Placement evidence and predictable costs

This cycle starts at `c1e33de`. Preserve Python-free execution and ordinary
host imports. FP chooses among legal implementations of the same logical
job. MAX owns device execution. Calibration is explicit and local to an
executor. Inspection never benchmarks, reads input values or submits work.

### 49. Isolate scalar counting

`experiments/native/count.mojo` compares the predicate loop, forced scalar
selection and the managed scalar executor on the same data. It checks
each result for signed and unsigned 8-, 16- and 32-bit inputs at lengths
257, 8,193 and 65,537. The threshold of seven keeps the distribution
comparable across signs.

On a Ryzen 9 9950X3D, the identical O3 client targeted x86-64-v3 with
Mojo 1.3.0. It ran on one pinned core in forward and reverse revision
order from pass 40 through pass 47. Pass 48 used the pass 47 code.
For 65,537 Int16 inputs, medians over ten batches were as follows.

| Source | Predicate | Selection | Managed |
|---|---:|---:|---:|
| Pass 40 | 13.90 µs | 14.20 µs | 14.01 µs |
| Pass 47 | 13.92 µs | 14.22 µs | 14.03 µs |

The managed medians across all eight builds ranged from 14.01 to
14.04 µs. For 8,193 inputs they ranged from 1.77 to 1.78 µs.
This standalone host experiment did not reproduce the slowdown in
the combined MAX benchmark on the T4 host. It leaves that observation
open. There is no evidence here for a change to generic traversal.

### 50. Separate identity and measurements

`arrays._calibration` separates the target, typed plan, operation symbols,
scalar representation and pack layout from length, movement and scratch.
Recording and lookup share the same exact match. Lookup borrows the
stored sample by index, avoiding a copy of the key's owned strings.
Replacing one length leaves measurements at other lengths intact.

### 51. Measure native execution

The native host and device benchmarks retain the original single-sample
compaction trial. A separate executor records 129, 1,025, 16,385 and
98,305 positions. It withholds 257, 4,097 and 65,537 positions. The
new matrix covers dense conversion, reduction, count and compaction
with Int16 and Int32 inputs, steps one and three, and a different
selection density during training. Device trials include current mirrors.

Each `train` or `held` row records the operation, input representation,
length, step, threshold, result length or hits, and mirror status. The
next three times in nanoseconds cover the first call for each route,
then three warmed medians follow in scalar, SIMD and device order.
The first call can reuse capacity from previous cases. Negative times
mark unavailable routes. Each `choice` row follows the pass 38 format.
The host run checked 64 training cases and 72 held-out cases.

### 52. Evaluate interpolation

`ex.tuning.interpolate = True` opts into estimates between recorded
lengths. Supplied costs take precedence, then exact samples. The default
is still exact lookup. An estimate requires a shorter and a longer
measurement of the same operation and target. Use comparable distributions.
The extra compatibility checks require one affine input, at least two
positions, the same input representation, stride, residency, pack
eligibility and a single row. Merged slots and multiple rows retain
exact lookup. Ineligible implementations stay excluded.

Interpolate completed execution times linearly in length, then recover
per-position rates. Interpolate fixed costs and byte rates separately.
Price the current request's transfers, scratch and compilation reuse
once. The nearest compatible neighbours win regardless of insertion order.
With insufficient evidence the original default applies.

In a Linux O3 trial, the `default` row and the last column of `choice`
compared the two policies against the same forced measurements. Total
excess time across 72 held-out requests fell from 40.52 to 11.21 µs.
Six compactions still chose a slower route. This comparison weights each
case once. The absolute times and winners depend on the machine.

### 53. Carry cardinality proofs

The shared selection plan now supplies the proven match count and the
separate decision to skip traversal. Full compaction still projects every
matching value. Empty compaction can return immediately. Storage checks
and the download upper bound retain the full capacity contract.

Interpolation keeps proven full, proven empty and unknown selections
separate. A proven partial result falls back to exact lookup. Equal
observed densities confer no proof. The estimate never samples values.
The existing exact key still omits captures and input distributions.

### 54. Explain estimates

The former inspection API reported estimate origin, optional interpolation bounds and a proven count.
An override can choose another eligible backend without changing the
evidence. `calibrated` still means exact. Read the movement, preparation
and route totals alongside `decision.reason` to distinguish an estimated
choice from an override or a capability constraint.

### 55. Protect ownership

The module checks keep interpolation out of adapters, logical actions
and the general placement policy. Array inspection has no timing dependency.
A managed device test prices a strided input with a current mirror.
It changes the stride, residency and override independently. Only actual
execution may change staging allocations, transfers or waits.

### 56. Qualify placement

The implementation at `395f203` used Mojo 1.3.0 (`421b1046`) and MAX
26.8.0. The targeted clients used source and package imports at O0 and
O3 with warnings as errors. Benchmarks used O3. The optional Python
Graph experiment was outside this cycle.

| Check | Result |
|---|---:|
| Linux isolated host clients, including 16 without MAX and 24 MAX controls | 108 passed |
| Targeted rejections | 92 passed |
| Linux precompiled O3 suite | 1,154 passed |
| Linux precompiled rejection suite | 2,938 passed |
| Executable documentation examples | 572 passed |
| Tooling | 118 passed |
| Apple M2 AIR builds | 20 passed |
| M2 Max host and Metal checks, including 16 accelerator cases | 44 passed |
| M2 Max reruns with reads of Python paths denied | 44 passed |
| SM75 builds with x86-64-v3 | 100 passed |
| High-RAM Tesla T4 execution | 100 passed |
| T4 reruns in a filesystem without Python | 16 passed |

The pass 48 isolation controls were repeated. The M2 Max used macOS
26.6.2 and Xcode 27.3. The Python control worked in development and
failed to resolve `Py_NewRef` under the Mac restriction. On Linux the
control failed to resolve `PyRun_SimpleString` in isolation. The first
package audit detected documentation changing during generation. A
fresh build with stable inputs passed. The documentation inventory test
was updated for the new `EstimateSource` export and rerun.

#### Placement on held-out lengths

Each case contributes one completed call. The loss is the chosen
route's forced time minus the fastest eligible forced time. Both policies
use the same forced measurements. The comparison isolates route choice.
The experiment also times automatic execution separately. Linux figures
are medians of three runs on a pinned core after compilation finished.
The M2 Max and T4 runs include both host inputs and current mirrors.

| Machine | Cases | Slower choices, default → interpolation | Total excess time | Largest loss |
|---|---:|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 35.83 → 14.67 µs | 17.92 → 7.19 µs |
| M2 Max | 144 | 30 → 6 | 80.10 → 16.52 µs | 15.25 → 7.75 µs |
| Tesla T4 host and device | 144 | 33 → 5 | 5,144.11 → 17.03 µs | 543.30 → 6.76 µs |

On the T4 host, summing the forced times for the selected routes gave
8.18 ms with the default and 3.05 ms with interpolation. Independently
timed automatic calls with interpolation summed to 3.11 ms. The
corresponding M2 Max totals were 2.19, 2.13 and 2.16 ms. Interpolation
chose the T4 for 24 cases and chose host execution for every Mac case.
The T4 worker checked the hashes before execution. It ran driver 580.82.07.
Colab confirmed termination.

The T4 improvement was concentrated at 65,537 positions. At 257 positions
total excess time rose from 1.07 to 1.32 µs. Four of the five remaining
T4 misses and all six Mac misses involved compaction. In the original
single-sample trial the T4 default still missed 13 of 24 choices. The
new comparison uses a richer set of measurements and different operations.
No threshold or measured rates ship with the library.

#### Scalar counting and build costs

Using the same pass 48 and pass 56 sources on Linux, the pass 49
benchmark showed a slowdown in the managed Int16 case at 65,537
positions. Across 16 runs per revision in alternating order, median
time rose from 14.01 to 15.96 µs. A sweep of intermediate builds first
showed the change at pass 53. The separate predicate and direct
selection loops stayed near 14 µs. Compiling only the managed layer
of the same client (`range(2, 3)` in the layer loop) gave 14.04 and
14.05 µs. The effect depends on the surrounding program. The cause
remains unresolved.

Recovered pass 48 Mac logs and the pass 56 run show 21.62 and
21.38 µs for the corresponding scalar count in `managed.mojo`.
On the same T4 machine, the pass 40, 48 and 56 binaries took 49.03,
66.49 and 44.59 µs respectively. They ran in that order and then in
reverse. Each median uses six batches of eight completed calls. The
earlier T4 slowdown was visible in the pass 48 binary. Its cause is
still unknown. These observations do not justify a width-specific path.

For 65,537 Int32 inputs the T4 count took 68.32 µs with upload and
34.14 µs with a current mirror. Warmed staging capacity, byte counts
and waits matched pass 48 across dense, count and compact requests.

The workstation rebuilt the same pass 48 client sources with both
library revisions, two compiler jobs, O3 and fresh Modular caches.
Build order was prior, current, current, prior. Times are means of
two builds per revision. The pass 48 comparison used older pass 40 clients.

| Client | Pass 48 | Pass 56 | Pass 48 bytes | Pass 56 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 3.17 s | 3.19 s | 183,648 | 184,600 |
| Managed SM75 executor | 10.86 s | 10.95 s | 1,284,536 | 1,295,816 |

## Explicit native calibration

Passes 57–64 start from `db42692`. Keep the same logical job, terminal
and input bindings for inspection, calibration and execution. Only an
explicit calibration call may time repeated evaluations. Normal runs
never train. FP selects eligible implementations and MAX performs the
device work. Execution stays Python-free.

### 57. Unify measurement compatibility

Exact lookup and replacement use the same compatibility checks as
interpolation, then require equal workload dimensions. A known full
selection and an unknown one previously shared an exact key. Recording
the second measurement now leaves the first intact. Equally long
mirrored slices with different strides also require separate samples.
A partial proof can only match its exact length and count.

### 58. Describe input access

The same traversal now records dtype, residency, offset and stride for
each leaf before merging transfer intervals. Reusing a slot preserves
the order of its uses and stages its data once. Swapping the mirrored
input of a zip changes the key even when total upload bytes stay equal.

### 59. Measure lookup overhead

The executor groups compatible measurements and uses binary search
within each group. Recording may shift later points. Inspection visits
each distinct family at most once. No hash of stage names is needed.

`experiments/native/lookup.mojo` times inspection on one pinned Linux
core at O3. With 256 lengths of one job, exact lookup at the last length
went from 98 to 37 ns, the preceding gap from 1163 to 43 ns and an
out-of-range miss from 1146 to 26 ns. Empty-table inspection took
16–17 ns. These medians describe this workload and machine only.

### 60. Share timing

The native placement and lookup probes share one explicit timer. It
returns the first completed result for verification and the first-call
time separately. Five batches then give a median warm time per call.
The standard library keeps each result observable, including tuples
and scalar counts. Errors propagate immediately. Timing has no
dependency on array operations, backends or Python.

### 61. Calibrate a dense request

`executor.calibrate(job, Dense(), xs)` uses the same inputs and placement
checks as `run`. Each timed call sets the candidate on a local settings
copy. The executor keeps its settings even on failure. Record one sample
only after every eligible route completes. A failing accelerator test
preserves the previous sample after the CPU batches finish.

Only measured routes receive prices. Relaxing a scratch limit cannot
create a missing device price. Manual rates and completed nanoseconds
are separate measurement conventions and cannot form a common interval.

### 62. Cover synchronous terminals

Overloads retain the native request signatures and delegate to the
same timer for forks, guarded counts, compact projections, reductions
and prefixes. Dense counts only validate the domain. Callers supply
representative inputs one at a time. No seed, source or result is
retained in the table.

The scan overload uses the same seed and row validation as execution.
Mojo 1.3 reflects the step as `<unprintable>`. Distinct transitions of
the same type could collide. The existing identity check therefore
rejects timing such scans, as it does for unidentifiable map stages.

### 63. Interpolate multi-input work

The access checks from Pass 58 replace the single-input restriction.
Each leaf must match, including repeated uses and the position of a
mirrored slot. The current request still supplies its own merged transfer
intervals. A zip can use a shorter right operand when the two input
domains differ. The native placement probe times calibration of a zip
at 257 and 65,537 positions and inspects a held-out length of 4,097.

### 64. Qualify the interface

The implementation at `f4ac75c` used Mojo 1.3.0 (`421b1046`) and the
pinned MAX environment. The optional Python Graph experiment was
outside this qualification. Targeted clients used source and precompiled
imports, O0 and O3, with warnings as errors.

| Check | Result |
|---|---:|
| Isolated Linux host runs, including 16 without MAX and 24 MAX controls | 112 |
| Targeted rejection checks | 92 |
| Linux precompiled O3 suite | 1,155 |
| Linux precompiled rejection suite | 2,938 |
| Documentation examples, four runs each | 576 |
| Tooling tests | 118 |
| Apple M2 AIR builds | 20 |
| M2 Max host and Metal runs | 44 |
| M2 Max reruns with reads of Python paths denied | 44 |
| SM75 builds for x86-64-v3 | 100 |
| High-RAM Tesla T4 executions | 100 |
| T4 reruns in a filesystem without Python | 16 |

The first tooling run flagged the previous count of 143 examples.
The reviewed inventory now includes the calibration example. Both
Linux package formats, API documentation and the strict site build
passed. The O3 Linux math and fork clients had no timer or
`clock_gettime` symbol. Both were present in the calibration clients.

The Python controls failed to resolve `PyRun_SimpleString` under Linux
isolation and `Py_NewRef` on macOS 26.6.2 with Xcode 27.3. The M2 Max
and T4 verified input checksums before execution. The T4 used
driver 580.82.07. Colab confirmed termination.

#### What calibration costs

The native zip probe starts with host lists. The preparation column
includes inspection and, at the two measured lengths, calibration across
all eligible routes. At 4,097 it only inspects. The last column times
a separate warm `run` returning an owned list. All times are in µs.
The first measurement can include one-time setup. Linux results are
medians of three runs on a pinned core after compilation finished.

| Machine | Positions | Preparation | Warm call |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 257 | 40.25 | 0.108 |
| | 65,537 | 413.99 | 5.280 |
| | 4,097 | 0.27 | 0.325 |
| M2 Max | 257 | 37,790 | 0.406 |
| | 65,537 | 7,485 | 13.500 |
| | 4,097 | 1.00 | 1.000 |
| Tesla T4 host and device | 257 | 4,714.35 | 0.498 |
| | 65,537 | 4,771.74 | 17.361 |
| | 4,097 | 0.92 | 1.512 |

Calibration can cost many calls. Reserve it for repeatable workloads
that justify the upfront measurements. With the final shared timer,
the pinned Linux lookup probe at 256 lengths reported 52 ns for an
exact hit, 62 ns for interpolation and 40 ns for an out-of-range miss.

#### Placement and build comparisons

The separate [placement sweep](#placement-on-held-out-lengths) uses
externally timed rates. Each held-out request contributes one call.
The excess time compares each policy's selected route to the fastest
eligible route using the same forced timings. It excludes training.

| Machine | Cases | Slower choices, default → interpolation | Total excess time |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 36.67 → 14.56 µs |
| M2 Max | 144 | 29 → 7 | 105.89 → 16.19 µs |
| Tesla T4 host and device | 144 | 31 → 5 | 4,526.20 → 51.59 µs |

Interpolation selected the T4 for 22 requests and the host for all
Mac requests. All five remaining T4 misses involved compaction. One
strided request at 65,537 positions accounted for 48.57 µs of the
remaining excess. Input data and captured values can still affect
the best choice.

The earlier [scalar count variation](#scalar-counting-and-build-costs)
remains sensitive to the binary. In six runs per build in alternating
order on Linux, the median managed Int16 count at 65,537 positions
was 16.20 µs for Pass 56 and 14.24 µs for Pass 64. The direct selection
loop was 14.15 and 14.12 µs.

The separate managed benchmark showed a slower forced scalar count
for the same size and type. On the Colab CPU the two binaries ran
in both orders, giving 43.17 and 48.55 µs. Separate M2 Max runs
gave 21.38 and 22.25 µs. The cause remains unresolved. Neither
observation justifies a type-specific path. The warmed allocation,
transfer and wait counts matched Pass 56 on both machines.

Cold builds used the same Pass 56 client sources, two compiler jobs
and fresh caches in prior, current, current, prior order. Times are
means of two O3 builds per revision. These measure existing clients
that do not call `calibrate`.

| Client | Pass 56 | Pass 64 | Pass 56 bytes | Pass 64 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 3.21 s | 3.33 s | 184,600 | 184,744 |
| Managed SM75 executor | 11.24 s | 11.49 s | 1,337,712 | 1,355,264 |

## Simplify the public array API

Passes 65–72 start at `a5708dc`. A caller describes independent work
once, chooses a terminal and supplies the same arguments to `explain`,
`run` and `calibrate`. Only calibration may repeat completed evaluations
for timing. Preserve existing calls, result types and failure order.
Execution stays Python-free. MAX owns GPU traversal and fusion.

### 65. Establish the public contract

| Use | Public entry point |
|---|---|
| Independent reusable computation | Start a `Plan` with `slot[i]()` |
| Work already bound to storage | Use `Expression` and keep the original origins |
| Desired result | Pass `Dense`, `Count`, `Compact`, `Reduction`, `Prefix` or `Scan` |
| Completed, owned results | Accept an `Execution` and call `run` |
| Placement and measurement | Inspect a `Report` and keep `Tuning` local to the executor |
| Queued results | Use the explicit MAX submission and completion operations |

At baseline, `Execution` has eight overloads per verb. Only single-input
dense jobs have a list shortcut. The portable executor test covers all
six terminals using public imports. Its heterogeneous zip checks the
shorter domain, guarded projection, and reuse of a measurement. Preserve
the existing bound and caller-owned paths for their distinct contracts.

### 66. Unify input binding

All three verbs accept heterogeneous lists and explicit descriptors in
any slot. Mojo rejected forwarding a pack and an embedded borrow of
one member as separate arguments. The adapter keeps the original pack
variadic and borrows each descriptor until the synchronous invocation
returns. It copies no list or mirror. Scan seeds remain a separate
borrow. The first version computed output types separately from the
binding. Pass 72 replaces that calculation with the binding itself.

### 67. Share request interpretation

This pass left seven overloads per verb. A stateless request selects either
metadata-only length or a typed write. Other results come directly
from the action type, including the scan that borrows its seeds. A
private bound keeps reductions and scans out of the stateless overload.
The single-list adapter initially preserved the `xs=` keyword and explicit
dtype arguments. [Pass 115](#remove-compatibility-layers) removed it.
All routes share the same input adapter.

### 68. Support public generic clients

Generic clients can constrain a descriptor with `ArraySource` and an
executor with `Execution`. The portable benchmark names its plan with
`type_of(job)` and its owned result with `type_of(ex.run(...))`. Neither
requires a private planner node, binding formula or staging operation.

### 69. Align filtering with map

`filter(p)` uses the ordinary stage adapter for the library identity.
The first map removes that identity before binding. Consequently
`filter(p).map(f)` and `select(p, f)` have identical types, device
captures and calibration keys. Later maps compose inside the guard.
Count skips projection and Compact retains input order.

### 70. Make the fork hint optional

`fork(left, right)` delegates to `fork[False]`. Both have the same
job type, read the producer directly and reserve no producer buffer.
`fork[True]` retains the original storage policy. Mojo requires
defaulted parameters to follow required parameters, so a forwarding
overload preserves the original explicit argument order.

### 71. Clarify configuration and diagnostics

Both packages introduced `Costs` as an alias of `DenseCosts`.
[Pass 115](#remove-compatibility-layers) made `Costs` the sole type
with the same fields and constructor. Supplied rates take precedence over exact
measurements, then optional interpolation. Report the source through
`estimate_source()` separately from route eligibility and forced
placement. A missing estimate leaves the existing policy in charge.

### 72. Qualify the public API

The new [portable example](../reference/arrays.md) exercises the same
job with ordinary lists and a generic executor. The calibration example
uses the same spelling. These passes reduced the executor overload count
from 24 to 21 and added two package exports, `ArraySource` and `Costs`.

The first Metal and SM75 builds exposed a problem in both precompiled
GPU imports. A map stage defined in another module left its output
element unresolved. A reduced client reproduced this with a list
and with a descriptor. The final implementation derives the owned
result through the existing native binding. For a list, `type_of`
obtains the descriptor type without allocation. The running job always
borrows the actual inputs. This removes the parallel element calculation
from every node and preserves the caller's origins.

#### Pass 72 verification

The qualified `src` tree is `85b4b165775f414ad87305e06d482014b102c99f`
on Mojo 1.3.0 (`421b1046`) with the locked MAX environment. Targeted
clients used source and precompiled imports at O0 and O3 with warnings
as errors. After the precompiled client fix, the first package audit
detected documentation changes during verification. Both package formats
and the full checks passed on a stable snapshot.

| Check | Passed |
|---|---:|
| Linux precompiled O3 suite | 1,156 |
| Expected compile failures | 2,938 |
| Isolated Linux runs, including 16 without MAX and 24 MAX host controls | 116 |
| Targeted rejection checks | 92 |
| Executable examples, 145 at four configurations | 580 |
| Tooling tests | 118 |
| Apple M2 AIR builds | 20 |
| M2 Max host and Metal runs | 44 |
| M2 Max reruns with access to Python paths denied | 44 |
| SM75 builds for x86-64-v3 | 100 |
| High-RAM Tesla T4 executions | 100 |
| T4 reruns in a filesystem without Python | 16 |

The Python control failed under isolation on all three machines.
The Linux O3 math and fork clients had no dynamic `clock_gettime`
reference. The calibration clients did. The Mac used macOS 26.6.2
and Xcode 27.3. The T4 used driver 580.82.07. A Colab connection
dropped during verification. The original worker kept running and
the recovered logs covered every binary. Colab confirmed termination.
The separate Python Graph experiment remains outside native qualification.

#### Placement, movement and build costs

The [held-out sweep](#placement-on-held-out-lengths) compared one call
per case against the fastest eligible forced route. The last column
sums the excess time without training. Linux uses medians of three
runs pinned to one core.

| Machine | Cases | Slower choices, default → interpolation | Total excess time |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 40.45 → 14.63 µs |
| M2 Max | 144 | 31 → 3 | 108.18 → 14.48 µs |
| Tesla T4 host and device | 144 | 33 → 5 | 4,391.02 → 52.87 µs |

Interpolation chose the T4 for 22 requests and kept all Mac results
on the host. One strided compaction accounted for 52.26 µs of the
remaining T4 excess. Interpolation stays opt-in. For the two-list
zip at 65,537 positions the preparation and warm call took 414.06
and 5.14 µs on Linux, 6,915 and 10 µs on the Mac, and 4,590.21
and 18.29 µs on Colab. Preparation includes inspection and calibration
of all eligible routes. A warm call returns an owned host list.

Allocation, upload, download and wait counts matched Pass 64 for
host inputs and current device mirrors on both accelerators. At 65,537
positions the median forced scalar Int16 count in the managed benchmark
changed from 50.03 to 53.05 µs on the Colab CPU and from 22.25 to
21.50 µs in separate Mac runs. The pinned Linux count probe gave
14.23 and 14.24 µs. The variation remains unexplained. No dtype-specific
implementation was added.

Cold builds used fresh caches, two compiler jobs and Pass 64 clients
in prior, current, current, prior order. Only the GPU helper's private
source import changed to the new public bound. These are means of two
O3 builds per revision. The Pass 64 clients include calibration tests,
so the builds differ from the earlier Pass 56 client comparison.

| Client | Pass 64 | Pass 72 | Pass 64 bytes | Pass 72 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 3.97 s | 4.24 s | 387,176 | 401,648 |
| Managed SM75 executor | 12.13 s | 12.44 s | 1,486,896 | 1,485,200 |

## Simplify everyday array jobs

Passes 73–80 start at `8121e1e`. Preserve all explicit calls, native
borrows, error order and the separation between ordered iterators and
independent reads. Only a synchronous accelerator executor authorizes
automatic staging and completion. Keep native execution Python-free.

### 73. Usability contract

Use executable clients with public imports. Count distinct imported
names, explicit slot indices, adapters, terminal arguments and type
arguments at call sites. Keep the job reusable across calls. The
baseline [examples](../reference/arrays.md) and tests cover these tasks.

| Task | Client | Baseline cost |
|---|---|---|
| Transform and combine two lists | `array_compare.mojo` | Two slot indices, one static adapter and an explicit dense request |
| Keep matches, inspect and transform | `array_job.mojo` | Six imports, one slot index and two compact requests |
| Reuse a job and count matches | `array_compare.mojo` | Explicit Count and Compact requests on the same job |
| Reduce, prefix and scan | `array_rows.mojo` | A regrouping permission, two mode flags and three scan types |
| Run the same computation on host and device | `test_expression_host.mojo` and `test_managed.mojo` | One executor argument, zero backend choices in the plan |
| Accept a reusable job | `experiments/native/measure.mojo` | A helper specialized with `type_of(job)` |

### 74. Default input

`slot()` defaults to slot zero and has the same plan type as `slot[0]()`.
The default parameter preserves explicit indices, reuse and
rejection of negative indices.

### 75. Natural results

All three verbs ask the job for its natural result through one typed
interface. Plain plans and forks select Dense. Guarded jobs select
Compact. The executor supplies the existing actions. Explicit requests
retain their original result types and share the same calibration keys.
The natural overload accepts sized inputs because an unconstrained
variadic pack also matched explicit reduction and scan requests.
Guarded requests have their own bound to distinguish a list from a
request. The same input adapter still validates every slot.

### 76. Named functions

Mojo rejected using a runtime thin function argument as the static
parameter of `stage`. A plan accepts `map[f]()`, `map[f](scalar)`,
`filter[p]()` and `zip_with[combine](other)`. Plain and guarded maps
share their overloads. Each adapter delegates to `stage` and the
existing callable method. No function pointer enters a launch.

### 77. Guarded composition

Each additional filter short-circuits after the prior tests. It sees
the value produced by preceding maps. The shared composition helper
drops the identity and uses the existing flow adapter for real maps.
Count evaluates the stages needed for membership and skips the final
projection. The existing selection traversal may evaluate a pure map
again for accepted output. The job stores a copy of its descriptor
when both consumers need it. No intermediate list is allocated.
A mixed-width test checks both divisions, independent rejection by
each predicate, stable order and a partial SIMD pack.

### 78. Generic jobs

`ArrayJob` is the existing natural-result contract. It requires neither
a wrapper nor a separate result formula. The portable `evaluate` client
forwards heterogeneous slots and returns `type_of(ex.run(job, *inputs))`.
It covers a dense zip, selection and fork with two different list types.
The native benchmark accepts any job in its shared measurement helpers.

### 79. Row requests

`scan[step](rows)` infers all three types and constructs the original
`Scan`. Its transition must return the same carry type it receives.
Mojo already accepts named parameters for `Prefix`, including
`reverse=True` and `exclusive=True`. Tests check type identity for
every direction and prefix mode. Regrouping still requires explicit
permission and scan seeds remain separate borrows.

### 80. Onboarding and qualification

The [API guide](../start/choosing-api.md) distinguishes eager pipelines,
ordered iteration, reusable jobs, direct span reads and queued tensor
work. The [iteration tutorial](../tutorial/iteration.md#reuse-an-independent-computation)
uses the same executable example as the [array reference](../reference/arrays.md).
The caller supplies an executor. No example needs to choose a backend
while constructing the job.

Compared with the public clients at `ba47ca9`, the examples now ask
the user for fewer details.

| Client | Before | After |
|---|---|---|
| `array_job.mojo` | Six imports, one slot index, two explicit requests | Five imports, no indices or requests |
| `array_compare.mojo` | Seven imports, one adapter, three explicit requests | Four imports, no adapter, only Count explicit |
| `array_rows.mojo` | Three scan types and two positional flags | Inferred types and named prefix parameters |

The comparison keeps both slot indices visible. The row example still
names its algebra and supplies its seeds. The same generic client on
CPU and GPU checks a heterogeneous fork and a guarded division, with
zeros in the first and last positions. Compile failures cover negative
indices, raising predicates and transitions that change the carry type.

#### Build cost

The comparison compiled the identical Pass 72 clients against `8121e1e`
and `dffbd41` with fresh caches, O3 and two compiler jobs. Each time
is the mean of two builds in prior, current, current, prior order.
These clients include the Pass 72 additions, so compare within this table.

| Client | Pass 72 | Pass 80 | Pass 72 bytes | Pass 80 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 5.210 s | 5.235 s | 591,800 | 591,664 |
| Managed SM75 executor | 13.085 s | 13.145 s | 1,545,664 | 1,545,576 |

#### Placement and execution

The [held-out sweep](#placement-on-held-out-lengths) measures how often
the chosen route was slower than the fastest eligible forced route.
Excess time sums the differences for one call per case and excludes
training. Linux results are medians of three runs pinned to one core.

| Machine | Cases | Slower choices, default → interpolation | Total excess time |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 35.62 → 14.50 µs |
| M2 Max | 144 | 30 → 6 | 112.19 → 16.01 µs |
| Tesla T4 host and device | 144 | 31 → 5 | 4,517.15 → 36.82 µs |

Interpolation kept all Mac results on the host and selected the T4
22 times. A strided compaction on 65,537 positions accounted for
35.33 µs of the remaining T4 excess. Interpolation remains opt-in.
For a two-list zip at that length, inspection and calibration together
took 414.80 µs on Linux, 6,954 µs on the Mac and 4,444.02 µs on Colab.
The corresponding warm calls took 5.30, 10 and 14.26 µs.

Warm allocation, pinned storage, upload, download and wait counters
matched Pass 72 for host inputs and device mirrors on both GPUs.
For the existing scalar Int16 count probe at 65,537 positions, medians
were 14.18 µs in both pinned Linux runs, 21.50 and 21.38 µs in separate
Mac runs, and 50.32 and 48.77 µs on the Colab CPU. These are observations
from the same general implementation across element types.

#### Pass 80 verification

The qualified `src` tree at `dffbd41` is
`b127e74b36a12227db5aa82d4c07731b72168ea8`. Both package formats
passed with Mojo 1.3.0 (`421b1046`). Targeted clients used source and
precompiled imports at O0 and O3 with warnings as errors.

| Check | Passed |
|---|---:|
| Linux precompiled O3 suite | 1,158 |
| Expected compile failures | 2,941 |
| Isolated Linux runs, including 16 without MAX and 24 MAX host controls | 124 |
| Targeted rejection checks | 104 |
| Executable examples, 147 at four configurations | 588 |
| Tooling tests | 118 |
| Apple M2 AIR builds | 20 |
| M2 Max host and Metal runs | 44 |
| M2 Max reruns with access to Python paths denied | 44 |
| SM75 builds for x86-64-v3 | 100 |
| High-RAM Tesla T4 executions | 100 |
| T4 reruns in a filesystem without Python | 16 |

The Python control failed under isolation on each machine. The Mac used
macOS 26.6.2 and Xcode 27.3. Colab used driver 580.82.07. A status
connection dropped during the T4 run. The same worker finished, its
logs covered every uploaded test and Colab confirmed termination.
The separate Python Graph experiment remains outside native qualification.

## Complete reusable array jobs

Passes 81–88 build on `dc7ee7d`. A complete job describes both the
computation and the desired result. Constructing it consumes a plan
and captures no input storage, executor or seeds. Execution borrows
the job and the current arguments. Keep explicit requests for several
consumers of the same plan. Equivalent forms share validation, result
types, placement and calibration. FP describes the work and MAX owns
device traversal. Native execution stays Python-free.

### 81. Scalar predicates

Use `filter[above](limit)` on a plain or already guarded job. The same
static stage adapter as `map` copies one scalar into the plan. Predicates
must return Bool and be pure and non-raising. At `b80ddbb`, the public count example used
an explicit request and a checked slice ending at the current input length.

### 82. Length-independent windows

Add `drop(n)` and `take(n)` before filtering. Resolve bounds relative
to each current domain at binding time. Follow iterator semantics for
negative and oversized counts. Keep strict slice validation and share
the existing affine composition, staging and calibration machinery.

### 83. Count jobs

Attach Count to a plain or guarded plan. Keep dense counts as metadata
and guarded counts as membership tests. Forward complete jobs through
the same generic `ArrayJob` client for inspection, calibration and execution.
A forwarding call that tried to infer its own return type from another
`run` overload caused recursive resolution. The existing typed consumer
contract selects the length action or the same guarded action as an
explicit request.

### 84. Reduction and prefix jobs

Use `reduce[P]()` and `prefix[P](rows)` on dense plans. Keep the explicit
parallel algebra permission, named direction and exclusion parameters,
nonempty reduction and existing prefix order.

### 85. Ordered scan jobs

Use `scan[step](rows)` with a static transition. Borrow one seed per row
before the slot arguments at each invocation. Preserve the exact carry
and emission types and validate geometry before submission.
Reconstructing the transition through a trait method lost type identity.
The private recurrence keeps the original Scan request and acquires a
seed origin inside the invocation. The input adapter starts at argument
one so that only the remaining lists or descriptors become slots.

### 86. Queued results

Infer dense writes, stable compaction and guarded counts for resident
inputs on the executor stream. Submission alone cannot authorize a host
transfer, wait or fallback. Keep explicit workspace calls available.

### 87. Readback

Read a submitted count as an Int and a submitted compaction as the valid
prefix only. Share collection with synchronous execution. The submitted
operation determines what may be read. A reusable compact workspace
can also receive a count and alone cannot prove that output was written.

### 88. Qualification

The [reference](../reference/arrays.md#multiple-inputs-and-terminal-results)
pairs each fluent form with the explicit request. The count example uses
two imports, down from three at `b80ddbb`. It no longer looks up the
input length or passes a terminal to the executor. The row example
uses four imports including the algebra, down from seven. All three
terminals are part of their jobs. In the queued chain, a consumer can
read just the matches without knowing their number or constructing a
sub-buffer.

The qualified source is `a61c006`, with `src` tree
`96b38430edd1b7c6986fbb0608ec6d249b9d4a88` on Mojo 1.3.0
(`421b1046`) and the locked MAX environment. Both package formats
passed. Targeted clients used source and precompiled imports at O0 and
O3 with warnings as errors. The first MAX host audit detected changes to
four documentation pages. A fresh run on the stable snapshot passed.

| Check | Passed |
|---|---:|
| Linux precompiled O3 suite | 1,159 |
| Expected compile failures | 2,942 |
| Linux runs with Python unavailable, including 16 without MAX and 24 MAX host checks | 128 |
| Targeted rejection checks | 112 |
| Executable examples, 148 at four configurations | 592 |
| Tooling tests | 118 |
| Apple M2 AIR builds | 20 |
| M2 Max host and Metal runs | 44 |
| M2 Max reruns with Python paths denied | 44 |
| SM75 builds for x86-64-v3 | 100 |
| High-RAM Tesla T4 executions | 100 |
| T4 reruns in a filesystem without Python | 16 |

The Mac used macOS 26.6.2 and Xcode 27.3. The T4 used driver 580.82.07.
The Python control failed under isolation on all three machines.
Colab confirmed termination. The separate Python Graph experiment was
compile-checked at its visitor boundary and excluded from native execution.

#### Equivalent calls and build costs

The Linux O3 count and row clients from `b80ddbb` and their simplified
versions printed identical results against the current library.
For each pair, the executable `.text` sections were byte-identical.
A separate check of 1,920 combinations of drop and take counts and
unequal zip lengths verified values, counts and planned upload sizes.
On both GPUs the chain client checked zero, partial and full matches.
Reading a count takes one wait and eight bytes. Reading matching values
adds only the bytes of the live prefix and one wait when it is nonempty.
Queued consumers executed without intervening transfers or waits.

The cold build comparison used the same Pass 80 clients against
`dc7ee7d` and `a61c006`. Times are means of two O3 builds with fresh
caches and two compiler jobs, in prior, current, current, prior order.

| Client | Pass 80 | Pass 88 | Pass 80 bytes | Pass 88 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 5.96 s | 6.00 s | 708,808 | 709,184 |
| Managed SM75 executor | 14.00 s | 14.01 s | 1,698,368 | 1,699,224 |

#### Placement and movement

The [held-out sweep](#placement-on-held-out-lengths) compares one call
per case with the fastest eligible forced route. Excess time excludes
training. Linux figures are medians of three runs pinned to one core.

| Machine | Cases | Slower choices, default → interpolation | Total excess time |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 36.66 → 14.85 µs |
| M2 Max | 144 | 30 → 6 | 103.86 → 15.49 µs |
| Tesla T4 host and device | 144 | 30 → 5 | 4,214.24 → 31.63 µs |

Interpolation selected the T4 for 21 requests and kept every Mac
result on the host. One strided compaction at 65,537 positions
accounted for 31.35 µs of the remaining T4 excess. Interpolation stays
opt-in. For the two-list zip at that length, inspection and calibration
took 414.53 µs on Linux, 6,825 µs on the Mac and 4,687.10 µs on Colab.
The corresponding warm calls took 5.19, 10 and 18.60 µs.

Warm allocation, pinned storage, upload, download and wait counters
matched Pass 80 for host inputs and current device mirrors on both GPUs.
For the existing scalar Int16 count at 65,537 positions, median times
changed from 14.18 to 14.20 µs on pinned Linux and from 50.52 to
50.07 µs on the Colab CPU. Both Mac runs gave 21.38 µs. All element
types use the same implementation.

## Native numerical clients and array interoperability

Passes 89–96 start at `2eb53a4`. Keep logical jobs independent of storage,
preserve existing calls and reject ineligible forced routes. The host
package stays independent of MAX. Only the optional numerical client
depends on NuMax. FP owns placement, logical order and admission. Reuse
MAX for physical execution and NuMax for numerical algorithms. A library
call that synchronizes must remain an explicit boundary.

| Pass | Contract |
|---|---|
| 89 | Pin NuMax separately and qualify native functions with source and precompiled FP. |
| 90 | Admit ordinary static borrowed functions through the same stages as consuming functions wherever native signatures permit. |
| 91 | Separate count and compaction from exact addition. Preserve guard safety, precision and stable order. |
| 92 | Borrow native spans and lists during managed execution with their original origins. |
| 93 | Combine dense or guarded values with an explicit parallel monoid. Empty input and no matches yield its identity. Keep nonempty reduction strict. |
| 94 | Write dense jobs into caller storage synchronously or queue them on a device with explicit completion. |
| 95 | Check statistical and guarded jobs, borrowed tiles and a real FFT pipeline. |
| 96 | Review the API and qualify builds, execution, costs and isolation on Linux, Metal and CUDA. |

### 89. Optional numerical client

The [NuMax 0.5.0 recipe](https://github.com/ehsanmok/numax/blob/v0.5.0/recipe.yaml)
ships Mojo source. Use the separate lock with Mojo 1.3.0 and MAX 26.8.0.

```sh
pixi run --locked --manifest-path experiments/numax/pixi.toml mojo run --Werror -O3 -I src experiments/numax/host.mojo
```

The existing plan admitted `ndtr[Float32]` and `xlogy[Float32]` directly.
Both optimization levels (O0 and O3) with source and precompiled FP
passed the Linux native-only filesystem check.

### 90. Native function admission

Mojo 1.3 adapts a borrowing function at the existing static parameter.
The stage owns the argument during the borrow. The same overloads accept
consuming callbacks, including scalar captures. The array tests cover
a borrowed String, binary combination and consecutive predicates. No
runtime function pointer or extra overload is needed.

### 91. Guarded numerical values

Membership and stable compaction can operate on native scalar inputs
without an integer range proof. The existing membership analysis declines
such proofs for floats and wide integers. Exact totals and positional
sums still require a bounded integer projection. The two former input
rejections now check that arithmetic boundary. Linux tests force both
scalar and SIMD execution, including a tail, NaN, infinity and UInt64
values beyond the signed range.

### 92. Managed span inputs

A scalar slot can borrow a list, a native span or an explicit source.
Mojo exposes the owned iterator's element type for both collections.
The span's origin remains available inside a private extension which
constructs the same descriptor and continues the existing invocation.
A mirror covers exactly the supplied range. Scan seeds retain their
separate list contract. A compile-failure client checks that a local
span cannot replace a longer-lived descriptor.

### 93. Combining matches

`combine_all[P]()` uses the existing ordered reduction. A guarded job
first maps the existing selection rule to a contribution per position.
Only a match invokes its projection. The monoid supplies the identity
for each miss and for empty input. No temporary compacted list or count
is required. The strict reduction still validates length at its request
boundary. Both forms share measurements for identical nonempty work.
Conditional device encoding follows the original predicate and projection.

### 94. Caller storage

Dense `run_into` validates host capacity before staging and uses the
ordinary placement policy. Its destination participates in the action
type, so timings for a newly allocated result are separate. On a GPU
the existing pinned readback copies directly into the requested prefix.
`submit_into` uses the queued dense writer. Caller storage and all
sources must remain disjoint and live through completion.

### 95. NuMax through ordinary jobs

The optional client in `experiments/numax` has one `statistics` function
over `E: Execution`. It maps `ndtr[Float32]`, counts probabilities at
least 0.95, evaluates `log_expit` on positive scores and zips scores
with probabilities using `xlogy`. The host client forces scalar and SIMD
execution. The accelerator client forces device execution.

```sh
pixi run --locked --manifest-path experiments/numax/pixi.toml mojo run --Werror -O3 -I src experiments/numax/device.mojo
```

The device client also scales eight samples into a writable NuMax tile
using `submit_into`. It explicitly finishes that write before moving the
owner into `rfft[gpu=True]`, which synchronizes internally in this release.
An FP zip borrows the real and imaginary tiles for the power calculation.
Both owners stay live until the five power values have been read and
checked against the analytical spectrum. The two FP jobs and the FFT
share one context. Each library owns its own operations. This check
covers these specializations only and makes no claim of fusion across
the FFT boundary.

### 96. Native numerical qualification

The tested implementation is `1149e0e`, with `src` tree
`96ed5cb8849370b5a9fd62166e2df962d00b64b7`, Mojo 1.3.0
(`421b1046`) and MAX 26.8.0. The only subsequent source change completes
the `run_into` documentation. Targeted checks used source and precompiled
imports at O0 and O3 with warnings as errors. A module-layer test now
checks that no native package imports NuMax.

| Check | Passed |
|---|---:|
| Linux precompiled O3 suite | 1,160 |
| Expected compile failures | 2,944 |
| Linux runs without Python, including 20 without MAX, 24 MAX host checks and 4 NuMax clients | 140 |
| Targeted rejection checks | 120 |
| Executable examples, 148 at four configurations | 592 |
| Tooling tests | 118 |
| Apple M2 AIR builds | 24 |
| M2 Max host and Metal runs | 56 |
| M2 Max reruns with Python paths denied | 56 |
| SM75 builds for x86-64-v3 | 104 |
| High-RAM Tesla T4 executions | 104 |
| T4 reruns in a filesystem without Python | 20 |

A separate Linux sweep compared 8,610 eligible scalar and SIMD cases
against a sequential reference. It used the first nonzero contribution
to detect reordering, divided only after a positive guard and checked a
second guard on the quotient. The same sweep verified dense writes to
offset spans and preservation of the following element.

On the M2 Max with macOS 26.6.2 and Xcode 27.3, eight of the 56
runs exercised the optional NuMax client. The remaining 48 covered
FP on the host and Metal. On the Tesla T4 with driver 580.82.07, the
isolated reruns covered all four NuMax GPU builds and 16 FP builds.
The Python control failed in isolation on all three machines. Python
served as a test launcher outside the native clients. The separate MAX
Graph experiment was excluded. Colab confirmed session termination.

#### Cost of existing clients

The same Pass 88 clients were built on Linux against both source trees,
using O3, two compiler jobs and a fresh cache each time. The table gives
the means of two builds per revision in prior, current, current, prior
order. This small sample cannot establish a compile-time trend.

| Client | Pass 88 | Pass 96 | Pass 88 bytes | Pass 96 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 7.27 s | 7.36 s | 859,872 | 859,984 |
| Managed SM75 executor | 14.69 s | 14.75 s | 1,829,824 | 1,828,824 |

On the pinned Linux core, the median time for the existing managed
scalar count over 65,537 Int16 values moved from 14.16 to 14.19 µs.
Both Mac runs gave 21.38 µs. On the Colab CPU it moved from 48.66
to 48.99 µs. The 24 Mac and 48 T4 warm measurements of allocations,
pinned buffers, bytes transferred and waits matched Pass 88 for both
host inputs and current device mirrors.
A short host destination was rejected before any upload.
A queued device write followed by another job incurred no transfer
or wait between submissions.

#### Placement for numerical clients

The [held-out sweep](#placement-on-held-out-lengths) compares each
choice with the fastest eligible forced route for the same inputs.
Total excess time excludes training. The Linux row gives medians of
three runs pinned to one core.

| Machine | Cases | Slower choices, default → interpolation | Total excess time |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 36.33 → 14.92 µs |
| M2 Max | 144 | 30 → 6 | 105.62 → 17.34 µs |
| Tesla T4 host and device | 144 | 30 → 4 | 3,991.55 → 66.10 µs |

Interpolation chose the T4 on 22 calls and kept every Mac result on
the host. In one strided compaction with 65,537 input positions, it
chose the T4 and took 55.14 µs longer than scalar execution. Interpolation
remains opt-in. These figures cover the existing placement workloads.
They do not estimate the cost of the optional NuMax FFT.

## Smaller execution adapters and native numerical composition

Passes 97–104 start at `4e04dfb`. Keep calls source compatible and preserve
origins, typed results, guarded evaluation, explicit completion and the
Python-free host and device packages. No operation selects an implementation
by matching a particular numeric type. NuMax stays in its own environment.

| Pass | Work and acceptance condition |
|---|---|
| 97 | Check MAX's native sum monoid with the existing admission and scratch rules. Delete the local adapter if the primitive suffices. |
| 98 | Consolidate executor request resolution. Keep the native overloads clients need and one implementation of each action. |
| 99 | Let both uploads and scan seeds accept borrowed spans. Validate lengths before staging. |
| 100 | Let queued jobs accept native device buffers and rank-one tiles alongside explicit bindings. Preserve owner lifetimes and strides. |
| 101 | Write guarded results and device readbacks into initialized lists and spans. Return the live count for a guarded write. Preserve unused capacity. |
| 102 | Check whether a generic numerical operation can consume full SIMD packs directly. Retain scalar semantics for arbitrary callbacks and partial projections. |
| 103 | Drive a native NuMax softmax between FP jobs over caller storage. Make any completion boundary explicit. |
| 104 | Qualify source and package use on Linux, Apple silicon and NVIDIA. Review production code size, calls, compile cost, placement and traffic against Pass 96. |

### 97. Use MAX's sum directly

[NuMax's row reductions](https://github.com/ehsanmok/numax/blob/v0.5.0/numax/core/rowwise.mojo)
import [ReduceSum](https://max.modular.com/api/mojo/builtin_kernels/monoids/ReduceSum/)
through `builtin_kernels.monoids`. The device lock already ships this module.
It replaces FP's local `ReduceOp` implementation at width one for every
admitted word. The original subset-sum proof, tail check, scratch schedule
and ordered alternative stay in force, including the Metal restriction
on rowwise closures. The device test checks every intermediate row and
untouched suffix for signed and unsigned 8-, 16-, 32- and 64-bit words.

NuMax's whole-tensor reduction can allocate its own partials. Its
`extract` reads back a count and its GPU tensor `cumsum` synchronizes.
Keep those operations out of FP's caller-managed queued primitives.

### 98. Resolve requests at the argument boundary

An explicit request and a job's natural result use the same factories
in `_Arguments`. Dispatch borrows the producer through `ArrayJob`. Five
free factory functions and the dependency from `_actions` to `_plan` are
gone. The overloads retain their native arguments and results. The
export inventory now names the replacement private result expressions.
The import check admits `builtin_kernels.monoids` only in the private
device reduction adapter.

### 99. Borrow ranges for seeds and snapshots

Scan seeds can be a list or a native span in both request forms. The
binding keeps the carry type and storage origin until the call returns.
Seed validation still precedes staging. An upload takes a snapshot of
the supplied range using the same pinned storage as a whole list. The
caller may mutate the original host data after the upload call returns.

### 100. Submit native inputs

`submit` and `submit_into` accept device buffers and rank-one MAX tiles
alongside explicit tensor bindings. A borrowed buffer passes through
`resident` using a shared MAX handle. A tile passes through `tensor`
with its layout and origin. Native extensions expose the scalar dtype
for result inference. The type used for inference never describes
storage at launch. Each slot binds once before submission begins.

The chain client mixes an immutable strided tile and a buffer in one zip,
including an explicit request with an existing binding. It checks the
transfer and wait counters before readback. The FFT client passes
NuMax tiles directly. Both routes still require live owners on one stream.

### 101. Write guarded results into existing storage

`run_into` accepts a guarded job and returns the live length. Check
capacity for the entire candidate domain before planning any transfer.
The same selection action and scalar or SIMD writers fill a mutable
span, whether borrowed or backed by an owned result. Only the latter
allocates and shrinks a list. A borrowed destination retains its exact
origin and a distinct calibration identity.

`read_into` uses native pinned storage and the same completion path as
`read`. A dense read checks capacity before enqueueing. A queued
compaction first completes the count. A short destination raises
without copying any matches, and the result can be read again. Empty
results require no second transfer. These operations never read an
uninitialized device suffix.

### 102. Check direct SIMD calls with NuMax

A client with native SIMD elements can already use
`slot().map[ndtr[Pack]]().bind(indexed(Span(rows)))` and
`run(job, Dense(), out)`. The optional host example compares each lane
to the scalar result for Float32 widths four and eight and Float64
width two. The ordinary executor client still tests 67 scalar positions
under both forced host routes.

In an optimized Linux LLVM probe of the bound Float32 map, reading
one eight-lane element called the standard library's width-eight
`erfc` once. Reading eight scalar positions through the scalar stage
made eight width-one calls. The pack route establishes a difference
in generated calls, without a throughput claim. Generic functions can
accept a width, but `ndtr[Float32]` already names one specialization.
Keep opaque callbacks and guarded projections unchanged. No new
operation registry, speculative lane evaluation or public adapter.

### 103. Compose with a native row-wise operation

The optional NuMax device client uses `submit_into` to scale logits,
then calls the tile overload of `numax.special.softmax` on two rows.
The caller views the same storage as a flat rank-one FP input and a
two-dimensional MAX tile. NuMax delegates the last-axis operation to
MAX. The following FP map converts probabilities to percentages.
The client issues one explicit read after both rows, including logits
near ±1000. The FFT example retains its separate completion boundary.

Keep NuMax in the optional client. This replaces the need for an FP
softmax implementation. The existing general selection, scan, and ordered
reduction contracts require more than row-wise floating-point normalization.

### 104. Qualify native inputs, destinations and numerical clients

Compared `a04337b` against Pass 96 (`4e04dfb`) with the same locked
Mojo 1.3.0 (`421b1046`), MAX 26.8.0 and optional NuMax 0.5.0.
The first suite exposed a test strategy still bound to list output.
The dependency check also caught an import of host traversal code
from the device dispatcher. The corrected strategy takes a span,
and the shared capacity check lives with the terminal descriptions.
All figures below use the corrected sources.

#### API and implementation size

The FFT client dropped one `resident` and two `tensor` wrappers.
The same five `submit` and two `submit_into` overloads handle native
and explicit bindings. Counts and compact workspaces still use
`resident` when they feed another job. The user explicitly decides
when to transfer a result, and the FP packages import neither Python
nor NuMax.

The private reduction adapter shrank by 38 lines. Across the 11
production files, the change adds 388 lines and removes 214, including
comments and documentation. Most of the net increase of 174 lines
comes from binding heterogeneous native queue inputs and supporting
borrowed storage. Removing the local sum and request factories
simplified their ownership but did not shrink the library overall.

#### Verification

| Check | Passed |
|---|---:|
| Linux precompiled O3 suite | 1,160 |
| Expected compile failures | 2,945 |
| Linux isolated host runs, including 20 without MAX and 4 NuMax clients | 140 |
| Targeted rejections from source and package at O0 and O3 | 124 |
| Executable examples at four configurations | 592 |
| Tooling tests | 118 |
| Apple M2 AIR builds | 28 |
| M2 Max native host and Metal runs | 60 |
| M2 Max reruns with Python paths denied | 60 |
| SM75 builds for x86-64-v3, including 4 NuMax clients | 104 |

On Linux, 8,610 eligible scalar and SIMD cases matched a sequential
reference. They covered guarded division and a second predicate, stable
compaction, ordered reduction and writes into offset spans. Every
position before and after the live prefix retained its sentinel.
Separate probes rejected a queued host list, a rank-two queue input
and an output with the wrong projection type.

On macOS 26.6.2 with Xcode 27.3, all eight optional NuMax builds ran,
including the two-row softmax and FFT device clients. The Python
control failed in both Linux and Mac isolation.

The 104 NVIDIA executables cross-compiled and their local archive
passed its checksum check. Colab returned HTTP 503 when allocating
a High-RAM T4, including retries after 30, 60 and 120 seconds. It
reported no active sessions. No T4 execution, Python isolation,
placement or transfer measurements were possible for this revision.
In particular, Metal exercises ordered reduction, so the new MAX
row-wise sum still needs an NVIDIA execution check.

#### Cost of existing clients

The same Pass 96 clients built at O3 with two compiler jobs and
an empty cache for each run. Times are means of two builds per
revision in prior, current, current, prior order. The small samples
describe this run only.

| Client | Pass 96 | Pass 104 | Pass 96 bytes | Pass 104 bytes |
|---|---:|---:|---:|---:|
| Host array executor | 7.09 s | 7.23 s | 859,984 | 875,872 |
| Managed SM75 executor | 14.82 s | 14.91 s | 1,872,984 | 1,876,128 |

Three interleaved comparisons of the managed scalar count over 65,537
Int16 values gave medians of 14.09 → 14.07 µs on a pinned Linux core
and 20.25 → 20.75 µs on the Mac. All 144 paired Mac observations of
warm allocations, pinned buffers, transfers and waits matched Pass 96.

#### Placement

The [held-out sweep](#placement-on-held-out-lengths) measures excess
time over the fastest eligible forced route, excluding training. Linux
uses medians of three runs pinned to one core. Interpolation remains
opt-in and picked a host route for every Mac case.

| Machine | Cases | Slower choices, default → interpolation | Total excess time |
|---|---:|---:|---:|
| Ryzen 9 9950X3D | 72 | 14 → 6 | 28.02 → 13.74 µs |
| M2 Max | 144 | 30 → 6 | 109.09 → 18.16 µs |

## Numerical plans over NuMax tensors

Passes 105–112 start from `f94ae4d`. Keep `fp` usable with Mojo alone.
An optional `fp_numax` package may depend on the public NuMax 0.5.0
interfaces in the numerical environment. Bind caller storage only at
execution. Select a target from its residency and fail closed when a
launch is unavailable. Never change a process-wide fallback setting,
implicitly copy, or turn a queued operation into a synchronous one.

| Pass | Work and acceptance condition |
|---|---|
| 105 | Identify the existing owner and replacement conditions for each numerical path. |
| 106 | Bind native owned and borrowed tensors through `TensorLike`, preserving shape, dtype, context and ownership. |
| 107 | Compose generic numerical stages before specialization. Reuse ordinary FP stages for fixed element types. |
| 108 | Delegate a complete eligible unary chain to one public `map_kernel` call. Check host SIMD, tails and device code. |
| 109 | Check binary maps, scalar arguments, broadcasting and destination reuse against the native contracts. |
| 110 | Centralize residency and build eligibility. Keep explicit placement for ordinary FP jobs. |
| 111 | Delegate compatible collectives. Remove redundant machinery where semantics and availability match. |
| 112 | Qualify source and precompiled use, Python isolation, transfers, compilation and execution cost on Linux, Metal and CUDA where available. |

### 105. Audit of execution responsibilities

| Existing owner | Public NuMax candidate | Decision |
|---|---|---|
| FP slots, views and logical plans | `TensorLike` and `TensorView` | Let NuMax own numerical storage. Keep lazy plans and the origins of borrowed inputs. |
| Host dense traversal and MAX independent writes | `map_kernel` | Delegate total, noncapturing, type-preserving floating kernels on contiguous tensors. Return one fresh tensor. Keep native scalar callbacks, type changes, strided jobs and explicit destinations. |
| Binary zips, scalar parameters and explicit outputs | `functional.map`, named arithmetic and broadcasting | Check exact shape semantics and completion first. FP zips truncate to the shorter domain. |
| Count, guarded projection and compaction | `extract`, `nonzero` | Both require an existing mask and the GPU packing path reads the count. Preserve FP guards, stable prefix and queued count. |
| Folds and prefixes | `stats.sum`, `cumsum` | Admit reassociated numerical sums only by explicit request. Preserve ordered algebras, scratch bounds, prefix direction, output and wait contracts. |
| Recurrences, batching and forks | Axis operations and `map_blocks` | Retain sequential carry, source reuse and explicit output guarantees. |
| Transfer policy, mirrors, queues and completion | Tensor context, public target parameters | Follow existing numerical storage. Keep ordinary FP cost estimates for jobs that may move data. |
| FFT, softmax and special functions | NuMax public operations | Reuse directly. Respect each operation's distinct completion and axis contract. |

The [generic mapping interface](https://github.com/ehsanmok/numax/blob/v0.5.0/numax/core/functional.mojo#L2705-L2775)
takes a function generic over `FloatLike`. Specializing the function to
one scalar type first discards the width information needed for SIMD.
The optional integration must establish residency before calling any
operation that permits host fallback. Numerical support alone cannot
retire the native paths required by clients without NuMax.

### 106. Use native numerical storage

`from fp_numax import slot` imports the existing FP slot and adds a
generic map overload in the optional package. A first map can start only
at the original slot zero. Running it borrows a contiguous floating
`TensorLike`, whether an owned tensor or a view. NuMax supplies one new
tensor with the input's layout, dtype and context. The host and device
clients check both storage forms. Ordinary `fp` and MAX clients have
no NuMax dependency.

### 107. Compose before specializing

`slot().map[ndtr]().map[log_expit]()` retains one generic function
until a consumer supplies the element type. Mojo's partially bound
function parameters preserve the open `FloatLike` type through each
composition. The ordinary `flow` operator requires concrete types.
`job.specialize[Float32]()` produces a normal FP plan through the
existing static map overload. The host client also specializes at
native SIMD types. A nonzero slot, a slice or a scalar stage before
the generic map fails at compile time instead of losing earlier work.

### 108. Delegate the complete unary chain

The numerical terminal supplies the composed generic function to
`numax.core.map_kernel` exactly once. The 65,537-element Linux O3
probe of `ndtr` followed by `log_expit` emitted one call to NuMax's
mapping driver and one traversal launch. It contained width-16
`erfc` calls and a width-one remainder. This establishes code generation
on the test host without assuming a fixed lane count elsewhere.
A shared client covers empty, single, 67- and 65,537-element dynamic
tensors and a static 3 by 5 matrix.

### 109. Reuse static destinations

The public tensor overloads of `numax.core.functional.map` accept
static row-major owners and complete their GPU launches before returning.
Use them for synchronous `run_into` only. The three native signatures
take a unary function, a pair of equal-shape tensors, or a tensor and
one bound scalar. Their step arguments have distinct width contracts.
The scalar occupies one lane and is broadcast inside the step. Each
route writes directly to a disjoint tensor on the same device.

An FP zip stops at the shorter input. An equal-shape zip needs no
truncation. General NumPy broadcasting can enlarge the domain, so it
remains an explicit NuMax operation. Dynamic layouts and borrowed
views continue to use the allocating unary operation. Existing FP
destinations and queued MAX submissions keep their original contracts.

### 110. Select by residency once

Every numerical terminal checks the input's native residency before
launch. Additional operands and destinations must be on the host together
or share the device context. A mismatch raises before the destination
is written. A host tensor still uses the CPU on an accelerator machine.
A build without an accelerator or with `NUMAX_CPU_ONLY` cannot launch
against device storage. No code changes NuMax's global fallback policy.
The host client also passed with an SM75 target and `NUMAX_CPU_ONLY`
defined together. Ordinary FP jobs retain their placement policies.

### 111. Sum a mapped vector

`job.sum(x)` for a contiguous floating vector passes the complete map
as the contribution to NuMax's public `rowwise.reduce_all`. A sum permits
reassociation. An empty input returns zero. For a nonempty input the
terminal waits for one scalar on the host. NuMax owns the reduction
strategy, including any partial results. FP allocates no dense map or
mask and introduces no reduction kernel.

The public primitive requires a rank-one tile. NuMax's general
`ravel` makes a copy and its internal flattening helper is private, so
the terminal accepts vectors only. Ordered folds, prefix scans, guarded
projection and asynchronous counts have different contracts and remain
in FP. There is no corresponding reduction implementation in the optional
package to maintain or a core dependency to remove.

### 112. Qualify the optional package

Passes 105–112 add 199 lines in `src/fp_numax` and change no production
files in `fp`, `fp_gpu` or `_fp_gpu`. The numerical package supplies the
plan and adapts the native signatures. NuMax and MAX own storage, SIMD,
threading, GPU kernels and reduction scratch. The original executors still
serve callers with other storage, effect and ordering requirements.
The [array reference](../reference/arrays.md#run-one-numerical-job-on-cpu-or-gpu)
covers the four numerical calls.

The following commands build the optional host client using precompiled
packages. Use `-I src` in place of the package directory for source use.

```sh
pkg=$(mktemp -d)
env_file=experiments/numax/pixi.toml
pixi run --locked --manifest-path "$env_file" mojo precompile --Werror -I src src/fp -o "$pkg/fp.mojoc"
pixi run --locked --manifest-path "$env_file" mojo precompile --Werror -I "$pkg" src/fp_numax -o "$pkg/fp_numax.mojoc"
pixi run --locked --manifest-path "$env_file" mojo run --Werror -O3 -I "$pkg" experiments/numax/host.mojo
```

#### Metal reduction limit

On the M2 Max at O0, both the transformed reduction and a separate
NuMax `stats.sum` over mapped values returned zero for nonzero sums
at lengths 1, 4, 17, 67, 127, 1,024 and 65,537. At O1 the separate
sum still failed for 65,537. O2 and O3 passed both probes in six repeats.
The optional terminal therefore rejects nonempty Metal sums below O2
before launching. The check uses the caller's compile-time optimization
level, including when importing precompiled packages. CPU sums, empty
inputs and other Metal operations remain available. This guard applies
to the pinned versions and should be retested when they change.

#### Qualification results

The December 30 run used Mojo 1.3.0 (`421b1046`), MAX 26.8.0 and
NuMax 0.5.0. Linux built both import routes at O0 and O3 with warnings
as errors. Device clients created their tensors on the accelerator.
They checked mixed residency before writes, read mapped outputs explicitly
and exercised synchronous writes and scalar sums.

| Check | Passed |
|---|---:|
| Linux host clients with Python unavailable | 4 |
| Apple M2 AIR builds on Linux | 4 |
| x86-64-v3 SM75 builds on Linux | 4 |
| MacBook host and Metal clients at O0 through O3 | 16 |
| MacBook reruns with Python access denied | 16 |
| High-RAM Colab T4 clients at O0 and O3 | 4 |
| T4 reruns in a filesystem without Python | 4 |
| Targeted rejection probes across both import routes and O0/O3 | 24 |
| Core precompiled O3 suite | 1,160 |
| Core expected compile failures | 2,945 |
| Documentation example runs | 592 |
| Tooling tests | 118 |

The Python control failed under isolation on all three machines.
The six rejection probes covered an earlier slice, a different slot,
a preceding concrete map, nonfloating input, unequal zip shapes and a
matrix passed to the vector sum. The strict documentation build and
both core package builds passed.

#### Linux cost probe

On a single pinned Linux CPU at O3, the job mapped `ndtr` followed by
`log_expit` over 16,387 resident Float32 values. Each timing below is
the median of 60 batches of 80 calls, in microseconds per call. Six
processes per variant each discarded two warmup batches. The direct
comparison passed the composed function to `map_kernel`. The two sum
variants produced matching checksums.

| Operation | Microseconds |
|---|---:|
| FP plan returning a tensor | 57.43 |
| Direct NuMax mapping returning a tensor | 57.28 |
| FP plan summing during the map | 51.36 |
| Map followed by a separate NuMax sum | 58.60 |

Two fresh-cache, two-job O3 builds took 3.97 and 4.00 seconds for the
plan and 3.52 and 4.89 seconds for the direct mapping. These small
samples describe one host and workload. They do not establish a general
speedup or supply a crossover threshold for ordinary FP placement.

## Remove compatibility layers

Passes 113–117 removed two private modules and 107 net lines from
production code relative to `7832e58`. Pass 115 changed the public
cost type and the single-list executor calls.

| Previous call | Current call |
|---|---|
| `DenseCosts(...)` from either package | `Costs(...)` with the same seven rates |
| `ex.run(job, Dense(), xs=xs)` | `ex.run(job, Dense(), xs)` or `ex.run(job, xs)` |
| `ex.explain[N, dtype](job, Dense(), xs)` | `ex.explain(job, Dense(), xs)` |
| `ex.calibrate[N, dtype](job, Dense(), xs)` | `ex.calibrate(job, Dense(), xs)` |

Import `Costs` from either `fp.arrays` or `fp_gpu`. Both expose the
same type. For `run`, `explain` and `calibrate`, pass the list
positionally and let Mojo infer the type. Existing positional calls
with inferred types need no changes.

When migrating an explicit dtype, remove the entire parameter list
on the verb. On Linux with Mojo 1.3.0, a positional call using the old
`[N, .int32]` syntax can crash the compiler after a type diagnostic.
The inferred calls above passed with source and precompiled imports.

The async runtime uses the original time types and `Signal` directly.
The callback generator emits only the native callable adapters it uses.
For fixed-width maps, `_AtWidth` checks totality in `_lanes`, and
`_map_independent` owns the indexed view. The pack writer accepts the
operation and span directly. Reductions use the single `ParallelMonoid`
witness, and both scans import direction from the terminal implementation.

A caller-owned buffer, a borrowed launch argument and an owned tensor
have different lifetime and completion rules. Their entry points remain
available. The optional NuMax package still has no role in core builds.

### 118. Verify the migration

The device selection test defined its own scalar `Above`. Removing the
private alias exposed a name collision. The scalar and vector cases now
share the library predicate and still exercise different projections.

Linux passed 1,160 runtime checks, 2,945 expected compile failures and
592 documentation example runs. With source and precompiled imports at
O0 and O3, all 52 Apple silicon host and Metal runs and 40 T4 runs passed.
Both machines repeated those runs with Python unavailable. Each rejected
a Python-dependent control.

## Verification and review

Run targeted checks during each pass. Before claiming support, repeat the
affected source and precompiled imports at O0 and O3 with warnings as errors.
Use the [development gates](../contributing/development.md) and
[device matrix](max-integration.md#8-qualification). Use the separate Graph
lock only when checking that experiment. Report host execution, accelerator
cross-compilation, actual device execution and expected rejections separately.
Record the revision, toolchain, target, input residency and any skipped cases.

The first design review covers the common expression and terminal signatures,
how callers bind resources, and which transfers and waits they authorize.
Keep the existing public entry points available during migration. Update this
page with decisions and evidence as each pass lands.
