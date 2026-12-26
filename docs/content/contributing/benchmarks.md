# Benchmarks

Runtime benchmarks against hand-written loops live in `tests/benchmarks/` and
run with the [suite](development.md#verification-gates). Compile time is measured
one program at a time, from an empty cache.

## Measuring compile time

Compile time is a cost users pay on every cold build. Mojo 1.1 compiles slowly
when the type-level program is large, not when the generated code is: before
the algebra core was rewritten, constructing a single Reader value took about
three minutes to compile, and before the matching signatures spelled their
result and error types flat, importing the sixteen-clause overloads took five
minutes (see [algebra and effects](../architecture/algebra.md#why-the-core-is-shaped-this-way)
and [native boundaries](../architecture/native-boundaries.md#generic-code)).
Measure a change that touches generic signatures before and after.

```sh
pixi run measure-compilation docs/examples/algebra_core.mojo --level 3 --timeout 60
```

The script builds one executable with two compiler threads, a 4 GiB process-tree
memory limit and a fresh, task-owned `MODULAR_CACHE_DIR`, then runs it if the
build succeeded. The script prints the path of a report under `.cache/compilation/`
with the commands, diagnostics, timings and outcomes. A timeout prints
`passed=False`, exits with status 1 and does not run the program. The script
stops at the first failure, so measure slow programs one at a time. `--timeout`
accepts up to 180 seconds.

The memory budget samples the compiler process and its descendants: on Linux
from `/proc` parent IDs, which include children launched by other threads and
work when the mount omits `task/*/children`, and on macOS from one
`ps -axo pid=,ppid=,rss=` snapshot per sample. Exceeding the sampled budget
terminates the command's process group. RSS samples are not an atomic measure
of unique physical memory: shared pages can appear in several processes, and
brief peaks can occur between samples. The report separately retains the native
timer's peak RSS. Older reports on mounts without child lists retained that
timer measurement but could undercount the sampled process tree.

**Always measure cold.** The shared project cache keeps compiled parameter work: a
build that takes minutes from an empty cache can take seconds warm.

To invoke the compiler directly on Linux:

```sh
mkdir -p .cache/repros
cache=$(mktemp -d -p .cache repro-cache-XXXX)
MODULAR_CACHE_DIR=$cache timeout --kill-after=5s 60s pixi run mojo build -I src -j 2 -O3 --Werror \
  docs/examples/algebra_core.mojo -o .cache/repros/algebra_core \
  && .cache/repros/algebra_core
rm -rf "$cache"
```

Add `--mlir-timing --mlir-timing-display=list` to see which compiler passes take
the time.

## Runtime benchmarks

### Reproduce iterator comparisons

On a High-RAM Linux x86-64 Colab CPU, run the checked-in comparison tool
from a fresh output directory:

```sh
pixi run --locked python scripts/compare_iterators.py \
  --output .cache/iterator-comparison --rounds 5
pixi run --locked python scripts/compare_iterators.py \
  --audit .cache/iterator-comparison
```

The default builds the current source and a fresh precompiled package. It
compares manual projection, captured List zip, scan, collection and indexed
counting, including native controls and the filtered zip sum. Each selected
workload is compiled both with its benchmark siblings and in isolation.
The existing Linux allocation probe runs separately from the timing programs.
It uses the shared allocation interposer; timings never preload that counter.

All client builds use the same cold-compilation profile as
`measure_compilation.py`: two compiler threads, warnings as errors, at most
180 seconds and 4 GiB. Builds run serially. Before retained timing starts,
every executable has passed its own checksum assertions and a smoke run.
The runner pins execution to one allowed CPU, sets a 1 MiB stack and keeps
the existing 60-second process limit. It shuffles executable order for each
round using the recorded seed. It checks for other compiler processes before
and after each measured process; these observations cannot detect every
transient process between checks. Use an otherwise idle instance.

For a smaller comparison, select cases and compilation contexts explicitly:

```sh
pixi run --locked python scripts/compare_iterators.py \
  --case zip:lists_captured --case stateful:snapshot_pulls \
  --layout shared --layout isolated --rounds 3 \
  --target-cpu broadwell --output .cache/iterator-focused
```

`--library before=.cache/before/src --library after=src` compares supplied
library trees using the same benchmark clients. A library directory may
instead contain `fp.mojoc`. All selected library files are hashed, including
copies under `.cache`. With no `--library`, source/package comparison is
automatic. `--size` controls the length for projection, zip, scan, collection
and fusion controls. The property client retains its fixed input domain;
`--repeats` selects one through nine query samples per process. Allocation
counts retain the existing probe's fixed workload sizes. `--no-allocations`
omits that probe explicitly.

The report retains commands, raw logs, checksums, per-sample timings, process
order, compiler and hardware details, source hashes, selected package hashes,
binary sizes, extracted `.text` sections and disassembly. It records Git HEAD
and status when available; an exported tree without `.git` still has exact
content hashes and records the unavailable Git observation. Keep the bundle
with the frozen checkout that produced it so `--audit` can recheck every
input and artifact. Changed inputs, missing samples, wrong checksums or
altered logs fail the audit. Failed runs retain their partial evidence and
stop before subsequent measurements.

Timing summaries describe raw samples and the distribution of per-process
medians. Medians use the benchmark helper's upper middle sample; p10 and p90
interpolate between sorted observations. Allocation counts, requested bytes,
collection capacity, build cost and code size remain separate observations.
No timing ratio is a correctness threshold, and these Linux comparisons do
not replace the historical macOS qualification profile.

The programs in `tests/benchmarks/` run library code and equivalent hand-written
native loops on identical inputs, check that their results agree, and print one
line per measurement: `bench <name> native_ns=<median> library_ns=<median>
samples=<n>`, the medians of alternating paired samples. `pixi run suite` builds
them into its `integration` executable, runs them after every test, and prints
the table below its results. They are diagnostics: a slow benchmark never fails
the suite.

| Benchmark | Library side | Native side |
|---|---|---|
| `result_map` | `map[ResultFamily[Int]]` over a `Result` that fails every 64th step | A `Variant` branch |
| `list_traverse` | `traverse` of a 1024-element `List` into an Applicative-only Identity | A loop that appends |
| `map_sum`, `sum_by` | Project and sum a range in two equivalent ways | Add each projection directly |
| `dense_filter_map_sum`, `sparse_filter_map_sum` | Select about 3/4 or 1/64 of the input, map and sum | Test each item before adding its projection |
| `two_filters_map_sum`, `filter_map_sum` | Two predicates or an Optional projection, followed by a sum | Test the same conditions before adding |
| `flat_map_sum` | Sum tiny inner ranges, half empty | Nested loops |
| `filtered_zip_sum` | Zip a dense left side with a sparse right side | Hold the accepted left item until the right advances |
| `map_find` | Find the first matching projected value | Return immediately on a hit |
| `map_collect` | Collect a projected range and checksum the List | Reserve the known length, append projections and checksum the List |
| `array_map` | Map and checksum batches of 128 integers | Fill a fixed-length Array by index and checksum it |
| `array_sum_by`, `array_find` | Sum projections or find the first multiple of 64 in each Array | Consume the same Arrays, breaking at the first hit for search |
| `list_map` | Map a List of integers and checksum the result | Reserve the input length and append each projection |
| `while_*` | `while_loop` with a countdown and accumulator | Test the same predicate before each tuple update |
| `fori_*` | Dynamic or static `fori_loop`, including explicit unrolling | Iterate over a range with the same bound and step |
| `scan_*` | Eager `fp.control.scan` with no input, a List in either direction or a finite iterator | Thread the carry, append each result and checksum the ordered outputs |
| `match_balanced` | `fp.match` evaluating a 9,556-value expression tree | A recursive function |
| `match_chain` | `fp.match` evaluating a 10,000-deep left chain | A recursive function |
| `rewrite_balanced` | `fp.rewrite` negating every number of the same tree | A recursive function that rebuilds it |
| `node_build` | Building a complete binary `Node` tree of 262,143 values | The same tree of hand-written `ArcPointer` cells |
| `node_traverse` | Summing the `Node` tree by recursion | Summing the `ArcPointer` tree by recursion |
| `node_drop` | Releasing the `Node` tree | Releasing the `ArcPointer` tree through its destructors |
| `match_large` | `fp.match` summing the `Node` tree | Recursion over the same `Node` tree |
| `node_revisions` | 32 path-copy edits of a 65,535-value `Node` tree, keeping the last 8 revisions and summing each with `fp.match` | The same edits and sums on the `ArcPointer` tree |

On the Linux x86-64 host that runs the verification gates, `result_map` takes about 1.4× and
`list_traverse` about 1.3× the native loop. `match_balanced` takes about 4×
and `match_chain` about 3.5× the recursive function, and `rewrite_balanced`
about 1.1×. Their clauses do almost nothing, so the matching loop is all that is
measured (see [matching execution](../architecture/matching.md#execution)).

The `node_*` benchmarks compare `Node` storage with what a program would write
without the library. Their trees are larger than the caches, so traversal is
bound by memory traffic and varies by tens of percent between runs on a shared
host. On Mojo 1.2.0 in a 4-CPU Linux x86-64 container, across three runs,
`node_build` took about 0.68×, `node_traverse` about 0.39× and `node_drop`
about 0.5× the `ArcPointer` tree, `match_large` about 2.7× the recursion, and
`node_revisions` about 0.8×. Before values were stored in compact cells, these
benchmarks measured 1.02–1.06×, 0.75–0.94×, 0.8–1.0×, 1.9–2.3× and 1.7–1.9×
(`experiments/node-storage` keeps the comparison).
A benchmark program also runs alone:

```sh
pixi run mojo run -I src -O3 tests/benchmarks/bench_algebra.mojo
pixi run --locked mojo run -I src -O3 tests/benchmarks/bench_fusion.mojo
pixi run --locked mojo run -I src -O3 tests/benchmarks/bench_control.mojo
```

For the [control loop measurements](../architecture/performance.md#control-loop-timings),
compare `*_tail` and `*_chunk4` at the same odd length, or `*_static_8`
and `*_full_8` at eight steps. The native loop stays rolled in both pairs.
The `scan_grow*` and `scan_pop*` controls change only the native loop's
output reservation and input traversal. Keep the whole program when
comparing revisions. Even the short native loops can change timing when
the executable changes.

For the [stream fusion measurements](../architecture/performance.md#stream-fusion-plan-for-mojo-13),
build the same benchmark against both revisions. Supply each library's source
directory or the directory containing its precompiled `fp.mojoc` as the only
`-I` argument. To inspect a build, emit assembly separately.

```sh
pixi run --locked mojo build --Werror -O3 -j 2 -I src --emit asm \
  tests/benchmarks/bench_fusion.mojo -o .cache/bench_fusion.s
```

Compare the loops in `mapped_sum`, `projected_sum` and `direct_sum` for
indirect calls and branches. Inspect the Array case separately from List
collection, which deliberately allocates. The program checks every pair's
checksum before reporting its medians. Pull order and lifetime checks belong
in the runtime and ownership tests.

When reporting a benchmark, record the compiler build, optimization flags,
operating system and architecture, data sizes, warm-up policy, repetitions and
dispersion, and compare against native code with the same order, ownership,
copying and error behavior.

### Separate List growth from callback costs

Run the [remaining length experiment](../architecture/array-fusion.md#what-exact-reservation-saves)
with both source types in one executable, then compile each by itself.
The default is `all`. A runtime switch would leave both specializations in
the binary and could hide the effect of sharing the traversal.

```sh
mkdir -p .cache
for route in all exact unknown; do
  pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
    -D FP_REMAINING_CASE="$route" experiments/iterator-fusion/bench_remaining.mojo \
    -o ".cache/remaining-$route"
done
for route in all exact unknown; do
  taskset -c 0 ".cache/remaining-$route" 1048576
done
```

Choose an available core on Linux. Inspect each linked binary with
`objdump -d --no-show-raw-insn`. In each `materialize` pair loop, look for
the arithmetic and follow any calls to the stage callback. That callback
can itself call through function pointers. Compare cursor updates in
the isolated builds even if the shared callback disappears. The
[ordered traversal measurements](../architecture/array-fusion-refactor.md#phase-13)
show why both comparisons matter.

To count allocations separately on Linux, preload the existing storage
probe **only when running the executable**.

```sh
mkdir -p .cache
gcc -O2 -shared -fPIC experiments/async-state-machines/probes/alloc_counter.c \
  -ldl -o .cache/alloc_counter.so
pixi run --locked mojo build --Werror -j 2 -O3 -I src -I tests/benchmarks \
  -I experiments/async-state-machines/tests \
  experiments/iterator-fusion/allocations.mojo -o .cache/iterator-allocations
pixi run --locked env LD_PRELOAD="$PWD/.cache/alloc_counter.so" .cache/iterator-allocations
```

Each line gives the case, Mojo heap allocations, non-null frees,
requested bytes and checksum for one call. The probe resolves the
counters and constructs labels outside the measured region. Counts
include the result buffer. Requested bytes accumulate across reallocations
and do not measure peak memory. See the [post-refactoring review](../architecture/array-fusion-refactor.md#phase-12).

### Isolate the cost of filtered zip

Use `experiments/iterator-fusion/bench_zip.mojo` to compare five ways of
consuming the same pairs. Run the full experiment first, then build just
one case and one route to check how sharing code affects optimization.
The experiment reuses the predicates, combiner and median helper from
`tests/benchmarks`. It runs separately from the release suite.

```sh
mkdir -p .cache
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  experiments/iterator-fusion/bench_zip.mojo -o .cache/zip-all
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  -D FP_ZIP_CASE=dense_sparse -D FP_ZIP_ROUTE=4 \
  experiments/iterator-fusion/bench_zip.mojo -o .cache/zip-sum
taskset -c 0 .cache/zip-all
taskset -c 0 .cache/zip-sum
```

On Linux, choose an idle CPU available to your process. To compare a
precompiled package, replace `-I src` with `-I` and the directory holding
`fp.mojoc`. Keep `-I tests/benchmarks` in both builds.

| `FP_ZIP_ROUTE` | Timed operation alongside the direct loop |
|---|---|
| 0 (default) | All four routes |
| 1 | Pull each input manually, combine and add |
| 2 | Pull native zip pairs, combine and add |
| 3 | Pull `zip_with` results and add |
| 4 | Consume `zip_with` with `sum()` |

Set `FP_ZIP_CASE` to a row name from the full run. The optional first
argument sets the input length (default 1,048,576). The second sets the
offset captured by the predicates (default zero). For instance,
`.cache/zip-all 4097 37` checks an odd length and a nonzero capture.
Each row checks equal sums during warmup and ten timed samples, rotating
the first route. Times are the upper median in nanoseconds. List setup
and checksum comparisons take place outside the timed region.

To isolate a resumable search, repeat the build for `left_only` and
`right_only` with routes 3 and 4. Compare both with the full run at
`1048576 23`. In the optimized loop, check which instructions repeat
when a predicate rejects an input. A multiply at the start of each
search can cost much less than one on every rejected candidate.
See the [resumption experiment](../architecture/array-fusion-refactor.md#phase-15)
and the [filtered zip measurements](../architecture/performance.md#filtered-zip-boundaries)
for the difference between shared and isolated builds.

### Compare manual projections with shared callback types

`bench_projection.mojo` checks manual `map` and `map_with_index` loops
after three different filters. The predicates have the same signature.
Each loop compares its checksum with a direct loop. The indexed control
advances the index only when an item passes the filter.

```sh
mkdir -p .cache
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  experiments/iterator-fusion/bench_projection.mojo -o .cache/projection
taskset -c 0 .cache/projection 1048576
```

Keep all six pairs in the same executable. In an optimized build, check
whether the library loops call a shared `Iter.__next__` and whether that
method loads its callbacks indirectly. Compare with the
[manual zip route](#isolate-the-cost-of-filtered-zip) in the full zip
benchmark. Its isolated build can hide the cost of sharing a cursor type.
See the [projection results](../architecture/array-fusion-refactor.md#phase-16).

### Compare selection with the same callback

The `filter_map_sum` case in `bench_fusion.mojo` compares a callback
returning an Optional with a loop that tests a predicate directly.
To measure the cost of the iterator with the same Optional callback
on both sides, run the selection experiment on an idle Linux core.

```sh
mkdir -p .cache
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  experiments/iterator-fusion/bench_selection.mojo -o .cache/selection
taskset -c 0 .cache/selection
```

The optional first argument sets the input length (default 1,048,576).
The dense and sparse cases use `sum()`. The rows ending in `_pulls`
add the same values in a `for` loop. The other cases cover a captured
offset and chains of selectors. Each row checks equal sums during warmup
and nine timed samples, alternates the execution order and reports
median nanoseconds. See the [selection measurements](../architecture/performance.md#selection-callbacks).

### Compare prefixes and scans

Run the stateful iterator experiment on an idle Linux CPU to compare
each pipeline with a direct loop that performs the same operations.

```sh
mkdir -p .cache
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  experiments/iterator-fusion/bench_stateful.mojo -o .cache/stateful
taskset -c 0 .cache/stateful
```

The optional first argument sets the input length (default 1,048,576).
The prefix cases filter the input and test whether each candidate is
below 524,288. The scan cases sum either every accumulator snapshot,
including the initial one, or one projected output per accepted input.
The `window` case captures two bounds, skips the first quarter and stops
before the last quarter.

The first five rows use `.sum()`. Rows ending in `_pulls` use a `for`
loop, and `_free` passes the wrapped scan to `sum(scan^)`. Each row checks
the sums during warmup and nine alternating samples, then reports median
nanoseconds. Compare the [original prefix and scan measurements](../architecture/performance.md#stateful-traversal)
with the [wrapped scan results](../architecture/performance.md#wrapped-scans).
If unchanged scan loops move in the executable, check whether the timing
gap survives a change in benchmark order. The
[cursor experiment](../architecture/array-fusion-refactor.md#phase-14)
compares function addresses and instruction bytes alongside the timings.

To measure two manual loops sharing a scan type, build the same program
with `FP_SHARED_SCANS` enabled.

```sh
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  -D FP_SHARED_SCANS=1 experiments/iterator-fusion/bench_stateful.mojo \
  -o .cache/shared-scans
taskset -c 0 .cache/shared-scans
```

The two extra rows use callbacks that shift each mapped input right by
one bit before combining it with the carry. Their signatures match the
original callbacks. Compare `snapshot_pulls` and `output_pulls` across
the two builds to see how adding another caller affects the original
loops. See the [manual scan results](../architecture/performance.md#manual-scans).

### Isolate the cost of pulling scan outputs

Build the same experiment with `FP_SCAN_CONTROLS` to vary where the
loop handles the initial value and how it finds the next input.

```sh
mkdir -p .cache
pixi run --locked mojo build -O3 -j 2 --Werror -I src -I tests/benchmarks \
  -D FP_SCAN_CONTROLS=1 experiments/iterator-fusion/bench_stateful.mojo \
  -o .cache/scan-controls
taskset -c 0 .cache/scan-controls
```

| Compare | What changes |
|---|---|
| `snapshot_pulls` and `snapshot_first` | The latter sums the first `next` result before entering the loop. Both include the initial snapshot in the timing and checksum. |
| `snapshot_each` and `output_each` | A `for_each` callback adds each value to a captured total. Compare with `snapshot_pulls` and `output_pulls`. |
| `unfiltered_pulls`, `output_pulls` and `sparse_pulls` | The scan receives all inputs, about three in four or about one in 64. |
| `output_search` and `sparse_search` | The handwritten reference searches for one accepted input at a time. The library runs the same loop as in the corresponding `_pulls` row. |
| `sparse_sum` and `sparse_pulls` | The same sparse scan feeds `.sum()` or a manual loop. |

You can combine the flag with `-D FP_SHARED_SCANS=1`. See the
[scan control measurements](../architecture/performance.md#scan-controls).
