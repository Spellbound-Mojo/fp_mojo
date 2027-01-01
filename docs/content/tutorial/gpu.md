# 19. GPU programming with FP Mojo

FP Mojo supports two complementary ways to run functional code on NVIDIA and
Apple Metal GPUs:

| Approach | When to reach for it | What you write |
|---|---|---|
| **1. Data-parallel tensor jobs (`fp.numax`)** | Elementwise maps/zips, fused floating sums, ordered reductions, per-row prefixes and scans, or guarded vector compaction | Reusable `indexed()` plans from `fp.numax`; pass a `DeviceContext` when creating your tensors |
| **2. Custom MAX GPU kernels (`fp` core + MAX)** | Custom thread indexing, `TileTensor` memory layouts, shared-memory kernels, or `max.algorithm.elementwise` | Ordinary pure, allocation-free `fp` functions called directly inside your own GPU kernel |

Both approaches share the same rule: **no hidden transfers and no silent CPU
fallbacks.** You decide when buffers move between host and device.

## Path 1: Run `fp.numax` plans on a GPU `DeviceContext`

If your computation fits elementwise maps, zips, broadcasts, reductions,
prefixes, scans, or guarded selection, you do not need to write a GPU kernel at
all. Create your NuMax tensors with a `DeviceContext` and run the exact same
`indexed()` plans from [Lesson 18](numax.md):

```text
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_like
from fp.arrays import Above
from fp.numax import indexed

var ctx = DeviceContext()
var x = Static[DType.float32, 2, 4](raw^, ctx)
var logits = indexed().map[twice]().run(x)   # queued on GPU
var out = empty_like(logits)
indexed().map[scale](Float32(100.0)).run_into(out, logits)  # synchronizes
var host_values = out.to_host()
_ = x^                                       # keep queued source alive until sync
```

Keep four GPU rules in mind when running `fp.numax` on an accelerator:

- **Stage contract for GPU predicates and projections.** Every stage executed
  on GPU must be pure, non-raising, trivially copyable and destructible, and
  conform to `DevicePassable` with `device_type == Self`. An unused final
  projection skipped by `.count()` does not need to satisfy the GPU contract.
- **Lifetime of queued unary `.run(x)`.** Dense unary `.run(x)` is the only
  operation that returns while GPU work is still queued. Keep `x` alive and
  unmodified until a synchronizing call (`run_into`, `to_host()`, `sum`,
  `reduce`, `prefix`, `scan`, guarded `run`, `count`, or `ctx.synchronize()`)
  completes.
- **Context matching.** Multi-tensor calls (`run_into`, `scan`) verify that
  every operand lives on the exact same `DeviceContext` before launching.
- **Metal optimization flags (Mojo 1.3).** Compile Metal GPU programs with
  `-O3` (or `-O2` when not using `.scan`). See the
  [`fp.numax` Metal table](../reference/numax.md#residency-lifetimes-and-metal-optimization-rules)
  for exact minimums.

## Path 2: Call pure `fp` functions inside your own MAX GPU kernels

Keep your calculation in a shared module that imports only core `fp` and
the Mojo standard library. Check it on the CPU first, then run the same
inputs on the target GPU and compare the results.

**Metal users.** On an A18 Pro with Mojo 1.3 and the `apple-m2` target,
both direct kernel examples below compiled, but Metal failed to create
the compute pipeline. The [tensor jobs above](#path-1-run-fpnumax-plans-on-a-gpu-devicecontext)
worked on that machine. For a custom kernel with known pure functions,
import `stage` from `fp.arrays` and wrap each function. For example,
`flow(stage[twice](), stage[increment]())(x)` passed on both the A18 Pro
and the T4. See [how callback storage affects Metal](../architecture/overview.md#how-callback-storage-affects-metal)
for the cases tested.

### Step 1: Write one allocation-free shared core

Every calculation in `core.mojo` runs with kernel-local values and zero heap
allocation—mixing `flow`, `compose`, `flip`, `partial`, `pipeline`, `tupled`,
`split`, `merge`, `iterated`, `fold_left`, `fori_loop`, `while_loop`, `Result`,
`Optional`, `Choice`, and `fp.match`:

<!-- source: docs/examples/device/core.mojo -->

### Step 2: Verify the logic on CPU without a GPU

Before touching GPU buffers, verify `core` against its reference oracle on the
host CPU using the ordinary `default` Mojo environment:

<!-- source: docs/examples/device/host.mojo -->

```sh
pixi run mojo run --Werror -I src -I docs/examples/device docs/examples/device/host.mojo
```

### Step 3: Launch the shared core in a MAX `DeviceContext` kernel

`run.mojo` transfers inputs into device memory with `TileTensor`, launches
`kernel` across GPU threads with `ctx.enqueue_function`, asserts
`is_gpu()` at compile time so a host build cannot masquerade as GPU execution,
and checks every output lane through `map_to_host()`:

<!-- source: docs/examples/device/run.mojo -->

Run on a GPU-equipped host with the `device` environment (Mojo 1.3.0 + MAX
26.8.0):

```sh
pixi run -e device mojo run -O3 --Werror -I src -I docs/examples/device docs/examples/device/run.mojo
```

### Or use `max.algorithm.elementwise` for per-element kernels

When your kernel applies one pure `fp` pipeline per coordinate without manual
grid/block math, `max.algorithm.elementwise` handles launch geometry while your
per-element helper stays ordinary, CPU-testable FP Mojo:

<!-- source: docs/examples/device/elementwise_kernel.mojo -->

Here `apply_fp` classifies each `Int32` into a stack-allocated `Choice[Sign]`,
matches it exhaustively with `fp.match`, wraps the result in `Result`, maps
`flow(triple, bump)` over `Ok`, and unwraps with `.get_or(Int32(0))`—running
both on the GPU inside `elementwise` and on the CPU to verify every output.

## What works inside GPU kernels (and what stays on the host)

| Candidates for device code with pure, allocation-free, non-raising callbacks | Keep on the host |
|---|---|
| `flow`, `compose`, `flip`, `partial`, `as_unary`, `tupled`, `split`, `merge` | `Node[F]` trees, `Indirect`, `Owned`, and heap-backed `List` growth |
| `pipeline` over scalars, SIMD vectors, `Optional`, `Result`, and `Choice` | `Capture[E]` catching raised native exceptions |
| `iterated(range(...))` with `map`, `filter`, `filter_map`, `zip_with`, `scan_left`, `fold_left`, `sum` | Raising callbacks (`raises E` with `E != Never`) |
| `fori_loop` and `while_loop` (`fp.control`) | `IO`, `Fiber`, `Runtime`, `Supervisor`, `BlockingPool`, `Resource` |
| `Choice[F]`, `Result[T, E]`, `Optional[T]`, `fp.match` (inline, non-recursive) | `fp.match` / `fp.rewrite` over recursive `Node[F]` |
| `map` and `flat_map` over `IdentityFamily`, `Optional`, and `Result` | Dynamic capturing closures stored across boundaries |

Keep all `fp` values **kernel-local**: transfer plain typed numeric buffers
(`TileTensor` or NuMax `Tensor`) across the host/device boundary, and construct
`Result`, `Choice`, or `pipeline` values inside each thread.

That completes **Part IV (Data-Parallel Arrays, NuMax & GPU)**. Next, start
**Part V** by describing suspended side effects, guaranteed cleanup, and scoped
resources in [20. Programs with IO](io.md).
