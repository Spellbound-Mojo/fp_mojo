# Installation and first run

FP Mojo uses **Mojo 1.3.0**. The package name is `fp_mojo` and the import
name is `fp`. For [tensor jobs](../reference/arrays.md#one-job-over-spans-and-tensors),
add NuMax 0.5.0 and import `indexed` from `fp.numax`.

See [Support and limitations](../guides/status.md) for supported platforms and
compiler boundaries.

## Install with Pixi

The following commands are for the Mojo Forge release. Until that release
is available on the channel, use the [checkout](#work-from-a-checkout).

With [Pixi](https://pixi.sh), create a project and install FP Mojo.

```sh
pixi init demo -c https://conda.modular.com/max -c https://forge.mojolang.org -c conda-forge
cd demo
pixi add fp_mojo
```

Use `from fp import indexed` or `from fp.arrays import indexed` with lists
and spans. For tensors, run `pixi add "numax==0.5.0"` in the same project.
NuMax brings in MAX. Change the import to `from fp.numax import indexed`.
Your job still uses `job.run(x)`. The tensor determines the device.

The installed package needs no build command or `-I` flag. Run your program
with `pixi run mojo run main.mojo`. If you used the earlier `fp_numax`
import, replace it with `fp.numax`.

## Work from a checkout

Clone `main`, install the locked environment and run the first pipeline.

```sh
git clone --branch main https://github.com/Spellbound-Mojo/fp_mojo.git
cd fp_mojo
pixi install --locked
pixi run mojo --version
pixi run mojo run -I src docs/examples/pipeline_quickstart.mojo
```

Check that `mojo --version` prints `Mojo 1.3.0 (421b1046)` and that
the program prints `42`. The optional `device` environment pairs Mojo
1.3.0 with MAX 26.8.0.

### Optional tensor jobs

From the checkout, try the CPU client with the same module layout that
the Forge package installs.

```sh
bash recipe/assemble.sh .cache/tensors
pixi run --locked --manifest-path experiments/numax/pixi.toml mojo run -O3 -I .cache/tensors experiments/numax/host.mojo
```

The checkout keeps `src/fp` independent of NuMax so you can still
[precompile the core](#install-the-package) with just Mojo.

## Import from source { #import-from-source }

Pass `-I src` when running against a checkout. The root `fp` package re-exports
the everyday prelude so most files start with one short import:

```text
from fp import pipeline, iterated, indexed, Result, Ok, Err, Capture, map, filter
```

The root prelude also re-exports `flow`, `partial`,
`flat_map`, `traverse`, `sequence`, `fold_map`, `combine_all`, `sum_by`,
`find_map`, canonical monoids (`StringMonoid`, `ListMonoid`, `IntSumMonoid`,
`IntProductMonoid`), `Accumulate`, `ValidationFamily`, `match`, `when`, and
`rewrite`.

- Root `map` and `filter` are eager (`fp.algebra`); for lazy zero-allocation
  streaming, use `iterated(source).map(...)` or `fp.iteration`.
- Pure effects live in `fp.effects`; structured async concurrency lives in
  `fp.effects.async_runtime`.
- For pattern matching, `import fp` lets you write `fp.match(...)`,
  `fp.rewrite(...)`, and `fp.when[...]`.

To build a release executable with warnings as errors:

```sh
mkdir -p .cache/local
pixi run mojo build -I src -O3 --Werror docs/examples/quickstart.mojo -o .cache/local/quickstart
.cache/local/quickstart
```

<a id="install-the-package"></a>

### Precompile locally for faster rebuilds

Build `fp.mojoc` once, then pass its directory to `-I` when running a
client with the same compiler. The smoke test uses `pipe` to double
`21` and prints `42`.

<!-- source: docs/examples/quickstart.mojo -->

```sh
mkdir -p .cache/local/package
pixi run mojo precompile -I src --Werror src/fp -o .cache/local/package/fp.mojoc
pixi run mojo run -I .cache/local/package docs/examples/quickstart.mojo
```

Rebuild `fp.mojoc` whenever you edit `src/fp`. You can also run `pixi run build`
(see [Development](../contributing/development.md)).

### Run the tutorial examples

Every tutorial and reference example lives in `docs/examples/` and runs directly
from the repository root:

```sh
pixi run mojo run -I src docs/examples/combinators.mojo
pixi run mojo run -I src docs/examples/async_sequencing.mojo
```

## Build this documentation site locally

```sh
pixi install --locked -e docs
pixi run -e docs docs-serve
```

Use `pixi run -e docs docs-build` to build into `.cache/docs-site` and
`pixi run -e docs docs-check` to run strict link, anchor, and policy checks.

Next: skim the [Quick reference](../guides/quick-reference.md), read
[Ownership and errors](ownership.md), or start
[1. Eager pipelines](../tutorial/pipelines.md).
