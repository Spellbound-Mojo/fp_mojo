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
  native Lists, Arrays and recognized cursors. A lazy map forwards the
  remaining count. A filter, a potentially failing projection or an unknown
  source starts with an empty List. The helper never calls an external
  iterator's `bounds` method.
- A match keeps its frames and pending results in standard `List` storage
  instead of the native stack. That is the price of its depth guarantee; the
  [matching contract](matching.md#execution) gives the measured cost.
- Hot paths in the algebra core avoid `Optional`/`Variant` storage for
  non-trivial types, which Mojo initializes and takes out of line, and use
  untagged `MaybeUninit` slots instead. A checked `Optional.take()` is not
  inlined.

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
exhaustion or early exit. Plain mapping keeps the simpler native pull path.
Borrowed callback steps keep one call boundary around the loop to preserve
writes to captured state.

Eager mapping and filtering keep their stage order. Interleaving two stages
can change captured state, the first error and the order of destruction.
For Array mapping, the native constructor owns destination initialization
and partial cleanup. The owning source cursor stays in place. Moving it in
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
