# Deriving operations from smaller contracts

## Inventory and implementation plan

Passes 233–248 start at `2e01269`. There are 181 top-level trait
declarations in the Mojo sources under `src`. Effects has 49,
algebra 25, callables 22, iteration 21 and arrays 19. Count an
inherited operation once at its implementation. A native overload
that only changes the argument convention has a different cost
from a second loop, validation policy or storage strategy.

The [traversal work](compositional-traversal.md) gives ordered
consumers one driver. The [fold work](composable-folds.md) gives
borrowed summaries one lifecycle. The next target is the amount
of code needed to supply one more summary, family or transformer.

### Constraints

* Keep one consuming traversal with a pre-pull demand check.
  A fold borrows an item. A monoid consumes two values. Only a
  component needing an owned operand may make a copy.
* The filtering families that keep the same carrier can implement
  selection through an Optional projection. A filter-only family
  must remain usable. A deferred family can change carrier types.
* For a layer over a base effect, preserve native carrier admission,
  precise origins, construction versus execution errors, recovery
  order, laziness and branch choice. Forwarding cannot grant a
  capability to a layer that lacks the representation it needs.
* Preserve shared, mutable and consuming invocation. Keep stream
  resumability, independent indexed reads and parallel regrouping
  explicit. Leave scheduling, masking, cleanup and GPU work with
  their existing execution owners.
* Check each proposed default against a client outside the library.
  Reject a derivation if it needs a new copy, an intermediate
  collection, weaker diagnostics or stronger client constraints.

### Passes

| Pass | Change and acceptance test |
|---|---|
| 233 | Trace consumers of every candidate. Identify which trait owns each requirement and where a public declaration changes. |
| 234 | Freeze Linux package, optimized clients and an independent Box implementation. Record the existing client obligations. |
| 235 | Default demand at the common accumulator parent. Verify stopping, empty sources, mixed live products and exhaustive effects. |
| 236 | Derive compatible borrowed leaves from the owned policies. Check noncopyable counting, exact copy counts, and raising monoids. |
| 237 | Share same-carrier filtering. Check empty Optional, mutable predicates, invalid carriers, ownership and dictionary order. |
| 238 | Trace convenience operations to their primitive. Remove repeated selection or reduction rules without changing native callback receivers. |
| 239 | Remove the empty computation parent. Verify external Reader, State and Writer actions, including incompatible origins. |
| 240 | Move identical transport and choice forwarding into the existing nested layer abstraction. Test deferred branches and value lifetimes. |
| 241 | Share nested map and traversal dispatch. Check inner absence, first error, exhaustive parallel evaluation and the lazy right operand. |
| 242 | Reuse lifted concurrent operations and clock rules where admission agrees. Retain temporal and context-specific restrictions. |
| 243 | Share writer capability forwarding. Check Tell alone, Listen and Censor, including log order and raising callbacks. |
| 244 | Review the lifting hierarchy by actual operations used. Keep independent proofs where a narrower consumer needs them. |
| 245 | Investigate deriving more algebra from pure and bind. Check eager, deferred, accumulating and one-shot alternatives. |
| 246 | Exercise small independent implementations using only public imports. Count required methods and associated declarations. |
| 247 | Remove obsolete machinery. Compare client sizes, allocation traces, compilation and paired runtimes against 234. |
| 248 | Verify one integrated revision on Linux, Apple silicon with Metal, and a High-RAM T4. Record test counts, limitations and cleanup. |

### Ownership map

| Requirement | Owner and consumers |
|---|---|
| Demand | `_LiveAccumulator` is shared by `Fold`, `_Accumulate` and direct loop policies. A control flow break, settled search or limit can override exhaustion. |
| Selection | `_CollectionFilter` already handles Deque, LinkedList, Dict and StringDict. List and Optional repeat its `_Select` projection. |
| Family identity | `_FamilyCarrier` provides Family and Value. Its empty child `_Computation` serves ReaderAction, StateAction and the internal writer carrier. |
| Nested effects | OptionalT and ResultT declare the same 13 method names. Their `_NestedLayer` already identifies the inner algebra and accumulator. The two error channels have different owners. |
| Lifted operations | LiftTemporal forwards eight operations to LiftConcurrent. LiftListen and LiftCensor reuse LiftTell. Test sharing declarations while retaining their current execution paths. |

## Pass 234 baseline

Mojo 1.3.0 on Linux precompiled `src/fp` into 8,414,385 bytes.
Three fresh cache directories gave 16.38, 16.26 and 16.40 seconds.
The [nine existing clients](composable-folds.md#pass-232-verification-on-eca5867)
were built at O3 with warnings as errors and two build threads.
Keep the baseline binaries for alternating paired measurements.

An external Box supplied three associated declarations and one
method for Functor, six and three for Applicative, and eight and
four for Monad. These counts include forwarding declarations.
Eight clients covering these families, custom capabilities, filters
and summaries passed all 32 source and package runs at O0 and O3.

## Accumulation and selection

### Pass 235

`_LiveAccumulator.live` now defaults to continued demand. Nine
trivial overrides and the duplicate default on `Fold` disappeared.
The exhaustive layer inherits that default while its inner policy
still decides which result to retain. The existing public method
remains callable, including through a generic Fold constraint.
The initial 18 runs covered limits, independent stopping, custom
consumers, traversal through layers and ownership at O0 and O3.

### Passes 236–238

`_Accumulated` supplies a borrowed operand to a stateless owned
accumulator using a compile-time projection. Counting projects
`True`, even for a `False` element. Monoidal combination copies
just the operand it consumes. A limited sum paired with a count
copied two of three inputs. A raising step copied the failing
operand once and preserved its Int error.

The six native filtering families share `_CollectionFilter` below
the concrete families. They obtain the output container for
`filter_map` by asking their existing map rule about the present
payload type. The signature probe has no runtime storage. Each
family keeps its own input admission and construction. For example,
a dictionary keeps its hash builder and Optional can skip a
one-shot mapper. Both List and Optional still require their
original carrier for predicate filtering.

The audit also confirmed that `contains` already uses existential
search, `count_where` filters the counting consumer, and `sum_by`
and `fold_map` share projection into a monoid. The Optional form
uses `_Keep` on the same accumulator. Keeping the two entry checks
retains the operation-specific error diagnostics.

## Effect families

### Passes 239–240

Reader and State actions and the internal writer type now inherit
`_FamilyCarrier` directly. Native IO already did so. All 16 external
and origin-focused runs passed.

OptionalT and ResultT now inherit listening, scope and carrier
transport from `_NestedLayer`. This allowed deletion of the
intermediate transport struct. Both select the same branch
compatibility rule and delegate branch construction to their
actual base. Mojo 1.3 rejected an inherited override of the
eager Applicative default for branch joining. The concrete
overrides preserve deferred bases with different branch types.
All 24 focused source runs passed, including construction errors,
borrowed environments and owned logs.

### Pass 241

`_NestedLayer` now defines map, pure and lift. The concrete injection
type remains part of a deferred base's carrier. Both layers derive
the wrapper from the inner family's Pure type. The parallel adapter
projects map and pure through Applicative and uses the refinement
only for layer-specific metadata. Calling the methods directly
through both native witnesses made overload resolution ambiguous.

The sequential loop already invokes the base with the layer's
accumulation policy. Applicative supplies a default there too.
Keep the concrete one-line calls. The parallel route wraps the
policy in `_Exhaustive`. All 24 focused runs and eight parallel
layer runs passed across the two async profiles, including the
independent audit.

### Passes 242–244

`LiftConcurrent` and `LiftTemporal` inherit one set of cell
operations. A shared lifted clock can sleep only when its base
supports Temporal. Timing and Temporal retain their own admission
rules. Both delegate readings and timing to that clock.

`LiftListen` and `LiftCensor` use the same observation operation
and delegate writes to `LiftTell`. This keeps a tell-only base
usable without an observation capability. All 18 writer runs passed.

A local scope needs one representation-specific decision before
the callback is known. Reader checks both environment origins,
State checks the action result, Writer checks the stored pair,
and the two nested families check the base carrier. Once admitted,
`LiftLocal` sends `_LocalOp` through the same transport as other
carrier operations. Deriving the result and error there removes
`_LocalLifting` and four forwarding methods. All 22 focused scope
runs passed at O0 and O3.

## Smaller external monads

### Passes 245–246

An eager bind usually returns the callback's carrier and propagates
its native error. `Monad` now supplies `Bound[V, F] = F.Out` and
`BindError[V, F] = F.Error`. Identity, Optional, List and Result
inherit both. Ior inherits the carrier and still accounts for
semigroup errors. A deferred family can override both types.

The independent Box now supplies six associated declarations and
four methods for Monad. Adding bind to its Applicative implementation
requires just the method. An external test binds `Box[Int]` first
to a nonraising step, then to a step returning `Box[String]` that
can raise an Int. Both the new carrier and the exact error are
checked at compile time. The negative input raises the original
value.

Keep `map` independently definable. In an optimized client,
`flat_map` with a callback that doubled and injected its input
agreed with ordinary Box mapping. The external family's map error
injection raised 702 on the same input while the derived operation
returned six. Replacing the family's map would lose that effect.

## Pass 247 measurements

Compared with the Pass 234 baseline, the library lost 355 source
lines across 19 files. The number of top-level traits stayed at
181. Two private parents disappeared and two private traits now
hold the shared operations for concurrency and writer observation.
Counting four-space-indented declarations under `src` gives 36
fewer `def` lines and 56 fewer `comptime` declarations. These are
source counts. They include private helpers and overrides.

| Linux measurement | Before | After |
|---|---:|---:|
| Precompiled package, bytes | 8,414,385 | 8,408,551 |
| Median of three fresh precompilations | 16.38 s | 16.74 s |
| Nine sequential O3 client builds, total | 15.36 s | 15.73 s |
| External Box Monad associated declarations | 8 | 6 |
| External Box Monad methods | 4 | 4 |

All 32 external client runs passed again. All nine optimized
clients had byte-identical `.text` sections across revisions.
Alternating old and new binaries on one pinned CPU gave the
following median ratios over 12 pairs. Each run discarded the
warmup and used the median of five measurements. The two List
clients used 100,000 inputs and the others used one million.

| Operation | New time / old time |
|---|---:|
| Count with a predicate | 1.00177 |
| Maximum by key | 0.99985 |
| List effectful fold | 1.00096 |
| List effectful existential search | 1.00175 |
| Combined searches | 1.00018 |

The change reduced the implementation work for a family. These
measurements show no runtime speedup. The small compilation sample
also gives no evidence of a build time improvement.

The [earlier allocation checks](composable-folds.md#final-measurements_1)
matched exactly across both builds. At one million inputs the
partition and Optional folds allocated nothing. Grouping over 997
keys still used 55 allocations and 302,176 requested bytes compared
with 52 and 194,768 for the manual loop. All frees matched. Over
40 warmed pairs, grouping took 4.901 ms against 4.241 ms for the
manual loop. The shared traits leave that overhead in place.

### Pass 247a diagnostic correction

On `239cffe`, the full rejection suite found that a list-valued
`filter_map` callback could report a traversal accumulator mismatch.
Mojo can instantiate the accumulator before a separate validation
call. Each native entry now asserts the same
`OptionalFamily.CarrierCompatible` predicate directly and uses a
shared error message. The original invalid program again reports
`filter_map: Optional result required` at O0 and O3. Its expected
diagnostic is unchanged. The correction brings the final source
reduction to 354 lines and 37 fewer indented method declarations.

## Pass 248 verification on `3e794da`

An interim async run passed its 52 individual checks but failed
the input audit because API generation rewrote two files while it
ran. The first integrated run also exposed the validation order
issue described above. We stopped the local runs, corrected the
diagnostic and repeated verification on a fixed revision, including
a fresh Mac build. Both temporary Mac build directories were
removed.

### Linux

* All six main reports matched the same 4,781 inputs. The native
  package smoke test, all 1,170 suite checks and 2,961 expected
  rejections passed. All 121 tooling tests passed.
* Across source and package imports at O0 and O3, 69 invalid
  programs covering bind, filtering, environment scopes and writer
  capabilities gave the expected diagnostics in all 276 runs.
  Ten invalid fold clients passed the same four checks each.
* Both async profiles were exercised. The async matrix passed
  96 checks and the independent audit. The documentation
  examples passed 592 checks per profile. The strict site build,
  API data and generated overload checks passed. The 570 exported
  names are unchanged.
* All 33 selected O3 package clients ran with Python access denied.
  After the diagnostic fix, direct precompilation produced
  8,409,325 bytes. A fresh build of all nine benchmark clients
  again matched the baseline `.text` sections byte for byte.

### Device checks

The test drivers use Python. The compiled applications ran without
it. All 304 files in the Mac source archive and the T4 environment
files matched the tested revision.

* Linux emitted Metal IR for nine programs, built 36 SM 75
  executables and ran four NuMax host cases with Python blocked.
* On an M2 Max, 26 host and nine Metal clients passed against
  source and precompiled packages at O0 and O3. All 140 passed
  again with Python access denied.
* The High-RAM Tesla T4 ran all 36 executables twice, including an
  isolated run without Python. The Python-dependent negative control
  failed as expected on both platforms. The T4 session was released
  and its absence verified.

### Verification records

SHA-256 digests identify the local reports for this revision.

| Report | SHA-256 |
|---|---|
| `linux/build/report.json` | `0de5a367e46c09b58114e57b03546edb3688847c618138c1503e3d52d5dbe474` |
| `linux/suite/report.json` | `08c257540650414426944a81fa5784e5218e475f80d5915cbeed1d4dc544295f` |
| `linux/reject/report.json` | `335ced69eddf053256bcb293cbdb4145d3f782cb28a2650e17e16d546cf04a7b` |
| `linux/example/report.json` | `2b2a3eadf1dc7487be4323a4e39282132c5318c9b24152b4a7a8777a853e2fcf` |
| `linux/example-ct/report.json` | `e5bfc1585d0aeff38a3804f232aae2563657fe3d7eb619af8dc95f2e86a952f1` |
| `linux/async/report.json` | `1e28c40c6a6e26800d96b20e9839191364452d62d555082673bb9c63c0a717e7` |
| `linux/tooling.log` | `c219e823d8a5a9a9b4fb9c39998048742bf462c5220486100caabb995a1a4f05` |
| `linux/native.log` | `9e9e6dfce43294c0b3babdd9b309afa6f7d6fcf246d67699db748aa3d73156db` |
| `linux/site.log` | `b0c03eddf5bd7d5e183027af6f8e0d002dc3dac2087d7a42ec1246fda858a1b7` |
| `linux/focus.log` | `65b49fa77be3cc6e4f74f8914dd11a0b35080e958638144a01364d89e509b383` |
| `linux/api.log` | `5bce15994c93bd78e151ded3f20325ac9567edeed35f46f5aad48d4ec20f7e32` |
| `apple.log` | `62544c85cf6d042eee4461bf89f2e6e847b06bd54334496ad02abb102846a3e9` |
| `verified/tasks` | `dec2c90c469e7fe67a38d1627405a4783dcc5bf7afd6ef9f64536efc8e0616a8` |
| `mac.log` | `6e022fc9f2e4bc343fa11e60769d107a1f905676b077e54651656f6524f2683b` |
| `mac-restricted.log` | `df5f5e4f2196d90052a6c796e3149e79bda6e507b389bc76734303f8444ed32f` |
| `final/run-result.log` | `fccc555f24b93d94cf8d2e716133b1fba8e675aaf59cf71adf7e7739664e340d` |
| `final/native-result.log` | `56a39cf11b5547bee09b04db4ea6891e6b25fbec33132a2406ec11d713df68d8` |
| `linux/extra-results` | `1858625fef9f816e0dba894aa28d56e7f3f2575a50a02abdc33565e2fbfb0b90` |
| `text-check` | `f721b7198f8964a06488a46f512095ae3e16e0ae782eef4bb47973fafbd054a4` |
| `Pass 247 timings` | `0e31df951c3a23cb5d529b63ab447f3082b7b988a21273ec2b175b08c9d15de5` |
| `Pass 247 allocations` | `8d14442a0b929826abd7a99c608832c1b109083ac94fd7b0b4a23af90fcf82c3` |
