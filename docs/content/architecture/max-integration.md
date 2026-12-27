# GPU compatibility and MAX integration

The primary compatibility test is a user-written MAX kernel calling ordinary
public `fp` operations. A supported specialization has device-compatible
values, captures and code. It must preserve ownership, origins and evaluation
order. Device execution of one specialization says nothing about arbitrary
payloads or other overloads. The [original scope](principles.md#scope) and
[portable indexed execution results](gpu-execution.md) give the background.

## Responsibilities

| Owner | Contract |
|---|---|
| `fp` | Pure operations, native values, sequential order, algebraic laws and host resource lifetimes. Ordinary imports require no MAX installation. |
| MAX | Tensors, physical views, streams, memory, device launch, standard collectives, graph execution and scheduling. |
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
host oracle. The direct group passed all eight source and package checks on
a High-RAM T4. Omit `--group direct` to include host checks, adapter clients and
expected compiler rejections. Each result records its group and compilation route.
