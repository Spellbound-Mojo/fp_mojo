# Composable folds

## Contract

Build on [ordered traversal](compositional-traversal.md) at `fd8e37f`.
A stream is consumed once at its current position. Each live consumer
borrows the same element for one step. Only the traversal owns that
element. A consumer may own a move-only state and return a different
result type. Keeping an input beyond its step requires an explicit copy
or an independently owned projection. Existing consuming terminals
retain their ability to move an input into their result.

A fold starts before its first input and finishes once after successful
exhaustion or early termination, including on an empty input. Product
initialization, each step and finalization run left to right. A failure
skips every later operation including finalization. Native destruction
cleans up pending owners. Errors must be identical or `Never` on either
side. A callback's `StopIteration` is an error. Only advancement can
report exhaustion. Demand is a pure observation of state. A settled
component stays settled. No further item is needed when both settle.

Pairing returns a native pair. Nesting preserves grouping. For example,
on `[2, -4, 5, 8]` an existential negative test stops at -4 and a
universal even test stops at 5. The stream never pulls 8. This requires
independent demand, which a product of monoids alone cannot express.
`ProductMonoid` remains the owner of componentwise monoid combination.
These are ordered host operations. No device placement, parallel
reassociation, Python runtime or implicit transfer is introduced.

## Implementation plan

| Pass | Change and acceptance check |
|---|---|
| 189 | Record search, branch, ownership, compilation and allocation baselines. Locate the source and callback boundaries before editing. |
| 190 | Move Boolean and first-present demand below algebra. Reuse them in the pull driver and dependent folds. Keep the import graph acyclic. |
| 191 | Derive ordinary quantification and search from those policies. Test empty, nested Optional, early success, throwing and mutable predicates across native and library calls. |
| 192 | Share selection and accumulation policies. Preserve single predicate evaluation, errors, and first-on-tie extrema. Separate finalization from pulling. |
| 193 | Introduce one consumer contract over existing demand and a single traversal. Check initialization, exact error propagation, empty and partially consumed inputs. |
| 194 | Pair consumers with independent demand, one borrowed value and left-first failure. Verify nested products, exhausted and initially settled children and no excess pulls. |
| 195 | Exercise external consumers with move-only input, state, output, custom finishing, borrowed captures and typed errors. Reject incompatible inputs, origins and errors. |
| 196 | Expose the same driver through Iter and add standard consumers. Check existing overloads, inference, examples and export inventory. |
| 197 | Compare List expansion in lazy Cartesian combination and applicative traversal. Share copying and ordered expansion where contracts agree. Keep inactive branches and producer timing with their existing owners. |
| 198 | Measure carrying settled branches without a singleton List. Preserve per-branch copies, drop order, final capacity and external family dispatch. Reject additional traversal or speculative user calls. |
| 199 | Give operation descriptions sole responsibility for search polarity and selection across generated spellings. Check regeneration, diagnostics and public declarations. |
| 200 | Compare optimized public consumers, allocations, fresh-cache compilation and package size. Qualify the integrated source and package, docs, negative diagnostics and remote hardware. |

## Evidence

### Pass 189

The existing `_consume` and `_pull` drivers own advancement. Plain
predicates cross `_consume_borrowed` to preserve captured writes.
Effectful searches use `_BoolLive` and `_FirstPresent` inside the
family's dependent fold. List bind lifts a settled answer through
`pure` and combines the singleton with the output. A custom family's
lift and bind can have their own effects.

Mojo 1.3.0 on Linux produced an 8,324,667-byte package. Four clients
covering nested Optional, effectful search, captured state and fold
cleanup passed 16 source and package checks at O0 and O3 and 16
Python-denied reruns. The two 100,000-input four-branch workloads from
the preceding plan recorded 1,399,992 allocations and matching frees
for 9,899,982 requested bytes. Single fresh-cache O3 builds took 2.13 s
for the branch client and 1.55 s for a combined any, all and find client.

### Passes 190–192. Share stopping and accumulation

A search now carries its answer directly. For `any` and `all`,
`_BoolLive` tests whether that answer still equals the empty result.
For `find` and `find_map`, `_FirstPresent` waits for the outer Optional.
A match containing an absent Optional still ends the search. The same
tests govern each branch of an effectful search. Plain callbacks keep
their borrowed receiver so writes to captured state remain visible.

Counting uses the same accepted-item accumulator as `count_where`.
Optional monoid combination reuses the conditional accumulator.
Extrema share a strict comparison, keeping the earlier item on ties.
An owned reduction moves its winner and drops the retained key during
finishing. A borrowing consumer copies only when it needs a new winner.

### Passes 193–196. Compose consumers

[The tutorial](../tutorial/iteration.md#get-several-answers-from-one-stream)
shows the standard consumers. A custom [`Fold`](../reference/iteration.md#Fold)
specifies `Input` and `Acc`, initializes in `start` and updates in `step`.
By default it stays live until exhaustion, returns the accumulator
and raises `Never`. Changing `Out` requires a matching `finish`.

Both `fold(source, consumer)` and `Iter.fold(consumer)` delegate to
`_consume`. The product owns its children and pairs their accumulators.
It asks for another element if either child needs one. Only live
children step. This keeps arbitrary nesting on one cursor, with no
temporary input collection. Each child adapts its own native error
because Mojo 1.3 cannot unify two symbolic error types in one
`try` block. Pairing checks both input types and error compatibility
at compile time.

A stored predicate owns its captures. Its mutable receiver preserves
writes under optimization. The default `finish` consumes the receiver
with `var self` so Mojo destroys unused captures even when the result
is just the accumulator. Tests observe cleanup on success and error,
including user-defined move-only inputs, states and results.
Compile-fail fixtures cover mismatched inputs, unrelated errors and
a borrowed capture escaping its origin.

### Passes 197–199. Share List work and operation descriptions

Lazy Cartesian combination and applicative traversal call the same
row expansion. Each caller decides when to ask for the right side.
List bind and dependent folds share the producer cleanup and
accumulation driver. A settled branch appends its answer directly.
The live branch still supplies a List, which combines in order.
A three-branch probe with only the middle branch live matched the
earlier copy, callback and destruction traces on success and failure
at O0 and O3. Successful output retained capacity three.

The predicate descriptions now determine stopping polarity and
generate the callback signatures for plain and composed searches.
The first qualification caught two stale inventory counts and a
changed primary diagnostic for an invalid monoid. The corrected
fixture checks the overload failure and the violated constraint.

### Pass 200. Measurements

These Linux host measurements compare the source at `fd8e37f` and
`acdd25e` with Mojo 1.3.0 at O3. Each row uses 12 pairs on one pinned
core, alternating the order of the binaries. Each run discards one
warmup and takes the median of five samples. The table gives the
median across runs. Checksums matched.

| Workload | Before | After |
|---|---:|---:|
| `fold_effect`, four active List branches over 100,000 inputs | 9.269 ms | 9.303 ms |
| `any_effect`, two of four branches settled on the first input | 9.503 ms | 6.731 ms |
| Plain `any`, `all` and `find` up to a match in a million-item range | 0.1927 ms | 0.1925 ms |

The partly settled search improved in all 12 pairs. It avoids two
singleton Lists on each of 99,999 subsequent inputs. Across the two
List workloads together, allocation calls fell from 1,399,992 to
1,199,994 and requested bytes from 9,899,982 to 9,699,984. Every
allocation was freed. The plain search allocated nothing. The first
version had slowed that search to 0.229 ms. Carrying the existing
absent state through a miss restored the previous optimized code size
and timing.

For a separate comparison, a hand-written loop and the composed
`(sum() & count()) & (minimum() & maximum())` both processed a million
values mapped by `(x * 17 + 13) % 10007`. After warmup, 40 alternating
pairs had medians of 1.842 ms and 1.881 ms respectively. Both produced
the same checksum without observed heap allocations. These results
describe the measured clients on one machine.

The precompiled package grew from 8,324,667 to 8,359,846 bytes
(0.42%). Single fresh-cache builds took 2.19 s for the branch client,
1.52 s for plain search and 1.69 s for the comparison client. These
single samples do not establish a compile-time trend.

### Verification on `acdd25e`

The Linux package passed the native smoke check and all 1,168 suite
tests. All 2,951 O3 compile-failure fixtures matched their declared
diagnostics. Both audits were clean. All 120 tooling tests passed.
The generated overloads and the API inventory were current.

In a Python-denied environment, 23 focused O3 package clients passed.
An additional nested product used a move-only error and move-only
accumulators. When its right child failed during initialization, a
step or finishing, the error reached the caller and all initialized
values were destroyed exactly once. This probe passed with source
and package imports at O0 and O3.

The integration checks covered eight native MAX programs and one
NuMax device program. Linux emitted M2 GPU IR for all nine and
cross-compiled 36 SM 75 executables. The NuMax host client also
passed the four Linux configurations with Python denied.

On an M2 Max with macOS 26.6.2, 13 host and nine Metal programs each
ran with source and package imports at O0 and O3. All 88 passed,
then passed again with Python reads denied. The Python-dependent
control failed. The two lists of successful runs matched and the
temporary build directory was removed.

On a High-RAM Colab Tesla T4, all 36 CUDA executables passed after
checksum verification. The same 36 passed in a filesystem without
Python. The control failed on `PyRun_SimpleString`. The session was
released and the session list checked. These hardware runs check
existing integrations. The new ordered folds execute on the host.

The two documentation profiles each passed 592 checks covering 148
examples with source and package imports at O0 and O3. The focused
async run passed all 36 checks and its separate audit. Python
orchestrated testing and documentation. Library execution remains
native.

#### Retained reports

These SHA-256 digests identify the completed reports in the local
`.cache/p200b` directory for `acdd25e`. They exclude the superseded
candidate. The documentation update was checked separately with the
strict site build.

| Evidence | SHA-256 |
|---|---|
| `build/report.json` | `4ce68d33d58004af535479255edf67ad1398eb65c796d54061d2347d61577839` |
| `suite/report.json` | `d60c5a60c020a56342a4d915de3b2ddda5f2dc2bfb3b456f7cc470d9afe3bd0e` |
| `reject/report.json` | `76575774621e4e0e8167ce1a148a6f82a05b80c2bf7d6c5a808d17ff9cc39f18` |
| `example/report.json` | `6a8f11bc5d98ac4997e28148527ef0e2b0742951fe61c4e5c7068de31d15b784` |
| `example-ct/report.json` | `481897eb0972acfcfd8b4cfd993fb4d6dc64bc489072a9d9767153eaa7ea2fb8` |
| `async/report.json` | `e3f97d9721152a3435898e3fe5e84b9f3b26fbf4d0d43e4d5d4b058ed8e190fd` |
| `tooling.log` | `bd3442d2870e11cf008cf758879db7c10786130da902c97bdbfc0c85b46277e8` |
| `site.log` | `9a695408c48237574959e9853c218fb74ae080cd42161296af05fed7ff43fa27` |
| `timing.log` | `79a0d1e5d396ce69148e62fb23f1f4bdec532c8dd7dd9fd4e67efb855a594b51` |
| `mac.log` | `b37cb99074c143b55352918a8eb9d1534036e182e5bdc2f3491f07d07cf2c706` |
| `mac-restricted.log` | `c53e5cc574296fc2389376e0774af33dbcd69bb6ce7551034e0d7fac5ac641dd` |
| `final/run-result.log` | `1d55b2db954e0158151648b8f0aaa4b871aa07cfb7d3d4913b0071f9300a12a0` |
| `final/native-result.log` | `c20996e2181a3624c000a831bfc2fb0030aadbbb076277b2df09e57643157cdb` |

## Transforming consumers

### Contract and owners

Passes 201–216 start at `d61d903`. The public `Fold` describes one ordered
host computation. Its transformations consume their descriptions and
callbacks at construction, without starting a fold or running user code.
A transformation wraps a consumer at one of three points.

| Expression | When the callback runs | Ownership |
|---|---|---|
| `c.map(f)` | Once after successful finishing, even on an empty stream | Pass the owned answer to a once-capable function. |
| `c.contramap(f)` | Once per live step, before the child sees the item | Borrow the input and lend the projected value to the child. |
| `c.filter(p)` | Once per live step, skipping the child on rejection | Borrow the original input for both the test and any accepted step. |

`(a & b).contramap(f).filter(p)` tests first. It computes one projection
per accepted item and shares it between the live children. Putting an
operation on each child requests independent calls. No rewrite may
duplicate, reorder or remove callbacks on an assumption of purity.
A filter affects only its own subtree. A live consumer can therefore
keep requesting input indefinitely even when every item is rejected.

Use the existing `_consume` cursor and `_Component` error boundary.
The wrapper preserves child demand, accumulator and initialization.
Failure immediately skips remaining work. Native errors must agree
unless one side raises `Never`. Origins, owned captures and pending
outputs follow native lifetimes. The existing callable contracts own
receiver selection. `Pipeline.fold` must prepare its source once via
`_fold_source`, including key destruction before dictionary callbacks.

The borrowing contract cannot replace a step that consumes its input.
In particular `fold_map` may move a projected value into a monoid and
`min_by` can return an owned candidate. Share the underlying operations
without copying these values or weakening the callback's signature.
The project keeps a single public consumer trait. Grouping, scans,
parallel regrouping and device dispatch are separate design questions.

### Plan

| Pass | Change | Acceptance |
|---|---|---|
| 201 | Audit traversal, receiver, accumulation and family boundaries. | Identify owners and native differences before changing code. |
| 202 | Characterize composition, ownership and costs. | Freeze release clients, exact callback traces, package size and fresh builds. |
| 203 | Map the final answer. | Run once after successful finish, support different output types and once-only captures. |
| 204 | Project borrowed input. | Share one projection across a pair and preserve move-only projected lifetimes. |
| 205 | Filter a consumer subtree. | Test before projection, skip rejected items and respect sibling demand. |
| 206 | Exercise arbitrary nesting and errors. | Check early stops, cleanup, captured mutations and invalid signatures, origins and errors. |
| 207 | Add a pipeline terminal. | Reuse family source selection and ordinary fold execution. |
| 208 | Evaluate a seed and step constructor. | Require inference, move-only seed, borrowed item and exact errors. |
| 209 | Consolidate counting and conditional accumulation. | Preserve single evaluation and scalar rank behavior. |
| 210 | Share monoidal and mapped reduction policies. | Retain consuming paths for noncopyable projections. |
| 211 | Consolidate extremum decisions. | Preserve strict earlier ties, unordered comparisons and one key per candidate. |
| 212 | Review predicate boundaries. | Check first-match timing and shared and mutable captures. |
| 213 | Share native signature descriptions. | Regenerate deterministically and audit the public inventory. |
| 214 | Remove obsolete forwarding code and reconcile documentation. | Check all usages and native boundaries, including external clients. |
| 215 | Compare optimized code and costs. | Check results, callback multiplicity, allocations, timing and package growth. |
| 216 | Qualify the integrated commit. | Package, rejections, tooling, examples, async checks, Apple and NVIDIA execution. |

### Evidence for transformations

Pass 202 froze the existing ordered search, branching and four-result
comparison clients on Linux with Mojo 1.3.0. A precompiled package
occupied 8,359,846 bytes. Single fresh-cache O3 builds of those three
clients took 1.51, 2.17 and 1.70 seconds respectively. Six external
programs passed all 24 combinations of source and package imports at
O0 and O3, then passed again with Python denied. The product trace
now records both left and right failures at all three lifecycle stages.

Passes 203–206 moved final answers through the existing once-only
receiver. Both input transformations invoke the same mutable borrowing
receiver. Only a product consults child demand separately. Wrapping an
already live fold requires no extra demand check. Mojo 1.3 reserves a
default method's type parameter names in implementing structs, so
these methods use fold-specific names to avoid common collisions.

Tests verify one projection per accepted input, no callbacks after a
child settles, move-only temporary destruction, and errors in all
phases. Five clients passed 20 source and package runs and 20
Python-denied reruns. Four invalid programs cover aliased mutable
captures, mismatched input and result types and incompatible errors.
An initial test invocation lacked the compiler's standard library path.
With the pinned environment restored, all 16 rejections matched the
expected diagnostics at O0 and O3.

Pass 207 adds `Pipeline.fold`. List, Dict and StringDict clients
verified the shared terminal. A dictionary with tracked keys and
move-only values released every key before the first predicate and
destroyed all three values even though one consumer stopped at two.

Pass 208 evaluates a lightweight constructor. A private client stored
the moved seed in an Optional and the native step in the existing
callable cell. The step signature `def(var A, T) raises E -> A`
inferred the borrowed item and preserved `Never` for pure functions.
Tests at O0 and O3 covered a move-only seed and items, a stateful
capture, a projection from String to Int, and a step throwing Int.
This representation needs no extra public callable trait. A consuming
binary step has different ownership and remains with `fold_left`.

Pass 208b makes [`accumulating`](../reference/iteration.md#accumulating)
public. The step's native signature is a bound on the stored function
itself. Direct storage passed the same ownership checks, so the consumer
needs an Optional only for the seed that moves out during `start`.

Passes 209–214 derived the consuming count from its consumer and
`count_where` from a filtered count. Both still use the same integer
update as the scalar lane of mask ranking. Owned repeatable predicates
for `any` and `all` run through the corresponding consumer. A shared
native predicate keeps its original borrowed receiver and the existing
capture-write boundary. `find` still moves the selected item.

Mapped accumulation now asks the policy for its initial state unless
the caller supplies prepared storage. For instance, a dictionary can
retain its hash builder and a List can reserve exact space. Monoidal
consumers share `_Combine` with ordinary projections. Only the borrowing
consumer copies its right operand. Both extrema use a strict comparison
of borrowed keys. A plain winner needs no second stored copy as a key.
Signed zero, unordered inputs and move-only projected keys exercise
the distinct storage paths.

Native fold methods and predicate consumers draw their signatures from
one description of a stored callback. The generated methods only
adapt signatures. The operation owners handle validation and invocation.
Stopping policies now come directly from the iteration layer. This
removes their previous forwarding through algebra and effect helpers.

### Pass 215 measurements

Linux, Mojo 1.3.0, O3, comparing `d61d903` with `1c1675e`. The two
binaries alternated on one pinned core for 12 pairs with no active
Mojo compiler. Each run dropped one warmup and took the median of
five samples. The table reports the median of those runs.

| Existing client | Before | After |
|---|---:|---:|
| Conditional count of a million integers | 0.741 ms | 0.739 ms |
| Largest projected key over a million integers | 0.902 ms | 0.902 ms |
| Four active List branches, 100,000 inputs | 9.163 ms | 9.154 ms |
| Two settled List branches, 100,000 inputs | 6.630 ms | 6.598 ms |
| Plain any, all and find up to a match | 0.1903 ms | 0.1903 ms |

All checksums matched. Optimized text size was unchanged for each
existing client. The combined List workloads still requested 9,699,984
bytes in 1,199,994 allocations with matching frees. These differences
in timing are small enough to treat as unchanged.

Two further comparisons used 40 pairs in alternating order after
warmup. The previous four-result fold took 1.869 ms against a manual
loop at 1.828 ms. A new client counted a million inputs and combined
a filtered, projected sum and count with a final answer transformation.
It accepted `(x * 37 + 5) % 997 < 519` and projected
`(x * 17 + 13) % 10007`. The fold took 1.265 ms against 1.209 ms
for a single manual loop, about 4.6% longer. Both versions returned
the same checksum. Neither comparison showed heap allocations.

The precompiled package grew by 21,589 bytes to 8,381,435 bytes
(0.26%). Single fresh-cache builds took 1.49 s for plain search,
2.09 s for List branching, 1.71 s for the original comparison and
1.65 s for the new one. Single samples cannot establish a trend.

### Pass 216 verification

All 4,773 tracked build and test inputs in the Linux snapshot matched
the working tree at `ade1d93`. This run includes the public seed
constructor and a diagnostic fix from Pass 210b.

The first full rejection run exposed two regressions. The new
accumulation overload hid the callback and monoid error mismatch in
`fold_map` and `collect_fold` behind an assertion. Constraining that overload with
`where _ErrorCompatible[E, K.Error]` restored both diagnostics.
The two original cases and five new invalid fold programs matched
all 28 expectations across source and package imports at O0 and O3.

The Linux precompiled package passed the native smoke test, all
1,169 suite checks and all 2,956 O3 rejection checks. Both audits
were clean. The 121 tooling tests, API and generation checks, and
36 focused async checks with their independent audit passed. Each
of the default and current-thread documentation profiles passed
592 checks covering 148 examples with both import modes at O0 and O3.

With Python denied, 24 focused Linux package clients passed at O3.
Two extra clients passed all eight source and package checks at O0
and O3. One used typed lambdas. The other tracked move-only errors,
outputs and captures through successful finishing and failures on
either side of a pair. Each owner was released exactly once.

The device checks exercise existing MAX and NuMax integrations.
Ordered folds still execute on the host. Python orchestrated the
checks and documentation builds. The library runs natively.

* Linux emitted M2 GPU IR for nine programs and 36 SM 75 executables.
  All four NuMax host runs passed with Python denied.
* On an M2 Max running macOS 26.6.2, 17 host and nine Metal programs
  passed with both import modes at O0 and O3. The same 104 runs
  passed with Python reads denied. The control failed as expected
  and the temporary build directory was removed.
* The first Colab connection dropped during setup. After reconnecting
  to the same High-RAM Tesla T4 and verifying checksums, all 36 CUDA
  executables passed. The same 36 passed in an isolated filesystem
  without Python. The control failed on `PyRun_SimpleString`. The
  session was released and its absence verified.

#### Final measurements

The same direct precompilation of `src/fp` produced 8,388,059 bytes,
up 28,213 bytes (0.34%) from `d61d903`. The five clients measured
in Pass 215 retained their optimized text sizes after the constructor
and diagnostic changes.

Repeating the Pass 215 protocol, all five existing workloads had
median paired time ratios within 0.4% of the starting revision.
These million-input comparisons used 40 alternating pairs after
warmup on one core.

| Workload | Manual loop | Fold |
|---|---:|---:|
| Four standard answers | 1.861 ms | 1.905 ms |
| Filtered sum and count with a final transformation, plus total count | 1.226 ms | 1.281 ms |
| Filtered custom accumulator plus total count | 1.805 ms | 1.884 ms |

The custom step used the same filter and projection as the previous
row. It started at 7 and updated the state with
`(state * 10 + projected) % 10007`. Its fold took about 4.4% longer
than the manual loop. All checksums matched. No heap allocations
were recorded for these three comparisons. These timings describe
the tested clients on one Linux host.

#### Retained reports

The SHA-256 digests below identify the final reports for `ade1d93`.
The local prefixes `linux/` and `hardware/` refer to
`.cache/p201/withseed/.cache/final216/` and `.cache/p216c/`.
Directory entries refer to their `report.json` files. Superseded
runs are excluded. The strict site build was repeated after recording
these results.

| Evidence | SHA-256 |
|---|---|
| `linux/build` | `cf31045a623fbe83af38068ca831ed3ba6fb70ba5fe02e63c36dd140255757dc` |
| `linux/suite` | `863a8dce9f9878555c2ed21b556a23f045320bd8987bf9358ea7e5f61e1c116c` |
| `linux/reject` | `ec7accbd662d9fc7dda4f2cf8598e91eeb48e23f5cee9980783a79e02fb45abf` |
| `linux/example` | `64bc92d87c2aafc703fbbb09f97fcd469e1a3ebee59e52aeba6d72745000d795` |
| `linux/example-ct` | `196587fae45532b0678b70321ae9eaba5e349403b4e4f85d6f538a5d8ec8e00d` |
| `linux/async` | `df506f57fdf0f41dadbe87f637b5566c771d1e7f3b1a19fe3c40589a6ed8c997` |
| `linux/tooling.log` | `baac337f30dd535a3d48ba526c92cd268fe1b95117b791dd45d6b4b687d9b8ed` |
| `linux/site.log` | `1c7fa10951bb124e3ba1a0485f7c04058c6d5718b216743792026773f103f369` |
| `linux/native.log` | `39a1bc99918639864265992b1cf64a9ad06f8b0eff6096788633ae8506ea2e76` |
| `linux/extra.log` | `3355ee97a2014b273a0aa4ccd93b7cdf16170511a9ee4d4f5d6e4d278cff0953` |
| `hardware/mac.log` | `add375652f24860b1c69ce462dbc5ef5fd130ab5aae728d49b24d12ce377de87` |
| `hardware/mac-restricted.log` | `3526480a059c648bf5c08185c995906b66913246e4517e61a62c788bba6bd3b0` |
| `hardware/final/run-result.log` | `d9ffbce6e182490f687b3a86ce194bc0f7eca691e66cf769e158834adcd7e45f` |
| `hardware/final/native-result.log` | `6a050e14e3045cfbbb3dde10f9ac0a32096ed7addf77f6df7248d5363cd253e7` |
| `hardware/final-times.log` | `284276a2db867048d87a45ef0a068e3b40838a268c43819c999adad0a1f295bf` |
