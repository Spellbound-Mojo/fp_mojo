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
