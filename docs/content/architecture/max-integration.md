# GPU compatibility and MAX integration

## One optional tensor integration

Use [numerical jobs](../reference/arrays.md#run-one-numerical-job-on-cpu-or-gpu)
for computations on NuMax tensors. The input owns its storage and determines
the execution context. FP owns the description, evaluation order and algebra.
Keep Python, MAX and NuMax out of the core package. Use only public native
NuMax and MAX operations in the tensor integration.

### Migration plan

| Pass | Change | Acceptance criteria |
|---|---|---|
| 270 | Replace the mixed FFT and softmax examples with FP jobs over NuMax tensors. | Preserve the frequency bins and row probabilities. Check the exact FFT layout and keep owners alive through completion. |
| 271 | Run ordered scalar reductions and prefixes on contiguous vectors. | Use existing jobs and user-defined monoids. Test identity, nonempty reduction, adjacent order, row boundaries and both directions. |
| 272 | Accept an initial tensor of row states and an input tensor for scans. | Check seed counts and context before launch. Preserve scalar types, original output positions and row totals. |
| 273 | Run guarded selection and counts through ordinary jobs. | Skip rejected projections and every final projection for count. Preserve stable order and handle empty input. |
| 274 | Consolidate packages and remove obsolete clients. | Delete the public MAX executor, manual submissions, workspaces and multiword encodings. Remove kernels without a remaining consumer. Preserve direct use of ordinary FP functions in caller kernels. |
| 275 | Document the migration and qualify the resulting package. | Check source and precompiled clients, rejections, Python-free execution, the site, Linux, Metal and a T4. |

The supported storage boundary is a native scalar per tensor element.
Advanced tensor terminals complete before returning so their temporary
storage can be released. The existing unary numerical map stays queued.
No operation may move device input to the host for computation, change a
global fallback policy or silently reorder a user's algebra. Raw buffer
chains, encoded records, shared GPU forks and reusable scratch storage
leave the public API. Ordinary host jobs retain their full range of types.

## Earlier native MAX design

The following sections record the design and validation of the original
standalone GPU integration.


The primary compatibility test is a user-written MAX kernel calling ordinary
public `fp` operations. A supported specialization needs device-compatible
values, captures and code. It must preserve ownership, origins and evaluation
order. Device execution of one specialization says nothing about arbitrary
payloads or other overloads. The [original scope](principles.md#scope) and
[portable indexed execution results](gpu-execution.md) give the background.

For a native tensor operation, start with MAX and call the desired pure
function inside its callback. For instance, the strided example in
`tests/device/test_native_elementwise.mojo` uses the following division of work.

1. MAX constructs the source and destination views with `slice_dim_as_view`.
2. MAX `elementwise` supplies the coordinates for each independent position.
3. The callback composes shift and square with `flow`. The CUDA client
   passes the functions directly. The Metal client wraps them with
   [static stages](../reference/arrays.md#supply-static-functions).
4. The caller retains the buffers and checks the result after synchronization.

Choose the optional adapters when a computation needs a specific FP contract
such as stable guarded projection or an ordered carry and emission per item.
Use ordinary host execution for effects, allocation-backed collections and
recursive ownership unless a particular device implementation is documented.

## Responsibilities

The [Python-free execution requirement](principles.md#python-free-execution)
applies to both sides of the optional GPU adapter. The pinned device
environment provides native MAX through `max-core`. Pass 147 retired the experimental
Python Graph bridge. Native comparison clients live in `experiments/native`.
The Graph measurements below describe the historical experiment.

| Owner | Contract |
|---|---|
| `fp` | Pure operations, native values, sequential order, algebraic laws and host resource lifetimes. Ordinary imports require no MAX installation. |
| MAX | Tensors, physical views, streams, memory, device launch, standard collectives, physical scheduling and kernel fusion. |
| `fp_gpu` | Optional public adapters to existing native MAX types. Validate the caller's storage and preserve the documented semantics of existing submissions. |
| `_fp_gpu` | Private bindings and any execution needed to preserve behavior that a native primitive cannot express. Document the specific constraint at the boundary. |

Start with the pinned MAX operation. Check its operand order, numeric domain,
launch representation, effects, empty shapes, aliasing and storage contract.
Delegate when equivalent. Keep logical transformations over computed values
independent of physical tensor layouts. A standard sum, a noncommutative
prefix and a general carry/output recurrence have different contracts.
A failure to compile an adapter calls for checking the native invocation
boundary before retaining custom execution.

## Consolidation passes

Starting at `94eb1f1` on main with Mojo 1.3.0 and MAX 26.8.0, preserve
public calls, diagnostics and assertions. Each pass has its own local commit.

1. Enforce package boundaries and identify existing MAX owners.
2. Establish a repeatable direct-kernel matrix with host oracles.
3. Delegate bounded fills and eligible elementwise work and examine native slicing.
4. Reuse native reductions when the algebra permits their operand order.
5. Delegate additive prefixes and check native alternatives for guarded compaction.
6. Simplify launch bindings and move GPU scheduling out of general iteration.
7. Exercise more ordinary public combinators, algebra, control and iteration
   inside user kernels. Resolve compatible implementation gaps.
8. Remove obsolete paths, update examples and run the device qualification
   and host regression gates.

Use the High-RAM Colab CPU and T4 environments for compilation. Keep host checks,
real kernel execution and expected compiler rejections separate. Exercise source
and precompiled imports at O0 and O3 with warnings as errors. The full library
release freeze is separate.

## Pass results

### 1. Package boundaries

The layer checks enforce one-way dependencies from optional adapters to the
host library. The public facade can use native MAX types while launch geometry
and warp operations remain outside it. Bindings use public native interfaces.
The design targets the [pinned upstream revision](https://github.com/modular/modular/tree/10bc34d0f7556a865a901890a862fc7d1e4fe06b).
The existing graph and indexed DAG clients remain experiments.

### 2. Direct kernel qualification

Run `pixi run -e device --locked python scripts/verify_device.py --group direct --output .cache/device-direct --jobs 2`
in a fresh output directory. This builds only the ordinary `fp` package.
The shared `docs/examples/device/core.mojo` example has an independent
host oracle. The initial two clients passed all eight source and package checks
on a High-RAM T4. Pass 7 added a third direct client. Omit `--group direct` to include host checks, adapter clients and
expected compiler rejections. Each result records its group and compilation route.

### 3. Physical views and elementwise work

MAX `create_sub_buffer` and `enqueue_memset` clear just the active prefix of
a reusable workspace. For empty batches, `max.algorithm.elementwise` writes
the algebra's encoded identity, including multiword and nonzero identities.
A bounded mutable sub-buffer supplies the output origin. Tensor-backed
slices and the scan experiment use [MAX physical views](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/kernels/src/nn/slice.mojo)
after validating the bounds. MAX normalizes out-of-range indices.

Two limits matter here. A slice after a zip or a map addresses a computed
domain and must still reject invalid bounds. It need not have a physical
tensor to slice. Also, [MAX elementwise](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/mojo/max/algorithm/backend/gpu/elementwise.mojo)
takes an implicitly copyable, register-passable closure. The
[follow-on delegation passes](max-delegation.md) use this path for safe
value captures and native device copies for contiguous tensors. Operands
that require conversion still use `DeviceContext.enqueue_function`, which
encodes scoped host borrows into their actual device arguments. Capturing
such a host aggregate directly would lose that conversion.

### 4. Ordered and bounded reductions

[The native warp collectives](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/mojo/max/gpu/primitives/warp.mojo)
accept direct scalar words. With an integer addition algebra and a bound on
**every subset**, `warp.sum` may merge nonadjacent lanes. Selection proves this
from its length and projection range. The indexed projection experiment now
shares the same witness. For the public adjacent-only guarantee, the final
lane of `warp.prefix_sum` is the total. Alternating positive and negative
integer maxima distinguish the intermediate bounds. Padded lanes hold zero.

Product encodings, custom codecs, floating-point operations and algebras
with order-sensitive ties retain their ordered combination. A generic
butterfly reduction changes their contract. All twelve targeted T4 checks
passed after the indexed client was given its benchmark include directory.

### 5. Prefixes and guarded compaction

The same scalar addition check enables MAX `warp.prefix_sum` for forward and
reverse traversal. Local summaries are inclusive. The output step applies
the requested shift or scatters only accepted items by their stable ranks.
The ordered implementation remains for cases such as affine composition,
where changing operand order changes the result.

[MAX cumsum](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/kernels/src/nn/cumsum.mojo)
takes input and output tensors. It provides neither the lazy projection
nor separate per-batch totals used here.
[MAX arg_nonzero](https://github.com/modular/modular/blob/10bc34d0f7556a865a901890a862fc7d1e4fe06b/max/kernels/src/nn/arg_nonzero.mojo)
returns coordinates. Stable compaction also guards the projection, which
can be undefined at rejected positions, and preserves the unused output
suffix. Materializing a projection for every position would break this
guarantee. Use native tensor operations directly for ordinary dense sums
or nonzero coordinates.

### 6. Launch bindings and ownership

`fp._internal.levels.LevelLayout` computes offsets from a width, a limit and
the required intermediate rows. The existing CPU geometry checks exercise
this arithmetic independently of MAX. Only `_fp_gpu._schedule` binds it to
the MAX warp width. Ordered iterators and logical selection plans have no
dependency on either layer. The signed index bounds remain unchanged.

Record arguments come from the same product binding that consumes their
axes. Paired batches use the ordinary zip binding. The only consumer of the
device-length view lives in `experiments/native/compact.mojo` and owns
it. Retain the launch pair and scoped borrow for native encoding.
A stored expression owns its captures, whereas one-shot submission may only
borrow them. Copying a user capture to unify the two would be observable.

### 7. Ordinary operations inside kernels

The shared host and direct kernel example now computes 32 outputs for
each integer from −32 to 32. The additional lanes cover pipeline stages,
tuple adaptation, split and merge, mapping over identity, optional and
result values, optional flat mapping, `fori_loop`, `while_loop`, and finite
range iterators. The iterator cases include captured lambdas, filtering,
folding, a shorter zip input and `scan_left` consumed by `sum`. The host
oracle uses simple arithmetic and loops. Each build checks 2,080 values.

`tests/device/test_native_elementwise.mojo` is a smaller integration example.
MAX owns the two strided views and traversal. A public `flow` computes the
value at each position for both Int16 and Float32. The host checks every
written value and all skipped positions. Neither client imports GPU adapters.
The evidence is limited to the tested specializations and their native
non-raising callbacks. The [M2 Max results](../contributing/development.md#checking-a-gpu-target)
distinguish the plain-function linking failure from the working
[shared expression](../reference/arrays.md#one-job-over-spans-and-tensors).

The [fixed-size computation checks](unified-computation.md#8-qualify-additional-pure-computations)
cover local Reader, State and Writer values and distinguish the Metal
optimization levels for guarded flat matching.

### 8. Qualification

Run the device groups together from the repository root with a fresh output
directory. MAX 26.8.0 comes from the locked device environment. The graph
experiment has its own lock and runs separately.

```sh
pixi run -e device --locked python scripts/verify_device.py \
    --output .cache/max-device-checks --jobs 4
```

`summary.json` records the compiler, input hashes, package hashes and
the outcome of each source and precompiled import at O0 and O3. The runner
checks that package bytes and source inputs stay unchanged and includes the
MAX Graph client imported by the scan rejection fixture. Per-case JSON and
logs retain the compiler diagnostics. A rejection counts only when the
expected diagnostic appears. Those programs never run.

On December 27, 2026, **140 of 140** checks passed on a High-RAM
Colab Tesla T4 with CUDA. Each column uses the same 35 clients. The host
controls run on the host even when a T4 is attached.

| Group | Source O0 | Source O3 | Package O0 | Package O3 | Total |
|---|---:|---:|---:|---:|---:|
| Public FP calls in native kernels | 3 | 3 | 3 | 3 | 12 |
| GPU adapter executions | 17 | 17 | 17 | 17 | 68 |
| Host controls | 3 | 3 | 3 | 3 | 12 |
| Expected compilation failures | 12 | 12 | 12 | 12 | 48 |

The separate High-RAM CPU checks passed all 24 configurations for the shared
oracle, indexed and ordinary iteration, inferred pipeline callbacks, owned
loops and asynchronous submission. The earlier CPU layout check passed in
all four configurations. The tooling suite passed all 112 tests. These
are functional checks on Linux x86-64 with Mojo 1.3.0 (`421b1046`).

The separate MAX Graph run passed on a High-RAM Tesla T4. It built the
extension from the same Mojo sources using `experiments/max-graph/pixi.lock`.
The `composed.py`, `check.py` and `scan.py` clients checked the following.

- A guarded projection fed a reverse scan directly on the device.
- Eight combinations of dtype, captured numerator and diagnostic output
  agreed with the reference.
- Twelve forward and reverse scan cases covered Int16 and Int32, widths
  0, 1 and 33, and up to 129 batches. Three built-in MAX Graph comparisons
  also passed.
- Invalid output, dtype, rank and extent declarations were rejected.

These tests check results and diagnostics. They do not establish a speedup
or qualify other GPU targets.

#### Retained evidence

The local evidence directory is `.cache/max-consolidation-94eb1f1/`.
It is outside the tracked site. Package and input hashes stayed unchanged
during the matrix. The archived Mojo and Python sources matched the working
tree. The documentation of results was added after the run.

| Artifact | SHA-256 |
|---|---|
| `p8device-evidence.tgz` | `941db04b2aa057a610afcb09de3f78e29ea0ac1944fb9617d3ecf0a3bf98d47f` |
| `p8cpu-evidence.tgz` | `b88b4ffb0ac82bd78ad812df4db459370d9c1ea1e032408b1f65a506e7922524` |
| `graph-clean-final.log` | `699091279826534dfcbb0e5a6fa8edd04a8760fc16d12ae66f7965fe661d0e1f` |
| `tool8cpu-run.log` | `d0bb4734db3632fb2d6dcc07b0dcf5527f76e84eb022e89cb2fa57f981086bfc` |
