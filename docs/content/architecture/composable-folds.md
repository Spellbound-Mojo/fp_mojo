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

## Bounding and routing consumers

### Contract and ownership

Passes 217–232 start at `9d9b429`. All operations are descriptions
until a fold runs. Every step borrows its input. The caller retains
the choice of source and the traversal owns advancement. Keep the
single `Fold` trait, the `_consume` driver and the `_Component`
native error boundary. No callback may be assumed pure.

* `c.take(n)` admits at most n steps into c. A nonpositive limit
  starts and finishes the child without asking for an input. The
  child's own stopping rule still applies. A limit inside a filter
  counts accepted items. A limit outside counts tested items.
* `partition(predicate, yes, no)` initializes and finishes like a
  pair. Each live step classifies once and advances only the selected
  child if it is live. Even if one side has settled, the predicate
  must still run to determine whether the other side gets the item.
  The existing `partition(source, predicate, buffer=...)` owns two
  independently pulled iterators. Keep their queues and overflow
  semantics at that boundary.
* `c.filter_map(f)` borrows an item for one projection and lends a
  present payload to c. An absent value skips this step. A present
  nested Optional is still a value. No intermediate List is needed.
* Investigate a custom early exit through the existing `ControlFlow`
  representation. Keep consuming steps available where ownership of
  the input matters. Preserve callback errors, including `StopIteration`.
* Keyed folds require fresh consumers for distinct keys. Check a
  factory representation against native dictionary ownership. Visit
  keys in first-seen order for finishing. A settled group stops
  stepping, while new keys remain possible until exhaustion.
  Bound routing storage by the number of distinct keys plus each
  consumer's own storage. A failed initialization, step, or finish
  stops execution immediately and native destruction releases owners.

### Plan

| Pass | Work and acceptance |
|---|---|
| 217 | Identify traversal, demand, error and routing owners. Define the contracts before changing execution. |
| 218 | Freeze existing clients and measure the source and package baseline. Characterize settled children. |
| 219 | Share the product lifecycle. Preserve the ordinary pair's traces, errors and optimized code. |
| 220 | Limit one subtree. Verify zero demand, filter order and short sources. |
| 221 | Route to one child using the shared pair. Preserve buffered partition and typed callbacks. |
| 222 | Check nested routes, both failure orders, native origins and cleanup. |
| 223 | Generalize the projection owner while preserving existing filter and projection semantics. |
| 224 | Add optional projection. Check exact callback counts and move-only payloads. |
| 225 | Investigate an accumulator returning ControlFlow. Check Break without another pull. |
| 226 | Consolidate compatible search and reduction paths. Preserve consuming callbacks. |
| 227 | Design keyed state creation and first-seen finishing. Define key, state and error lifetimes. |
| 228 | Probe native dictionary storage, inference and cleanup in external clients. |
| 229 | Integrate keyed aggregation only if its ownership and inference checks pass. |
| 230 | Reconcile public declarations, generated signatures, examples and guidance. Remove obsolete machinery. |
| 231 | Compare with existing optimized clients and manual loops. Include storage costs and package size. |
| 232 | Qualify the integrated revision on Linux, Apple silicon and a High-RAM T4. |

### Pass 218 baseline

Mojo 1.3.0 on Linux produced an 8,388,059-byte package by direct
precompilation. The four-result, filtered and custom accumulator
clients had 18,246, 18,490 and 18,810 bytes of optimized text.
Six clients passed 24 source and package runs at O0 and O3 and
all 24 reruns with Python denied. The expanded product trace confirms
that a child settled at initialization still finishes in order without
receiving a step while the other child advances.

### Passes 219–222

The pair constructor checks the common input and error rules. A
classifier adds its error to the same calculation. The native
signature generator recognizes `on_true` and `on_false` as handlers
and retains predicate-first order for a consumer description.
The buffered iterator form still takes its source first.

Both forms of product use the same start, live, step and finish
methods. With an absent classifier both live children receive the
item. A predicate selects at most one. Tests trace both orders of
child failure, classifier failure, exact pulls after settling,
captured writes, move-only owners and the placement of a limit
inside or outside a filter. The original four-result client's
optimized text remained 18,246 bytes.

### Passes 223–225

The projected child compares its input type with the complete
projection result. A matching type passes straight through. For
`filter_map`, one additional Optional layer controls admission and
the child borrows the payload for that step. A nested absence can
therefore be data. The native generator infers both endpoint types
before checking the result. Directly instantiating a wrapper around
a fixed plain function signature lost Mojo 1.3's mutable closure
witness in an external probe. The inferred signature worked at O0
and O3.

An external prototype inferred both payload types of
`ControlFlow[B, A]` from a step taking an owned A and borrowing its
input. It started with `Continue(seed)`, used the existing
`_Continuing` demand rule, and unwrapped a Continue only in a live
step. At O0 and O3 a move-only state reached Break on input three
without requesting a fourth input. A paired count continued to
seven. An empty input retained the seed and a throwing callback
preserved its exact Int error.

This remains an investigation. The general Fold contract already
supports this pattern through `live`. Inferring early exit from the
accumulator type alone would change the meaning of existing jobs
that intentionally store a ControlFlow as ordinary data.

### Passes 226–227

The consuming `last` now uses the same Optional state update as
first-present searches. It marks every element present and leaves
the state live through exhaustion. A final absent Optional remains
an element. The tests also check release of earlier move-only
elements before returning the winner. Borrowing searches keep the
existing receiver boundary for captured writes.

For grouping, test a borrowed key projection and a zero-argument
factory. Invoking the factory on the first occurrence of a key
gives each group its own consumer and state, including move-only
captures. Empty input invokes neither callback. A limit inside
a group restricts that key. A limit outside grouping bounds the
whole input. Apply the key projection once per item, including
items whose group has settled. This is necessary to discover new
keys. Keep the first equal key and finish in insertion order.

Native Dict owns hashing and ordered storage. Its `setdefault`
accepts an owned key and returns a mutable reference to the slot.
An empty Optional can stand for a new group without constructing
a consumer for an existing key. Wrapping a live group in Optional
also allows moving its state out while a step runs. End the slot
borrow before returning the dictionary. Map completed groups with
the dictionary family's existing value transformation. This drains
entries into a result dictionary without storing a list of items.
The state and result tables can coexist during finishing.

### Pass 228 native storage probe

A prototype used one `Dict` with an optional pair of consumer and
accumulator per key. The output map inferred the table's actual
hash builder from `hasher()`. The compile-time string dictionary
builder was incompatible with a runtime Dict.

The initial factory adapter used a shared receiver. An owned
counter advanced correctly at O0 but produced the first seed again
at O3. The existing mutable borrowing adapter already supports
zero-argument factories for lazy sequencing. Its factory call now
admits the native error type via `_RaisingThunk`, including Never.
Using that receiver for both callbacks passed the stateful factory,
move-only destruction, typed failure and inference probes at both
optimization levels. The factory receives no inputs. The adapter
ignores the step's borrowed payload in factory mode.

A named function with a declared result inferred the complete
consumer. A standalone untyped lambda could not infer its result,
and a direct reference to overloaded `count` was ambiguous.
An explicit lambda result such as `lambda () -> type_of(count()): count()`
worked with the same constructor.

Using the raising signature for every factory broke the existing
plain-function sequencing tests. The compiler could not find the
plain closure's witness through a raising signature at either
optimization level. Keeping the two native invocation signatures
separate restored all ten focused sequencing and consumer runs.
All six grouping prototype runs passed with the same implementation.

### Passes 229–231

[`group_by`](../tutorial/iteration.md#compute-a-result-per-key) uses
the approved zero-argument factory. Tests include move-only keys,
inputs, factory captures, states, outputs and errors. Event traces
check first-seen finalization and failure at every stage. Mojo
releases a result dictionary after its last use. On a throwing
finish the existing dictionary map drops the partial result before
the unread entries. The ownership traces check both points.

#### Costs on Linux at `716bf69`

Mojo 1.3.0 at O3, using the Pass 215 protocol on one pinned core
with no competing Mojo compiler. Compared with `9d9b429`, median
paired times for the five original workloads stayed within 0.3%
over 12 pairs. Six existing executables retained their optimized
text sizes. Direct precompilation grew from 8,388,059 to 8,417,607
bytes, an increase of 29,548 bytes (0.35%).

These three one-million-input clients alternated the manual loop
and fold for 40 pairs after warmup. All checksums matched.

| Workload | Manual loop | Fold | Fold allocation calls |
|---|---:|---:|---:|
| Partition, limiting one sum to 250,000 steps | 1.264 ms | 1.309 ms | 0 |
| Optional projection with sum and count | 1.230 ms | 1.185 ms | 0 |
| Sum and count per key over 997 keys | 4.236 ms | 4.880 ms | 55 |

The first two use the Pass 215 predicate. The optional projection
uses the same arithmetic as that pass. Grouping uses
`(x * 37 + 5) % 997`. The reference updates a pair directly via
`Dict.setdefault`. Both compute the sum of the products of each
group's sum and count to check the result.

Writing an initial group into a slot only to take it out again for
the first step cost time. Keeping the new group local until after
that step reduced the fold median from 5.074 ms to 4.880 ms. An
occupied slot is checked before taking its contents. The optimized
fold still took about 15% longer than the manual loop. The two
tables requested 302,176 bytes in total compared with 194,768
bytes in 52 allocations for the manual version. All frees matched.
The byte totals count cumulative allocation requests.

### Pass 232 integration findings

The first full Linux run passed on `716bf69`. An additional O3
client failed during compilation. A plain group factory returned
a limited pair that stored its own classifier. Its inferred function
signature and the generated layout of the nested Optional callback
field disagreed. At O0 the client passed.

The mutable receiver borrows its function exclusively for every
invocation. There is no point at which that field is vacant. Storing
the function directly removed the layout mismatch and retained
captured writes. The regression uses 25,000 inputs and 257 groups,
checks first-seen order and verifies independent limits and routing.
An additional client exercised 257 distinct noncopyable keys with
only seven hash values. All 28 focused source and package runs at
O0 and O3 passed, as did their Python-denied reruns.

#### Group factories that map a final answer

A separate client returned `sum().map(inc).filter(even)` from a
factory, where `inc` was a named native function. This exercises
the owned result mapper `NativeUnary`. It still has an Optional
field and a public accessor borrowing that field's payload.
On Mojo 1.3 the client compiled at O0 and failed at O3 with a
`kgen.call_param` type mismatch. This happened with both source
and package imports, for a plain factory and for one capturing a
counter. The original mapper worked outside the factory. Removing the
filter alone did not fix the factory.

For this client, `sum().map(as_unary(inc)).filter(even)` uses the
existing thin-pointer adapter. Both factory forms passed all eight
source and package runs at O0 and O3 with Python denied on Linux
and all eight on Apple silicon. A user-defined `OnceUnary` also
passed all four Linux runs. Neither option changes when the answer
is transformed. The public callback storage and origin declaration
remain unchanged.

An additional Linux client grouped 50,000 inputs by two successive
keys. Each innermost consumer applied `filter_map`, took two accepted
values and paired a custom `accumulating` step with `count()`. An
outer count saw all 50,000 inputs. All 15 groups matched the
expected order and values in both import modes at O0 and O3.

### Pass 232 verification on `eca5867`

The Linux build, suite, rejection, async and example reports all
matched the same 4,780 inputs. The precompiled package passed the
native smoke test. All 1,170 suite checks and 2,961 O3 rejections
passed with clean audits. The ten focused invalid programs also
matched their expected diagnostics with source and package imports
at O0 and O3. The 121 tooling tests, public API and generated code
checks, strict site build and 36 async checks with their separate
audit passed. The default and current-thread profiles each passed
592 documentation checks. All 25 focused Linux package clients
passed at O3 with Python access blocked.

Ordered folds run on the host. The device checks exercise the
existing MAX and NuMax integrations. The test harness uses Python.
Execution of the compiled clients requires no Python interpreter.

* Linux emitted M2 GPU IR for nine programs and built 36 SM 75
  executables. All four NuMax host runs passed with Python denied.
* The High-RAM Tesla T4 ran all 36 executables. The same 36 ran
  in an isolated filesystem without Python. The negative control
  failed as expected. The session was released and its absence
  verified.
* On an M2 Max, 18 host and nine Metal clients passed with source
  and package imports at O0 and O3. All 108 passed again with
  Python reads denied. The negative control failed as expected.
  After a connection interruption, both the initial and corrected
  runs finished and their temporary directories were removed.

#### Final measurements

Repeating the Pass 231 protocol on `eca5867` gave these medians
over 40 pairs. Each client consumed a million inputs. Every result
matched the hand-written loop.

| Workload | Manual loop | Fold | Fold allocation calls |
|---|---:|---:|---:|
| Partition with one limited sum | 1.264 ms | 0.966 ms | 0 |
| Optional projection with sum and count | 1.229 ms | 1.182 ms | 0 |
| Sum and count per key over 997 keys | 4.243 ms | 4.872 ms | 55 |

The grouped fold took 14.8% longer than the direct dictionary
loop. It requested 302,176 bytes across 55 allocations. The manual
loop requested 194,768 bytes across 52 allocations. Holding the
key count fixed and raising the input size from 100,000 to one
million left allocation counts and byte totals unchanged in each
case below. Every allocation had a matching free.

| Distinct keys | Fold allocations | Cumulative bytes requested |
|---:|---:|---:|
| 1 | 6 | 1,328 |
| 997 | 55 | 302,176 |
| 65,521 | 97 | 19,397,824 |

Across the five existing workloads the median paired ratios were
within 0.35% of `9d9b429` over 12 pairs. Optimized text shrank by
516 bytes for the filtered client and 756 bytes for the custom
accumulator. Four other clients kept their original sizes. Direct
precompilation produced 8,414,385 bytes, up 26,326 bytes (0.31%).

#### Verification records

These local files are under `.cache/p232b/`. The integration
reports cover `eca5867`. The checks on named and captured factories
with explicit adapters and the nested grouping client are separate
from the main suite.

| Evidence | SHA-256 |
|---|---|
| `linux/build/report.json` | `69997b7c434c55c1a1d4c07af81930bda9eec6f1714c5145cea37b1b0d7ad8d6` |
| `linux/suite/report.json` | `ff3b8e4fa535aed7e3e6fdaa5be0158f73266fbbe2f93aae0c44fcca52e2e5a3` |
| `linux/reject/report.json` | `d2ce63872919950b268d89ea4304317d42af63d8091fbeb0b11014baf5595153` |
| `linux/example/report.json` | `2f11e382e0570eff157fae8f10480a2ce5eb52d92a9cefb0207906c30e469d59` |
| `linux/example-ct/report.json` | `44afd9ca1d915798477631c336a051da12f9ddb0582d2b324c68bbf7f11e68bb` |
| `linux/async/report.json` | `8e98ab76c3e483d1e21b6489592f09ae353cbbfed42e8d1012ecc974dbddf571` |
| `linux/tooling.log` | `2de42eaefedd85cf4da7767ad04bc8d22bea3a0788c05523dce553e96c1d5eca` |
| `linux/native.log` | `8a8281f73e76899470a63a330c8747c0484715610466d264ea3d6b82f27b0071` |
| `linux/site.log` | `1164255169ddf263ba940a3651269e0957200a0886f9c2da6cc7141454b1a618` |
| `linux/focus.log` | `65b49fa77be3cc6e4f74f8914dd11a0b35080e958638144a01364d89e509b383` |
| `linux/api.log` | `5bce15994c93bd78e151ded3f20325ac9567edeed35f46f5aad48d4ec20f7e32` |
| `apple.log` | `d57d268f45112531651b5f4c200df6c03de148b5e1a4b9785dc60ae3599187af` |
| `verified/tasks` | `12b8eb0a89592f48e5403aa0f82fcf5cfcea3ba69f84e94d26f2088c0d2d2e1d` |
| `mac.log` | `9721c88e888444c96ec0e9640e6113d28aa6d76b984cbfd8c629e61daa292c87` |
| `mac-restricted.log` | `0705abd6425738ede42e0689783fbd5fd90e444ea9a207dd33af14c6d8ccf70e` |
| `final/run-result.log` | `ef940a7f292093774286c72ea19b8735c0a063afdec058262141f5fafd64ac60` |
| `final/native-result.log` | `aec3c6330e1784085afbad343ace87b515c2308217ac381bbd77c4160871740c` |
| `extra/adapted.log` | `8bf056846c02cef3e06a9326bc5d7230250c10cdd731c92819d37f1b93878372` |
| `extra/arm.log` | `54c6e07179f444c88b3a9b4e3f77349ec69e735476d6884a74f2a1c20e1fd657` |
| `extra/deep.log` | `9a072b4200f917df9f0e902774cd8106d273f5366d5ccded1f91ef19ead2c8d1` |
| `timings` | `20dbf4ab675db52491ffcbf79e9f97039feb4a00d1c28fa519ed6aa58feea5c1` |
| `allocations` | `64708340e2d9c3d75076e8e6b71762bd19c6be3420093a112edfcaad070be04e` |
| `scale` | `cefe7a6aa195420becc507d7526217bd6776a236bdb719f92110d21eb1a58bef` |
| `sizes` | `326313e6a9d95aa922c8fdf9b5a51ebd186c5f2f425ffe369799abe911c1f919` |
