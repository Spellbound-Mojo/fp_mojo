# Installation and first run

Install [Pixi](https://pixi.sh) and use the source checkout on `main`.
Its locked environment selects **Mojo 1.3.0** and includes the latest
[lambda examples](../architecture/mojo-13.md). You can also
[precompile the library](#install-the-package) from this checkout.

See [Support and limitations](../guides/status.md) and
[Mojo compatibility](../guides/compatibility.md) for platform details.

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
