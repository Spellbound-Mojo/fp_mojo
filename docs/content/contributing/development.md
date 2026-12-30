# Development

Use this guide to set up the development environment, choose verification
commands and work with the pinned Mojo compiler. Start with the
[design principles](../architecture/principles.md), which define the library's
scope and the ownership of shared mechanisms.

## Environment

Set up the environment as in [installation](../start/installation.md). The
tooling scripts call `pixi` and `mojo` from `PATH`, so make sure
`$HOME/.pixi/bin` is on it. The compile-time measurement and its tooling test use
GNU `time` (`/usr/bin/time`, or `time` on `PATH` when that path is absent);
on Debian or Ubuntu install it with
`apt-get install time`.

Mojo shares one compile cache per environment under
`.pixi/envs/default/share/max/cache`. A warm cache hides most compile-time cost,
so measure compile time only with an empty `MODULAR_CACHE_DIR` (the measurement
tooling does this for you).

## Choosing a machine

Keep the working tree and routine compilation on the Linux workstation.
Use the same source snapshot and lockfiles for each comparison. Keep remote
jobs in isolated directories so they leave other checkouts and builds alone.

| Work | Where to run it | What to verify |
|---|---|---|
| Precompilation, host tests, rejections, x86 SIMD and tooling | Local Linux workstation | Use the locked compiler and check the expected diagnostic for each rejection |
| GPU cross-compilation | Local Linux workstation | Set the accelerator explicitly and record the host CPU target |
| ARM CPU and Apple GPU tests | Apple silicon Mac | Check host results separately from Metal execution |
| NVIDIA execution and timings | High-RAM Colab T4 | Verify the device, completed results and transfer costs |
| Python MAX Graph experiments only | Linux with the separate Graph lock | Run GPU comparisons on the T4 and record the extension build |

Mojo needs a C compiler for linking. On a Linux workstation without one,
an isolated Pixi workspace avoids changes to system packages or FP's locks.
For a fresh directory, run the first two commands once. Set the path in
each build shell that needs this toolchain.

```sh
pixi init --format pixi .cache/host-cc
pixi add --manifest-path .cache/host-cc/pixi.toml gcc_linux-64 gcc gxx 'sysroot_linux-64=2.34'
export PATH="$PWD/.cache/host-cc/.pixi/envs/default/bin:$PATH"
```

Start with a few representative jobs before choosing parallelism. On a
16-core Ryzen 9 9950X3D with 60 GiB RAM, 12 small host clients built at O3
with two compiler threads per build in 5.64 seconds with eight concurrent
jobs and 5.27 seconds with twelve. Each run used a fresh Mojo cache.
These single observations at `94c9b73` give a starting range for similar
clients. Check memory and throughput again for larger specializations.

### Checking Python-free execution

The development environment uses Python for tooling. Qualify
[Python-free execution](../architecture/principles.md#python-free-execution)
separately for native clients. A passing Graph experiment cannot establish
support for an FP Mojo backend.

On Linux with Bubblewrap installed, use a fresh output directory and
trusted local executables. The first example uses the ordinary library.
The second also checks native MAX host storage and the adapter imports.

```sh
mkdir -p .cache/native-check
pixi run --locked mojo build --Werror -O3 -I src tests/runtime/test_array_executor.mojo -o .cache/native-check/executor
python3 scripts/verify_native.py .cache/native-check/executor
pixi run --locked -e device python scripts/verify_device.py --group host --jobs 4 --output .cache/native-check/host
python3 scripts/verify_native.py .cache/native-check/host/executables/*/host-*
```

The Python launcher stays outside the child filesystem. Each child sees
only its executable, native link dependencies, CPU information, minimal
devices and a fresh temporary directory. An unavailable sandbox or missing
library fails the check. An accelerator needs its native driver, JIT
libraries and device interfaces too. Record [device isolation and
execution](../architecture/unified-computation.md#40-qualify-python-free-execution)
separately from cross-compilation.

### Checking a GPU target

Check `pixi run -e device --locked mojo build --print-supported-accelerators`
against the exact device architecture. Driver detection alone cannot establish
compiler support. For example, ROCm identified a Radeon Pro 5500M as
`gfx1012`, which Mojo 1.3.0 rejected when compiling the native elementwise
test. The same check rejected the integrated Radeon 610M target `gfx1036`.

On Apple silicon, verify `xcrun --find metal` and `xcrun --find metallib`.
If they fail, check the selected Xcode installation and install the
[Metal Toolchain component](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components).
Run a client that checks its outputs and rejects CPU fallback on the Mac.

```sh
pixi run -e device --locked mojo run --Werror -O3 -I src -I tests/device \
    tests/device/test_expressions.mojo
```

On December 29, 2026 the M2 Max ran macOS 26.6.2, Xcode 27.3 and Apple
Metal 32023.928. With Mojo 1.3.0 and MAX 26.8.0, the shared expression,
public array and evaluation clients passed at O0 and O3 with both source
and package imports. The following two cases have distinct causes.

- **Nested tensor views.** The original `94c9b73` expression emitted an
  aggregate with a generic pointer field receiving a device pointer.
  Apple’s AIR reader reported an aggregate type mismatch and the linker
  crashed. Inlining could hide the mismatch at O3 while O0 still read
  incorrect values. The adapter now uses MAX’s
  [native address-space cast](https://github.com/modular/modular/blob/main/max/kernels/src/layout/tile_tensor.mojo)
  to retain the GPU address space when storing a device input. The tensor
  layout, origin and engine stay intact.
- **Plain functions stored in a composition.** The original plain-function variant of
  `tests/device/test_native_elementwise.mojo` fails when Apple’s
  `air-lld` links the AIR generated for `flow(shift, square)`. Running
  `xcrun metal` on one emitted file reproduces the crash independently.
  `xcrun metal-opt -S` reports a load/store type mismatch. A small Mojo
  kernel with no FP imports reproduced the failure when a struct holding
  a thin function pointer was stored in an `Optional`. The same kernel
  passed with direct storage. Both original strided computations passed
  with `flow` over `Unary` stages whose functions were compile-time
  parameters. The client now uses `stage[shift]()` and `stage[square]()`
  for Metal, and keeps the plain functions for CUDA.

To isolate the link step, emit one AIR file per kernel with
`mojo build --target-accelerator=apple-m2 --emit air` in the device
environment. Inspect each file separately. A successful IR build alone
does not verify execution or output values.

### Building locally for a T4

Use a host CPU target supported by the worker. The following
[cross-compilation](https://mojolang.org/docs/tools/compilation/) builds a
Linux executable with embedded T4 code. Run from the repository root.

```sh
mkdir -p .cache/t4
pixi run -e device --locked mojo build --Werror -O3 -j2 -I src \
    --target-cpu=x86-64-v3 --target-accelerator=nvidia:sm_75 \
    tests/device/test_native_elementwise.mojo -o .cache/t4/elementwise-t4
sha256sum .cache/t4/elementwise-t4 pixi.toml pixi.lock
```

For compile-only device rejections on a host without a GPU, set the
accelerator explicitly. Otherwise the inferred warp width can be zero,
and a schedule assertion can hide the diagnostic under test. The runner
records this target and checks source and package imports at O0 and O3.

```sh
pixi run -e device --locked python scripts/verify_device.py \
    --group rejection --target-accelerator=nvidia:sm_75 \
    --jobs 8 --output .cache/t4-rejections
```

Keep executable device tests on the actual accelerator. For a remote
execution check, transfer the executable and the two environment
files together. Verify the hashes and executable permission. In the fresh
worker directory, install the locked runtime and point the dynamic loader
at its libraries.

```sh
pixi install --locked -e device
export LD_LIBRARY_PATH="$PWD/.pixi/envs/device/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
ldd ./elementwise-t4
pixi run -e device --locked ./elementwise-t4
```

At `94c9b73`, the executable built with Mojo 1.3.0 (`421b1046`) and MAX
26.8.0 passed unchanged on a Colab Tesla T4 with driver 580.82.07 and
glibc 2.39. Both Int16 and Float32 strided computations ran. This checks
one executable. Keep the [full device matrix](../architecture/max-integration.md#8-qualification)
and independent clean builds for qualification. Report compilation and
actual execution separately.

## Mojo 1.3 migration

See the [Mojo 1.3 implementation plan](../architecture/mojo-13.md) for
lambda inference, example updates and native language features.

On `main`, `pixi install --locked` selects [stable Mojo 1.3.0](https://mojolang.org/releases/v1.3.0/)
from Modular's `max` channel. Check that `pixi run --locked mojo --version`
reports `Mojo 1.3.0 (421b1046)`. The package lock and the verification
scripts require the same compiler. The optional `device` environment pairs
it with MAX 26.8.0. See the [host and T4 checks](../architecture/array-fusion.md#device-qualification)
for the commands and the scope of the device example.
[GPU compatibility and MAX integration](../architecture/max-integration.md)
covers the current device matrix, including direct kernels, host controls,
optional adapters and negative compilation tests.

The [compatibility tables](../guides/compatibility.md#qualification-checkpoint)
and the [development compiler results](#pinned-development-compiler-checkpoint)
record earlier checkpoints.

### Stable Mojo 1.3 checkpoint on Linux x86-64

On December 26, 2026, `65be9ce` on `main` passed **24,694 checks** with
Mojo 1.3.0 (`421b1046`) on two High-RAM Colab CPU hosts. The
[coverage index](../architecture/consolidation-qualification.json) identifies
the frozen commit, the 159 suite filters and the SHA-256 digests of all
651 reports. The [performance review](../architecture/architecture-consolidation.md#phase-8-review-performance-and-qualify-the-result)
compares the original and final iterator implementations. The separate
[T4 checks](../architecture/architecture-consolidation.md#phase-7-consolidate-owners-and-prove-extensibility) cover the
optional device backend.

| Gate | Coverage | Passed |
|---|---|---:|
| Packages | Source and precompiled builds with a smoke client | 2 |
| Host programs | 1,000 tests, 142 examples and 5 benchmarks per configuration | 4,588 |
| Compiler diagnostics | 2,930 expected rejections per configuration | 11,720 |
| Native boundaries | 456 positive and 1,058 negative cases per configuration | 6,056 |
| Example output | 142 examples on the [work-stealing pool](../architecture/evidence/consolidation-65be9ce-docs-work-stealing-linux.json) and [current thread](../architecture/evidence/consolidation-65be9ce-docs-current-thread-linux.json) | 1,136 |
| Async runtime | All applicable routes for 251 clients | 1,192 |

Each configuration pairs source or precompiled imports with O0 or O3.
These totals count checks across overlapping suites. Both runtime profiles
matched every reviewed example output. All 44 additional runs with a 1 MiB
stack passed. The [eight churn routes](../architecture/evidence/consolidation-65be9ce-async-churn-linux.json)
and [four timing-sensitive clients](../architecture/evidence/consolidation-65be9ce-async-timing-linux.json)
ran serially on an idle host. The other async clients ran in
[group 1](../architecture/evidence/consolidation-65be9ce-async-1-linux.json),
[group 2](../architecture/evidence/consolidation-65be9ce-async-2-linux.json),
[group 3](../architecture/evidence/consolidation-65be9ce-async-3-linux.json)
and [group 4](../architecture/evidence/consolidation-65be9ce-async-4-linux.json).
All 102 tooling tests, the generated API check and the strict site build
passed separately. This checkpoint makes no macOS arm64 or overnight-load
claim.

To reproduce the [gates](#verification-gates), use the frozen commit, the
filters in the coverage index and the [December 23 runner settings](#december-23-linux-checkpoint).
The producing checkout retains the frozen tree, reports, logs and binaries in
`.cache/consolidation-phase8/`. The manifest covers all 5,232 tracked files.
The audit matched each configuration's inventory to the frozen files and
verified the reported outcomes against the raw logs.

| Record | SHA-256 |
|---|---|
| `inputs.sha` | `ad9368623b7f388d8e0a18f9f05c8118c406f58a372f50884dad90babe0ed9bc` |
| `coverage.json` | `d5d6fc58e83f7e737833f469ee4dc93f0d60e2763936aab849cc3be102d7ccaf` |

### December 23 Linux checkpoint

On December 23, 2026, [`9f728b7` on `main`](https://github.com/Spellbound-Mojo/fp_mojo/commit/9f728b7032534c9c2af091bf00d8e973ee5326d4)
passed **24,470 checks** on two High-RAM Colab CPU hosts with stable Mojo
1.3.0 (`421b1046`). This freeze covers the [Mojo 1.3 changes](../architecture/mojo-13.md#phase-6-qualification)
from lambda inference through native sums.
The [performance comparison](../architecture/performance.md#mojo-13-release-comparison)
used the [December 22 checkpoint](#december-22-linux-baseline) as its baseline.

Each of the four configurations combines one import route (source or
precompiled) with one optimization level (O0 or O3). Some programs
participate in multiple suites. The totals count checks across those
suites, with additional small-stack runs counted separately.

| Check | Coverage | Passed |
|---|---|---:|
| Package builds | Source and precompiled packages, each with an O3 smoke client | 2 |
| Host programs | 981 tests, 141 examples and 5 benchmark programs per configuration | 4,508 |
| Compiler rejections | 2,896 fixtures per configuration, each with the expected diagnostic | 11,584 |
| Native boundaries | 456 positive cases and 1,058 expected rejections per configuration | 6,056 |
| Example output | 141 programs per configuration on the [work-stealing pool](../architecture/evidence/mojo13-stable-9f728b7-docs-work-stealing-linux.json) and [current thread](../architecture/evidence/mojo13-stable-9f728b7-docs-current-thread-linux.json) | 1,128 |
| Async runtime | All declared routes for 251 clients | 1,192 |

Both runtime profiles produced identical reviewed output for every example.
The async run covered [`fiber_churn`](../architecture/evidence/mojo13-stable-9f728b7-async-churn-linux.json)
and [four timing-sensitive clients](../architecture/evidence/mojo13-stable-9f728b7-async-timing-linux.json)
on an idle host. The remaining clients ran in
[group 1](../architecture/evidence/mojo13-stable-9f728b7-async-1-linux.json),
[group 2](../architecture/evidence/mojo13-stable-9f728b7-async-2-linux.json),
[group 3](../architecture/evidence/mojo13-stable-9f728b7-async-3-linux.json)
and [group 4](../architecture/evidence/mojo13-stable-9f728b7-async-4-linux.json).
All 44 extra runs with a 1 MiB stack passed, including all eight
`fiber_churn` routes. The [upstream unwinding risk](../architecture/native-boundaries.md#mojo-13-linux-x86-64-o0-frame-pointer-unwinding)
remains relevant to arbitrary callbacks.

All 79 tooling tests, the generated API check and the strict site build
also passed. This run covers Linux x86-64. It leaves macOS arm64, GPU
execution and [sustained load](../architecture/async-qualification.md)
for separate qualification.

<details markdown="1">
<summary>Reproduce the checks and verify the reports</summary>

Check out the frozen commit and run `pixi install --locked`. Follow the
[verification gates](#verification-gates) with the [coverage index](../architecture/mojo-13-qualification.json).
The index lists the 159 host filters in order, starting at `000`, and the
SHA-256 digests of all 651 reports. Each filter ran once per configuration.
The audit checked the union of the filters against the full inventory
and required exactly one result per program per configuration.

- Build both package formats serially with `--compile-timeout 180`.
  Point the package routes at the precompiled build.
- Run `suite` with `--filter` for each listed filter, `--werror --jobs 1`,
  `--compile-timeout 1800 --run-timeout 600` and up to five concurrent
  filters. Run `compile-fail` with `--werror --jobs 6`. Repeat each
  command at `--optimization 0` and `--optimization 3`, once with
  `--source` and once with `--package <precompiled-build-directory>`.
- Run `boundaries-test` with seven workers. Run both `docs-test` profiles
  with six workers and `--compile-timeout 300`. For the async groups,
  use the clients listed in each linked summary, one worker for the two
  idle-host runs and six for the other four groups.

The first two async launches lacked Pixi's standard-library paths and
stopped during precompilation. The reruns used `pixi run --locked` with
fresh output directories and unchanged limits. The producing checkout
keeps both attempts and the final bundles in `.cache/mojo13-phase6/`.

| Local file | SHA-256 |
|---|---|
| `inputs.sha` | `1507c3065f614b6974c5b042463dac35d8109ccc2d3ea98e5855b4f79f274462` |
| `coverage.json` | `6cc8840d0d3722474dab9e36820acc61c65db9f4b400b0ff68b513ae3836962b` |

</details>

### December 22 Linux baseline { #december-22-linux-baseline }

On December 22, 2026, the source tree committed as `cb2a175` on `nightly`
passed **all 24,450 checks** on two High-RAM Colab CPU hosts with Mojo 1.3.0
(`421b1046`). This includes the [iterator changes](../architecture/performance.md#consumer-driven-iteration-on-december-20-2026)
and the [native control loops](../architecture/performance.md#control-loop-decision).
The checkpoint covers Linux x86-64. macOS, GPU execution and
[overnight load](../architecture/async-qualification.md) need separate runs.

The four configurations combine source and precompiled imports with O0
and O3. The totals count checks across overlapping suites. Each host
configuration covered its full program inventory once across 159 filters.

| Check | Coverage | Passed |
|---|---|---:|
| Package builds | Source and precompiled, each with a smoke client | 2 |
| Host programs | 980 tests, 141 examples and 5 benchmarks in each configuration | 4,504 |
| Compile rejections | 2,893 fixtures with their declared diagnostics | 11,572 |
| Native boundaries | 456 positive and 1,057 negative cases per configuration | 6,052 |
| Documentation examples | 141 programs in each configuration on the [work-stealing pool](../architecture/evidence/mojo13-stable-cb2a175-docs-work-stealing-linux.json) and [current thread](../architecture/evidence/mojo13-stable-cb2a175-docs-current-thread-linux.json) | 1,128 |
| Async runtime | 251 clients across all declared routes | 1,192 |

All 76 tooling tests, the API inventory and the strict documentation
build also passed. The async total includes [8 `fiber_churn` checks](../architecture/evidence/mojo13-stable-cb2a175-async-churn-linux.json),
[28 timing checks](../architecture/evidence/mojo13-stable-cb2a175-async-timing-linux.json)
and 1,156 checks split across [group 1](../architecture/evidence/mojo13-stable-cb2a175-async-1-linux.json),
[group 2](../architecture/evidence/mojo13-stable-cb2a175-async-2-linux.json),
[group 3](../architecture/evidence/mojo13-stable-cb2a175-async-3-linux.json)
and [group 4](../architecture/evidence/mojo13-stable-cb2a175-async-4-linux.json).
All 44 additional runs with a 1 MiB stack passed, including all eight
`fiber_churn` routes. The [upstream unwinding risk](../architecture/native-boundaries.md#mojo-13-linux-x86-64-o0-frame-pointer-unwinding)
still applies to arbitrary callbacks.

<details markdown="1">
<summary>Reproduction notes and report digests</summary>

The first snapshot rejected both move-only sequencing fixtures in all four
configurations, but the `map` diagnostic omitted the repeatability requirement.
Only that message changed before the full rerun. The first snapshot also
failed the `os_layer` CPU-time check during parallel compilation. All four
routes passed on each snapshot with an idle host. Both package builds on
the final snapshot timed out under concurrent load and passed when run
one at a time with the original 180-second limit.

The producing checkout keeps the final bundles under
`.cache/freeze-77b4547-r2/`. Its coverage index binds 651 reports.
The eight linked summaries record the source commit, input digests and
individual outcomes. The original failed run is separate.

| File | SHA-256 |
|---|---|
| `inputs.sha` | `f5452e44b5cf611eb66147b3fc05ee1e1e9ae59751ebb6231d1757bb99d7950c` |
| `coverage.json` | `95a65de1e24f3257358e7ae704a008c6f268763491422d2fca46f7f8df41e9f4` |
| `timed-out.tgz` | `3624622252b3748a97aea8821bb4491a126366a3ff335240740a04c3b0a7a842` |
| `../freeze-77b4547/coverage.json` | `38013354847af0deecf52753bb6cc0f6f3593d6979574a4cebe319cdd1926ddd` |

</details>

### Stable compiler checks on Linux x86-64

The following results trace the earlier migration attempts.
On December 20, 2026, two isolated source snapshots ran on High RAM Colab
with the same release manifest, lockfile and compiler check. Both failed
`pixi run --locked build --format precompiled --compile-timeout 180` during
package precompilation with `--Werror`. The counts include follow-on diagnostics.

| Snapshot | Source diagnostics | Files | Pipeline quickstart from source at O3 |
|---|---:|---:|---|
| Before integration (`7d9465a`) | 714 | 72 | Failed to compile |
| Integrated sources (`2c5433f`) | 50 | 11 | Printed `42` |

The integrated sources passed the Reader and State run-origin tests,
`test_iterated` and all 18 `iteration_filtering` rejection fixtures from
source at O3. All 74 tooling tests and strict documentation checks also
passed. The O0 `test_container_map` source build failed at the callback
returning `Span(anchor)`.

### Stable compiler fixes

- The library and partial-application generator use the current `TypeList`
  operations. The three sites that concatenate native parameter lists use
  the standard library's `_Concat` spelling. The `map_n` and `par_map_n`
  constraints compiled without changes to the overloads.
- Erased storage uses `is_trivially_movable` and `is_trivially_deinitable`.
  Modules that need `MutOpaquePointer` import it from `std.memory`.
- Test clients preserve the [interior origin of list elements](../architecture/native-boundaries.md#mojo-13-list-element-origins)
  when building spans and specializing callbacks. For stored `thin` pointers
  with origin-dependent signatures, the affected tests take a
  [span with a named origin](../architecture/native-boundaries.md#stored-function-pointers)
  at the helper boundary.

After these changes, the full package precompiled with `--Werror` and the
O3 package smoke test produced its expected output. The source runs of
`test_container_map` at O0 and both `test_partial.mojo` programs at O3
passed. The focused checks also covered the following cases.

| Check | Configuration | Passed |
|---|---|---:|
| Host clients | Precompiled package, O0 | 227/227 |
| Stored pointers and related callbacks | Source, O3 | 24/24 |
| Callable pipeline suite | Precompiled package, O3 | 12/12 |
| Native context suite | Source, O3 | 12/12 |
| Rejection fixtures | Precompiled package, O3, including 386 origin, 28 related and 24 callable pipeline cases | 438/438 |
| Async clients | 18 clients across source and package at O0 and O3, with extra work-stealing runs for pool clients | 80/80 |
| Tooling | Linux x86-64 | 74/74 |

The focused host checks used the suite drivers and checked each program's
result. The 227 programs include all 195 standalone host tests that construct
a span directly. The O3 runs overlap with the O0 selection. Both named
suites and the 386-case origin run passed their independent audits. The
async checks include the four queue rejections that failed on the development
compiler. The generated API reference and strict documentation checks passed.

### December 20 checkpoint before the async workaround

On December 20, 2026, High RAM Colab CPU hosts ran the
[verification gates](#verification-gates) on `nightly` commit `9d948fa`
with Mojo 1.3.0 (`421b1046`). The source and precompiled package builds
and their smoke clients passed. The following matrices used source and
freshly precompiled package imports at O0 and O3 with warnings as errors.

| Check | Coverage per configuration | Passed |
|---|---|---:|
| Host programs | 980 tests, 141 examples and 4 diagnostic benchmarks | 4,500/4,500 |
| Compile rejections | 2,893 fixtures with declared diagnostics | 11,572/11,572 |
| Native admission | 456 positive and 1,057 negative cases | 6,052/6,052 |
| [Examples on the default pool](../architecture/evidence/mojo13-stable-9d948fa-docs-work-stealing-linux.json) | 141 standalone programs | 564/564 |
| [Examples on the current thread](../architecture/evidence/mojo13-stable-9d948fa-docs-current-thread-linux.json) | 141 standalone programs | 564/564 |

Each host configuration used 159 disjoint filters. The combined inventory
matched the complete program list exactly once per configuration. All 76
tooling tests, the API inventory and the strict site checks passed.

**Async qualification was incomplete on `9d948fa`.** The initial matrix passed 1,191
of 1,192 checks across 251 clients. The runner used one worker for the
[three timing clients](../architecture/evidence/mojo13-stable-9d948fa-async-timing-linux.json)
on an idle host and six workers for each of two separate groups.
The [first group](../architecture/evidence/mojo13-stable-9d948fa-async-1-linux.json)
passed all 572 checks. The second passed 595 of 596. Rebuilding its
[other 125 clients](../architecture/evidence/mojo13-stable-9d948fa-async-rest-linux.json)
gave 588 passes. These three successful bundles cover 250 distinct
clients and 1,184 checks.

`fiber_churn` crashed with `SIGSEGV` in the source O0 work-stealing
configuration. The identical executable then completed six consecutive
runs of one million start/join cycles with the expected output. Two
fresh, serial builds on separate hosts also crashed at O0, this time
during the 1 MiB stack check on the current-thread profile. The first
used a precompiled package and the second imported source. Each serial
run passed seven of eight checks. All O3 routes passed on every run.

The traces reached `GetStackTrace` during allocation of an erased
outcome. Smaller O0 probes each passed 80 runs, half with the 1 MiB
stack limit. They exercised a native `OwnedPointer`, a pointer created
ten calls deep and an erased `Outcome[Int, Int]` outside the async driver.
Live GDB isolation subsequently established the root cause as a native
[Mojo 1.3 Linux x86-64 O0 frame-pointer unwinding](../architecture/native-boundaries.md#mojo-13-linux-x86-64-o0-frame-pointer-unwinding)
defect (upstream
[modular/modular#7526](https://github.com/modular/modular/issues/7526)): Mojo
`-O0` omits frame pointers, scalarizes composite
`Variant`/`Optional` moves using a 16-bit `%bp` write that preserves
`__libc_start_main`'s upper 48 stack-address bits, and `libAsyncRTRuntimeGlobals.so`'s
Abseil `GetStackTrace` unwinder dereferences the resulting hybrid pointer above
`[stack]` without checking stack VMA bounds. Two pure standard-library Mojo
reproducers without `fp_mojo` imports reproduce the identical fault at `-O0`
and pass at `-O3`. To mitigate the affected internal paths with zero `-O3`
overhead while waiting on `#7526`, `src/fp/effects/_async/engine.mojo` isolates
its erased/typed rebinds and `IO._mapped` callback evaluation in plain private
helpers (`_take_as`, `apply_value`/`apply_value_raising`, and
`_Boxed._poll_typed`); on the `9d948fa` baseline this passed canonical
`--client fiber_churn --jobs 1` (8/8, `--audit` clean, 0 `%bp` writes in
`engine::invoke`/`_Boxed::poll` at `-O0`, exact `121,499`-byte `.text` and 0
out-of-line helpers at `-O3`) and 32/32 focused async regression checks. Keep
the original checks and limits when reproducing `fiber_churn` with
`--client fiber_churn --jobs 1`.

<details markdown="1">
<summary>Report digests and crash evidence</summary>

The producing checkout retains the reports, logs and three failing
executables under `.cache/mojo13-9d948fa/`, and the live GDB captures,
pure-stdlib reproducers, Option A benchmark patches and verification bundles
under `.cache/fiber-churn-9d948fa/`. The coverage index binds
651 reports, including all 636 host groups and the three failed bundles.

| File | SHA-256 |
|---|---|
| `coverage.json` | `7ce1029ccf864737a6483c4ab0d3ba28363c37ead6244f1f4627b883430a276b` |
| `async-2/report.json` | `aef0db3e0e6cfa97195a8096b5a0e9f734065e220a10d461710bebc7ff1f1285` |
| `async-serial/report.json` | `a7bdece0164bf3b4c49b2598a323ff07662de6532f646254f31130726c0513e6` |
| `async-fresh/report.json` | `7c6db4d86e5f06494cb2e1ba7b9d9bde89cc10184b985b9f2101102e1dcb6fa5` |
| `isolation-evidence.tgz` | `26d9908a45531aa37a0f4b56cfef72374c9f840ead291eef03efea00c359b9d9` |
| `optionA-evidence.tgz` | `5021862b1bd4c7f0cd0d2703ad976ec218de6aa25cd5f1888614158d807d8c9c` |
| `w5-qualification-evidence.tgz` | `4c16866aadc8f4ee9c588a952bfeefcc7bcf2b05cb21eaac7063201e0cec5532` |
| `churn-isolation-w5/report.json` | `b93b2a5e8037e745ec47b2e4fc271513bf3a94b8f99c095cb80ef1b7788817e0` |
| `async-focus-w5/report.json` | `f758f198bef7508d58ad058fcff386640a932871b6396e1228a37c517b42979e` |

</details>

This checkpoint predates the
[consumer-driven iteration changes](../architecture/performance.md#consumer-driven-iteration-on-december-20-2026).
Those changes passed 142 focused programs and 161 rejection fixtures in
each of the four configurations, plus the package smoke client, API
inventory and tooling tests. The [December 22 checkpoint](#december-22-linux-baseline)
covers those changes in the full Linux matrix.

### Changes integrated from `mojo_13`

- Native closure signatures omit the removed `capturing` effect. Compile-time
  function pointers retain `thin`. Borrowed callbacks retain their origins and
  exact error types. References to owned optional payloads use interior origins.
- Dictionaries take a `HasherBuilder`, and `DictEntry` takes only key and value
  types. Value transformations require a copyable, defaultable builder and copy
  its state, preserving seeded hashing, keys and insertion order. The shared
  native-collection helper reserves the source length before inserting keys,
  then installs the copied hash builder while the destination is still empty.
  This preserves capacity planning despite the separate native state and
  capacity constructors. The private `StringDict` bridge uses
  `DefaultHashBuilder[DefaultComptimeHasher]`.
- Compile-time `Iter.take_while` and `drop_while` delegate to the existing shared
  prefix adapters. `Iter.count` matches the new native `Iterator` receiver and
  consumes the complete iterator owner. Generator output tracks these changes.
- Renamed ordering, numeric-limit, origin and optional-pointer APIs follow the
  Mojo 1.3 standard library. Existing `guard` identifiers use keyword escaping.
  Conditional associated types are selected before projecting their members.

### Verifying the port

Start with a precompiled package build (which uses `--Werror`) and focused
`suite --werror` runs for `test_callable`, `test_iteration`, `dict`,
`test_container_map`, `test_result`, `test_control` and `test_native`. Check
`compile-fail --werror --filter iteration_filtering` as well. Use a fresh output
directory for each run, and exercise both source and package clients.

For the full [verification gates](#verification-gates), freeze the inputs
before building either package. Run the host suite, rejection fixtures,
native boundaries and documentation examples with warnings as errors in
all four configurations. Check the examples on both runtime profiles.

If you split the async inventory, run `--client fiber_churn --jobs 1` on
an idle host. Keep the host idle for a second run with
`--client os_layer --client run_parks --client wstp_worker_timers --client wstp_parallel --jobs 1`.
The clients check thread CPU time, timer precision and parallel speedup.
Competing builds can prevent a thread from getting enough CPU time.
Select the remaining clients with repeated `--client` options. Check that
the combined reports cover each declared route exactly once, including the
pool routes, and preserve the bounded-stack and exact output checks.

### Changes to test fixtures

- Native iterators can store callbacks constrained by a function-type trait now
  that `capturing` is removed. The former native closure rejection is an
  integration test that invokes an owned closure repeatedly.
- A caller raising `Error` can accept an `Int` error through native conversion.
  Error mismatch fixtures use an incompatible `String` context, while positive
  tests continue checking the callback's exact error type. Typed-error helpers
  have ordinary names because `main` can raise only `Error`.
- Origin conversion failures can report an unsatisfied constructor constraint
  instead of `cannot implicitly convert`. Fixtures retain origin-specific
  evidence and use immutable views where shared aliasing is intended. Reader
  and State origin mismatch tests exercise rejected `run` calls; distinct local
  origins do not supply proof for a negated type-equality `where` constraint.
- The standard `map` takes its callback as a value. Its move-only result rejection
  selects `ResultType` explicitly and checks the native `Copyable` bound.
- Caught errors used only in compile-time assertions need a runtime use, and
  locals assigned by every successful branch are declared without an unused
  initial value. Captured locals formerly named `guard` use `lifetime_guard`
  because the development compiler rejected keyword escaping in capture lists.

### Pinned development-compiler checkpoint

The earlier Linux x86-64 checkpoint used Mojo `1.3.0.dev2026120405` (`06742f62`).
Host suites, rejection fixtures, documentation examples and the initial async
matrix tested commit `d9127a8b61f434b202d265ce64f812f812cc93c9`.
The focused async follow-ups and native-admission matrix tested `0b69f1bc3ec18ea03510219165934e5e4fc16335`.
The production `src/` tree is identical at both commits. The latter commit
corrects two experimental qualification fixtures: it unwraps the new optional
`String.find` result and makes the wake assertion match the existing rule that
stopping a sibling preserves the initiating error's cancellation state.

| Gate | Scope | Result |
|---|---|---|
| Host suite | 1,124 programs per configuration, including 141 examples and three diagnostic benchmark programs | 4,496 / 4,496 |
| Host rejection fixtures | 2,893 fixtures per configuration, checked for their declared diagnostics | 11,572 / 11,572 |
| Native admission | 1,513 clients across four configurations | 6,052 / 6,052 |
| Standalone documentation | 141 examples across four configurations for each explicitly selected runtime profile | 1,128 / 1,128 |
| Initial deterministic async matrix | 250 clients, including declared pool profiles; excludes `wstp_parallel` | 1,165 / 1,184; failed bundle retained |
| Corrected async fixtures | `wakes` and `wstp_stress`, every declared route/profile | 12 / 12 |
| Isolated timing and speedup | `run_parks`, `wstp_worker_timers` and `wstp_parallel`, every declared route/profile | 24 / 24 |
| Python tooling | Unit tests, including generator drift and bounded-process controls | 74 / 74 |

Every compiler matrix uses source and freshly precompiled package clients at
O0 and O3, with warnings treated as errors. Runtime clients retain their
assertions; documentation and async clients also check exact output. Rejection
clients must produce their declared diagnostics. All finished bundles recorded
unchanged inputs.

The initial async bundle had four unexpected origin acceptances, twelve
failures from the two fixtures corrected above, and three timer-precision
failures under shared compiler load. The corrected fixtures passed all twelve
checks. The timer clients and speedup client then passed all twenty-four checks
serially on an otherwise idle host, with their assertions unchanged. Their
original failures remain recorded; passing the isolated run establishes the
idle-host checkpoint, not a timer-latency guarantee under arbitrary load.

The initial matrix and scoped follow-ups account for all 1,192 maintained
async checks. Taking the follow-up outcome for the selected clients leaves
1,188 passing checks and the four unresolved origin rejections. The initial
failed bundle records the development compiler result. The stable compiler
passes the four queue checks described above.
`reject_queue_origin_escape` must be rejected on source/package O0/O3;
its invalid programs were compiled only and never executed. The
[native-boundary investigation](../architecture/native-boundaries.md#mojo-13-list-element-origins)
retains native-only reproducers and valid controls. The payload contract and
the expected rejection remain intact.

The host suite uses 159 disjoint filters per configuration, with at most
29 programs per filter. The aggregate inventory is exactly the maintained
1,124 programs, without omissions or duplicates; each canonical suite run
retains its normal driver, execution and artifact audits. Two original
monolithic O0 runtime builds exceeded their 1,800-second limits. The remaining
large builds were explicitly stopped before switching to smaller groups.
That original bundle remains failed evidence; the complete partitioned matrix
supplies the passing host results.

The raw bundles are under `.cache/mojo13-qualification/` in the producing
checkout. The host aggregate `partition-suite/coverage.json` binds all 636
group reports by SHA-256. Canonical, re-audited summaries retain the successful
[work-stealing documentation](../architecture/evidence/mojo13-dev2026120405-docs-work-stealing-linux.json),
[current-thread documentation](../architecture/evidence/mojo13-dev2026120405-docs-current-thread-linux.json),
[corrected async fixtures](../architecture/evidence/mojo13-dev2026120405-async-fixtures-linux.json)
and [isolated timing clients](../architecture/evidence/mojo13-dev2026120405-async-timing-idle-linux.json).

<details markdown="1">
<summary>Raw report digests</summary>

| Report under `.cache/mojo13-qualification/` | SHA-256 |
|---|---|
| `partition-suite/coverage.json` | `4e56a1fa3060b591109c8ef2aae9992659bbab0e72e4f73cec38bf720aa8032a` |
| `reject-source-O0/report.json` | `138b546e0459d46db4205de073d675fc2b1adc5fdaa96cdbd6caddcc51489028` |
| `reject-package-O0/report.json` | `0406aa6934c592251f54d6edbcb36a2abe5a5c7e836246eecd7e5722e5e65cde` |
| `reject-source-O3/report.json` | `5f8864686716adc276c9f19bb76281fc46891a5d1b6cc995b4e6226702e2df7c` |
| `reject-package-O3/report.json` | `0a7ecebd28527dbebaa91b617c4e73f8b74be4a05072fcf4c1564f63c509e603` |
| `native/report.json` | `43fbb0f9f3de9e8fd491ae873db5f9a47ee8e57278b2916a881dbffd3c065455` |
| `docs-work-stealing/report.json` | `32a274040fd7024fae788f9a39030f4d84a7e4200fbccf9151fe60c99587571c` |
| `docs-current-thread/report.json` | `87c01327fb6f32888cfd5a7b77673ee0d8c4a75f9734012ead24d8d18a8f4e20` |
| `async/report.json` | `d99ccdb4cbd06843d7faf93f4b6a05d9568f5c929510c88790c87aca9634266d` |
| `async-fixtures-1/report.json` | `a53f3fd590a302c9f4a6d761ed72dfb591706af3d7d0774120f4134a8dc0b44e` |
| `async-timing-idle-1/report.json` | `42904838533ff49da1e8f7beb5e38c4925880258a1d79bfe46e3123c1099cac9` |

</details>

The development compiler ran on a host with a four-core CPU quota and 32 GiB
of memory. Functional checks shared the host. Timing-sensitive clients ran
serially while other jobs were idle. See the
[stable compiler checkpoint](#stable-mojo-13-checkpoint-on-linux-x86-64) for the
results on the release toolchain.

## Repository layout

| Path | Contents |
|---|---|
| `src/fp/` | The library, one directory per public package plus `_internal` |
| `tests/runtime/`, `ownership/`, `laws/`, `integration/` | Programs with a `main` that assert their results |
| `tests/benchmarks/` | Programs that time library code against hand-written loops; the suite reports them as diagnostics |
| `tests/compile_fail/` | Programs that must be rejected, with `# error:` lines naming the [expected diagnostics](../architecture/verification.md#rejection-diagnostics) |
| `tests/tooling/` | Python unit tests for the scripts |
| `scripts/` | Test, build, measurement and documentation tooling, and the generator of plain-function `pipe`, `flow`, `compose`, `match` and `rewrite` overloads (`python scripts/generate_plain_overloads.py`; `--check` reports drift). Capture and selected Pipeline signatures use `generate_capture.py` and `generate_context.py`; tooling tests check their generated output |
| `docs/content/` | This site's pages; navigation is in `mkdocs.yml` |
| `docs/examples/` | The runnable examples |
| `docs/theme/` | The MkDocs theme: templates, styles, scripts and bundled fonts |
| `docs/*.json`, `docs/hooks.py` | Public export inventory, API descriptions, example outputs and the MkDocs hooks |

## Verification gates

Run from the repository root. Commands with `--output` need a directory that
does not exist yet; use a new name under `.cache/` each time.

| Command | Checks | Compilation workload |
|---|---|---|
| `pixi run suite --package .cache/b2` | Runtime, ownership, law and integration tests, reviewed example output and benchmark diagnostics at O3 | Four executables; `--jobs` limits concurrent builds |
| `pixi run compile-fail --package .cache/b2` | Every rejection fixture produces its declared diagnostics | One compile per fixture; `--jobs` limits concurrency |
| `pixi run build --output .cache/b1` | Builds a source package in `<output>/fp/`, precompiles with `--Werror`, then runs `docs/examples/algebra_core.mojo` against it | Package precompile and a bounded client build/run |
| `pixi run build --format precompiled --output .cache/b2` | The same with `fp.mojoc` | Package precompile and a bounded client build/run |
| `pixi run -e docs docs-check` | Strict MkDocs build, then links, anchors, assets and the search index | No Mojo compilation |
| `pixi run boundaries-test --output .cache/native-admission --jobs 4` | Capture and selected Pipeline tests, including rejection diagnostics and lifetime controls | Fresh package, then source/package builds at O0/O3 per fixture |
| `pixi run docs-test --output .cache/d1 --jobs 4` | Every example prints its reviewed output with `--Werror` | Fresh package, then four builds and runs per example |
| `pixi run docs-test --output .cache/d2 --jobs 4 --define FP_ASYNC_PROFILE=current_thread` | The same examples on the current-thread profile; the run above uses the host's default, the work-stealing pool on more than one processor | As above |
| `pixi run python experiments/async-state-machines/qualify.py --output .cache/async-1 --jobs 1` | On an idle host, every async runtime client and rejection fixture in `experiments/async-state-machines/tests/`, which `suite` does not run | Four routes per client (source and package, O0 and O3); four more for each client that also runs on the work-stealing pool |
| `pixi run python experiments/async-state-machines/stress.py --output .cache/async-stress-1 --seconds 3600 --jobs 2` | Sustained-load soaks of the stress clients on both profiles; required only before a claim about sustained load ([async qualification](../architecture/async-qualification.md)) | Twenty-four one-hour cases; about twelve hours at two jobs |
| `pixi run python -m unittest discover -s tests/tooling` | Tooling unit tests | Python checks, including bounded subprocess/resource controls |

Choose concurrency from the available memory as well as the CPU count. The
suite builds large groups of programs, while rejection and example runners
compile separate clients; the same `--jobs` setting does not imply the same
memory use. Elapsed time also depends on the selected fixtures, optimization,
compiler cache and competing work. Use retained build/run timings to estimate
the next comparable run; benchmark diagnostics collected under shared load do
not establish a performance regression.

The opt-in [async overnight qualification](../architecture/async-qualification.md)
has its own bounded runner and evidence audit. Run it from an immutable checkout;
its twenty-four one-hour cases take approximately twelve hours with two workers,
plus compilation and separate serial performance measurements. It is not part of
the routine suite, and short calibrations do not qualify as overnight results.

`suite` and `compile-fail` test the library a `build` produced: pass its output
directory to `--package`. `--source` compiles against `src/` instead, and with
neither option they precompile `src/fp` into their own output folder first.
`--optimization 0` builds at O0 instead of O3; the suite's O0 executables take
several times longer to build and up to about 5 GB each, so pass `--jobs 2` on a
16 GB machine. `--filter <text>` selects the programs whose path contains the text, and
`--output <dir>` names the report folder (a fresh one under `.cache/` by
default). `build` defaults to a 60-second limit for each package and client compilation,
with two compiler threads and a 4 GiB memory limit. Select a longer
recorded budget with `--compile-timeout 180` when a larger package exceeds that
limit. A timeout remains a failed run; retain it and use a fresh output directory
for the new budget.
The Linux resource test checks the whole timed process group. It accepts a killed
child reaped by the timer or by the test's subreaper, while requiring that the
child is gone. Reaping ownership is a scheduling detail, not the memory-limit
contract. The correction passed 20 repeated runs of the resource checks.

The suite keeps every program standalone: each still has its own `main` and can
be run alone with `pixi run mojo run -I src -I tests <path>`. `scripts/suite.py`
generates one driver per executable that imports the programs as top-level
modules and calls each `main` between marker lines, builds the four
executables in parallel into one directory (`--jobs` limits how many build at
once; each needs up to about 3 GB), then runs them in sequence:

| Executable | Programs |
|---|---|
| `runtime-1` | `tests/runtime/test_[a-c]*` |
| `runtime-2` | The rest of `tests/runtime/` |
| `ownership` | `tests/ownership/` |
| `integration` | `tests/integration/`, `tests/laws/`, the examples in `docs/examples.json`, then `tests/benchmarks/` |

A failing assertion fails only its program. A crash or timeout fails the
program that was running, and the executable restarts after it (`--from N`). An
example passes only when it prints its reviewed output. Benchmark lines are
reported as diagnostics and never fail the suite. The report in the output folder
keeps the generated drivers, the build and run logs and the executables, and an
independent audit re-derives every outcome from the raw logs.

Programs built into one executable must not spell the same function type over
different declarations that share a name: Mojo 1.1 treats them as one type and
the build fails with `invalid redefinition of 'def(...)'` (see
[native boundaries](../architecture/native-boundaries.md#known-compiler-defects)).
Give a test-local type a name specific to its test, such as `PipelineFailure`
rather than `Failure`, when the build reports it. Each executable resolves its
programs by module name, so file names must be unique across its directories;
the suite checks this before building.

Rules that matter:

- **Do not edit inputs while `suite`, `compile-fail` or `docs-test` runs.** They hash `src/`,
  `tests/`, `scripts/`, `docs/`, `benchmarks/`, `README.md`, `pixi.toml`,
  `pixi.lock` and `mkdocs.yml`, and fail if anything changes before they finish.
- **Precompile after changing traits or generic signatures.** A package
  precompile type-checks generic declarations that no client instantiates;
  several Mojo 1.1 trait errors appear only there.
- **Interrupted runs are incomplete evidence.** Keep their partial logs, then
  start the interrupted gate in a fresh output directory. Individual successful
  compiles do not replace its final report and audit. Reuse a completed gate only
  after checking its recorded inputs against the current tree and its package
  digest against the package being used. See the
  [runner guarantees](../architecture/verification.md#runner-guarantees).
- **Stopping a run.** `pkill -f "<pattern>"` also matches your own shell if the
  pattern appears in its command line. Use a bracketed pattern such as
  `pkill -f "scripts/[s]uite.py"`, and stop orphaned `mojo build` children too.

The local documentation audit also checks `docs/compatibility.json` against the
reviewed public export inventory. New Pipeline methods must have a family,
callback, ownership, error and evaluation contract; completed migration names
move out of the pending assignment. Qualification checkpoints name the tested
source commit and retain report digests. Update them only from completed gates.

## Making a change

1. **Design the whole contract first.** State ownership, evaluation order, errors,
   empty and no-match behavior, and costs before editing. A restricted example
   that works does not complete a feature.
2. **Find the owner.** Every shared mechanism has one implementation (see the
   [overview](../architecture/overview.md#shared-mechanisms)). Reuse or
   generalize it and migrate every consumer; never add a parallel version.
3. **Name API changes explicitly.** Public API or behavior changes are decided
   before they are implemented and documented with a migration.
4. **Test both ways.** Add positive programs and compile-failure programs for the
   new rejections. Keep expected values independent of the operation under test,
   pair each rejection with a nearby valid program, and never execute a program
   the compiler was expected to reject. A compiler crash or timeout is a failure,
   never a passing rejection.
5. **Run the suite and the compile-failure fixtures** against a fresh package
   build, and `docs-check` and `docs-test` if pages or examples changed.
   `docs-test` also covers the source route and O0.
6. **Update the documentation** in the same change (see
   [maintaining the docs](documentation.md)).

## Working with the pinned compiler

These practices were established on Mojo 1.1 and retained for the Mojo 1.2
migration. The limits and compatibility changes are recorded in
[native Mojo boundaries](../architecture/native-boundaries.md).

- **Keep the type-level program small.** Associated types should name only a
  struct's own parameters and their immediate members; put behavior in method
  bodies; use one concrete struct per operation. Chains of conditional aliases
  and `TypeList` pipelines can take minutes to verify, especially through a
  precompiled package.
- **Diagnose compile time by bisection.** `--mlir-timing
  --mlir-timing-display=list` shows only the phase (`Import Mojo` is the front
  end). The compiler binary is stripped and attaching a debugger is blocked, so
  precompile package variants that each remove one declaration, build a tiny
  import-only client against each in parallel, and compare.
- **Report admission errors first.** The first failing inline `comptime assert`
  is reported before failures inside called helpers. Put admission checks inline
  and gate the callee with `comptime if admitted:` so its errors do not mask the
  admission message.
- **Infer a callback's error as `AnyType` before catching it.** Under a
  `Movable & Deinitable` bound, a non-raising function's inferred error is an
  uninhabited type that is not `Never`, and a `try` around a call that raises it
  crashes the compiler. Infer it as `AnyType` and normalize it with
  `_internal.errors._NativeError`, or call through `_forward`.
- **Do not nest calls to an overloaded function.** Overload resolution
  backtracks through nested calls, so compile time grows exponentially with the
  nesting depth; give each overload of a nested builder its own name.
- **Spell signature types flat.** A type derived through a chain of generic
  structs, such as a result computed from a list of clauses, can take compile
  time exponential in the chain's length when it appears in a signature. Spell
  it over the parameters directly and pass it to the implementation explicitly.
- **Never borrow a shared object mutably from two threads.** A `mut`
  argument, `mut self` included, is an exclusive borrow, so the compiler may
  assume nothing else touches the borrowed value during the call. An atomic
  stored inline in a struct that several threads borrow mutably at once can
  therefore lose updates. This hung `close` in the async scheduler until its
  counters moved out. An object reached from several threads takes immutable
  `self` in every method that can run concurrently. Its atomics and mutable
  state live in separate allocations behind pointers: an `ArcPointer`, or a
  `Pointer[..., MutUntrackedOrigin]` as in the work-stealing structures.
- **Tie a guard's references to the guard.** Mojo destroys a value after its
  last use, and a reference derived from a raw pointer the value holds does not
  count as a use of it. Code such as `guard.cell[].slot.value().append(x)`,
  where `cell` is a borrowed `Pointer`, may release the lock before `append`
  runs, and a probe double-freed that way. A guard therefore keeps its pointer
  private and returns the guarded value as `ref[self]`, as `_CellGuard.value()`
  does, so every use of the reference keeps the guard alive. A reference
  derived from a field the guard owns, such as `_Guard`'s `ArcPointer`, is
  already tied to it.
- **Check hot paths in assembly.** `Optional` and `Variant` storage of
  non-trivial types is initialized and taken out of line, and `Optional.take()`
  is not inlined; use untagged `MaybeUninit` slots where it matters. Compare O3
  `--emit asm` output against hand-written code.
- **Measure against a hand-written version, then count instructions.** Write the
  same computation by hand in the shape the library uses (a loop with an
  explicit stack, say) to separate the cost of the shape from the cost of the
  library. Count instructions with `valgrind --tool=callgrind` on a build with
  `-g --target-cpu x86-64-v3` (valgrind cannot run AVX-512 instructions), and
  give `callgrind_annotate --include` the standard-library checkout to see its
  lines. Wall times on a shared host vary by 2x over minutes, so only compare
  runs taken back to back.
- **Inline small helpers on hot paths.** The pinned compiler can leave a small
  generic helper out of line; `@always_inline` on the matching engine's
  per-value helpers halved its time. Keep per-element state small: a 64-byte
  frame instead of a 16-byte one doubled the time of a hand-written loop over a
  deep value.
- **Never pass an iterator source through `iter()`** inside the library: it
  restarts sources that are both iterator and iterable. Take sources through
  `iteration._advance._source`, which uses an iterator as it is and consumes
  only an owned collection.
- **Test heap contents.** A `String`'s `byte_length()` reads inline metadata and
  can look correct for a dangling buffer; compare contents.
- **Read the pinned standard library.** Clone
  `https://github.com/modular/modular` at branch `mojo/v1.2.0` and read
  `Mojo/stdlib/std`; `mojo doc` cannot read the compiled `std.mojoc`.
