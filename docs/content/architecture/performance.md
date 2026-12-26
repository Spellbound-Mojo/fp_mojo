# Performance and execution targets

This page gives the cost of each operation and the measurements behind it. The
library makes no general zero-overhead claim: every performance statement on
this site names the operation, the compiler, the optimization level and how it
was measured. The numbers here were taken on Mojo 1.1.0 (8189361e), Linux
x86-64, unless stated otherwise.

## Cost model

Costs below exclude work done inside user callbacks and source iterators.

| Operation | Time and callback work | Auxiliary storage |
|---|---|---|
| `pipe` with `k` stages | One call per reached stage | Live intermediates only; no intermediate collection |
| `flow` / `compose` construction | Proportional to the moved component state | The components, stored natively; no callable box |
| `partial` construction | One copy of each bound argument | The bound copies and the function |
| `partial` call | One copy of each bound argument, then one call | The per-call copies, destroyed after the call |
| Sequential fold | Linear in consumed elements | Constant bookkeeping plus accumulator, callback and source state |
| `scan_left` | Linear, plus one accumulator copy per snapshot | The accumulator and the next snapshot |
| `map`, `filter`, `filter_map` | Linear in inspected elements | Constant bookkeeping plus source and callback state |
| `flatten`, `flat_map` | Linear in outer advances and yielded inner elements | The current inner source and outer state |
| `fp.match` | One dispatch and the selected clause per distinct value evaluated, plus the clauses tried before it | A 32-byte frame per pending value and one result per evaluated child on a value stack; a result per shared value when the result is `Copyable` |
| `fp.rewrite` | As `fp.match` | Plus one new node for each rebuilt value |

Two caveats: a fold whose accumulator is a growing collection does not use
constant storage, and a `filter` over an infinite source whose predicate never
succeeds does not terminate.

## Allocation policy

- The minimal non-capturing, trivial-payload cases of composition, folds and
  constructor dispatch perform no heap allocation for the abstraction itself.
- Allocation that the semantics require is allowed and documented: captured
  state, bound-argument copies in `partial`, snapshot copies in `scan_left`,
  `collect_list`, `collect_results`, `fp.control.scan` outputs, `Node` values
  (one allocation each) and the matching loop's frames and slots.
- For one-to-one output, `_output_list` reserves known input lengths from
  native Lists, Arrays and recognized cursors. These include both
  `range(stop)` and `range(start, stop)`, which use different native
  iterators. The [remaining output count](array-fusion.md#remaining-length)
  passes through `Iter`, lazy maps and scans, even after a partial traversal.
  `zip_with` uses the shorter input and alignment uses the longer one.
  Eager `fp.control.scan` supplies its validated step
  count, including when it has no input. A filter, a potentially failing
  projection or scan step, an unknown count or an unrepresentable byte
  size starts with an empty List.
  The helper never calls an external iterator's `bounds` method.
- A match keeps its frames and pending results in standard `List` storage
  instead of the native stack. That is the price of its depth guarantee; the
  [matching contract](matching.md#execution) gives the measured cost.
- Owned tuples move directly into local bindings. The dictionary adapter
  still needs one `MaybeUninit` slot to receive both fields from
  `DictEntry.deinit_with`. When only the value is needed, it calls
  `reap_value()` and skips that slot.

## Run-time evidence

At O3 the following compile to the same instructions as the equivalent
hand-written code, checked by comparing `--emit asm` output:

- a call through `as_unary`;
- `partial(scale, 3, 7)(x)` and the same partial passed through
  `map[IdentityFamily]`, against `scale(3, 7, x)`;
- Reader, State, OptionalT, ResultT and Writer pipelines built from `map`,
  `flat_map`, `map2`, `ask`, `get` and `modify`.

The suite's [runtime benchmarks](../contributing/benchmarks.md#runtime-benchmarks)
time `Result` mapping and list traversal against hand-written loops on every run;
they currently take about 1.4× and 1.3× the native loop.

Benchmarks compare against straightforward native code with the same order,
ownership, copying and error behavior. A parallel reduction is not a fair
baseline for a sequential fold, nor a borrowing binder for a copying one.

For the current iterator measurements, see the
[performance review after array fusion](array-fusion-refactor.md#phase-12).
It compares the original range and collection workloads with direct
loops, isolates callback sharing and measures CPU and T4 execution.

## Mojo 1.3 release comparison { #mojo-13-release-comparison }

The [Mojo 1.3 changes](mojo-13.md#phase-6-qualification) left executable
size unchanged for all six clients. Median cold build times changed by
less than 0.25 seconds. Of 40 runtime workloads, 39 had median library times
within 2% of the previous checkpoint.

On December 23, 2026, the same High-RAM Colab CPU ran the previous
checkpoint (`cb2a175`) and the candidate (`9f728b7`). Both used Mojo 1.3.0
(`421b1046`), Linux x86-64, source imports and O3. The client files,
lockfile and measurement script were byte-identical across the two commits.

| Client | Cold build, previous | Cold build, candidate | Executable bytes, both | `.text` bytes, previous → candidate |
|---|---:|---:|---:|---:|
| `bench_control` | 8.21 s | 8.03 s | 158,192 | 72,921 → 72,953 |
| `bench_fusion` | 10.63 s | 10.87 s | 129,368 | 62,761 → 62,761 |
| `bench_match` | 9.10 s | 9.25 s | 91,032 | 37,385 → 37,385 |
| `test_match_inline` | 8.95 s | 9.05 s | 58,272 | 22,201 → 22,201 |
| `test_composition` | 11.55 s | 11.48 s | 77,920 | 24,329 → 24,329 |
| `test_partial` | 10.35 s | 10.39 s | 117,200 | 35,113 → 35,113 |

The only change in machine code size was 32 extra bytes in the control
benchmark. Equal sizes alone cannot establish identical instructions.

### Runtime observations

| Workload | Previous median | Candidate median |
|---|---:|---:|
| `scan_list` | 491.7 µs | 494.3 µs |
| `map_collect` | 746.0 µs | 715.2 µs |
| `array_find` | 530.5 µs | 538.1 µs |
| `match_chain` | 49.0 µs | 48.5 µs |

The largest decrease was 4.1% for `map_collect` and the largest increase
was 1.4% for `array_find`. The run ranges overlapped for both workloads.
The hand-written `map_collect` loop also ran faster in the candidate
sample. These observations give no clear evidence of a repeatable speedup
or slowdown from the library changes.

### Reproduce the comparison

Use the [cold-build runner](../contributing/benchmarks.md#measuring-compile-time)
on each checkout with a fresh output directory for each round.

```sh
pixi run --locked measure-compilation --level 3 --threads 2 --timeout 180 --memory-mib 4096 \
  tests/benchmarks/bench_control.mojo tests/benchmarks/bench_fusion.mojo \
  tests/benchmarks/bench_match.mojo tests/runtime/test_match_inline.mojo \
  tests/runtime/test_composition.mojo tests/runtime/test_partial.mojo
```

Run four rounds serially on an otherwise idle host, alternating which
checkout goes first. Each build starts with an empty Mojo cache. Take the
median of the four compile times. Record the file length and the `.text`
section from `size -A` for each executable.

For runtime measurements, run each of the three benchmark executables
12 times per commit on one fixed logical CPU, alternating checkout order
and cycling through the four builds. Each workload checks its result
against a native loop and reports the median of nine samples. The table
uses the median of the 12 library observations. The
[measurements](mojo-13-measurements.json) include all 40 workloads,
their native controls, build sizes, times and source hashes.

## Stream fusion plan for Mojo 1.3

The target is a lazy pipeline whose optimized inner loop does the same work
as a direct loop. [Stream Fusion](https://www.cs.tufts.edu/~nr/cs257/archive/duncan-coutts/stream-fusion.pdf)
suggests separating progress without output from yielding and exhaustion.
First check which costs survive specialization in this library.

1. Extend the [paired benchmarks](../contributing/benchmarks.md#runtime-benchmarks)
   with mapping, dense and sparse selection, nested sources, uneven zip,
   early search, list construction and fixed-size Array mapping. Compare
   checksums, O3 timings and emitted code from source and a precompiled
   package. Track compilation cost and binary size alongside throughput.
2. Test moving the owning Array cursor with counted, move-only elements.
   Remove temporary lists where native construction preserves element order,
   typed failure, origins and exactly-once cleanup, including empty input.
3. Compare the algebra accumulator and terminal drivers. Share consumption
   only if an initially finished accumulator performs zero pulls and a break
   or callback error stops immediately. Keep callback errors outside the
   source exhaustion handler.
4. Where optimized code retains costly producer loops, try a private
   single-step producer. A skipped input must neither terminate the source
   nor invoke the consumer. Keep native iteration and terminal consumption
   on one implementation of each transformation.
5. Use tiny, frequently empty inner sources and uneven filtered zip to test
   the result. Preserve left-to-right pulls and disposal of any pending
   element. Keep a specialization only for a repeatable measured benefit.
6. Record the evidence and remaining limits here. Check semantics at O0 and
   O3 on High RAM Colab. Preserve the public API and all native signatures.

### Decisions

The [shared terminal loop](iteration.md#terminal-driver) reads native
elements directly. A consuming terminal can pass its step through a chain
of filtering and mapping adapters. A rejected input then continues the
same source loop, with no inner search for the next accepted item. For
nested iteration the consumer also drives the current inner source to
exhaustion or early exit. Plain maps can pass their results directly to a
terminal. Borrowed callbacks with storage keep one call boundary around
the loop to preserve writes to captured state.

Eager mapping and filtering keep their stage order. Interleaving two stages
can change captured state, the first error and the order of destruction.
For Array mapping, the native constructor owns destination initialization
and partial cleanup. A non-raising map can read trivial inputs by index.
When a map needs the owning source cursor, it stays in place. Moving it in
a separate three-element probe destroyed each element twice on Mojo 1.3.0
at both O0 and O3. Folds, predicate searches and linear accumulation
can borrow the cursor in place when given a raw Array. Array sources that
need a movable cursor still buffer their elements in a List.

An experimental producer used an absent Optional for `Skip`, a present value
for `Yield` and native exhaustion for `Done`. The additional state survived
optimization in several cases. Even with forced inlining it slowed down
the nested range benchmark. The library keeps the native pull adapters
and the existing left-to-right zip. No additional producer protocol is
required of library users.

### Measurements on December 20, 2026

The same `tests/benchmarks/bench_fusion.mojo` ran against `523f3ae` and
the revised library on a High RAM Colab CPU instance (AMD EPYC 7B12,
Linux x86-64, Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`). Each run warmed
up once and alternated nine paired samples, checking equal checksums.
Five rounds ran the four binaries in shuffled order on one pinned CPU
with no concurrent builds. Each input has 1,048,576 integers, except
List collection (262,144). Array mapping uses 8,192 batches of 128.
Search can exit early.

Times are medians of the five run medians in milliseconds. Parentheses
give the range across runs for the revised source build. Direct loops
come from that same binary. Each speedup divides the old library time
by the new one for the indicated import mode.

| Benchmark | Direct | Old source | New source (range) | Source speedup | Package speedup |
|---|---:|---:|---:|---:|---:|
| `map_sum` | 0.663 | 2.344 | 0.666 (0.657–0.832) | 3.52× | 3.48× |
| `sum_by` | 0.656 | 1.444 | 0.658 (0.654–0.718) | 2.19× | 2.18× |
| `dense_filter_map_sum` | 0.501 | 3.734 | 2.153 (2.127–2.228) | 1.73× | 1.73× |
| `sparse_filter_map_sum` | 0.674 | 1.807 | 1.719 (1.702–1.868) | 1.05× | 1.02× |
| `two_filters_map_sum` | 0.755 | 4.387 | 2.048 (2.036–2.077) | 2.14× | 2.03× |
| `filter_map_sum` | 0.494 | 2.649 | 2.061 (2.008–2.354) | 1.28× | 1.29× |
| `flat_map_sum` | 1.488 | 3.864 | 3.673 (3.605–3.925) | 1.05× | 1.08× |
| `filtered_zip_sum` | 0.438 | 2.143 | 1.820 (1.811–2.108) | 1.18× | 1.17× |
| `map_find` | 0.132 | 0.988 | 0.621 (0.619–0.624) | 1.59× | 1.60× |
| `map_collect` | 0.351 | 0.854 | 0.677 (0.666–0.722) | 1.26× | 1.26× |
| `array_map` | 0.596 | 7.105 | 1.329 (1.305–1.561) | 5.34× | 5.67× |

In both import modes, `map_sum` and `sum_by` emitted the same instructions
as `direct_sum` after normalizing local assembly labels. The Array benchmark
went from two List growth call sites and two frees to no calls. These
observations apply to this integer workload. Nested iteration and filtered
zip still contain indirect calls. The small changes for sparse selection
and short inner ranges warrant retesting on other machines.

The benchmark executable's `.text` section shrank from 54,581 to 51,525
bytes. The unstripped file grew from 104,112 to 108,208 bytes as the
symbol string table grew. One cold client build per configuration took
7.49 s before and 7.31 s after from source, and 6.46 s before and 6.11 s
after against a precompiled package. Each build used a fresh
`MODULAR_CACHE_DIR`. These single observations exclude package creation.

### Consumer-driven iteration on December 20, 2026

This second comparison uses `9d948fa` as its baseline. Both libraries ran
the expanded 14-case [fusion benchmark](../contributing/benchmarks.md#runtime-benchmarks)
on the same High RAM Colab CPU host (AMD EPYC 7B12, Linux x86-64,
Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`). The four binaries ran on
one pinned CPU in shuffled order for nine rounds with no concurrent
builds. Each case warmed up once and checked the checksums for nine
alternating pairs of native and library runs. Each time below is the
median of nine run medians in milliseconds. Speedup is the baseline
time divided by the revised time for that import mode.

Each case starts with 1,048,576 inputs, except the two List cases
(262,144). Array cases use 8,192 batches of 128. Searches can stop
early. `list_map` includes construction of the input List. Both List
cases include a final pass over the output.

| Benchmark | Source before | Source after | Speedup | Package before | Package after | Speedup |
|---|---:|---:|---:|---:|---:|---:|
| `map_sum` | 0.657 | 0.656 | 1.00× | 0.657 | 0.667 | 0.98× |
| `sum_by` | 0.654 | 0.655 | 1.00× | 0.655 | 0.654 | 1.00× |
| `dense_filter_map_sum` | 2.125 | 0.720 | 2.95× | 2.125 | 0.723 | 2.94× |
| `sparse_filter_map_sum` | 1.698 | 0.489 | 3.47× | 1.698 | 0.490 | 3.47× |
| `two_filters_map_sum` | 2.033 | 0.852 | 2.39× | 2.036 | 0.853 | 2.39× |
| `filter_map_sum` | 2.006 | 0.983 | 2.04× | 2.010 | 0.982 | 2.05× |
| `flat_map_sum` | 3.264 | 1.572 | 2.08× | 3.268 | 1.606 | 2.04× |
| `filtered_zip_sum` | 1.809 | 2.090 | 0.87× | 1.815 | 2.086 | 0.87× |
| `map_find` | 0.619 | 0.619 | 1.00× | 0.619 | 0.619 | 1.00× |
| `map_collect` | 0.588 | 0.340 | 1.73× | 0.586 | 0.356 | 1.64× |
| `array_map` | 1.358 | 1.357 | 1.00× | 1.347 | 1.330 | 1.01× |
| `array_sum_by` | 3.531 | 0.786 | 4.49× | 3.489 | 0.786 | 4.44× |
| `array_find` | 3.113 | 0.325 | 9.58× | 3.076 | 0.324 | 9.49× |
| `list_map` | 0.436 | 0.450 | 0.97× | 0.428 | 0.449 | 0.95× |

The nested range function went from two call sites to none in both
import modes. The projected and mapped sums still matched the direct
loop instruction for instruction after normalizing local labels. The
Array search and projection benchmarks pass an owned Array directly
to the terminal, avoiding a temporary List. These results do not apply
to an Array wrapped in a lazy iterator first.

The full benchmark showed two slowdowns in both import modes. Filtered
zip took about 15% longer and eager List mapping took 3–5% longer. The
zip loop still had the same instructions and three call sites, with
differences confined to assertion diagnostics. Forcing more inlining
did not reliably improve zip.

Two controls tested how the source-import results depended on the
surrounding program. Each used nine more rounds on the same idle host.

| Cases in the executable | Filtered zip before → after (ms) | List map before → after (ms) |
|---|---:|---:|
| All 14, original order, repeated | 1.808 → 2.077 | 0.431 → 0.451 |
| All 14, reverse order | 2.079 → 2.085 | 0.444 → 0.455 |
| Only filtered zip and List map | 1.822 → 1.820 | 0.437 → 0.345 |

The zip slowdown disappeared in both controls. An experimental List
`fill_with` path took 0.353 ms in the repeated full benchmark and
0.431 ms in the two-case benchmark. It still emitted a capacity check
and a growth call site. With the relative timings sensitive to the
executable, eager List mapping keeps the shared collection path. These
measurements establish the cost for these binaries on this host. They
do not isolate the cause of the variation.

### Mapping and filtered zip on December 23, 2026

Against `62ba385`, all four workloads ran faster in every round with
both source and precompiled imports. Filtered zip still took 2.53 times
as long as the paired native loop in the source build. For search, the
List control below gives a more useful estimate than the range benchmark.

The unchanged 14-case [fusion benchmark](../contributing/benchmarks.md#runtime-benchmarks)
ran on one pinned core of a High RAM Colab CPU (AMD EPYC 7B12, Linux
x86-64, Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`). Each of nine rounds
shuffled the four executables. Each executable checked the results of
nine alternating pairs after warmup. No builds ran during timing.
Times are medians of the nine run medians in **microseconds**. The
native column uses the revised source build.

| Workload | Source before | Source after | Native | Package before | Package after |
|---|---:|---:|---:|---:|---:|
| `map_find` on a range | 621 | 0.030 | 126 | 618 | 0.030 |
| Search control on a List | 3,633 | 1,973 | 1,648 | 3,633 | 1,978 |
| `filtered_zip_sum` | 2,081 | 1,292 | 511 | 2,084 | 1,294 |
| `array_map` | 1,341 | 651 | 516 | 1,355 | 649 |
| `map_collect` | 361 | 260 | 219 | 367 | 267 |

In `map_find`, the compiler could see both `mix` and the predicate
through the [terminal driver](iteration.md#terminal-driver). It computed
the first matching index arithmetically. The optimized library function
has no loop, so the 30 ns measurement says little about general searches.
The separate control used a borrowed List of 1,048,576 integers, with
`-1` in the last slot and nonnegative indices elsewhere. Each timed
search mapped `mix` and called a non-inlined predicate testing equality
with `mix(-1)`. Both loops read the List through the last element. The
library took 46% less time than before and finished within 20% of native.

The filtered zip loop lost both indirect predicate calls while keeping
native zip's pull order. Array mapping emitted vector multiplies. The
collector reserved the remaining length of the two-argument range.
Reversing the 14 cases in a separate source build preserved all four
improvements over nine more rounds. The original benchmark's `.text`
section shrank from 62,789 to 62,261 bytes in both import modes.

Among the other cases, `array_sum_by` took about 4% longer in both
builds. Its native comparison moved similarly and both functions had
unchanged instructions. In 15 alternating rounds with only the two
Array terminals, the source median for `array_sum_by` went from 801 to
797 µs. The `array_find` median rose from 329 to 333 µs in isolation,
from 328 to 330 µs in the full source build and from 322 to 331 µs in
the package build.

The focused checks covered 81 test programs, 23 expected compiler
rejections and ten examples with both import modes at O0 and O3.
All 456 checks passed. The earlier [release qualification](mojo-13.md#phase-6-qualification)
covers the previous snapshot.

### Where filtered zip spends time { #filtered-zip-boundaries }

The baseline at `ce13b71` exposed two costs. A filter searched for its
next match even when the compiler inlined the whole pipeline. When
several pipelines shared a zip iterator type, Mojo also moved advancement
into a separate function that called the predicates indirectly.

The [zip experiment](../contributing/benchmarks.md#isolate-the-cost-of-filtered-zip)
compares a direct loop with four iterator routes. **Isolated** builds
contain one case and one iterator route alongside its direct loop.
The **full** build contains all 16 cases and all four routes. Each
pair of columns below compares the loop and `zip_with(...).sum()` in
the same executable. Times are in milliseconds for source imports.

| Input | Isolated loop | Isolated sum | Full loop | Full sum |
|---|---:|---:|---:|---:|
| Plain ranges without filters | 0.819 | 1.318 | 0.652 | 1.315 |
| Both filters always accept | 0.819 | 1.756 | 0.655 | 10.484 |
| Only the right input has a sparse filter | 0.715 | 1.277 | 0.405 | 1.183 |
| Dense left, sparse right | 0.419 | 1.209 | 0.412 | 2.161 |
| Sparse left, dense right | 0.748 | 1.316 | 0.746 | 2.167 |
| Both dense | 1.566 | 2.554 | 1.656 | 9.204 |
| Both sparse | 1.105 | 2.438 | 1.104 | 4.126 |
| Dense left, sparse right, captured offset | 0.740 | 1.304 | 0.423 | 1.169 |
| Ascending Lists, dense left and sparse right | 0.802 | 1.442 | 0.798 | 2.065 |
| Scrambled Lists, dense left and sparse right | 0.909 | 1.600 | 0.906 | 2.330 |

**Finding the next match.** With a dense left and sparse right, the
right filter rejects 1,032,193 of 1,048,576 candidates. The isolated
loop that manually pulls both filtered inputs took 1.359 ms. Native
zip with explicit addition took 1.207 ms, `zip_with` with explicit
addition took 1.187 ms and `zip_with(...).sum()` took 1.209 ms. Each
route had its own build. The manual pulls and the sum both retained
exhaustion checks and a conditional cursor increment on the rejection
path. Removing zip alone left this cost in place.

**Sharing zip across callers.** In the full build the dense-left,
sparse-right sum called a shared `_ZipIterator.__next__` with two
indirect predicate calls. The isolated sum had no calls in its loop.
Compiling just the sum route across all inputs also retained the
indirect calls and took 2.169 ms. In the full build, a predicate that
captured a runtime offset of zero kept the same selection and eliminated
the indirect calls. That result depends on the generated code. It
does not establish a general advantage for captured closures.

**Method.** On December 23, 2026, one High RAM Colab CPU (AMD EPYC
7B12, Linux x86-64, Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`) ran
62 executables in shuffled order for nine rounds on one pinned core
with no concurrent builds. Each input above has 1,048,576 integers.
Dense and sparse filters accept about 3/4 and 1/64 respectively.
The table reports the median across rounds. For dense left and sparse
right, the isolated sum ranged from 1.200 to 1.222 ms and the full
sum from 2.150 to 2.166 ms. Precompiled imports gave medians of
1.208 and 2.166 ms. The unchanged `bench_fusion` client ran its
original `filtered_zip_sum` in 1.294 ms from source and 1.292 ms
from the package. The [measurements](filtered-zip-measurements.json)
include all rounds, shorter inputs, both import modes and source hashes.

### Resumable selection on December 23, 2026

In the original `filtered_zip_sum` benchmark, [resuming after a match](iteration.md#resuming-after-a-match)
cut the median time from 1.292 to 0.441 ms. The paired native loop took
0.461 ms in the revised build. The two ranges each contain 1,048,576
integers. The left filter accepts about three quarters of its input and
the right accepts about one in 64. The speedup depends on the sources
and which other pipelines share the executable.

The table compares `ce13b71` with the revised traversal in **milliseconds**.
The direct loop comes from the revised source build. The zip experiment
times `zip_with(...).sum()` in three configurations. An isolated build
contains a single case, a shared build contains all 16 cases with just
the sum route, and a full build contains all cases and routes.

| Workload | Source before | Source after | Direct loop | Package before | Package after |
|---|---:|---:|---:|---:|---:|
| Original `filtered_zip_sum` | 1.292 | 0.441 | 0.461 | 1.300 | 0.447 |
| Dense left, sparse right, isolated | 1.211 | 0.481 | 0.469 | 1.213 | 0.526 |
| Dense left, sparse right, shared | 2.177 | 2.167 | 0.436 | 2.168 | 2.160 |
| Dense left, sparse right, full | 2.177 | 1.831 | 0.419 | 2.175 | 1.832 |
| Both dense, full | 9.307 | 8.316 | 1.670 | 9.262 | 8.323 |
| Captured offset, full | 1.172 | 0.549 | 0.450 | 1.172 | 0.547 |
| Ascending Lists, isolated | 1.463 | 1.526 | 1.017 | 1.451 | 1.529 |
| Ascending Lists, full | 2.079 | 3.181 | 1.093 | 2.164 | 2.285 |
| Scrambled Lists, full | 2.203 | 3.247 | 1.161 | 2.227 | 2.525 |
| Ascending Lists, sparse left and dense right, full | 3.152 | 1.925 | 1.544 | 3.502 | 1.932 |

**What changed.** A filter uses the same transformation for one pull
and for a whole terminal. Checking a native unit-step range for emptiness
before a resumable pull removed the conditional increment in the isolated
rejection loop. The compiler also replaced a multiply on every candidate
with an addition. Extending the check to every consuming terminal slowed
`map_find` in a trial. The [later cursor experiment](array-fusion-refactor.md#phase-14)
applies it to a stage that can reject candidates while consuming a range
and to the individual pulls of `zip_with`.

**Remaining costs.** With several pipelines sharing the native zip
iterator, its advancement still made two indirect predicate calls. The
full build took over four times as long as its direct loop on the
dense-left, sparse-right ranges. Lists get no range specialization.
Their isolated median rose by 4% from source and 5% from the package.
In the full build, the revised ascending List times varied from 2.22 to
3.19 ms from source. Reversing which side had the sparse filter improved
the median. Both orders matter when evaluating changes to zip.

**Array control.** In the same 14-case executable, `array_map` rose from
0.654 to 0.968 ms and its direct loop rose from 0.527 to 0.810 ms.
Both functions retained their respective instructions and moved by
32 bytes in the executable. Reversing the case order reproduced the
slowdown. Building just the Array case produced byte-identical executables
with medians of 0.662 and 0.665 ms. The combined build remains slower.
These measurements do not establish the cause.

**Verification.** On a High RAM Colab CPU (AMD EPYC 7B12, Linux x86-64,
Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`), each of nine rounds ran
28 executables in shuffled order on one pinned core with no concurrent
builds. Each executable checked its results against direct loops.
The table gives the median of the nine run medians. The two additional
Array controls ran for 15 rounds. The [measurements](resumable-traversal-measurements.json)
include the raw run medians, code sizes and source hashes.

Focused verification covered 81 test programs, 37 expected compiler
rejections and ten examples at O0 and O3 with both source and package
imports. All 512 checks passed. Full release qualification still covers
the [earlier snapshot](mojo-13.md#phase-6-qualification).

### Binary traversal on December 23, 2026 { #binary-traversal }

With 16 pipelines in one executable, the dense-left, sparse-right
`zip_with(...).sum()` took 0.434 ms, down from 1.823 ms at `a90f6cc`.
The original `filtered_zip_sum` was already close to its direct loop.
The improvement came from keeping the two [resumable searches](iteration.md#resuming-after-a-match)
inline when pipelines shared an iterator type. In both import modes the
full build previously called a shared `_ZipIterator.__next__` with two
indirect predicate calls. The revised sum loop contained no calls.

Times are medians in **milliseconds**. The direct loop ran in the
revised source build. The shared build runs the sum and direct loop for
all 16 cases. The full build includes all five routes. Dense filters
accept about three quarters of the 1,048,576 inputs and sparse filters
accept about one in 64.

| Workload | Source before | Source after | Direct loop | Package before | Package after |
|---|---:|---:|---:|---:|---:|
| Original `filtered_zip_sum` | 0.438 | 0.428 | 0.435 | 0.430 | 0.430 |
| Dense left, sparse right, shared | 2.157 | 0.446 | 0.434 | 2.174 | 0.446 |
| Dense left, sparse right, full | 1.823 | 0.434 | 0.413 | 1.831 | 0.433 |
| Sparse left, dense right, full | 2.143 | 0.743 | 0.750 | 2.441 | 0.740 |
| Both dense, full | 8.287 | 2.346 | 1.665 | 8.303 | 2.354 |
| Both sparse, full | 3.880 | 0.902 | 1.108 | 3.887 | 0.853 |
| Captured offset, full | 0.516 | 0.445 | 0.440 | 0.514 | 0.452 |
| Ascending Lists, full | 2.258 | 1.484 | 0.917 | 2.282 | 1.481 |
| Ascending Lists, sparse left and dense right, full | 1.936 | 1.526 | 1.542 | 3.155 | 1.525 |
| Lists with captured offset, full | 1.601 | 1.698 | 0.962 | 1.599 | 1.697 |

**Choosing a pull order.** Five separate rounds compared three source
builds. All pulled left first. One drove the left input and pulled right
for each accepted left. Another held a left value while driving the right
input, refreshing the left only if the consumer continued. The selected
`_Pairs` iterator pulls both on demand. It reuses the map loop and needs
no pending value between calls.

| Full sum (ms) | Left drives | Right drives | Paired pulls |
|---|---:|---:|---:|
| Dense left, sparse right | 1.838 | 0.736 | 0.432 |
| Sparse left, dense right | 4.101 | 0.442 | 0.745 |
| Both dense | 7.803 | 2.100 | 2.340 |
| Ascending Lists | 1.890 | 1.527 | 1.476 |

**Limits.** Driving the right input won on reversed ranges. With captured
List predicates, paired pulls slowed the sum by 6% in the full build and
15% in the shared build. The isolated dense pair slowed by 3%. A manual
`for` loop over `zip_with` still called both predicates and the combiner
indirectly through `Iter.__next__` for shared thin callbacks. Forcing
that method inline slowed manual pulls on filtered ranges. The separate
fusion executable also showed a slower `list_map` (0.390 to 0.450 ms)
and faster `array_map` (0.927 to 0.726 ms). Neither uses `zip_with`.
The [later manual projection experiment](array-fusion-refactor.md#phase-16)
revisits this shared call after the ordered driver changes.

**Verification.** A High RAM Colab CPU (AMD EPYC 7B12, Linux x86-64,
Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`) ran 28 executables in shuffled
order for nine rounds on one pinned core without concurrent builds.
All results matched the direct loops. The first table reports medians
across rounds after warmup. The full executable's text section grew from
76,309 to 77,157 bytes. The [measurements](binary-traversal-measurements.json)
include both comparisons. All 284 focused checks passed across source
and package imports at O0 and O3, including 34 expected compiler rejections
per configuration.

### Selection and Optional callbacks on December 23, 2026 { #selection-callbacks }

For a predicate followed by an independent projection, try
`filter(dense).map(mix).sum()`. If one operation decides whether it
has a result and produces it, `filter_map(selected).sum()` lets that
operation run once. Both pipelines use one source loop.

The original `filter_map_sum` comparison measures two differences.
The direct loop tests `dense(i)` and adds `mix(i)` on success. The
library callback `selected(i)` returns an `Optional[Int]`. Its machine
code branches to construct that result and checks the presence flag
before adding the payload.

The [selection experiment](../contributing/benchmarks.md#compare-selection-with-the-same-callback)
uses the same Optional callback in both loops. For both dense and sparse
inputs, the direct loop and `filter_map(...).sum()` had identical
instructions after accounting for function addresses and alignment.
The two composed pipelines also had no calls in their loops. Iterating
with `for` and adding the values manually retained additional branches
to handle each [resumable pull](iteration.md#resuming-after-a-match).

The table shows median times in **milliseconds** across nine rounds
with 1,048,576 inputs. Each direct loop ran in the same executable as
the library code beside it. Compare within each row. The two benchmarks
place the same operations at different addresses.

| Workload | Source | Direct loop | Package | Direct loop |
|---|---:|---:|---:|---:|
| Original `filter_map_sum` against a predicate | 0.982 | 0.490 | 0.982 | 0.491 |
| Original `filter(dense).map(mix).sum()` | 0.719 | 0.489 | 0.720 | 0.491 |
| Original two filters followed by map and sum | 0.848 | 0.815 | 0.851 | 0.815 |
| Dense Optional callback, sum | 0.894 | 0.893 | 0.898 | 0.889 |
| Sparse Optional callback, sum | 0.702 | 0.702 | 0.702 | 0.703 |
| Dense Optional callback, manual pulls | 1.303 | 0.879 | 1.300 | 0.877 |
| Sparse Optional callback, manual pulls | 0.727 | 0.713 | 0.725 | 0.704 |
| Captured offset, sum | 0.882 | 0.981 | 0.877 | 0.980 |
| `filter_not`, `filter_map`, `filter`, `map`, sum | 1.003 | 1.238 | 0.998 | 1.238 |
| `filter_not`, two `filter_map` stages, sum | 1.061 | 1.566 | 1.030 | 1.564 |

**Implementation.** Mojo 1.3 accepts `Optional[U]` as the result of
the same unary callback used by `map`. Matching the returned value
with `.some(var item)` transfers it without an unchecked extraction.
This removed the separate callback implementation. All four builds
of the selection experiment produced byte-identical executables.
Timing differences between these builds reflect run variation.

**Verification.** The baseline includes the [binary traversal](#binary-traversal)
changes on top of `a90f6cc`. The [measurements](selection-measurements.json)
identify both source snapshots and their packages by checksum. On a High
RAM Colab CPU (AMD EPYC 7B12, Linux x86-64, Mojo 1.3.0 `421b1046`,
`-O3 -j 2 --Werror`), nine rounds ran 12 executables in shuffled order
on one pinned core without concurrent builds. Each executable checked
the library result against its direct loop.

All 588 focused checks passed. They covered 86 runtime, ownership,
integration and law programs, 51 expected compiler rejections and ten
examples at O0 and O3 with source and package imports. The full release
matrix still covers the [earlier snapshot](mojo-13.md#phase-6-qualification).

### Prefixes and scans on December 23, 2026 { #stateful-traversal }

At `65ef384`, `scan.sum()` let the scan feed each output straight
to the sum. The [shared traversal](iteration.md#resuming-prefixes-and-scans)
also lets `take_while` end the source loop at its first rejection and
`drop_while` stop calling its predicate after the prefix.

In the [prefix and scan experiment](../contributing/benchmarks.md#compare-prefixes-and-scans),
all five chains ending in `.sum()` compiled without any calls in the
optimized workload functions. Previously the four individual operations
called `__next__` for each output, and the combined window called the
map and scan callbacks. The executable's text section shrank from 55,333
to 52,037 bytes in both import modes.

The table shows median times in **milliseconds** for 1,048,576 inputs.
The first five rows use `.sum()`. Each direct loop ran in the same
executable as the corresponding **after** measurement.

| Workload | Source before | Source after | Direct loop | Package before | Package after | Direct loop |
|---|---:|---:|---:|---:|---:|---:|
| `take_while` | 3.661 | 0.343 | 0.559 | 3.682 | 0.326 | 0.556 |
| `drop_while` | 4.857 | 0.959 | 1.309 | 4.913 | 0.961 | 1.309 |
| `scan_left` | 10.206 | 0.654 | 0.654 | 10.213 | 0.655 | 0.655 |
| `scan_map` | 9.314 | 0.816 | 0.979 | 9.321 | 0.820 | 0.983 |
| Captured window and `scan_map` | 3.530 | 0.653 | 0.978 | 3.545 | 0.655 | 0.981 |
| `take_while`, manual pulls | 3.757 | 0.971 | 0.555 | 3.776 | 0.933 | 0.557 |
| `drop_while`, manual pulls | 4.995 | 1.155 | 1.310 | 5.001 | 1.167 | 1.317 |
| `scan_left`, manual pulls | 10.193 | 6.230 | 0.654 | 10.211 | 6.252 | 0.654 |
| `scan_map`, manual pulls | 9.299 | 5.412 | 0.982 | 9.289 | 5.433 | 0.983 |
| `scan_left`, free sum | 10.196 | 6.258 | 0.654 | 10.185 | 6.247 | 0.653 |
| `scan_map`, free sum | 9.604 | 5.408 | 0.979 | 9.545 | 5.421 | 0.984 |

**Limits at this revision.** A manual `for` loop and the free function
`sum(scan^)` both called `Iter.__next__` on wrapped scans. Forcing that method
to inline improved those loops in a separate trial but slowed sparse
selection and some filtered zip workloads.

The four selection binaries were byte-identical. In the zip experiment
all 65 workload functions kept the same instructions after accounting
for addresses and padding. Some timings still varied. For example, the
source median for a sparse left and dense right rose from 0.744 to
0.808 ms, while the reverse pairing went from 0.456 to 0.444 ms.

**Verification.** The baseline includes the [selection changes](#selection-callbacks)
on top of the [binary traversal](#binary-traversal) and `a90f6cc`.
The [measurements](stateful-traversal-measurements.json) identify the
source files, packages and executables by checksum. On a High RAM Colab
CPU (AMD EPYC 7B12, Linux x86-64, Mojo 1.3.0 `421b1046`,
`-O3 -j 2 --Werror`), nine rounds ran 16 executables in shuffled order
on one pinned core without concurrent builds. Every result matched its
direct loop.

All 616 focused checks passed. They covered 84 runtime, ownership,
integration and law programs, 63 expected compiler rejections and seven
examples at O0 and O3 with source and package imports. The full release
matrix still covers the [earlier snapshot](mojo-13.md#phase-6-qualification).

### Free terminals on wrapped scans { #wrapped-scans }

Both `sum(scan^)` and `scan.sum()` use the same accumulator. At
`65ef384`, the free function received a wrapper that hid the scan's
ability to feed the sum directly. It asked for one output at a time,
just like a manual `for` loop. With [conditional forwarding](iteration.md#passing-an-iter-to-a-free-function),
the free function can use the same source loop as the method.

In the [prefix and scan experiment](../contributing/benchmarks.md#compare-prefixes-and-scans),
the two ways of summing each scan produced the same optimized instructions
after accounting for addresses and padding. Neither called `Iter.__next__`.

Median times in **milliseconds** for 1,048,576 inputs follow. The direct
loop column comes from the updated source build.

| Workload | Source before | Source after | Direct loop | Package before | Package after |
|---|---:|---:|---:|---:|---:|
| `scan_left`, free sum | 6.266 | 0.655 | 0.654 | 6.257 | 0.658 |
| `scan_map`, free sum | 5.414 | 0.820 | 0.802 | 5.442 | 0.820 |
| `scan_left`, method | 0.653 | 0.650 | 0.657 | 0.652 | 0.650 |
| `scan_map`, method | 0.816 | 0.942 | 0.809 | 0.818 | 0.932 |
| `scan_left`, manual pulls | 6.253 | 1.340 | 0.655 | 6.297 | 1.316 |
| `scan_map`, manual pulls | 5.460 | 1.621 | 0.803 | 5.431 | 1.624 |

**Method timings.** The `scan_map` method slowed by 15% in the combined
source build. Its instructions stayed the same but the function moved
from offset `0x1970` to `0x1980`. To check the method in isolation,
keep only the `scan_map` call to `paired` in `bench_stateful.mojo`.
All four isolated builds produced byte-identical binaries. Source medians
were 0.825 ms before and 0.823 ms after. The measurements do not establish
what caused the combined timing difference.

**Manual iteration.** The `for` loop in this experiment also got faster.
Once the free sum stopped calling `__next__`, Mojo inlined the remaining
call. This depends on what else is compiled into the program. In a
separate check, two manual loops used different scan callbacks with the
same type. Mojo kept a shared `Iter.__next__` function and called those
callbacks indirectly in both revisions. The wrapper still delegates
each manual pull to the underlying iterator.

**Verification.** A High RAM Colab CPU (AMD EPYC 7B12, Linux x86-64,
Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`) ran nine rounds on one
pinned core without concurrent builds. Each round shuffled 16 executables
across the prefix and scan, selection, fusion and zip benchmarks.
Nine separate rounds compared the four isolated binaries. All results
matched the direct loops. The [measurements](wrapped-scan-measurements.json)
include the timings and checksums. The combined prefix and scan executable's
text section shrank from 52,037 to 51,285 bytes.

All 656 focused checks passed. They covered 91 runtime, ownership,
integration and law programs, 63 expected compiler rejections and ten
examples with both import modes at O0 and O3. The full release matrix
still covers the [earlier snapshot](mojo-13.md#phase-6-qualification).

### Manual loops sharing a scan type { #manual-scans }

The [shared scan experiment](../contributing/benchmarks.md#compare-prefixes-and-scans)
adds a second manual loop for each scan type. Both loops use thin
callbacks with the same signature. Before [selective inlining](iteration.md#manual-loops-over-scans),
Mojo emitted one copy of `Iter.__next__` for each scan type. In the
`scan_left` loop it called the map and scan callbacks indirectly. The
`scan_map` loop also called the predicate indirectly.

With inlining enabled for the scan driver, all four manual loops
compiled without calls. Some work remains in the generated code.
The snapshot loop checks whether it has emitted the initial value,
and the filtered scan branches to search for its next input. The
corresponding direct loops use a counted loop and conditional moves,
respectively. A callback chosen at runtime can still require an
indirect call.

The table shows median **milliseconds** for 1,048,576 inputs. Both
builds include the [wrapped scan change](#wrapped-scans) on top of
`65ef384`. The direct loop column uses the updated source build.
The shared build runs the original callbacks and a second pair that
shift the mapped input right by one bit.

| Manual loop | Source before | Source after | Direct loop | Package before | Package after |
|---|---:|---:|---:|---:|---:|
| `scan_left`, single caller | 1.461 | 0.929 | 0.654 | 1.467 | 0.890 |
| `scan_map`, single caller | 1.658 | 1.010 | 0.766 | 1.637 | 1.013 |
| `scan_left`, shared | 6.268 | 0.931 | 0.655 | 6.325 | 0.949 |
| `scan_map`, shared | 5.408 | 1.012 | 0.802 | 5.455 | 0.999 |
| `scan_left`, shared, shifted | 6.275 | 0.919 | 0.656 | 6.283 | 0.911 |
| `scan_map`, shared, shifted | 5.514 | 1.008 | 0.842 | 5.474 | 1.008 |

Adding a second caller now changes the original source timings by
less than 1%. In the shared build, the original manual loops still
take 42% and 26% longer than the corresponding direct loops.
`sum(scan^)` took 0.656 and 0.819 ms. The `scan_map` method timing
rose from 0.852 to 0.937 ms in the shared build and fell from 0.937
to 0.855 ms in the single-caller build. Its instructions were unchanged
in both comparisons.

**Why did the first change limit inlining to scans?** Five preliminary rounds compared three
policies on the same core. Forcing every `Iter.__next__` to inline slowed
both of the following controls. The table shows median milliseconds
for source imports.

| Workload | Automatic | Scans only | All iterators |
|---|---:|---:|---:|
| Sparse `filter_map`, sum | 0.703 | 0.703 | 1.045 |
| Dense left, sparse right, manual pulls | 0.747 | 0.762 | 1.252 |

**Verification.** A High RAM Colab CPU (AMD EPYC 7B12, Linux x86-64,
Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`) ran nine shuffled rounds
of 20 executables on one pinned core without concurrent builds.
The [measurements](manual-scan-measurements.json) include the timings,
checksums and code sizes for both scan builds, selection, fusion and zip.
The shared executable's text section shrank from 57,397 to 56,437 bytes.

All benchmark results matched their direct loops. Both scan builds
also passed with 0, 1 and 4,097 inputs. All 656 focused checks passed
across source and package imports at O0 and O3. The full release
matrix still covers the [earlier snapshot](mojo-13.md#phase-6-qualification).

### Initial snapshots and filtered inputs { #scan-controls }

For a fresh `scan_left`, you can take the first value with `next` and
then loop over the remaining snapshots. For a callback that visits
every value, you can use `for_each`. Both approaches let Mojo move
the initial snapshot out of the loop in this experiment. The first
pull still copies the initial carry and leaves the source untouched.

**Why keep the current driver?** Four ways of rewriting the initial
snapshot check compiled to the same instructions. In five preliminary
rounds, bypassing the resumable driver and pulling the underlying
source directly increased the shared `scan_left` time from 0.944 to
1.976 ms and `scan_map` from 1.042 to 1.743 ms. The existing driver
also keeps pause, exhaustion and carry handling in one place.

**What changes with a filter?** A manual loop over `scan_map` asks
for one result at a time. The filter searches until it can supply that
input. The dense test accepted 786,434 of 1,048,576 inputs. The sparse
test accepted 16,383. In the optimized integer loops, `.sum()` tested
each input and used conditional moves to update the carry and total.
The manual loop branched past the scan work on rejected inputs.

The table gives median **milliseconds** with source imports. Both builds
enable the [scan controls](../contributing/benchmarks.md#isolate-the-cost-of-pulling-scan-outputs).
The shared build also includes the second pair of callbacks.

| Workload | Single caller | Shared type |
|---|---:|---:|
| `scan_left`, direct loop | 0.655 | 0.654 |
| `scan_left`, manual loop | 0.868 | 0.902 |
| `scan_left`, first `next` then loop | 0.659 | 0.654 |
| `scan_left`, `for_each` | 0.655 | 0.657 |
| Dense `scan_map`, direct loop | 0.982 | 0.802 |
| Dense `scan_map`, handwritten search | 0.668 | 0.903 |
| Dense `scan_map`, manual loop | 0.978 | 1.006 |
| Dense `scan_map`, `for_each` | 0.818 | 0.820 |
| Dense `scan_map`, `.sum()` | 0.932 | 0.855 |
| Sparse `scan_map`, direct loop | 0.844 | 0.801 |
| Sparse `scan_map`, handwritten search | 0.479 | 0.488 |
| Sparse `scan_map`, manual loop | 0.570 | 0.728 |
| Sparse `scan_map`, `.sum()` | 0.844 | 0.787 |

The handwritten search was faster than the manual filtered scan in
both builds. Searching for a match explains the branch, but it does
not explain the entire timing gap. Manual pulls beat `.sum()` on
the sparse input in both builds. Mojo can evaluate pure arithmetic
speculatively in these integer examples. The library must still call
the user's scan step only for accepted inputs.

**Timing sensitivity.** Without a filter, the manual `scan_map` and
the direct loop had identical instructions after excluding padding
and normalizing jump addresses. They took 0.654 and 0.492 ms at
offsets `0x1920` and `0x1840` in the single-caller build, then 0.656
and 0.658 ms in the shared build. The dense `for_each` and `.sum()`
loops also had identical instructions. These measurements do not
establish a consistent advantage for either terminal.

**Verification.** The [measurements](scan-control-measurements.json)
cover nine shuffled rounds of eight optimized executables on one
pinned High RAM Colab CPU core (AMD EPYC 7B12, Linux x86-64,
Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`). All 72 runs matched
the reference checksums. The original scan functions retained their
optimized instructions in every build. With source and package imports
at O0 and O3, all four flag combinations also passed at lengths
0, 1, 2, 7, 65 and 4,097.

## Control loop plan for Mojo 1.3

The goal is to keep default loops rolled as bounds grow, while preserving
explicit unrolling, native ownership, typed errors and callback order.

| Phase | Question | Status |
|---|---|---|
| 1 | Does Mojo already generate a loop for `while_loop`, `fori_loop` and `scan`? | [Confirmed for the integer probes](#how-mojo-13-lowers-control-loops) |
| 2 | Where does the library spend more time than handwritten loops? | [Measured 23 paired cases](#control-loop-timings) |
| 3 | Can scans avoid repeated output growth and a call per element? | [Implemented and checked](#scan-output-allocation-and-inlining) |
| 4 | Can forward scans consume inputs in order without reversing them first? | [Implemented with a cleanup guard](#forward-scan-inputs) |
| 5 | Does a remaining cost justify inline MLIR? | [Retained native loops and simplified the while condition](#control-loop-decision) |

Only consider an MLIR prototype if a repeatable cost comes from the loop
itself and the native scheduler cannot remove it. Keep the
[full verification gates](../contributing/development.md#verification-gates)
for the release candidate separate from these focused measurements.

## How Mojo 1.3 lowers control loops

[Functional control flow](../reference/control-flow.md) uses native loops.
`fp._internal.loops` owns counted traversal and `fp.control._loops`
owns predicate-driven scheduling. In the inspected
builds, Mojo already generated structured loops with explicit loop-carried
values. Writing inline MLIR just to keep the loop rolled would duplicate
that work.

On December 21, 2026, the probe used commit `77b4547`, Mojo 1.3.0
(`421b1046`) and High RAM Colab CPUs on Linux x86-64. Each client had a
non-inlined entry point and a runtime seed. The non-raising integer step
computed `mix(carry ^ index)` using the arithmetic from
`tests/benchmarks/bench_algebra.mojo`. This makes the next step depend on
the previous result. The scan emitted each new carry as well.

At O0 the specialized `_while` and rolled `_indexed` schedulers contain
`hlcf.loop` in MLIR. At O3 the dynamic `fori_loop` client carries the index
and accumulator through `hlcf.loop` and `hlcf.continue`. Its LLVM IR has two
`phi` values and a single bounds comparison. The final assembly keeps both
values in registers. The tuple carried by `while_loop` also fits entirely
in registers in this example.

| O3 client | Backward branches | Work in the loop body or fully expanded code |
|---|---:|---|
| `while_loop`, countdown and accumulator | 1 | One arithmetic step, no calls |
| `fori_loop`, dynamic or static length 8 or 65,536 | 1 | One arithmetic step, no calls |
| `fori_loop[unroll=4]`, dynamic | 1 | Four arithmetic steps with conditional moves for the tail |
| `fori_loop`, static length 8, `unroll=0` | 0 | Eight arithmetic steps |
| `scan`, no input, static length 8 or 65,536 | 1 | One call to `_scan_step` |
| `scan`, no input, static length 8, `unroll=0` | 0 | Eight calls to `_scan_step` |

For the default static counted loop, changing the bound from 8 to 65,536
changed only the immediate operand of the comparison and local labels.
The larger trip count did not generate more copies of the body.

In this baseline the scan callback arithmetic inlined **inside** `_scan_step`.
The scheduler still called that helper once per element and reloaded the
returned carry and List state from the stack. The helper checked capacity
and retained a conditional growth path. Forward List scans reversed the
input before popping elements. Reverse scans reversed the output. The
iterator case materialized the input before the first step, as required.
These are candidates for measurement. Instruction counts alone do not
establish the runtime cost.

The Intel Xeon builds used source and precompiled package imports. Their
O3 assembly files were byte-identical. The source build on AMD EPYC 7B12
had the same loop and call counts. All six builds at O0 and O3 matched
reference carries, output lengths and position-weighted checksums for
dynamic lengths 0, 1, 3, 4, 5, 8, 17 and 257.

The compiler's `--emit llvm` output precedes LLVM optimization. The
assembly observations use `--emit asm`. To inspect MLIR, the debugger
printed the modules at entry to the first and last MLIR pass managers
in the Intel source builds. Both captures produced byte-identical LLVM
IR to their respective ordinary builds. The observations apply to these
integer clients. Raising steps, mutable captures and move-only carries
need separate checks before changing the scan call boundary.

### Control loop timings

At 65,536 steps, `while_loop` and `fori_loop` took 0.98–1.01 times as
long as their handwritten loops across both import modes. The largest
opportunity was in `scan`. Even with the same input reversal, pops and
output growth, a forward List scan took about 1.7 times as long as the
handwritten loop.

On December 21, 2026, the [control benchmark](../contributing/benchmarks.md#runtime-benchmarks)
used the same library revision and compiler as the lowering probes
(`77b4547`, Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`). The source and
precompiled package builds had byte-identical `.text` sections. They ran
alongside a third build using the suite driver, one executable at a time
in shuffled order for 15 rounds on one pinned High RAM Colab CPU
(AMD EPYC 7B12, Linux x86-64), with no concurrent builds. Each case
warmed up once and checked nine alternating pairs with varying seeds.

Each sample made 16,384 calls of length 8 or two calls of length 65,536.
The `tail` and `chunk4` cases used two calls of length 65,535 so the last
chunk had three steps. The native references kept the same runtime or
static bounds and used ordinary loops throughout. Scans include input
construction, output allocation, cleanup and a checksum of the final
carry, length and position-weighted outputs. Both iterator cases collected
the full range before the first step. No-input scans used a constant
step argument of 1.

Times are microseconds per **sample**, using the median of the 15 run
medians. Parentheses give the range of the source library medians.
Each ratio divides library time by native time in the same build.

| Case | Native, source | Library, source (range) | Source ratio | Package ratio |
|---|---:|---:|---:|---:|
| `while_8` | 111.0 | 136.2 (132.1–210.2) | 1.23× | 1.23× |
| `while_large` | 246.1 | 245.7 (242.0–252.0) | 1.00× | 0.98× |
| `fori_8` | 134.9 | 110.0 (109.2–122.4) | 0.82× | 0.79× |
| `fori_large` | 246.4 | 246.8 (242.0–251.5) | 1.00× | 1.01× |
| `fori_tail` | 246.4 | 245.5 (242.0–251.5) | 1.00× | 1.00× |
| `fori_chunk4` | 243.3 | 246.0 (242.0–255.8) | 1.01× | 1.00× |
| `fori_static_8` | 111.7 | 111.2 (103.6–120.4) | 1.00× | 1.00× |
| `fori_full_8` | 102.5 | 69.3 (69.3–75.4) | 0.68× | 0.70× |
| `fori_static_large` | 245.4 | 242.8 (242.0–247.2) | 0.99× | 0.99× |
| `scan_8` | 629.1 | 2,398.2 (2,374.4–2,475.7) | 3.81× | 3.80× |
| `scan_large` | 323.6 | 527.9 (508.6–699.4) | 1.63× | 1.65× |
| `scan_tail` | 323.8 | 534.1 (507.6–553.7) | 1.65× | 1.66× |
| `scan_chunk4` | 323.4 | 542.7 (531.9–747.2) | 1.68× | 1.68× |
| `scan_static_8` | 609.3 | 2,390.7 (2,370.3–2,494.8) | 3.92× | 3.92× |
| `scan_full_8` | 610.8 | 2,697.1 (2,675.2–2,829.5) | 4.42× | 4.43× |
| `scan_static_large` | 323.7 | 553.9 (535.8–593.6) | 1.71× | 1.68× |
| `scan_list` | 378.6 | 779.0 (767.3–833.3) | 2.06× | 2.06× |
| `scan_reverse` | 418.9 | 778.4 (766.6–799.1) | 1.86× | 1.87× |
| `scan_iterator` | 380.3 | 783.4 (771.3–810.7) | 2.06× | 2.08× |
| `scan_grow_8` | 2,146.5 | 2,400.0 (2,376.5–2,496.5) | 1.12× | 1.12× |
| `scan_grow` | 359.6 | 531.1 (503.8–609.8) | 1.48× | 1.48× |
| `scan_pop` | 422.7 | 777.4 (765.2–917.5) | 1.84× | 1.84× |
| `scan_pop_grow` | 458.6 | 779.3 (762.0–851.4) | 1.70× | 1.69× |

**Short loops depend on the executable.** The two dynamic `fori_8`
functions had identical machine instructions. Their ratio went from
0.82× to 1.03× in 15 runs of an executable containing just the four
short `while` and `fori` cases. Full expansion of the static eight-step
counted loop helped in both executables (0.68× and 0.66×). Fully
expanding the eight-step scan took about 13% longer than the rolled
static scan. Chunking by four gave no consistent improvement.

**Output growth matters most for short scans.** By default the native
loop reserves space for all outputs. Starting it with an empty List
instead raised its time for eight steps from 629 to 2,147 µs per
sample, closing most of the gap. At 65,536 steps it went from 324 to
360 µs. The library still took 1.48× as long in that comparison.

**Input reversal accounts for part of the List cost.** The forward
native loop reads by index. Reversing the input and popping instead
raised its time from 379 to 423 µs. Growing the output as well raised
it to 459 µs. The same library client took about 779 µs in all three
comparisons. The suite driver also measured a 1.69× ratio with both
controls. Reverse scans on both sides pop the input and reverse the
output.

These controls vary only the handwritten loop. The next experiment
changes the library itself.

### Scan output allocation and inlining

The eager scan now passes its validated length to `_output_list` and lets
Mojo decide whether to inline `_scan_step`. The shared allocation policy
reserves space for all outputs when the **step** has error type `Never`.
The scan itself can still raise a length error before allocating outputs.
Steps that can raise grow the List as outputs arrive. A first-step
failure in a no-input scan of length 2³⁴ returned the expected typed
error under a 16 GiB virtual memory limit. Reserving all the `Int`
outputs would have required 128 GiB.

The comparison used a fresh build of `77b4547` on the same host as the
revised library (High RAM Colab CPU, Intel Xeon 2.20 GHz, Linux x86-64,
December 21, 2026). Both rounds of experiments used Mojo 1.3.0
`421b1046`, `-O3 -j 2 --Werror`, and the same benchmark, sample sizes,
warm-up and checksum checks as the [baseline](#control-loop-timings).
Each experiment ran its four binaries in shuffled order for 15 rounds,
one at a time on a pinned CPU with no concurrent builds.

The first experiment varied the two changes independently in source
builds. Each cell is the median of 15 run medians in µs per sample.

| Case | Baseline | Reserve only | Remove `@no_inline` only | Both |
|---|---:|---:|---:|---:|
| `scan_8` | 3,771.8 | 1,352.7 | 3,411.1 | 1,013.9 |
| `scan_large` | 777.5 | 703.8 | 451.4 | 403.1 |
| `scan_list` | 1,085.4 | 1,004.7 | 603.2 | 541.4 |

Reservation accounted for most of the improvement on short scans.
Inlining helped more on long scans. The integer benchmark went from
16 static call sites for `_scan_step` to zero. Forcing that helper to
inline produced byte-identical executables to ordinary inlining with
either allocation policy. Only the separate `_scan_raising` invocation
bridge needs forced inlining for
[owned mutable captures](native-boundaries.md#known-compiler-defects).

The second experiment compared the combined change with the baseline
using both source and precompiled imports. Parentheses give the middle
50% of the revised source times. Speedups divide baseline time by
revised time in the same import mode. The last column divides revised
library time by native time in the revised source binary.

| Case | Before (µs) | After (µs) | Source speedup | Package speedup | After / native |
|---|---:|---:|---:|---:|---:|
| `scan_8` | 3,736.4 | 1,013.5 (1,006.9–1,015.0) | 3.69× | 3.69× | 1.00× |
| `scan_large` | 765.8 | 400.2 (395.7–401.9) | 1.91× | 1.90× | 1.00× |
| `scan_chunk4` | 766.8 | 391.9 (387.4–393.7) | 1.96× | 1.96× | 0.98× |
| `scan_full_8` | 4,049.7 | 939.2 (935.4–950.7) | 4.31× | 4.29× | 0.98× |
| `scan_list` | 1,092.5 | 542.5 (539.9–546.2) | 2.01× | 2.00× | 1.12× |
| `scan_reverse` | 1,084.3 | 540.1 (537.6–543.2) | 2.01× | 2.00× | 1.00× |
| `scan_iterator` | 1,108.0 | 567.5 (564.5–569.4) | 1.95× | 1.95× | 1.17× |
| `scan_pop` | 1,090.0 | 538.0 (534.9–539.3) | 2.03× | 2.00× | 1.00× |

Source and package imports produced identical machine code for each
revision. The benchmark's `.text` section went from 72,873 to 72,777
bytes. At this point forward List scans still reversed the input and
popped each item.
The native loop in `scan_list` reads by index. With matching reversal
and pops in `scan_pop`, the two ran at the same speed. Iterator scans
still finish all pulls before the first step. These timings cover
non-raising integer callbacks on this CPU.

### Forward scan inputs

Removing the initial reversal brought forward integer List scans to the
speed of the handwritten loop. The driver selects the input once. An
owning List iterator moves each element in order, including move-only
values. The validated length guarantees one item per scheduled step.
Only the input pull uses `_next_optional`. An absent Optional payload is
an ordinary element, and a callback that raises `StopIteration` still
produces a step error.

The choice depends on cleanup. If a forward scan fails on item 2 of 7,
the original reversed List releases the remaining items in order
7, 6, 5, 4, 3. The owning iterator releases them in order 3, 4, 5, 6, 7.
For a step that can raise and an input type with a nontrivial destructor,
the driver keeps the reversed List and pops from it. Otherwise the
forward path uses the iterator. Reverse scans and scans without input
keep their original traversal. The final implementation matched the
baseline's callback and destruction traces in both directions on
success and at each of the seven failure positions at O0 and O3.

The baseline here includes [output reservation and step inlining](#scan-output-allocation-and-inlining).
Both versions ran on the same High RAM Colab CPU (AMD EPYC 7B12,
Linux x86-64, December 21, 2026) with Mojo 1.3.0 `421b1046`,
`-O3 -j 2 --Werror`. The four source and package binaries ran in
shuffled order for 15 rounds on one pinned CPU without concurrent
builds. Each case checked one warm-up and nine alternating pairs.
Each sample includes two scans of 65,536 integers, input construction
where applicable, output checksums and cleanup.

Times are medians of run medians in µs per sample. Parentheses show
the middle 50% of revised source times. Speedup divides baseline time
by revised time for each import mode. The last column compares the
revised source client with its native reference.

| Case | Source before | Source after | Source speedup | Package speedup | After / native |
|---|---:|---:|---:|---:|---:|
| `scan_list` | 434.1 | 383.6 (381.3–386.5) | 1.13× | 1.12× | 1.00× |
| `scan_iterator` | 461.6 | 412.1 (408.0–418.7) | 1.12× | 1.11× | 1.06× |
| `scan_reverse` | 448.6 | 428.8 (425.0–432.8) | 1.05× | 1.03× | 1.00× |
| `scan_large` | 323.0 | 322.9 (319.8–323.8) | 1.00× | 0.99× | 1.00× |

The source and package builds had identical `.text` sections for each
version. The benchmark's machine code grew by 160 bytes. The revised
integer scan has separate forward and reverse loops and no call to
`_scan_step`. Both versions collect the finite iterator before stepping.
The small difference for reverse scans cannot be attributed to removing
a forward pass.

### Control loop decision

Keep the native schedulers. The default loops stay rolled, and the
measured scan gains came from allocation, traversal and callback inlining.
The remaining differences do not justify maintaining a second scheduler
in inline MLIR.

**Short countdowns.** The original `while_loop` computed one extra
arithmetic result in the optimized integer probe and discarded it on
exit. This was speculative arithmetic in a pure workload. The observable
callback count was correct. Moving only the predicate into the loop
condition or forcing the scheduler to inline left the machine code
unchanged. With the predicate in the condition and body error handling
in a local function, the countdown matched all 47 bytes of the direct
loop through its return instruction. The eight-step sample fell from
136.4 to 119.9 µs in the complete source benchmark and from 132.6 to
110.9 µs in a separate executable containing six countdown and counted
loop cases. Both comparisons used the preceding forward-scan revision
as their baseline.

**Iterator collection.** The optimized List and iterator cases call the
same scan function after constructing the input. In a smaller executable,
collecting the range with `collect_list` and checksumming it took 0.99×
the time of the handwritten equivalent in both import modes. In that
executable, before changing the countdown, scanning the iterator took
1.01–1.02× the native time. In the full benchmark the ratio moved from
1.06–1.08× to 0.92–0.93× when only the countdown implementation changed.
There is no consistent iterator penalty to address by changing scan
semantics. All pulls still finish before any step.

**Combined results.** The comparison below starts at `77b4547` and
includes the changes to `scan` and `while_loop`. These experiments
ran on December 21, 2026 on a High RAM Colab CPU (AMD EPYC 7B12,
Linux x86-64) with Mojo 1.3.0 `421b1046`, `-O3 -j 2 --Werror`.
Each comparison used 15 shuffled rounds on one pinned CPU, one binary
at a time, without concurrent compilation. The [original benchmark](#control-loop-timings)
defines the sample sizes and checksum checks. Times are medians of run
medians in µs per sample. Speedups divide the original time by the
revised time. The final columns compare each revised client with its
handwritten reference.

| Case | Source before | Source after | Source speedup | Package speedup | Source / native | Package / native |
|---|---:|---:|---:|---:|---:|---:|
| `while_8` | 134.5 | 125.4 | 1.07× | 1.09× | 1.13× | 1.13× |
| `while_large` | 245.4 | 242.0 | 1.01× | 1.00× | 1.00× | 1.02× |
| `fori_8` | 110.0 | 134.8 | 0.82× | 0.80× | 1.23× | 1.26× |
| `fori_large` | 242.5 | 242.6 | 1.00× | 0.99× | 1.00× | 1.01× |
| `fori_static_8` | 111.2 | 136.0 | 0.82× | 0.68× | 1.16× | 1.28× |
| `scan_8` | 2387.7 | 633.0 | 3.77× | 3.77× | 0.99× | 0.99× |
| `scan_large` | 535.8 | 319.2 | 1.68× | 1.64× | 1.00× | 1.00× |
| `scan_full_8` | 2684.6 | 577.7 | 4.65× | 4.66× | 0.95× | 0.95× |
| `scan_list` | 772.8 | 424.3 | 1.82× | 1.81× | 1.00× | 1.00× |
| `scan_reverse` | 772.5 | 487.6 | 1.58× | 1.57× | 1.03× | 1.04× |
| `scan_iterator` | 771.5 | 393.1 | 1.96× | 1.99× | 0.92× | 0.93× |

Both short rolled counted loops slowed down in the full executable.
The instructions in every counted client through its return were
byte-identical across all three revisions. In the six-case executable
the dynamic eight-step library loop went the other way, from 151.7 to
109.3 µs in the source build. Short-loop timings remain sensitive to
the surrounding executable.

The complete benchmark's `.text` grew from 72,629 to 72,677 bytes.
Source and package imports produced identical code at each revision
when compiled from the same client path. Four serial cold builds per
configuration used a fresh `MODULAR_CACHE_DIR` each time and rotated the
build order. Median client build time rose from 5.285 to 5.435 seconds
from source and from 5.030 to 5.235 seconds against a precompiled
package, excluding package creation.

## Compile-time cost

Compile time is a cost users pay on every cold build, so it is measured like run
time, from an empty cache ([measuring compile time](../contributing/benchmarks.md#measuring-compile-time)).
Small algebra and effects programs build in 3–6 seconds cold on Linux x86-64,
and each additional transformer layer adds about a tenth of a second.

What makes Mojo 1.1 compile slowly is the type-level program, not code
generation:

- associated types that reach through chains of other structs' aliases,
  conditional types, or `TypeList` tabulate/filter pipelines can take minutes to
  verify, especially when a precompiled package is imported, because the import
  verifies conformances symbolically with unknown parameters;
- a warm compile cache hides this completely, so every measurement uses an empty
  `MODULAR_CACHE_DIR`.

The library therefore keeps associated types to a struct's own parameters and
their immediate members, puts behavior in method bodies, and uses one concrete
struct per operation (see [algebra](algebra.md#why-the-core-is-shaped-this-way)).
A client using `partial` builds cold in about 3 seconds from source or from the
precompiled package.

### Mojo 1.2 boundary prototype

The isolated [boundary prototype](https://github.com/Spellbound-Mojo/fp_mojo/blob/fe511cb/docs/content/architecture/mojo12-redesign.md) was compared with the
API under development on October 25, 2026 using Mojo 1.2.0 (2016d0cd), Linux
x86-64 and an AMD EPYC 9V74 host. The container had a four-CPU quota and 16 GiB
of memory. Builds ran serially, at O3 with one compiler thread, `--Werror` and
a separate empty Mojo cache per build. No other qualification builds ran
during measurement.

Each API compiled and executed three equivalent programs three times. The
order alternated by round: current/prototype, prototype/current,
current/prototype. These source-import measurements include compilation and
linking; package-import build cost and large programs were not measured.

| Client | Current median seconds (range) | Prototype median seconds (range) | Median peak RSS, current / prototype |
|---|---|---|---|
| Ordinary chain and capture | 5.11 (4.96–5.59) | 4.64 (4.50–4.85) | 250.1 / 255.9 MiB |
| Typed errors | 4.98 (4.97–5.02) | 4.54 (4.45–4.90) | 240.7 / 245.3 MiB |
| Generic forwarding | 4.61 (4.53–4.80) | 4.33 (4.17–4.43) | 242.1 / 228.7 MiB |

All 18 builds and executions passed, with clean audits and unchanged inputs.
These small samples show no compilation-time increase for these clients; they
do not establish a general speedup or a runtime performance claim.

The programs are under `experiments/mojo12-boundary/baseline/` and `clients/`.
Reports are `.cache/mojo12-architecture/measure-{baseline,prototype}-{1,2,3}/report.json`.
After creating the prototype overlay, reproduce one pair of rounds with the
canonical measurement tool, using fresh output paths:

```sh
pixi run measure-compilation \
  experiments/mojo12-boundary/baseline/ordinary.mojo \
  experiments/mojo12-boundary/baseline/raising.mojo \
  experiments/mojo12-boundary/baseline/generic_forwarding.mojo \
  --include src --level 3 --threads 1 \
  --output .cache/mojo12-architecture/measure-baseline-1
pixi run measure-compilation \
  experiments/mojo12-boundary/clients/ordinary.mojo \
  experiments/mojo12-boundary/clients/raising.mojo \
  experiments/mojo12-boundary/clients/generic_forwarding.mojo \
  --include .cache/mojo12-architecture/review/library --level 3 --threads 1 \
  --output .cache/mojo12-architecture/measure-prototype-1
```

## Mojo 1.2 API-quality passes

The contract metadata, Result generator policy and native collection adapter
passes were compared at `1d90a02` and `09f1664` on October 26, 2026. The baseline
source copy was checked byte-for-byte against all 99 tracked Mojo files at its
commit. Both versions used Mojo 1.2.0 (2016d0cd), Linux x86-64, the same
four-CPU/16-GiB container and source imports. No other compiler jobs ran during
measurement.

Each case ran twice per version, in baseline/current then current/baseline
order. Every invocation used a separate empty Mojo cache, O3, two compiler
threads, `--Werror`, a 180-second timeout and a 4-GiB sampled process-tree RSS
limit. Successful examples also executed; rejection clients never executed.
The table gives observed ranges, not confidence intervals or speedup claims.

| Client | Before, seconds | After, seconds | After native-timer peak RSS, MiB |
|---|---:|---:|---:|
| Selected workflow | 7.42–7.69 | 7.47–8.70 | 299.2–311.0 |
| Reusable Capture context | 2.98–3.40 | 3.44–3.48 | 232.4–240.9 |
| Dictionary values | 4.43–4.86 | 4.27–5.15 | 247.7–262.4 |
| Reject consuming filter predicate | 0.53–0.59 | 0.49–0.63 | 119.8–120.7 |
| Reject wrong n-ary callback arity | 0.81–1.15 | 0.83–0.90 | 123.0–123.5 |
| Reject consuming callback for mutable Capture | 0.18–0.22 | 0.17–0.18 | 102.1–103.2 |

All 24 invocations passed with clean audits and unchanged inputs. The selected
negative clients use ordinary calls without callback-type hints. They do not
qualify the invalid legacy calls described in the
[diagnostic audit](native-boundaries.md#current-api-quality-audit).
The observed valid-build range remains approximately 3–9 seconds for these
examples; the sample is too small to establish unchanged compile cost, a
general regression or an improvement. Package imports and larger applications
were not measured in this comparison.

Reports are `.cache/quality/cold-{baseline,current}-{1,2}/report.json`.
Reproduce the current cases with a fresh output directory:

```sh
pixi run measure-compilation \
  docs/examples/selected_workflow.mojo \
  docs/examples/capture_context.mojo \
  docs/examples/dictionary_values.mojo \
  tests/compile_fail/context_filter_owned.mojo \
  tests/compile_fail/context_native_nary_arity.mojo \
  tests/compile_fail/capture_m_convention.mojo \
  --include src --level 3 --threads 2 \
  --output .cache/quality/cold-current-recheck
```

## Mojo 1.2 Capture qualification

The Capture signature change in `51e0ef4` was compared with `3bf6041` on
October 26, 2026, using Mojo 1.2.0 (2016d0cd), Linux x86-64 and an AMD EPYC
9V74 host. Each compilation used a fresh Mojo cache, two compiler threads,
`--Werror`, a 180-second timeout and a 4-GiB sampled process-tree RSS limit.
Builds ran serially without other Mojo jobs. These are single observations
per client and route, not medians or evidence of a general speedup.

| Client and import route | Before, seconds | After, seconds | After peak RSS, MiB |
|---|---:|---:|---:|
| Capture tutorial, source | 4.15 | 3.77 | 256.7 |
| Selected workflow, source | 7.63 | 7.33 | 306.8 |
| Capture tutorial, precompiled | 3.84 | 4.31 | 256.1 |
| Selected workflow, precompiled | 5.59 | 6.37 | 327.8 |

The new stored-pointer convention and ownership clients also passed through
source and precompiled imports at O0 and O3. Those eight cold builds took
4.05–11.16 seconds and 271.2–437.8 MiB native-timer peak RSS. The maximum
sampled process-tree RSS was 448.6 MiB; it is a separate measurement from the
native timer. All sixteen builds executed successfully with unchanged input
and library hashes.

The generated Capture module grew from 156,455 to 390,299 bytes and from 218
to 551 `run` declarations, including private argument-bundle methods. The
Context module remained byte-identical. The finite signatures come from one
shared descriptor; they retain the explicit two-positional-operand limit.
The measured clients remain within the verification budget. These results do
not justify weakening ownership or error admission to reduce the overload count.

Reports are under `.cache/roadmap/resource-accounting/qualification/`, in
`{baseline,current}-{source,package}-O3` and `native-{source,package}-O{0,3}`.
The compiler, target, commands, client hashes, library hashes and cache policy
are recorded in each report. Reproduce a current client with:

```sh
pixi run measure-compilation tests/runtime/test_capture_native_abi_register.mojo \
  --include src --level 0 --threads 2
```

Independent source and precompiled installations also passed sixteen clients:
the Capture tutorial, selected workflow, stored stateful pointers and move-only
Capture ownership, each at O0 and O3 through both delivery formats. Compilation
used copied artifacts and an empty working directory outside the checkout;
executables then checked their assertions or reviewed tutorial output.
The install report is `qualification/install/report.json` under the same
workspace folder. This establishes those Linux host clients, not macOS or GPU
qualification, and does not publish a release.

## SIMD

One algorithm serves scalar, SIMD and non-numeric operations: `fold_left` over
SIMD vectors with vector addition returns a vector accumulator. Lanes are never
reduced horizontally unless the callback does it explicitly, and a SIMD mask is
never collapsed into a branch decision. A combinator adds no host-only
allocation, logging, reflection, exceptions or runtime dispatch to a
specialization that passes through it.
