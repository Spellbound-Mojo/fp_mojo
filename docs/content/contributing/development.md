# Development

Use this guide to set up the development environment, choose verification
commands, and work with the pinned Mojo 1.3.0 compiler. Start with the
[design principles](../architecture/principles.md), which define the library's
scope and the ownership of shared mechanisms.

## Environment

Set up the environment as in [installation](../start/installation.md). On
`main`, `pixi install --locked` selects **Mojo 1.3.0** (`421b1046`) and the
optional `device` environment pairs it with MAX 26.8.0. The tensor
clients use those same versions plus NuMax 0.5.0. Use the manifest
under `experiments/numax` for the host, tensor, rejection and full
device groups. The direct group also runs with just `-e device`.

### Check the Forge package

The package recipe combines the core and optional modules under one
`lib/mojo/fp` directory. To test the install locally, build into a fresh
file channel and use a separate consumer project.

```sh
channel="$PWD/.cache/local-forge"
pixi publish --target-channel "$channel"
pixi init .cache/consumer -c "file://$channel" -c https://conda.modular.com/max -c https://forge.mojolang.org -c conda-forge
pixi add --manifest-path .cache/consumer/pixi.toml fp_mojo
pixi run --manifest-path .cache/consumer/pixi.toml mojo run --Werror docs/examples/array_job.mojo
pixi add --manifest-path .cache/consumer/pixi.toml "numax==0.5.0"
pixi run --manifest-path .cache/consumer/pixi.toml mojo run --Werror -O3 experiments/numax/host.mojo
```

Run both clients without `-I` so they can only find the installed modules.
Check that the first environment contains neither MAX nor NuMax. The
device verifier uses the same assembly script for its source and
precompiled tests. The core build still uses `src/fp` alone.

### Tooling

The tooling scripts call `pixi` and `mojo` from `PATH`, so make sure
`$HOME/.pixi/bin` is on it. The compile-time measurement and its tooling test
use GNU `time` (`/usr/bin/time`, or `time` on `PATH` when that path is absent);
on Debian or Ubuntu install it with `apt-get install time`.

Mojo shares one compile cache per environment under
`.pixi/envs/default/share/max/cache`. A warm cache hides most compile-time cost,
so measure compile time only with an empty `MODULAR_CACHE_DIR` (the measurement
tooling does this for you).

## Choosing a machine

Keep the working tree and routine compilation on the Linux workstation.
Use the same source snapshot and lockfiles for each comparison. Keep remote
jobs in isolated directories so they leave other checkouts and builds alone.
For routine GPU changes, run on one available Apple silicon Mac.
Prefer the A18 Pro and use the M2 when convenient. A successful Metal
run is sufficient for a routine pass. Skip Colab in that case.

Use a High-RAM Colab T4 for CUDA-specific changes, NVIDIA performance
measurements, release qualification or an explicit request. Record
Metal execution, CUDA cross-compilation and CUDA execution separately.
A Metal run cannot establish how the CUDA compiler or driver behaves.

| Work | Where to run it | What to verify |
|---|---|---|
| Precompilation, host tests, rejections, x86 SIMD and tooling | Local Linux workstation | Use the locked compiler and check the expected diagnostic for each rejection |
| GPU cross-compilation | Local Linux workstation | Set the accelerator explicitly and record the host CPU target |
| ARM CPU and Apple GPU tests | Apple silicon Mac | Check host results separately from Metal execution |
| NVIDIA execution and timings | High-RAM Colab T4 | Verify the device, completed results and transfer costs |

Mojo needs a C compiler for linking. On a Linux workstation without one,
an isolated Pixi workspace avoids changes to system packages or FP's locks:

```sh
pixi init --format pixi .cache/host-cc
pixi add --manifest-path .cache/host-cc/pixi.toml gcc_linux-64 gcc gxx 'sysroot_linux-64=2.34'
export PATH="$PWD/.cache/host-cc/.pixi/envs/default/bin:$PATH"
```

### Checking Python-free execution

The development environment uses Python for tooling. Qualify
[Python-free execution](../architecture/principles.md#python-free-execution)
separately for native clients. On Linux with Bubblewrap installed, use a fresh
output directory:

```sh
mkdir -p .cache/native-check
pixi run --locked mojo build --Werror -O3 -I src tests/runtime/test_array_executor.mojo -o .cache/native-check/executor
python3 scripts/verify_native.py .cache/native-check/executor
pixi run --locked --manifest-path experiments/numax/pixi.toml python scripts/verify_device.py --group host --jobs 4 --output .cache/native-check/host
python3 scripts/verify_native.py .cache/native-check/host/executables/*/host-*
```

The Python launcher stays outside the child filesystem. Each child sees only
its executable, native link dependencies, CPU information, minimal devices and
a fresh temporary directory. An unavailable sandbox or missing library fails
the check. Record device isolation and execution separately from
cross-compilation.

### Checking a GPU target

Check `pixi run -e device --locked mojo build --print-supported-accelerators`
against the exact device architecture—driver detection alone does not establish
compiler support.

On Apple silicon, verify `xcrun --find metal` and `xcrun --find metallib`,
install Xcode's Metal Toolchain component if missing, and run a device client
that rejects CPU fallback:

```sh
bash recipe/assemble.sh .cache/tensors
pixi run --locked --manifest-path experiments/numax/pixi.toml mojo run --Werror -O3 -I .cache/tensors experiments/numax/device.mojo
```

On a MacBook Neo with an A18 Pro, Mojo 1.3 needed an explicit
`--target-accelerator=apple-m2` even after installing the Metal toolchain.
If `xcode-select -p` points to Command Line Tools, select the full Xcode
installation for this check in a subshell. This leaves the system default
unchanged.

```sh
(
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    unset MODULAR_METAL_INTREE_METALLIB
    xcrun --find metal && xcrun --find metallib &&
    pixi run --locked --manifest-path experiments/numax/pixi.toml mojo run --Werror -O3 \
        --target-accelerator=apple-m2 -I .cache/tensors experiments/numax/device.mojo
)
```

Report the physical GPU, compiler target and linker separately. To compare
with the in-tree linker, repeat the check with
`export MODULAR_METAL_INTREE_METALLIB=1` in place of the `unset` line.

To check kernel compilation independently of linking and running on Metal,
emit Apple AIR on the Linux workstation. Use a separate directory because
Mojo writes one file per kernel.

```sh
mkdir -p .cache/air
bash recipe/assemble.sh .cache/tensors
pixi run --locked --manifest-path experiments/numax/pixi.toml mojo build --Werror -O3 -I .cache/tensors \
    --target-accelerator=apple-m2 --emit air experiments/numax/device.mojo -o .cache/air/device
```

### Building locally for a T4

Use a host CPU target supported by the worker to cross-compile a Linux
executable with embedded T4 code:

```sh
mkdir -p .cache/t4
pixi run -e device --locked mojo build --Werror -O3 -j2 -I src \
    --target-cpu=x86-64-v3 --target-accelerator=nvidia:sm_75 \
    tests/device/test_native_elementwise.mojo -o .cache/t4/elementwise-t4
sha256sum .cache/t4/elementwise-t4 pixi.toml pixi.lock
```

For compile-only device rejections on a host without a GPU, set the accelerator
explicitly so the inferred warp width stays nonzero:

```sh
pixi run --locked --manifest-path experiments/numax/pixi.toml python scripts/verify_device.py \
    --group rejection --target-accelerator=nvidia:sm_75 \
    --jobs 8 --output .cache/t4-rejections
```

To run the cross-compiled binary on a remote GPU worker, transfer the executable
alongside `pixi.toml` and `pixi.lock`, install the locked `device` environment,
and point `LD_LIBRARY_PATH` at `.pixi/envs/device/lib`. Report compilation and
actual execution separately.

## Repository layout

| Path | Contents |
|---|---|
| `src/optional/fp/numax/` | Optional `fp.numax` tensor jobs, with clients and lockfiles under `experiments/numax/` |
| `recipe/` | Forge package recipe and the source assembly script shared by device checks |
| `src/fp/` | The core library, one directory per public package plus `_internal` |
| `tests/runtime/`, `ownership/`, `laws/`, `integration/` | Programs with a `main` that assert their results |
| `tests/benchmarks/` | Programs that time library code against hand-written loops; the suite reports them as diagnostics |
| `tests/compile_fail/` | Programs that must be rejected, with `# error:` lines naming expected diagnostics |
| `tests/tooling/` | Python unit tests for the scripts |
| `scripts/` | Test, build, measurement, documentation, and code-generation tooling (`generate_plain_overloads.py`, `generate_capture.py`, `generate_context.py`, etc.) |
| `docs/content/` | This site's Markdown pages; navigation is in `mkdocs.yml` |
| `docs/examples/` | The runnable examples |
| `docs/evidence/` | Retained qualification summaries written by `scripts/retain_evidence.py` |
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
| `pixi run -e docs docs-check` | Strict MkDocs build, then links, anchors, assets, policy checks and search index | No Mojo compilation |
| `pixi run boundaries-test --output .cache/native-admission --jobs 4` | Capture and selected Pipeline tests, including rejection diagnostics and lifetime controls | Fresh package, then source/package builds at O0/O3 per fixture |
| `pixi run docs-test --output .cache/d1 --jobs 4` | Every example prints its reviewed output with `--Werror` | Fresh package, then four builds and runs per example |
| `pixi run docs-test --output .cache/d2 --jobs 4 --define FP_ASYNC_PROFILE=current_thread` | The same examples on the current-thread profile; the run above uses the host's default (work-stealing pool on multi-core hosts) | As above |
| `pixi run python experiments/async-state-machines/qualify.py --output .cache/async-1 --jobs 1` | On an idle host, every async runtime client and rejection fixture in `experiments/async-state-machines/tests/`, which `suite` does not run | Four routes per client (source and package, O0 and O3); four more for pool routes |
| `pixi run python experiments/async-state-machines/stress.py --output .cache/async-stress-1 --seconds 3600 --jobs 2` | Sustained-load soaks of the stress clients on both profiles (opt-in; ~12 hours at 2 jobs) | Twenty-four one-hour cases |
| `pixi run python -m unittest discover -s tests/tooling` | Tooling unit tests | Python checks, including bounded subprocess/resource controls |

Choose concurrency from available memory as well as CPU count. `suite` builds
four combined executables (`runtime-1`, `runtime-2`, `ownership`, `integration`)
where each needs up to ~3 GB at O3 (~5 GB at O0, so pass `--jobs 2` on a 16 GB
machine). Pass `--filter <text>` to select matching test paths, `--source` to
compile against `src/`, and `--optimization 0` for O0. Every program also runs
standalone with `pixi run mojo run -I src -I tests <path>`.

Programs built into one executable must not spell the same function type over
different declarations that share a name: Mojo treats them as one type and fails
with `invalid redefinition of 'def(...)'`. Give test-local types names specific
to their test, and keep test file names unique across directories built into
the same executable.

Rules that matter:

- **Do not edit inputs while `suite`, `compile-fail`, or `docs-test` runs.**
  They hash `src/`, `tests/`, `scripts/`, `docs/`, `README.md`, `pixi.toml`,
  `pixi.lock`, and `mkdocs.yml`, and fail if anything changes before they finish.
- **Precompile after changing traits or generic signatures.** Precompilation
  type-checks generic declarations that no client instantiates.
- **Interrupted runs are incomplete evidence.** Keep partial logs, then start
  the interrupted gate in a fresh output directory.
- **Stopping a run.** Use a bracketed pattern such as `pkill -f "scripts/[s]uite.py"`
  and stop orphaned `mojo build` children too.

## Making a change

1. **Design the whole contract first.** State ownership, evaluation order, errors,
   empty and no-match behavior, and costs before editing.
2. **Find the owner.** Every shared mechanism has one implementation (see the
   [overview](../architecture/overview.md#shared-mechanisms)). Reuse or
   generalize it and migrate every consumer; never add a parallel version.
3. **Name API changes explicitly.** Public API or behavior changes are decided
   before implementation and reviewed in `docs/public-exports.json`.
4. **Test both ways.** Add positive programs and compile-failure programs for
   new rejections. A compiler crash or timeout is a failure, never a passing
   rejection.
5. **Run the verification gates** (`suite`, `compile-fail`, `docs-check`,
   `docs-test`, and `tests/tooling`) as appropriate for the change.
6. **Update the documentation** in the same change (see
   [maintaining the docs](documentation.md)).

## Working with the pinned compiler

Practical habits for Mojo 1.3.0 generic library code:

- **Keep the type-level program small.** Associated types should name only a
  struct's own parameters and their immediate members; put behavior in method
  bodies; use one concrete struct per operation.
- **Diagnose compile time by bisection.** Use `--mlir-timing --mlir-timing-display=list`
  to locate slow front-end phases, and bisect by pruning declarations from a
  precompiled package variant against a tiny import-only client.
- **Report admission errors first.** Put inline `comptime assert` checks before
  gating callees with `comptime if admitted:` so callee errors do not mask the
  admission message.
- **Infer a callback's error as `AnyType` before catching it.** Under a
  `Movable & Deinitable` bound, a non-raising function's inferred error is an
  uninhabited type that is not `Never`. Infer it as `AnyType` and normalize it
  with `_internal.errors._NativeError`, or call through `_forward`.
- **Do not nest calls to an overloaded function.** Give each overload of a
  nested builder its own name so overload resolution does not backtrack
  exponentially.
- **Spell signature types flat.** Avoid chains of derived generic structs in
  signatures; spell the result over the parameters directly.
- **Never borrow a shared object mutably from two threads.** Methods that can
  run concurrently take immutable `self` and store atomics/mutable state behind
  pointers (`ArcPointer` or `Pointer[..., MutUntrackedOrigin]`).
- **Tie a guard's references to the guard.** Keep raw lock pointers private and
  return guarded values as `ref[self]` so Mojo keeps the guard alive through the
  reference's last use.
- **Check hot paths in assembly.** `Optional` and `Variant` storage of
  non-trivial types can initialize out of line; use untagged `MaybeUninit` slots
  where it matters and verify with `-O3 --emit asm`.
- **Inline small helpers on hot paths.** Keep per-element stack frames compact
  and verify small generic helpers with `@always_inline` where measured.
- **Never pass an iterator source through `iter()`** inside the library: it
  restarts sources that are both iterator and iterable. Use
  `iteration._advance._source`.
- **Test heap contents.** Compare `String` contents directly, not only
  `byte_length()`.
- **Inspect the pinned standard library.** Clone
  `https://github.com/modular/modular` at the pinned Mojo 1.3.0 tag to read
  `Mojo/stdlib/std` (`mojo doc` cannot read compiled `std.mojoc`).
