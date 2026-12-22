# Installation and first run

Install FP Mojo as a [precompiled Pixi package](#install-the-package) or run
directly from a [source checkout](#work-from-a-checkout).

- **FP Mojo 1.0.3** targets **Mojo 1.3.0** (`nightly` branch; Linux x86-64
  qualified in the [Mojo 1.3 checkpoint](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64)).
- **FP Mojo 1.0.2** targets **Mojo 1.2.0** (`main` branch; qualified on Linux
  x86-64 and macOS arm64).

See [Support and limitations](../guides/status.md) and
[Mojo compatibility](../guides/compatibility.md) for platform details.

## Install the package

Install [Pixi](https://pixi.sh) if it is not on your `PATH`, then create a
project with the Modular and
[Modular community](https://github.com/modular/modular-community) channels:

```sh
pixi init fp-start \
  --channel https://conda.modular.com/max \
  --channel https://repo.prefix.dev/modular-community \
  --channel conda-forge
cd fp-start
pixi add fp_mojo "mojo==1.3.0"
```

*(If you are pinning Mojo 1.2.0 with FP Mojo 1.0.2, use `pixi add fp_mojo "mojo==1.2.0"`.)*

For an existing Pixi project, add any missing channels under `[workspace]` in
`pixi.toml` and run the same `pixi add` command:

```toml
[workspace]
channels = ["https://conda.modular.com/max", "https://repo.prefix.dev/modular-community", "conda-forge"]
```

Pixi installs the precompiled `fp` package where Mojo finds it automatically—no
`-I` flag needed. Save this smoke test as `quickstart.mojo` beside `pixi.toml`:

<!-- source: docs/examples/quickstart.mojo -->

Run it:

```sh
pixi run mojo run quickstart.mojo
```

It prints `42`.

## Work from a checkout

Clone the repository, switch to `nightly` for FP Mojo 1.0.3 / Mojo 1.3.0 (or
stay on `main` for FP Mojo 1.0.2 / Mojo 1.2.0), install the locked environment,
and run the quickstart:

```sh
git clone https://github.com/Spellbound-Mojo/fp_mojo.git
cd fp_mojo
git switch nightly
pixi install --locked
pixi run mojo --version
pixi run mojo run -I src docs/examples/pipeline_quickstart.mojo
```

Check that `mojo --version` prints `Mojo 1.3.0 (421b1046)` on `nightly` (or
`Mojo 1.2.0 (2016d0cd)` on `main`). The optional `device` environment pairs Mojo
1.3.0 with MAX 26.8.0 (or MAX 26.7.0 on `main`).

## Import from source { #import-from-source }

Pass `-I src` when running against a checkout. The root `fp` package re-exports
the everyday prelude so most files start with one short import:

```text
from fp import pipeline, iterated, Result, Ok, Err, Capture, map, filter
```

The root prelude also re-exports `pipeline_values`, `flow`, `partial`,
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

### Precompile locally for faster rebuilds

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
