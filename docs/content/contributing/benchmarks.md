# Benchmarks

Runtime benchmarks against hand-written loops live in `tests/benchmarks/` and
run with the [suite](development.md#verification-gates). Compile time is
measured one program at a time from an empty cache.

## Measuring compile time

Compile time is a cost users pay on every cold build—especially when generic
signatures grow deep. Measure changes that touch generic signatures before and
after:

```sh
pixi run measure-compilation docs/examples/algebra_core.mojo --level 3 --timeout 60
```

The script builds one executable with two compiler threads, a 4 GiB process-tree
memory limit, and a fresh `MODULAR_CACHE_DIR`, then runs it if the build
succeeds. Reports are written under `.cache/compilation/`. A timeout exits with
status 1 without running the program (`--timeout` accepts up to 180 seconds).

**Always measure cold.** The shared project cache retains compiled parameter
work, which hides cold compile-time regressions.

To invoke the compiler directly on Linux:

```sh
mkdir -p .cache/repros
cache=$(mktemp -d -p .cache repro-cache-XXXX)
MODULAR_CACHE_DIR=$cache timeout --kill-after=5s 60s pixi run mojo build -I src -j 2 -O3 --Werror \
  docs/examples/algebra_core.mojo -o .cache/repros/algebra_core \
  && .cache/repros/algebra_core
rm -rf "$cache"
```

Add `--mlir-timing --mlir-timing-display=list` to inspect compiler pass times.

## Runtime benchmarks

The programs in `tests/benchmarks/` run library code and equivalent hand-written
native loops on identical inputs, verify their results agree, and report paired
median timings (`bench <name> native_ns=<median> library_ns=<median> samples=<n>`).
`pixi run suite` runs them in the `integration` executable as diagnostics
(benchmarks never fail the suite).

| Benchmark | Library side | Native side |
|---|---|---|
| `result_map` | `map[ResultFamily[Int]]` over a `Result` failing every 64th step | A `Variant` branch |
| `list_traverse` | `traverse` of a 1024-element `List` into `IdentityFamily` | A loop that appends |
| `map_sum`, `sum_by` | Project and sum a range in two equivalent ways | Add each projection directly |
| `dense_filter_map_sum`, `sparse_filter_map_sum` | Filter (~3/4 or ~1/64 kept), map, and sum | Test each item before adding |
| `two_filters_map_sum`, `filter_map_sum` | Two predicates or an `Optional` projection followed by sum | Test the same conditions directly |
| `flat_map_sum` | Sum tiny inner ranges, half empty | Nested loops |
| `filtered_zip_sum` | Zip a dense left side with a sparse right side | Hold accepted left item until right advances |
| `map_find` | Find the first matching projected value | Return immediately on hit |
| `map_collect` | Collect a projected range and checksum the `List` | Reserve length, append projections, checksum |
| `array_map`, `array_sum_by`, `array_find` | Map, sum, or search batches of 128-element `Array`s | Direct `Array` loops |
| `list_map` | Map a `List` of integers and checksum | Reserve input length and append |
| `while_*`, `fori_*`, `scan_*` | `fp.control` loops and scans (rolled, unrolled, forward, reverse) | Equivalent native loops |
| `match_balanced`, `match_chain`, `rewrite_balanced` | `fp.match` / `fp.rewrite` on balanced and deep expression trees | Recursive functions |
| `node_build`, `node_traverse`, `node_drop`, `match_large`, `node_revisions` | `Node` tree construction, traversal, drop, match, and path-copy revisions | Hand-written `ArcPointer` trees |

Run any benchmark program standalone:

```sh
pixi run mojo run -I src -O3 tests/benchmarks/bench_algebra.mojo
pixi run --locked mojo run -I src -O3 tests/benchmarks/bench_fusion.mojo
pixi run --locked mojo run -I src -O3 tests/benchmarks/bench_control.mojo
```

Emit assembly to inspect hot loops for indirect calls or branches:

```sh
pixi run --locked mojo build --Werror -O3 -j 2 -I src --emit asm \
  tests/benchmarks/bench_fusion.mojo -o .cache/bench_fusion.s
```

### Reproducible iterator comparisons

On an idle Linux x86-64 host, use `scripts/compare_iterators.py` to compare
source vs. precompiled packages (or two library trees with
`--library before=... --library after=...`) across shared and isolated layouts:

```sh
pixi run --locked python scripts/compare_iterators.py \
  --output .cache/iterator-comparison --rounds 5
pixi run --locked python scripts/compare_iterators.py \
  --audit .cache/iterator-comparison
```

Pass `--case`, `--layout`, `--size`, `--target-cpu`, and `--no-allocations` for
focused comparisons. The runner pins to one CPU, shuffles executable order per
round with a recorded seed, checks output checksums, and saves commands, logs,
binary sizes, and disassembly so `--audit` can verify the bundle independently.

When reporting a benchmark, always record the compiler build, optimization
flags, OS and architecture, input sizes, warmup policy, repetitions, and
dispersion, and compare against native code with identical order, ownership,
copying, and error behavior.
