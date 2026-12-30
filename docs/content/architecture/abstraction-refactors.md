# Shared contracts and execution boundaries

This plan implements the architecture review of `main` at `a5523ce`.
The work proceeds in numbered passes, with targeted verification and a local
commit after each completed pass. The existing GPU and MAX work is described
in [GPU compatibility](gpu-compatibility.md).

## Contracts

Logical operations own meaning, algebraic laws and required input capabilities.
Encoding owns lossless value representation. Execution strategies own traversal,
target cost decisions and launch scheduling. Bindings own native descriptors,
origins and extent validation. Storage owners control allocation and lifetime.
Each shared mechanism has one implementation used by its existing consumers.

Element types remain generic. Native ownership, origins, typed errors, ordering,
short circuit behavior and validation order are part of each migration contract.
Parallel execution requires an explicit algebra witness and a valid domain for
every intermediate result. Partial projections execute only on accepted inputs.

The approved scope covers the internal refactors and experimental contracts
below. Any further public signature or observable behavior change needs its
own explicit review. Existing qualification assertions and limits apply.

## Passes

| Pass | Shared owner and implementation | Required evidence | Status |
|---|---|---|---|
| 1 | Lane operations declare totality. Selection admits total predicates through one check. Standard comparisons and their compositions work as ordinary total maps. | Comparison maps, composed predicates, padding, guarded partial projections, and intended rejection of partial predicates. | Complete |
| 2 | Value codecs own scalar, Boolean, product, optional and result encoding. Reduction binds a codec to a parallel algebra with exact value equality. | Existing reduction, tagged transport and segmented prefix clients, multiple algebras over one representation, and type mismatch rejection. | Complete |
| 3 | Device row storage and checked requirements sit below reduction and prefix executors. Workspaces use those same requirements for allocation and submission. | Empty and boundary sizes, storage overflow and insufficient capacity, output sentinels, source/package execution, and dependency direction. | Complete |
| 4 | One count resolver orders known answers, legal indexed algorithms and strategy fallback. Target traversal cost belongs to its execution adapter. | Frequency count, explicit strategy selection, out-of-range keys, skipped projections, SIMD boundaries and paired optimized timings. | Complete |
| 5 | ADT pinned storage owns alignment and initialized-slot lifetime. Growing and height-bounded stacks retain their allocation policies. | Move-only destruction, zero-sized and aligned values, spillover, shared DAGs, deep matching, small-stack execution and optimized code review. | Complete |
| 6 | Record binding adapters derive packed field views from one native descriptor and column fields from their separate descriptors. Batch pairing consumes validated axes. | Packed and columnar layouts, offsets, empty records, invalid extents and alignment, native origins and existing record clients. | Complete |
| 7 | The submission experiment reports completion status alongside the typed operation outcome using existing resource and effect machinery. | Validation rejection, partial submission, cancellation, failed completion, retained owners and established completion before reuse. | Complete |
| 8 | The async engine shares typed callback invocation and program installation across bind, recovery and masking. Each frame retains its own input and control transition. | Typed failures, cancellation, ownership, async regressions and the existing fiber churn qualification. | Complete |
| 9 | Review consumers, remove superseded paths, and finalize architecture documentation and verification evidence. | Automatic backend discovery in dependency tests, targeted combined CPU/T4 matrix and strict documentation checks. | Complete |

Dependency tests evolve with the affected pass. They discover backend modules
and enforce forbidden dependency directions, while representative consumer tests
establish that shared mechanisms are actually used. Reduction and prefix depend
on common row storage. Representation may be used independently of an algebra.

## Verification and commits

Mojo compilation and execution run on Google Colab High-RAM instances with at
least 40 GiB RAM. GPU checks use T4. The locked compiler is Mojo 1.3.0 and the
optional device environment pins MAX 26.8.0. Live workspaces and environments
stay on the VM's local disk. Python tooling and documentation checks may run
locally.

Each pass records its changed contract, migrated consumers, commands, results
and remaining limitations here before committing on `main`. Targeted source and
package checks at O0 and O3 are selected for the affected boundary. Performance
claims require paired measurements on the same instance. This plan's targeted
matrix does not replace a release freeze and qualification.

## Results

The initial review passed all 21 module-layer tests. Implementation results
will be recorded as the passes complete.

### Pass 1

All six standard lane comparisons now declare totality. Both rule constructors
use the same predicate admission check. The test-only `Toggle` and `Between`
operations explicitly declare their existing total behavior. Partial projections
retain guarded execution. A new fixture exercises each comparison as a view,
a fixed-width callback and a selection, including a composed comparison.
Two negative fixtures reject a partial predicate and a partial composition.

The High-RAM CPU checked 26 programs or intended rejections with source and
package imports at O0 and O3. The existing 100 cases passed. The four instances
of the new positive fixture initially lacked native type evidence in its generic
helper. After constructing its inputs with the predicate's associated type,
all four replacement cases passed. The library source was identical between
those runs. All 12 T4 selection and binding executions passed. Both instances
had 51 GiB RAM and used Mojo 1.3.0 (421b1046). The T4 used MAX 26.8.0.
All 105 tooling tests passed on Colab. Strict local documentation checks passed.

The first remote harness attempt lacked Pixi activation and was discarded.
Tooling also required the pinned Python environment and an existing temporary
cache directory. The successful records below supersede those harness failures.

| Local evidence archive | SHA-256 | Passing cases |
|---|---|---|
| `.cache/abstraction-a5523ce/p1b-evidence.tgz` | `38901ded57ace91ee2853059d2aabc58e8044d701e5bc34082e8ba52880d0322` | 100/104 |
| `.cache/abstraction-a5523ce/p1device-evidence.tgz` | `7d7b6b1ac51e284a3e334e9b9635e67ea0accc8af977e609980d4d5d7b4e15b6` | 12/12 |
| `.cache/abstraction-a5523ce/p1d-evidence.tgz` | `3fd4273faf042797c3ee6ca88c4630c713358231e1fa3369ec9dd93354b01dcf` | 4/4 |

### Pass 2

`_ValueCodec` now owns native value and word types and lossless encoding.
Scalar, Boolean, product, optional and result representations have no algebra
or execution dependency. `_ReductionCodec` binds an encoding to an admitted
algebra and verifies exact value equality. Its shared encode/decode adapters
restate native Array type equality for Mojo 1.3. `_Encoded` and the product
binding share those adapters. Segmented prefixes use a Boolean representation
directly, removing the former Boolean monoid witness used only for transport.

The affine prefix and integer summary clients now declare independent encodings.
The new round-trip fixture transports a move-only native status payload without
an error algebra and uses one Boolean encoding with both all and any monoids.
The existing common-word rejection retains its semantic assertion against the
encoding's word type. A new rejection checks algebra/value disagreement.
Backend dependency discovery includes every module, and a separate boundary
check prevents value codecs from reaching reduction or algebra implementations.

All 32 High-RAM T4-host cases passed with source/package imports at O0/O3.
They include 20 GPU executions, four host codec executions and eight expected
rejections. Prefix order, tagged payloads, fused consumers and segmented prefixes
passed. The unchanged `fp` package was reused only after matching every source
file fingerprint. The backend package was freshly precompiled. All 106 tooling
tests and strict documentation checks passed. Earlier associated-type diagnostic
failures were resolved with exact native type restatements.

Evidence is retained at `.cache/abstraction-a5523ce/p2c-evidence.tgz` with SHA-256
`ea64858022a59dc769aa377b4c25a5e7a8d195b812b7807edc90cf0e2b2f910a`.

### Count dispatch contract for pass 4

A membership proof answers a count before any strategy is invoked. For a count
that requires reads, an explicit strategy retains its choice of algorithm,
including linear traversal on an ordered source. The default strategy chooses
an eligible indexed method before its linear fallback. The fallback retains the
source's contiguous-read capability and the caller's selected pack width.
Equality counting borrows its original view and validates the key's range before
narrowing it. Shared continuations must preserve that borrow's native origin and
must not copy a source or require it to be copyable.

### Pass 3

`_rows` owns native row reads and writes and checked scratch/answer word
requirements. Reduction and prefix executors both depend on this module.
Workspace allocation and submission use the same requirements. Prefix storage
checks explicitly include the answer count for all batches. Allocation minima,
empty-prefix identity output, validation order and rejection diagnostics retain
their existing contracts. Dependency checks forbid either executor from reaching
the other and discover every backend module for selection independence checks.

All 24 existing T4 executions passed with source/package imports at O0/O3.
The four new host storage checks initially attempted to consume a temporary
Optional through a mutating method. Giving that Optional a local owner fixed the
fixture, and all four replacement cases passed. They cover zero and tile-boundary
row counts, short storage, invalid dimensions and native integer overflow.
The initial backend precompile also required an explicit ownership transfer for
the checked allocation requirements. Both fixes use native Optional ownership.
All 106 tooling tests and strict documentation checks passed.

| Local evidence archive | SHA-256 |
|---|---|
| `.cache/abstraction-a5523ce/p3b-evidence.tgz` | `02618275e8b769c8352cbc206e08d5f886304c59a0ed66fec596a3af38258692` |
| `.cache/abstraction-a5523ce/p3c-evidence.tgz` | `e1586ac5b49a3ab04563e81c6279cbe6570a789169f44ea3f62739d2077307b5` |

### Pass 4

The query and equality adapters delegate known answers to `_count_known_or`.
Only default strategies enter `_count_indexed_or`. Eligibility, estimated cost,
indexed execution and the scalar or packed fallback now have separate owners.
A borrowed pointer carries the source origin through the equality continuation.
The module tests caught an early dependency from queries to indexed execution.
Keeping the known-answer resolver independent restored that boundary.

All 28 CPU and eight T4 cases passed with source and package imports at O0 and
O3. All 106 tooling tests passed. An incomplete T4 upload was replaced with a
verified archive before testing. The only subsequent source edits were whitespace
and module documentation.

For `bench_properties.mojo`, two O3 builds with `FP_BENCH_RAW=1` produced
byte-identical 36,757-byte machine code sections, SHA-256
`b7c686d4534799d3ec09bb75c4593e4d625738f062d1f618206b6e531fb1c8b0`.
After a warmup pair, nine randomized pairs ran on one CPU with three samples
per process. The plain count medians went from 392 to 406 µs for one query
and 6.52 to 6.65 ms for 32. Indexed medians went from 640 to 700 ns and
18.52 to 19.80 µs. The overlapping ranges and identical code support no
speedup or slowdown claim. Timing data is in the CPU archive.

| Local evidence archive | SHA-256 |
|---|---|
| `.cache/abstraction-a5523ce/p4b-evidence.tgz` | `1c006083a1764b6b9f699a7b4aa56b0175c1e40f93c8816e9ae4f0cabd00831c` |
| `.cache/abstraction-a5523ce/p4deviceb-evidence.tgz` | `70953252231c88bb193be692ef3179dc437fb8becb5bb181ac345af85146cf2e` |

### Pass 5

The two traversal stacks now specialize `adt._stack._PinnedStack`.
Alignment, inline storage, slot lifetime, origin-preserving borrows and heap
release have one owner. Capacity above the inline limit identifies an owned
allocation. The growing policy moves the live prefix on spill. Matching keeps
the height proof and selects the exact policy, with no growth path in push.

All 28 CPU executions passed with a 1 MiB stack across source/package and
O0/O3. These cover a million-node match, graph pruning, DAG release, error
cleanup and the new move-only, aligned and zero-sized slot fixture. In both
O3 import modes, `nm` and `objdump` showed no stack growth routine or calls
in the matching and cleanup binaries. The graph binary retained growing
stacks. All 107 tooling tests passed.

Local evidence is `.cache/abstraction-a5523ce/p5b-evidence.tgz` with SHA-256
`7cc1eecc128ec98cddda1b1d8198215f1e42b43e01d77b46d75a7025cc8b1c76`.

### Pass 6

The packed and columnar layouts now live in `tests/device/test_record_fields.mojo`.
`_PackedFields` derives both
typed views from one native tensor after checking equal widths and compatible
alignment. `_Columns` retains each descriptor's native origin. Both implement
`_RecordLayout` and delegate offset arithmetic to one helper. `_ZipBinding`
consumes their axes without choosing a physical representation.

The host-only column input is a native tuple, which supports consuming its
fields. The launch operands continue to use MAX's supported encoding.
The generic reconstruction fixture explicitly restates associated type equality.
These changes resolved the initial native ownership and callback diagnostics.

All eight T4 executions and four intended width rejections passed across
source/package and O0/O3. Existing reconstruction, output and scratch assertions
remain. New cases cover an empty slice at the storage endpoint and rejection
beyond it. All 107 tooling tests passed.

Evidence is `.cache/abstraction-a5523ce/p6deviced-evidence.tgz` with SHA-256
`097dbe025e1695a500677a6eb46508e5b7defb4896fd975c4a126029c12e0ef5`.

### Pass 7

The experimental submission boundary returns `SubmissionReport`, retaining
the exact outcome and a separate `SubmissionState`. A successful wait records
completion even after submission failure or cancellation. A failed wait keeps
completion unconfirmed. Validation failure and pre-acquisition cancellation
record no submission. The result refers only to work within this scope.

The native resource lease carries the job borrow and a shared state cell.
An attempted mutable-origin state borrow was rejected as aliased across resource
callbacks. The implementation uses one native `ArcPointer` allocation per
scope, accessed only by its synchronous host run. Caller ownership of workspace
storage remains explicit. This experiment adds no scheduler or GPU reclamation.

All four host and four T4 executions passed across source/package and O0/O3.
The host matrix now includes cancellation combined with a failing completion,
both before enqueue and after it. Original event order, typed errors, concurrent
waiters and destruction assertions remain. T4 reuse checks require completed
status before examining the output. All 107 tooling tests passed.

| Local evidence archive | SHA-256 |
|---|---|
| `.cache/abstraction-a5523ce/p7b-evidence.tgz` | `05a130dcc69c4f18d5bd5f47e78982690b10774f0ae432416fbec893aa874b95` |
| `.cache/abstraction-a5523ce/p7deviceb-evidence.tgz` | `9c58eee57464bf1f940c840f04c96aa49877d8be7ab47d0570cb7b0a76714305` |

### Callback contract for pass 8

Bind, recovery and masking retain their own frame transitions and input
extraction. Their shared continuation helper consumes the exact native argument,
calls the admitted owned callback once, installs its returned IO directly, and
turns a thrown domain error into one ordinary effect failure. Error identity
and origins pass through the existing invocation boundary. The native Never
case has no catch path.

Mapping retains the separate callback-evaluation frame required by the Mojo
1.3 O0 mitigation. Deferred construction retains its thunk signature. Both
delegate failure construction to the same run-loop method. The new helper is
always inlined, preserving the existing caller frame around the native call.

### Pass 8

Bind, recovery and masking now delegate to `_install_continuation`. One
run-loop method constructs ordinary callback failures, including those from
mapping and deferred factories. Native callback dispatch, input ownership,
frame transitions and the existing O0 mitigation helpers remain explicit.

Canonical `qualify.py --client fiber_churn --jobs 1` passed all eight cases,
covering source/package, O0/O3 and both runtime profiles. Each executable ran
the original million-cycle test normally and with a 1 MiB stack. All 20 focused
masking, recovery, engine, finalization and move-only ownership cases also
passed. Both canonical evidence audits were clean. Disassembly found zero
writes to `%bp` in both affected `invoke` functions in all eight churn builds.
All 107 tooling tests and strict documentation checks passed.

The archives include the canonical reports, logs and qualified executables.
The source snapshot is `.cache/abstraction-a5523ce/p8.tgz`.

| Local evidence archive | SHA-256 |
|---|---|
| `.cache/abstraction-a5523ce/p8-evidence.tgz` | `5d016ed2c3e4f427bad1dfd84254d2be23ea59276098e169c7f6adad11c84706` |
| `.cache/abstraction-a5523ce/p8deviceasync-evidence.tgz` | `2cd92ed675452848e7d2d02cad8c24b4c4fb328d0612496ca06ab5af047f1f14` |

### Pass 9

The final review traces each shared mechanism through its consumers in the
architecture overview. Known answers, indexed eligibility, cost preference and
physical traversal retain distinct responsibilities. Encoding does not depend
on a reduction algebra. Executors share row requirements, and physical layouts
delegate to batch pairing. The two memo-table lifetime policies remain separate.

The batch fixture now also uses `_Columns` over native Int16 and Int32 inputs,
reusing its existing pointwise and recurrence assertions. The original strided
cases remain. This checks unequal field widths, separate origins, offsets,
empty input, warp boundaries and untouched output sentinels through the new
adapter.

The combined matrix passed all 44 High-RAM CPU and 52 T4-host cases with source
and package imports at O0/O3. Every CPU execution used a 1 MiB stack. The T4-host
matrix includes 32 GPU executions, eight host codec/storage checks and twelve
intended rejections. All 107 tooling tests and strict documentation checks passed.
The tested source bytes match the working tree. Only documentation changed
afterward. The snapshot is `.cache/abstraction-a5523ce/p9.tgz`.

The plan is complete. These are targeted architectural checks, together with
the canonical async qualification in pass 8. A release freeze and full release
qualification remain separate. The experimental completion report adds one
state allocation per scope. The pinned Mojo upstream unwinding limitation
still applies to arbitrary user callbacks, as described in native boundaries.

| Local evidence archive | SHA-256 |
|---|---|
| `.cache/abstraction-a5523ce/p9-evidence.tgz` | `27322ffa784dde8b374bebd834188e309a58c59bd9c2487506afdb1cc364f0e7` |
| `.cache/abstraction-a5523ce/p9device-evidence.tgz` | `96adabf91b985e36529c8365bd12cf2fecd3dbedd0626a89b7564ebdc3a8698a` |
