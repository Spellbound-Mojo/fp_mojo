# Native Mojo boundaries

The `main` branch pins [stable Mojo 1.3.0](../contributing/development.md#mojo-13-migration).
Run `pixi run boundaries-test` to check each maintained Capture, Pipeline
and native-view client against source and a fresh
package at O0 and O3, with warnings treated as errors. Compiler crashes,
timeouts and unexpected acceptance of invalid clients fail this gate.
The [development compiler checkpoint](../contributing/development.md#pinned-development-compiler-checkpoint)
records the earlier matrix and the separate async origin failure.

The Mojo 1.2 notes and Mojo 1.1 tables below preserve the behaviors that shaped
the existing design. They are historical evidence, not a claim that every
defect persists in Mojo 1.3. New native features do not broaden the library's
supported API without a separate review.

## Capture and native invocation

A `Capture` call binds arguments before it sees a function. An owned
argument already has a type when `run` admits a thin function pointer.
An unconstrained pointer factory can still be inferring that same type.
Keep this distinction at the native boundary.

### Pass 249 inventory and plan

At `7023fdd` the capture generator produces 11,398 lines of argument
storage and invocation plus 9,439 lines of Result admission. The 85
layouts cover zero through three independently borrowed, mutable or
consumed arguments, with or without a keyword pack, and four through
eight consumed arguments. There are 2,102 `run` declarations. Count
physical lines per file, including documentation and blank lines.

| Pass | Implementation and decision rule |
|---|---|
| 249 | Trace the existing owners. Preserve native types, origins, exact errors, moves and cleanup. Record a fresh package and four optimized clients. |
| 250 | Reuse the known-operand convention of native tuple application in Capture. Keep generic forwards, concrete pointers, closure calls and stateful calls separate where their evidence differs. |
| 251 | Test which register choices can be resolved independently. Consolidate the native signature and value rendering for each operand. Reject any encoding that loses read or result evidence. |
| 252 | Trace storage, argument transitions and invocation back to the same operand descriptions. Remove redundant shape logic where it can be shared without changing field order, aliasing or destruction. |
| 253 | Exercise mixed three-argument calls, stored pointers, typed errors and keyword packs. Check generated sources against their owners and protect the reduction against a return to unnecessary combinations. |
| 254 | Verify the integrated revision with source and package imports, O0 and O3, rejection diagnostics, ownership and native execution. Compare generated code size, package size and optimized clients. |

`generate_capture.py` owns the finite layouts and the public method
signatures. The shared convention catalog in `native_signatures.py`
also serves `callables.native` and native tuple application. Reuse a
matching invocation there before generating a new one. Keep the exact
callback borrowed inside `_BoundThunk`. Its consuming call still
transfers one bundle through `call_once`. Only `_attempt_once` catches
the declared error. No new runtime dispatch, copying, allocation or
unchecked origin conversion is needed.

### Passes 250–251

The existing `_NativeOwnedArg` projection already sets the type of
each consumed operand in the pointer signature of a bound call.
Using that projection during invocation as well removed 4,245 lines
from `_arguments.mojo`. The 173 selected programs passed from source
at both O0 and O3.

A broader probe on Mojo 1.3.0 lost the native signature of a stored
pointer in two independent cases. A read of a register argument with
two mutable arguments and no return failed, as did three mutable
arguments with a register return. In each case the compiler reached
a closure conversion for a thin pointer. Both original clients ran
when the projection was limited to owned operands.

`Operand` now describes which positions need a register witness
for both admission and invocation. A single renderer handles
concrete pointers, symbolically typed pointers and closures. It
preserves the branch order, literal no-value and `raises Never`
forms and exact field transfers. Rewriting the generator after the
projection change reproduced its Mojo output byte for byte.

### Pass 252 tuple storage

The earlier builder wrapped a second builder. Each transition
forwarded the previous fields through another consuming method.
Removing that method and moving nested fields individually failed
Mojo's destruction checks. The receiving object still had a partially
consumed field.

Each builder now stores one native tuple. A borrowed slot is a
pointer with its original origin. An owned slot is the value itself.
A keyword pack occupies the last position. Extending a call moves
the tuple into a local variable before destructuring it. This lets
Mojo check the transfer of a complete value. The one-shot thunk
moves that same tuple to the layout's static invocation. Larger
all-owned calls pass it straight to the existing n-ary adapter.

The layouts retain the distinction between mutable and immutable
access when spelling a native signature. They have no runtime
instances. This removes 84 duplicate transition methods, while all
85 combinations of arguments and all existing `run` declarations
remain available. The zero-argument case uses the empty tuple.

### Pass 253 regression checks

A stored pointer with two owned register arguments, one borrowed
register argument and a keyword pack exercises both success and a
typed failure. Mojo 1.3.0 requires the pointer type's keyword
parameter name to match `kwargs` at this boundary. The original and
revised packages both rejected a stored pointer typed with
`**options` here. The declaration passed directly can use that name.

Abandoning a partially bound call drops its owned fields in order
and leaves the borrowed value alive. The test checks this before
releasing the borrowed owner. Both new clients passed at O0 and O3
against the original package, the new source and the new package.
The generator test checks that an owned position with known type
introduces no register branch of its own.

### Pass 254 verification

On Mojo 1.3.0, revisions `7023fdd` and `7cd5805` had identical
declarations for all 2,215 methods in `_capture.mojo`, in the same
types and order. Of the 2,102 `run` overloads, 2,101 pass native
arguments through `_attempt_bound`. Their signatures tell Mojo which
parameter conventions, effects and return types to admit. The library
thunk overload calls `_attempt_once` directly. All share that one
error boundary.

| Measurement | Before | After |
|---|---:|---:|
| Argument storage and invocation lines | 11,398 | 6,790 |
| Capture and Result admission lines | 9,439 | 9,683 |
| Both files, all lines | 20,837 | 16,473 |
| Both files, excluding documentation, comments and blank lines | 17,870 | 13,590 |
| Generated lines across `src` | 50,324 (44.1%) | 45,960 (41.8%) |
| All Mojo lines across `src` | 114,189 | 109,828 |
| Precompiled `fp.mojoc` in bytes | 8,409,325 | 8,054,243 |

Tuple construction moved into the admission file. Counting both files
captures its cost. Together the two generator scripts also shrank by
158 lines.

Four Linux O3 clients used the same test sources before and after the
change. Their combined `.text` size fell from 138,375 to 133,595 bytes.
Each client kept the same allocation count and allocated byte total.
All allocations were freed. These measurements cover code size and
allocation behavior only.

| Capture client | Before, bytes | After, bytes | Allocations | Allocated bytes |
|---|---:|---:|---:|---:|
| Three mixed arguments | 32,709 | 32,325 | 3 | 40 |
| Three arguments and keywords | 29,685 | 27,845 | 9 | 2,184 |
| Register arguments | 45,220 | 42,664 | 39 | 9,464 |
| Three-argument ownership | 30,761 | 30,761 | 17 | 2,112 |

Two independent clients exercised each layout with stored pointers.
One returned a value and the other raised a typed error. Across the
original package, revised source and revised package at O0 and O3,
all 1,020 checks passed. Destructor traces also matched for abandoned
calls, mixed borrows, keyword values and a failing call.

#### Linux checks

The package build, 1,170 suite checks, 2,961 expected rejections
and 122 tooling tests passed. The native boundary matrix
covered 458 valid and 1,060 invalid clients against source and a
fresh package at O0 and O3. All 6,072 checks passed. These matrices
overlap. Both async profiles passed all 592 documentation checks.
The strict site build, generated source checks and public API
inventory passed. A further 96 async checks passed their independent audit.
All seven reports matched the same 4,781 inputs.

#### Native execution

Test drivers use Python. Linux ran 45 O3 package clients and
four NuMax host configurations with Python
blocked. It also emitted Metal IR for nine programs and built 36
SM 75 executables. The 317 files sent to the Mac and the T4 environment
files matched the verified revision.

On Apple silicon, 38 host clients and nine Metal clients passed
against source and packages at O0 and O3. The host set included 12
Capture clients. All 188 runs passed again with Python blocked.
The High-RAM Tesla T4
passed all 36 executables twice, including an isolated run without
Python. The Python-dependent control failed as expected on both
devices. The temporary Mac build was removed and T4 release was
confirmed.

#### Verification records

These digests identify the local reports and device logs in `.cache/p254`.

| Report | SHA-256 |
|---|---|
| `linux/build/report.json` | `26fa4c56b16986df9ad3a31583fbd096e7b17455fe22901200e96f012867b96d` |
| `linux/suite/report.json` | `b4d45c2d42ffb3313a1c750aae08e26380e9c49c33e93c55ee71582caba91233` |
| `linux/reject/report.json` | `b12d87cc79ddcb8b8d5a7c6080dbe16032cdd241917f385be61d105aff4632f1` |
| `linux/example/report.json` | `83d0006f9cf0bcba2e42da58875803cd5bc3c302805117d7a016c99b26a1f869` |
| `linux/example-ct/report.json` | `d30b1a571419bd0ae7ebfd36409968abb1b793fcdd58c67adab0161e880cf35d` |
| `linux/boundaries/report.json` | `ce6a8e8447b78e822e02157a048a014e4d36aa0bd4650158dd2c6a604f0f0da8` |
| `linux/async/report.json` | `d986a4c7871d66714129301e9d702436bd5c616e7e059c04293049a2c2c55aea` |
| `mac.log` | `65fc315cf2caa6e60f483e11dd61e6432b781aee7f39c8e3edf614ea62c6b031` |
| `mac-restricted.log` | `2883e7211277ecb28c927124adc49031e0fe94df3a412f410511793ea0739815` |
| `final/run-result.log` | `3db0190ebdbc55f0565602df06d17efb2018ee8247038236a5d62c9232fc858e` |
| `final/native-result.log` | `f0e65b9da071c450e529cb45f80cb71cd364d43b946ce4dae8b70cc73c58804d` |

### Pass 255 and the next invocation reductions

At `ce98bea`, the three files that invoke native callbacks contain
9,671 lines. Each new combination of register arguments repeats
branches for effects and return values. Admission already supplies
the exact callback type, whether it can raise, its error and its
result. Test how much of that information survives an invocation
through the pinned Mojo 1.3 compiler.

| Pass | Work and acceptance criteria |
|---|---|
| 255 | Compare thin pointers and closures independently. Check implicit no-value returns, explicit `NoneType`, `raises Never`, typed errors and generic forwards. |
| 256 | Share invocation through the selected result and error types where the native calling convention permits it. Preserve exact pointer comparisons, register evidence and borrowed origins. |
| 257 | Isolate any remaining no-value register rule. Share it across callers that have the same receiver and ownership contract. Preserve mutable closure state. |
| 258 | Construct Capture methods from their actual receivers. Remove forced inlining where forwarding, lifetime and optimized client checks permit it. Preserve every declaration. |
| 259 | Exercise the surviving exceptions and check generated sources against their owners. Compare package size and the same optimized clients on both revisions. |
| 260 | Verify source and package builds, diagnostics, documentation and native execution on Linux, Apple silicon and a T4. |

Keep the public overload set fixed throughout. The argument tuple
still transfers each owned slot once, and `_attempt_once` remains the
only place that converts a callback error to a Result. A failed
specialization must never retry a callback at runtime.

### Passes 256–259 on Mojo 1.3

Capture still offers distinct overloads for pure functions and
functions declared with `raises Never`. Once Mojo selects an overload,
the selected error `E` suffices in `raises E`, including
when `E` is `Never`. A thin pointer can use `-> R` even when the result
is `type_of(None)`. This removes both distinctions from the register
combinations. The generated code still compares the full pointer type.
A single renderer spells parameter conventions, keyword packs, effects
and results for Capture and the shared native adapters.

Two experiments established where to keep explicit closure handling.

* A conditional alias over whole function types lost its callable
  witness. Also, calling a no-value closure as a generic `-> R` failed
  for the eight-argument client. Closures retain a literal no-value
  signature, distinct from an explicitly returned `NoneType`.
* Removing the trivial register specialization broke the ownership and
  observer clients at O0 and O3. Only a unary no-value closure needs
  the extra read convention here. The shared renderer supplies that
  witness after the thin pointer checks. Lazy callbacks keep their
  mutable receiver.

One-stage `pipe` already knows the callback signature. Calling it
directly preserved forwarding and destruction order. We removed
`_call_native_never` and `_call_native_register_void`.

The Capture generator now emits each receiver directly. Removing
1,929 forced inline annotations preserved the declarations, method
documentation and bodies of all 2,215 methods in `_capture.mojo`.

### Pass 260 verification

The comparison used `ce98bea` and `30fdcbb` on Mojo 1.3.0. The two
file groups overlap in `_arguments.mojo`.

| Measurement | Before | After |
|---|---:|---:|
| Native invocation across `_arguments`, `_nary` and `native` | 9,671 | 5,818 |
| Capture across `_arguments` and `_capture` | 16,473 | 11,237 |
| Generated lines across `src` | 45,960 (41.8%) | 40,229 (38.7%) |
| All Mojo lines across `src` | 109,828 | 104,042 |
| Precompiled `fp.mojoc` in bytes | 8,054,243 | 7,740,051 |

The four O3 clients from `ce98bea` produced byte-identical
`.text` sections totaling 137,179 bytes on each build. Allocation counts,
allocated bytes and frees matched per client. This comparison holds
client sources fixed, including the keyword client before its extension
in Pass 259. No runtime speedup is inferred.

Independent stored pointer tests covered 85 layouts with successful
values, typed failures, implicit no-value returns with `raises Never`
and explicit `NoneType` returns. The original and revised packages
and revised source passed all 2,040 checks across O0 and O3.

A stored `raises Never` pointer passed directly as the only stage
of `pipe` produced the same admission diagnostics on both revisions.
Passing the declaration directly or using `pipe(value, as_unary(pointer))`
worked across all six configurations. The simplification preserves
this distinction.

#### Integrated checks

Linux passed the 1,170 suite checks, 2,961 expected rejections, 123
tooling tests, strict site build, generated source checks and API
inventory. The native matrix passed 1,832 runtime and ownership checks
and 4,240 expected rejections. It overlaps the suite and the rejection
runner. Each async profile passed 592 documentation checks. A further
96 async checks passed independent audit. All seven reports used the
same 4,781 inputs.

Linux ran 49 O3 package clients and four NuMax host configurations
with Python blocked. It also emitted Metal IR for nine programs and built
36 SM 75 executables. The 321 Mac archive files and T4 environment
files matched the verified revision.

Apple silicon passed 204 runs covering 42 host and nine Metal clients
from source and packages at O0 and O3. The first T4 launch lacked a
local worker script. After restoring it, all 36 executables passed
on the same High-RAM Tesla T4. Both devices repeated every run with Python blocked,
and the Python-dependent control failed on both as expected. The
temporary Mac directory was removed and T4 release confirmed.

The local report and device log manifest `.cache/p260/checked-final`
has SHA-256 digest `06ef18957b262af561b0dcbe1bc67449965168897f8825f924e8aeb55f6a1e39`.

## Generating selected Pipeline methods

`scripts/generate_context.py` constructs the Pipeline and both effect fold
stages in one pass. A fold source pairs the carrier type with the expression
that consumes it. The family selects that pair before the generator builds
the callback signature. A seeded stage already owns the selected source.
Library predicates and borrowed views keep their existing carrier contract.

A raising thin pointer contributes its native error at its position in the
argument list. The generator builds each compatibility constraint and the
next selected error together. Both the returned Pipeline and its constructor
use that selection. Closures keep the selected signature, and a stored
Result failure remains independent. The generated-overloads test compares
the complete rendered file with the checked-in source.

## Mojo 1.3 list element origins

Stable Mojo 1.3.0 (`421b1046`) rejected both compile-only probes below at the
invalid return at O0 and O3. The initial queue fixture also failed at
`queue.offer`, before the invalid return, and the valid control failed too.

For a borrowed list, `Span(owner)` carries the interior origin of its
elements. Use `comptime View = type_of(Span(owner))` for the exact payload
type and `View.origin` when a callback takes an origin parameter. A pointer
to the list itself still carries the list's own origin. The queue stores
the original view unchanged.

The corrected `coordination_origins` control passed with both execution
profiles. The queue, deferred, masked and racing fixtures each failed at
the attempt to return a view with `ImmUntrackedOrigin`. All 24 checks
passed against source and a fresh package at O0 and O3.

### Stored function pointers

Some overloaded calls on this compiler report a function-type conversion
error when the stored `thin` pointer's signature contains the interior
origin of a list. In a paired `merge` test, naming the list borrow with
`ref[o]` still failed. Passing `Span(owner)` to a helper whose parameter
is `view: Span[Int, o]` passed. This names the origin of the elements at
the function boundary. The helper can specialize the pointer on
`type_of(view)` and return the same origin.

The ownership tests check the returned addresses against the original
storage. Corresponding negative tests reject the attempt to return a
local view under an unrelated origin. Check that the compiler reaches
that mismatch without first failing to pass the callback.

### Development compiler behavior

On `1.3.0.dev2026120405` (`06742f62`), a raising function can return
`Optional[Span[Int, o]].take()` directly as `Span[Int, ImmUntrackedOrigin]`
without an origin diagnostic. The native-only, compile-only reproducer is
`experiments/async-state-machines/probes/native_optional_return_origin.mojo`.
It compiles at O0 and O3, including a use after the original owner is consumed;
it must not be executed. Removing `raises`, or first materializing the taken
value in a local, restores the constructor's origin-constraint diagnostic.
A counterpart returning the original `Span[Int, o]` passes its runtime check.

The async `reject_queue_origin_escape` fixture encounters this native boundary
and remains an expected rejection. Unexpected acceptance fails qualification;
the fixture is not replaced with the local-variable workaround. The library
continues to expose the exact payload type, including its origin. These
observations identify an origin-checking failure outside FP Mojo; they do not
establish its internal compiler or standard-library cause.

The smaller `native_identity_return_origin.mojo` probe reproduces the escape
with a generic `identity[T](var item: T) -> T`. At O0 and O3, a raising caller
accepts its result as a span with an unrelated origin. The same caller rejects
a direct `Span(owner)` return, a locally materialized result, and a direct
optional return after removing `raises`. Returning the original origin passes
the runtime control. Both probes are compile-only.

The generic identity preserves its exact result type, as do `Queue.take`
(`IO[T, E]`) and the test's `value` helper (`P.Value`). Changing Queue storage
cannot repair the demonstrated caller conversion. Restricting queues to values
without external origins would change their supported API. The migration
keeps the origin-bearing payload contract.

## Mojo 1.3 Linux x86-64 O0 frame-pointer unwinding

Stable Mojo 1.3.0 (`421b1046`) on Linux x86-64 can crash with `SIGSEGV` at
`libAsyncRTRuntimeGlobals.so+0xcd163` (`mov 0x8(%r13), %rsi`) inside
`absl::lts_20250814::GetStackTrace` during ordinary heap allocation at `-O0`
(tracked upstream in
[modular/modular#7526](https://github.com/modular/modular/issues/7526)).
The fault reproduces in 100%-safe pure standard-library Mojo programs with no
`fp_mojo` imports and passes at `-O3`.

### Mechanism

Four behaviors combine to produce the fault:

1. **No frame pointers in generated x86-64 code.** Mojo 1.3.0 emits Linux
   x86-64 code without frame pointers at both `-O0` and `-O3` (including under
   `--debug-level=full`, and `mojo build --help-hidden` exposes no flag to
   enable frame pointers). Across Mojo frames from `main` through
   `std::memory::alloc::_alloc_bytes`, `%rbp` remains `__libc_start_main`'s
   saved stack frame pointer unless LLVM uses `%rbp` as a callee-saved
   general-purpose register.
2. **16-bit partial-register write (`mov mem, %bp`) at `-O0`.** When moving a
   composite `Variant` or nested `Optional` value whose linearized layout has
   at least 11 scalar pieces (for example, nested `Variant`/`Optional` 7-byte
   alignment padding split into `1+1+2+4` chunks), LLVM `-O0` loads all pieces
   into registers before storing them back. The 11th load spills into `%bp`
   (the low 16 bits of `%rbp`). On x86-64, writing `%bp` preserves the upper
   48 bits of `%rbp` (`libc_rbp_hi48`), synthesizing a hybrid address
   `(libc_rbp_hi48 | loaded_u16)` within 64 KiB of the process stack.
3. **Sampled allocation while `%rbp` holds the hybrid pointer.** If a heap
   allocation occurs in that frame (or any callee before `pop %rbp`), TCMalloc
   inside `libAsyncRTRuntimeGlobals.so` pushes the corrupted `%rbp` in its own
   prologue (`libAsyncRTRuntimeGlobals.so+0x11c899`) and calls
   `absl::lts_20250814::GetStackTrace` (`+0xcce25`) → `UnwindImpl` (`+0xcd100`)
   when the allocation is sampled.
4. **Unchecked frame-pointer bounds in `UnwindImpl`.** Disassembly of
   `libAsyncRTRuntimeGlobals.so+0xcd163..+0xcd1ba` shows that `UnwindImpl`
   validates each `next_fp = *(r13)` only by checking `0 < next_fp - r13 <= 100000`
   (`0x186a0`), `next_fp > getpagesize()`, `next_fp < -8`, and
   `(next_fp & 7) == 0`, without verifying `[stack]` VMA bounds. Whenever the
   16-bit value written to `%bp` is 8-byte aligned and produces an address at or
   above the high end of `[stack]` (in the unmapped gap below `[vvar]`),
   `UnwindImpl` loads it into `%r13` and faults on `mov 0x8(%r13), %rsi`.

At `-O3`, LLVM avoids partial-register `mov mem, %bp` writes (using
zero-extending `movzbl`/`movzwl` to `%ebp` or vectorized/inlined moves), so
`UnwindImpl` rejects any non-stack `%rbp` immediately.

### Live GDB evidence

All probes and captures ran on a High RAM Linux x86-64 host (`Mojo 1.3.0
(421b1046)`, `GNU gdb 15.1`) against the archived `9d948fa` executables and
fresh builds.

| Capture | Mapped `[stack]` | Saved caller `%rbp` at `lib+0x11c899` | `%r13` / fault address | Result |
|---|---|---|---|---|
| `fiber_churn-package-O0` (attempt 13) | `0x7ffddf973000..0x7ffddf994000` | `0x7ffddf99df98` (`delta=+77384`, aligned) | `0x7ffddf99df98` / `0x7ffddf99dfa0` | `SIGSEGV` at `lib+0xcd163` |
| `fiber_churn-package-O0` (attempt 22) | `0x7fff862f1000..0x7fff86312000` | `0x7fff86318630` (`delta=+59840`, aligned) | `0x7fff86318630` / `0x7fff86318638` | `SIGSEGV` at `lib+0xcd163` |
| `fiber_churn-source-O0` (passing run, same allocation) | `0x7ffc2e49d000..0x7ffc2e4be000` | `0x7ffc2e4b2e4b` (`delta=-13557`, unaligned) | Rejected by `UnwindImpl` | Completed safely |
| `stdlib_explicit_O0` (pure stdlib) | `0x7ffd8d200000..0x7ffd8d221000` | `0x7ffd8d22fff8` (`delta=+68248`, aligned) | `0x7ffd8d22fff8` / `0x7ffd8d230000` | `SIGSEGV` at `lib+0xcd163` |

In all three archived `fiber_churn` `-O0` binaries (`source-O0`, `package-O0`,
`source-pool-O0`), `fp::effects::_async::engine::invoke` for
`_Unwrap` / `_Delivery[Int]` executes `mov 0x82(%rsp), %bp` while moving the
57-byte `_Delivery[Int]` (which holds triple-nested
`Optional[Outcome[_Erased, Int]]`), immediately before calling
`_Erased::__init__[Outcome[Int, Int]]` → `OwnedPointer::__init__` → `alloc` →
`_alloc_bytes` in the same frame. Byte offset `0x82(%rsp)` lies inside
uninitialized `Optional` padding that holds bytes `[2..3]` of a stale stack
address (for example, `0xdf98`, `0x8630`, `0x9105`, `0x2e4b`), explaining why
roughly 1 in 25–30 fresh ASLR processes faults within `< 1 s` while safe ASLR
layouts complete all 1,000,000 cycles repeatedly. Stack usage is ~30 KiB, so
normal (8 MiB) and bounded (1 MiB) stacks fail identically.

Scanning all functions in `fiber_churn-source-O0` found 28 functions writing
`%rbp`/`%ebp`/`%bp`/`%bpl` before a call and 6 writing 16-bit `%bp` before a
call (`Optional::unsafe_take`, `OwnedPointer::into_inner`, `_Join::poll`,
`call_once[_Unwrap]`, `invoke[Next, Outcome[Int, Int]]`, and
`invoke[_Unwrap, _Delivery[Int]]`). Only `invoke[_Unwrap, _Delivery[Int]]`
reaches a heap allocation in `fiber_churn`; `invoke[Next, Outcome[Int, Int]]`
is a latent sibling site if a `flat_map` callback receiving `Outcome[T, E]`
allocates. The earlier `erased.mojo` control passed 80/80 runs because no frame
on its allocation path wrote `%bp` before `alloc`.

In 60-trial 3-second ASLR batches on the archived `-O0` binaries, all three
reproduced `SIGSEGV` at `libAsyncRTRuntimeGlobals.so+0xcd163`: `source-O0`
(1/60), `package-O0` (3/60), and `source-pool-O0` (2/60) — 6/180 (3.3%)
combined.

### Pure standard-library reproducers

Two standalone Mojo programs with zero `fp_mojo` imports (retained in
`.cache/fiber-churn-9d948fa/isolation-evidence.tgz` under `repro/`) reproduce
the identical `libAsyncRTRuntimeGlobals.so+0xcd163` crash at `-O0` and pass at
`-O3`:

- **Deterministic explicit-field reproducer (`repro/stdlib_explicit.mojo`)**:
  100% initialized; defines a 13-field `Movable` struct `Explicit13` (`4 x UInt64`,
  `UInt8`, `UInt8`, `UInt16`, `UInt32`, `UInt8`, `UInt8`, `UInt16(0xFFF8)`,
  `UInt32`, `UInt8`) wrapped in `Variant[Explicit13, UInt8]`. A `@no_inline`
  `trigger` moves the `Variant` by value (emitting `mov 0x2a(%rax), %bp` for
  the 11th field `0xFFF8`), passes it to a `@no_inline` `sink`, and allocates
  `OwnedPointer(v)` in a 500,000-iteration loop. Crashed **33/40 runs (~83%)**
  at `-O0` (`17/20` initial + `16/20` control) and **0/20** at `-O3`.
- **Unseeded triple-`Optional` reproducer (`repro/stdlib_triple_opt.mojo`)**:
  25 lines mirroring `_Delivery`'s nested `Optional` padding using
  `Optional[Optional[Optional[Array[UInt64, 4]]]]` moved by value in a
  `@no_inline` `trigger` before `OwnedPointer(v)` over 500,000 iterations, with
  no crafted payload bytes. Crashed **2/30 runs** at `-O0` and **0/10** at
  `-O3`.

### Library mitigation and scope

Because the defect lies in Mojo 1.3.0's Linux x86-64 `-O0` codegen and
`libAsyncRTRuntimeGlobals.so`'s frame-pointer unwinder, no library change can
prevent arbitrary user callbacks from triggering it at `-O0` if user code moves
a $\ge 11$-piece `Variant` or nested `Optional` before allocating.

To close the affected internal async-engine paths with zero `-O3` performance
cost and zero public API change, `src/fp/effects/_async/engine.mojo` isolates
its typed `rebind_var` and callback-evaluation steps in plain (non-`@no_inline`)
private helpers:

- `_take_as` unboxes and rebinds the erased argument in its own callee frame for
  both `IO._bind` and `IO._mapped`.
- `IO._mapped` evaluates `apply_value` / `apply_value_raising` in its own callee
  frame before `_Erased(result^)` allocates.
- `_Boxed._poll_typed` isolates the typed `Step` rebind before `_box_step`
  allocates.

At `-O0`, Mojo keeps ordinary helpers out-of-line so x86-64 `pop %rbp; ret`
restores `__libc_start_main`'s `%rbp` before any subsequent heap allocation or
continuation call. At `-O3`, LLVM inlines all three helpers completely: all four
qualified `-O3` `fiber_churn` binaries retained the exact baseline `.text` size
(`121,499` bytes, 0 out-of-line helper symbols) and showed `+0.0%` overhead on
interleaved `-O3` `IO.map` microbenchmarks (compared with `+5.0%` inline /
`+11.8%` boxed when `@no_inline` was used).

On Linux x86-64 with Mojo `1.3.0 (421b1046)`, the mitigation passed canonical
`qualify.py --client fiber_churn --jobs 1` (**8/8**, normal and 1 MiB stack,
`--audit` passed), focused async regression qualification across `io_engine`,
`io_operations`, `fiber_basics`, `fiber_reporting`, `async_recovery`, and
`race_record` (**32/32**, `--audit` passed), disassembly verification across all
four `-O0` `fiber_churn` routes (`0` `%bp` writes in `engine::invoke` or
`_Boxed::poll`), and `0/120` crashes across 60-trial 3-second ASLR batches on
`fiber_churn-source-O0` and `fiber_churn-package-O0`. All existing assertions,
public types, and qualification limits remain unchanged.

## Mojo 1.2 compatibility

- A struct that stores a function type whose result contains that struct
  crashes the compiler: a callback type returning a node that holds the
  callback is enough. `experiments/async-state-machines/probes/recursive_function_type.mojo`
  reproduces it without the library. The IO engine's callbacks therefore
  receive the run loop through an opaque pointer whose target type the engine
  fixes, and install their result directly. Generic structs that recurse only
  through `OwnedPointer` compile when they declare `__deinit__`.

- An invalid consuming native callback can crash an unbounded borrowing-function
  signature while Mojo infers its native error type. Minimal `def(P) raises E -> R`
  admission reproduces the crash for an owned argument; non-raising signatures
  and signatures with a fixed Error or Never reject the same callback normally.
  This also reproduces on the committed iterator `traverse_tap` boundary before
  target inference changes. Fixing the input type, tightening its movable bound,
  adding a rejecting overload, or defaulting E does not resolve it. Raw native
  inferred-target overloads were therefore not adopted. Library callable metadata
  supports inferred targets; BorrowSignature selects its input, output and error
  before capturing a native callback. The raw crashes remain unsupported probes,
  separate from the supported adapter and library-callable rejection fixtures.

- Direct Result sequencing checks its callback's complete Result type at
  admission, including the stored error's origins. Before this check, a
  factory returning a view of one owner could compile through `before` as a
  Result whose error named another owner, even with the existing body assertion.
  The moved-factory case reproduced on the committed baseline; the unsafe
  program was compiled only. `before`, `followed_by`, `flat_tap`,
  `flat_pair_with` and the library `flat_map` entry point now require this
  equality in their admission predicates. Invalid origins receive ordinary
  diagnostics; valid native and library callbacks retain their original types.

- Mixed Result folds use thin signatures for the native handler. A prototype
  with generic native function traits admitted captures but introduced seven
  additional crashes across fourteen invalid-signature probes, so it was not
  adopted. The thin signatures reject eleven probes normally. The remaining
  three crashes reproduce on the prior committed source: a native success
  handler taking `mut Int` in `fold` or `fold_owned`, or `var Int` in `fold`,
  paired with a valid library error handler. These invalid calls are tracked
  compiler limitations, not passing rejection tests. Capturing callbacks use
  `BorrowSignature.capture` or `as_unary` before entering the library boundary.

- Invalid raw native `while_loop` predicates taking the carry as `var` or `mut`
  can crash Mojo 1.2 during function-trait inference. A minimal call is
  `while_loop(bad, Body(0), 0)` with a valid mutable unary library body and
  `bad(mut value: Int) -> Bool` (or `var value`). Both forms crash on the
  committed baseline and the owned-body prototype; reordering native type
  parameters does not help. Predicates must read the carry. Selected
  `BorrowSignature` adapters and library borrowing contracts retain their
  separate admission checks. The raw crash probes are not passing rejections.
- An invalid native `fori_loop` callback taking its index as `mut Int` can crash
  Mojo 1.2 during inference instead of producing a diagnostic. The minimal
  call is `fori_loop(0, 2, bad, 0)`, where
  `bad(mut index: Int, var carry: Int) -> Int` returns the carry. This reproduces
  on the baseline before owned library-body overloads and on the updated source.
  It remains an unsupported native signature, not a passing rejection test.
  Library bodies use `BinaryContract` and exact metadata constraints; their
  invalid index types receive ordinary diagnostics.

- `std.hash` replaces `std.hashlib`. Native `Dict` hasher parameters require
  `Defaultable & Hasher & Deinitable`; dictionary adapters carry those same bounds.
- Native function traits no longer expose named signature aliases such as
  `F.A`, `F.R` or `F.E`. Callback adapters check the exact structural function
  trait and invoke it directly, retaining the public type and origin admission
  predicates. Forwarding does not inject synthetic function parameters.
- Tuple and variadic-pack `consume_elements` handlers are runtime closures.
  Their explicit reference captures retain the destination slots while each
  source element moves once; this adds no copying requirement.
- Consuming receivers that partially move fields across `try` boundaries are
  rejected. Error adaptation uses the existing receiver helpers, or an owned
  static boundary, so the handler never reuses a partially consumed receiver.
- Inferring a nested native `Result.map_err` or `or_else` call from a generic
  fluent overload crashes this compiler. Those forwards use the shared native
  callback view and Result's existing library-callback entry point.
- Direct generic callback fields can lose their native function witnesses.
  `NativeUnary` and the private lazy adapters use the existing inline optional
  cell, without allocating or copying captures. `NativeUnary.function` becomes
  `function()` for borrowing and `into_function()` for consuming extraction.
- Stored thin pointers need explicit register or memory evidence at `as_unary`
  and `as_binary` admission, just as Capture does. The factories share that
  signature policy.
  Borrowed callback views call their native helpers directly: an extra
  function-valued dispatch policy can corrupt Bool results at O0. The
  [callable architecture](callables.md) describes the shared invocation and
  storage owners.
- A consumed scalar forwarded through the generic borrowing bridge can arrive
  as zero at O0. Mandatory inlining of `invoke_borrowed` preserves the payload
  reference and fixes the effectful reduction example through both import routes.
- An unconstrained variadic pipeline overload outranks the fixed thin-function
  overloads. Inferred library-stage packs now carry their existing callable
  requirements in the signature, allowing plain functions to reach the fixed
  overloads. Explicit-result and explicit-error forwarding remain available.
- Native callback signatures referring directly to `Self` aliases can fail
  plain-function conversion. Result folds and transformations infer callback input
  types independently and require equality with the stored payload in `where`
  clauses. These Result operations use the shared native invocation bridges.
- Explicit `raises Never` callbacks require a literal `Never` signature during
  native dispatch. An implicit no-value return is `type_of(None)`, distinct from
  `NoneType`; discarded Result observers dispatch through its literal signature
  inside the shared borrowing bridge, preserving the existing overload set.
- Stored native pointers with homogeneous keyword packs retain the pack name
  in their type. Mojo 1.2 rejects conversion between `**options` and `**kwargs`
  even in a native-only client. Capture's stored-pointer type uses `**kwargs`;
  the function declaration may retain its own spelling. The maintained
  `capture_native_abi_keyword_name` fixture records this normal compiler
  diagnostic separately from the library's ownership and error rejections.
- Native `map_n` and `par_map_n` overloads use fixed tuple signatures for one
  through eight operands. Mojo 1.2 can crash before checking a variadic pack's
  length, including when both forms are available. These boundaries delegate
  to the existing product runner. Ordinary calls stay the same; explicit extra
  carrier type packs become inferred or individually named carrier types.
  Library callable overloads retain their variadic packs. Inferred `map2` overloads
  infer the second carrier independently, then constrain its exact payload.
- Generic `Piped.then` inferred a native callback's exact error without an
  explicit hint. Piped has since been removed; see
  [removed surfaces](#removed-surfaces).
- Native Result `flat_tap_err` and `attempt_tap` infer the complete callback
  result before checking its stored error and embedded origins in `where`.
  The existing positional `C`/`X` bindings and named `U` binding remain available.
- Native Result outcome handlers infer their result types independently, then
  require equality in `where`. `redeem_with` infers
  the complete returned Result before checking its payloads. This avoids
  conflicts with explicit family bindings while preserving positional callback
  and error bindings, and named `U`/`V` bindings.
- Native family `map` and `flat_map` entries are always inlined. Otherwise,
  captured callbacks forwarded through generic functions can receive invalid
  capture storage at O0 when the entry builds a borrowed reference adapter.
  Invocation and family execution still use the existing shared drivers.
- Native callbacks that mutate owned captures must be marked `@always_inline`
  on Mojo 1.2, including stored borrowing predicates. Without it, a native-only
  reproducer records `[1, 1, 1]` instead of `[1, 2, 3]` at O3. An explicit mutable
  library callable is an alternative. Annotated iterator callbacks retain the
  state-update and destruction checks at O0 and O3.

## Mojo 1.2 qualification

The production Capture and Pipeline APIs select family and native error context
before callback inference. Their maintained invalid-call clients need no explicit
callback-type hints. The [current compatibility inventory](../guides/compatibility.md)
records the verified production checkpoint, scope and pending migration.

The sections below preserve earlier qualification evidence and the legacy
restrictions that remain relevant. Their test counts are historical checkpoints,
not the current suite inventory. The [archived redesign history](https://github.com/Spellbound-Mojo/fp_mojo/blob/fe511cb/docs/content/architecture/mojo12-redesign.md)
records the experiments and the promoted architecture.

### Rejection diagnostics

#### Current API-quality audit

The October 26, 2026 audit at `09f1664` rechecked all 31 rejection fixtures
containing a literal `F=type_of(...)`, `C=type_of(...)` or `G=type_of(...)`
binding. Removing just that binding reproduced a compiler crash in all 31
source-import probes at O0 on Mojo 1.2.0 (2016d0cd). Of these, 21 bind `F`,
nine bind `C`, and one binds `G`. This count includes later `attempt` selector
fixtures; it is not the historical 22-fixture inventory below. Generic forwards
using a symbolic binding such as `F=F` were not part of this removal audit.

A small reproduction needs no FP import. The maintained
[inferred-error client](https://github.com/Spellbound-Mojo/fp_mojo/blob/main/experiments/mojo12-diagnostics/inferred_error.mojo)
passes a consuming callback to a function requiring a borrowing callback.
The paired
[selected-error client](https://github.com/Spellbound-Mojo/fp_mojo/blob/main/experiments/mojo12-diagnostics/selected_error.mojo)
keeps the same invalid convention and fixes only the expected error type.
Both clients are intentionally invalid; the inferred variant records an
unresolved compiler failure under `experiments/`.

```sh
pixi run mojo build -O0 --Werror experiments/mojo12-diagnostics/inferred_error.mojo
pixi run mojo build -O0 --Werror experiments/mojo12-diagnostics/selected_error.mojo
```

The invalid call crashes while inferring the native signature. Replacing
`raises E` with `raises Int` and removing the unused `E` parameter gives a normal
`value passed to 'function' cannot be converted` diagnostic. An overload pair
with separate pure and generic-raising candidates also crashes. Fixing only the
input/result types, defaulting `E` to `Never`, or adding an unconstrained
diagnostic fallback did not repair the tested failures. These observations
identify an inference boundary; they do not establish the compiler's internal
root cause or prove that every possible native encoding fails.

The production solution selects the family, argument conventions and native
error context before callback admission:

| Use | Preferred boundary | Evidence without callback-type bindings |
|---|---|---|
| Container predicates and transformations | `pipeline(values).filter(predicate)`; use `.raising[E]()` before a raising native callback | `context_filter_owned.mojo`, `context_filter_owned_raising.mojo` |
| N-ary combination | `pipeline(value).map_n(others, callback)` | `context_native_nary_arity.mojo` |
| Mutable native capture | `Capture[E].mutable(value).run(callback)` | `capture_m_convention.mojo` |
| Observers and effectful queries | Selected Pipeline `pair_with`, `traverse_tap`, `all_effect` | `context_observers_pair_with_thin_owned.mojo`, `context_effect_queries_all_effect_convention.mojo` |

These APIs preserve their documented ownership and error contracts. A selected
native error does not replace a family's or library callable's error. Passing a
native callback directly to Pipeline also avoids unnecessary `as_unary`
promotion; code that actually needs an owned `Unary` still uses that factory.
There is no new diagnostic guarantee for invalid `as_unary` calls.

This pass retains the legacy signatures and their explicit-binding controls.
Changing execution helpers cannot fix a crash that occurs before a body is
selected, and silently dropping error inference would break valid legacy calls.
The ordinary selected rejection clients remain separate tests; a successful
explicit-binding control is never counted as an ordinary-call fix. The local
removal audit is in `.cache/quality/{diagnostics,result-diagnostics}/report.json`;
the [cold-build comparison](performance.md#mojo-12-api-quality-passes) records
selected diagnostics and valid examples with independent empty caches.

The same production source passed 632 programs/examples and all 1,385 declared
rejection fixtures through fresh precompiled packages at O3 with `--Werror`.
The focused `context_filter`, `context_native_nary` and `capture_m_` inventories
also passed all 116 source/package checks at O0/O3. Each report has unchanged
inputs and clean audits. Reports are in `.cache/quality/final-suite/`,
`final-rejections/`, `final-context_filter/`, `final-context_native_nary/` and
`final-capture_m_/`. The full rejection count includes the legacy explicit-binding
controls; it does not imply that every invalid inferred native call diagnoses
normally.

#### Historical explicit-binding checkpoint

The 22 remaining convention and arity fixtures now bind the callback's existing
native type parameter explicitly. The invalid callbacks and their original
expected diagnostics are retained. Each fixture additionally requires a
`value passed to 'F' cannot be converted` diagnostic (or `C` / `G`, as applicable),
so an unrelated overload or parameter-name error cannot satisfy the test.
Compiler crashes and timeouts still fail; negative clients are never executed.

This is a diagnostic workaround in the tests, **not a transparent fix for the
compiler's invalid-call inference**. Removing the explicit callback type from
these fixtures reproduces the Mojo 1.2 crash. The library's public API and valid
inferred calls are unchanged. As with an incompatible `attempt` selector, an
explicit type lets the compiler reject the bad signature during parameter
binding, before runtime-operand inference:

| Existing parameter | Boundaries covered by these fixtures |
|---|---|
| `F=type_of(callback)` | `mutating`, `as_unary`, Pipeline `pair_with`, `map_n`, `filter`, `filter_not`, `filter_effect`, `traverse_tap`, and Iterated `all_effect` |
| `C=type_of(callback)` | Result and Pipeline projection, recovery and observer callbacks |
| `G=type_of(factory)` | Pipeline `ensure` error factory |

`tests/integration/test_native_rejection_bindings.mojo` supplies valid
counterparts with the same explicit bindings, checking mutable input updates,
retained owned payloads, tuple handling, effectful traversal and Result branches.
The targeted matrix also compiles and runs a minimally corrected counterpart
for each of the 22 negative clients. All 180 checks pass through source and
fresh package imports at O0/O3 with `--Werror`, with unchanged inputs and clean
audits (`.cache/mojo12-rejection-binding/qualification/report.json`).

That earlier checkout passed these complete gates on Mojo 1.2.0 (2016d0cd),
Linux x86-64, with `--Werror`:

| Check | Result | Report under `.cache/mojo12-rejection-binding/` |
|---|---|---|
| All rejection fixtures, fresh package at O3 | 712/712 pass; zero crashes, unexpected acceptances, executions or audit failures | `compile-fail/report.json` |
| Full positive suite, the same package at O3 | 332/332 programs pass; zero audit failures | `suite/report.json` |
| All 57 documentation examples, source/package at O0/O3 | 228/228 checks pass | `docs-examples/report.json` |

All three reports have unchanged inputs. The rejection result qualifies the
explicitly bound fixtures; it does not qualify the original unhinted invalid
calls. The source snapshots and failing reports from before this workaround
remain in `.cache/mojo12-rejection-binding/original/` and
`.cache/mojo12-remaining/compile-fail/report.json`. The fixture comments identify
the binding to remove when checking whether a future compiler fixes inference.

The observer and inference results below record the preceding checkpoint;
its 22 failing rejection fixtures are the ones updated here.

### Observer storage and exact callback inference

The October 25 compatibility pass preserves the admitted borrowing signature in
lazy observer storage, using the existing inline optional cell. This keeps its
native destruction witness when the callback returns an origin-bound value.
Lazy calls retain mutable access to owned captures. No-value calls recover the
literal native signature, including the register-argument form; eager calls
reuse the existing register dispatcher. The regression exercises pointer
identity, repeated pulls, abandonment before the first pull, capture mutation
and exactly-once destruction.

Native Result `map_err`, `or_else`, `fold` and `fold_owned`, terminal folds and
predicates, lazy `scan_left` and `filter_map`, native loop results and Piped
filter results now infer callback types before checking exact equality with the
requested types. Invocation uses the actual native signature. The shared fold
bridges adapt only types whose equality is established by the public constraint;
origins, ownership, evaluation order, cleanup and exact errors remain unchanged.
Existing positional callback/error bindings and named requested result types
are retained. Generic user forwarders may need the same separation to diagnose
invalid calls: infer the actual result as `R`, then require
`R == Optional[U]`, for example.

Three combined rejection fixtures were split so the compiler checks each bad
call independently. Seven fixtures now expect the constraint diagnostic that
replaces their former inference crash. Five positional-family fixtures retain
their original call and check Mojo 1.2's ambient-error diagnostic; five companion
fixtures bind `I=` and check the intended family constraint. A positional family
type can also bind the native error parameter of a Result-specific overload.
This diagnostic ambiguity does not require changing valid positional calls or
restricting the set of native error types.

Full compatibility remains incomplete. Some invalid argument conventions and
callback arities still crash during overload inference. An incompatible
`attempt` selector still needs `F=type_of(callback)` for a normal diagnostic;
the supported convention selectors and four adapters are unchanged. Compiler
crashes remain failing tests, and rejection clients are never executed.

Targeted qualification on Mojo 1.2.0 (2016d0cd), Linux x86-64, passes with
`--Werror` through source and package imports at O0/O3:

| Coverage | Result | Report |
|---|---|---|
| Callback inference, origins, ownership, lazy observers and positional bindings | 432/432 checks pass | `.cache/mojo12-remaining/qualification-v3/report.json` |
| Positional and named-family rejection diagnostics | 40/40 checks pass | `.cache/mojo12-remaining/family-qualification-v2/report.json` |

Both reports have unchanged inputs and clean per-case audits. The promoted
library also passes the following complete gates:

| Check | Result | Report under `.cache/mojo12-remaining/` |
|---|---|---|
| Positive suite, fresh package at O3 with `--Werror` | 331/331 programs pass; zero audit failures | `suite/report.json` |
| Rejection suite, the same package at O3 with `--Werror` | 690/712 pass; 22 compiler crashes | `compile-fail/report.json` |
| All 57 documentation examples, source/package at O0/O3 | 228/228 pass | `docs-examples/report.json` |
| Source and precompiled package builds | Both precompile and run the native core client successfully | `build-source/report.json`, `build-precompiled/report.json` |
| Python tooling | 36/36 tests pass | `tooling-v2.log` |

The rejection failures fell from 58 to 22, with no newly failing fixture.
All 22 are compiler crashes: 19 involve wrong native argument conventions and
three involve callback arity or tuple unpacking. No negative client was
unexpectedly accepted or executed. The rejection audit reports two entries per
crash; there are no unrelated audit failures or input changes. The remaining
fixture inventory is `.cache/mojo12-remaining/remaining-rejection-failures.json`.
The separate unhinted-selector reproducer still crashes against the promoted
package (`selector-without-hint/report.json`); the explicit-`F` diagnostic
fixtures pass in the rejection suite.

### Earlier qualification checkpoints

The following checkpoints record earlier stages of the migration. Their
remaining-failure counts are superseded by the results above.

On October 24, 2026, the environment used stable Mojo 1.2.0. The migration
was still in progress on Linux x86-64. These checks did not cover macOS
or GPU execution.

| Check | Result |
|---|---|
| Locked default environment | Compiler reports `Mojo 1.2.0 (2016d0cd)` |
| Whole-package precompilation | Passes with `--Werror` |
| Standalone test modules, source at O0/O3 | 232/257 at each level; the same 23 compiler crashes and 2 compilation errors remain at each level; all compiled tests run successfully |
| Compile-failure fixtures at O3 | 560/673 at the broad checkpoint; 24 additional fixtures subsequently match their declared rejection in the focused run below |
| Runnable examples, source/package at O0/O3 | 188/220 at the broad checkpoint; the four regressed generic-pipeline runs subsequently pass |
| Python tooling tests | 36/36 pass, including GNU time resource accounting |
| Strict documentation build and generated-overload check | Pass |

The earlier source report is `.cache/mojo12-source-o0-o3-4/report.json`:
464/514 test runs pass, with 12 more passing modules at O3 and no regressions
against `.cache/mojo12-fix-individual-o3-3/report.json`. The broad rejection and
example checkpoints are `.cache/mojo12-fix-rejects-6/report.json` and
`.cache/mojo12-fix-docs-5/report.json`. Inputs were unchanged during each run.
The rejection checkpoint contains 107 compiler crashes, 5 diagnostic mismatches
and 1 unexpected acceptance before the focused fixes below. Compiler crashes
are failures, never successful rejection checks.

The broad runs exposed a regression in explicit `raises Never` thin function
pointers stored by `as_unary`. Literal `Never` dispatch fixes the four affected
test modules at O0/O3 and the generic-pipeline example through both import
routes. The focused reports are `.cache/mojo12-thin-never-matrix/report.json`
(26/28 pass; the remaining two runs reach the existing `attempt` blocker) and
`.cache/mojo12-thin-never-docs/report.json` (4/4 pass).

The native entry fix passes 48 source/package checks at O0/O3 in
`.cache/mojo12-native-entry-matrix/report.json`. The Result and fluent outcome
fixes pass 152 source/package checks at O0/O3 in
`.cache/mojo12-positional-outcome-matrix/report.json`, including explicit
positional error and callback bindings. Its focused rejection companion,
`.cache/mojo12-positional-outcome-rejects/report.json`, passes 69/80: 24 more
declared rejections than the broad checkpoint, with no previously passing
fixture regressing. Six compiler crashes and five incidental error-context
diagnostics remain failures. Each report records unchanged inputs during its
run. The affected examples also pass all 12 source/package checks at O0/O3 in
`.cache/mojo12-positional-outcome-docs/report.json` and
`.cache/mojo12-native-entry-docs/report.json`. These focused checks do not
replace complete package, rejection and example reruns.

The earlier 2026-10-23 baseline had 487/673 declared rejections and 118/220
example runs passing. All four grouped package executables failed compilation;
standalone modules are being used to isolate failures. The O0 scalar-forwarding
runtime failure in `effectful_reductions.mojo` has since been corrected.

Outstanding work includes `attempt` overload inference, remaining fluent error
and outcome overload conflicts, `scan_map` result inference, stored callbacks
with implicit void returns, generic native witnesses, and rejection fixtures.
Result-specific `Piped` combinators retain their existing positional type
bindings. Compatibility fixes must preserve those bindings.

The old `Piped.then` rejection has been replaced with positive exact-error
propagation coverage and a rejection for an incompatible enclosing error type.
The broad checkpoint unexpectedly accepted `terminal_fold_until_result.mojo`
despite distinct embedded origins for the requested break payload and callback
result. The subsequent [origin and pipeline fixes](#origin-checks-and-one-stage-pipelines)
address this contract regression. Ownership, origins and error guarantees must
not be relaxed to obtain a passing baseline.

The grouped package suite, compile-time budget and device checks have not been
requalified. Existing performance numbers remain Mojo 1.1 measurements.

### `attempt` inference on Mojo 1.2

Keyword-pack callbacks now use `attempt_kwargs(function, ...)`, including when
the pack is empty. Ordinary positional calls retain `attempt(function, ...)`.
Both entry points retain the existing result/error inference and native
argument conventions; the name separates their overload candidates. In the
source checkpoint above, 19 of the 25 remaining modules first fail at `attempt`;
resolving those first failures may expose other blockers.

Library-independent overload probes isolate an inference failure. A pair of
overloads accepting `F: def() raises E -> T` and
`F: def(var **kwargs: K) raises E -> T` crashes when resolving a plain raising
function, even though one overload matches. Fixing both the result and keyword
value types still crashes while `E` is inferred. Borrowed capturing callbacks
also reproduce the crash.

The controls in `.cache/mojo12-attempt-v1/controls-report.json` were compiled
at O0 and O3 on Mojo 1.2.0 (2016d0cd):

| Probe | Outcome at both levels |
|---|---|
| Non-raising callbacks and signatures | Expected overloads selected |
| Literal `raises Error` or `raises Int` signatures | Expected overloads selected |
| Generic `raises E`, with `[E=Error]` supplied at each call | Expected overloads selected |
| Keyword overload alone, with matching keyword callbacks | Expected overload selected, including an empty pack |
| Generic `raises E` inferred across positional and keyword signatures | Compiler crash |
| Infer an unconstrained callback first, with a separate defaulted signature parameter | Compilation error: result and keyword value types cannot be inferred |

These probes check inference and overload selection, not complete forwarding
semantics. Fixing the error type or adding caller hints does not satisfy the
existing inferred API. Signature aliases and parameter reordering also failed
to avoid the crash in exploratory probes, motivating the separate keyword
entry point.

The split alone does not complete forwarding compatibility. The first source
run at O3, `.cache/mojo12-attempt-kwargs/initial-source/report.json`, passes
4/21 affected modules: `test_errors` and `test_cq_closure_operations` newly pass,
and the previously passing keyword-value ownership and `attempt_once` tests
remain passing. At that checkpoint, read callbacks still matched mutable
overloads ambiguously; consuming and mutable argument inference still crashed. The keyword
integration module now reaches an implicit-void callback witness failure.
No argument conventions or error types have been weakened to bypass these
remaining failures.

The final focused report,
`.cache/mojo12-attempt-kwargs/qualification/report.json`, checks source and
precompiled imports at O0/O3 with unchanged inputs. Package precompilation
passes with `--Werror`. Five of 22 selected test modules pass in all four
combinations (20/88 runs), including the new entry-point regression covering
empty packs, exact inferred errors, generic forwarding and borrowed captures.
The other 17 modules fail compilation at both levels and through both routes;
no compiled positive program fails at runtime. The source comparison confirms
the two newly passing modules above and no regression among the selected
previously passing modules.

The five affected documentation examples pass 8/20 runs: `foundations` and
`attempt_once` pass through both routes at both levels; `attempt_generic`,
`results` and `job_router` remain compilation failures. At O3, the selected
rejection fixtures pass 44/94 source/package checks; 48 runs crash the compiler
and two report an incidental error-context diagnostic. No rejection fixture
is unexpectedly accepted. These focused results do not replace a full-suite
qualification.

### Ranking read and mutable `attempt` overloads

`attempt` and `attempt_kwargs` now add one defaulted compile-time parameter
per mutable argument to their mutable overloads. Mojo 1.2 admits a read
callback where a mutable callback is expected without charging a conversion
penalty. Its final overload tie-breaker prefers fewer parameter bindings, so
these defaults let an otherwise equally suitable read overload win. They
follow `F`, preserving existing positional callback type bindings, and do not
add runtime arguments or change how a callback executes. Callers leave them
at their defaults. This uses the pinned compiler's
[overload ranking implementation](https://github.com/modular/modular/blob/mojo/v1.2.0/Mojo/lib/MojoParser/OverloadFitness.cpp#L218).

The initial source comparison at O3 passes 6/22 affected modules, up from
5/22 after the keyword split. `test_attempt_forwarding_borrowed` now passes;
the larger forwarding tests proceed past their read ambiguity to existing
consuming or mutable inference crashes. The new `test_attempt_borrow_ranking`
regression checks a move-only input borrowed repeatedly, generic read
forwarding, positional callback type bindings, exact errors, captured
callbacks, and two shared arguments referring to the same owner, including
keyword-pack calls.

The final focused run, `.cache/mojo12-attempt-ranked/qualification/report.json`,
precompiles the package with `--Werror` and checks source/package clients at
O0/O3. Seven of 23 selected test modules pass in all four combinations (28/92
runs), including the new regression; 16 modules still fail compilation. The
`job_router` example also now passes in all four combinations, bringing the
five selected examples to 12/20 runs. No previously passing selected case
regresses. Rejection fixtures pass 88/188 checks across both levels and routes;
none is unexpectedly accepted. Inputs remained unchanged during verification,
and every passing case has a clean audit. This remains focused verification,
not a replacement for the broad qualification above.

Effect unification was tested alongside ranking and was not adopted. Although
the compiler infers `E = Never` for non-raising callbacks, some resulting calls
lose their native closure witness when instantiated. Replacing each
pure/raising pair with a single `raises E` overload reduced the same source
selection to 3/22 passing modules. Isolated probes also still crash while
matching an incompatible convention, including with `E: AnyType`; this happens
before overload ranking. Separate pure and raising signatures remain necessary
for the currently working API. Prototype comparisons and logs are under
`.cache/mojo12-attempt-ranked/`; full `attempt` compatibility remains incomplete.

### Keyword no-value returns

Zero-prefix `attempt_kwargs` calls now invoke native callbacks through
`callables.native._call_native_keywords`. As with the existing borrowed native
dispatcher, the helper receives `F` without a native signature bound and
recovers the literal no-value or explicit `Never` signature before invoking
it. Recovering that signature inside the original `F: def(...) -> T` overload
retains the wrong generic result witness. Result wrapping and error capture
remain in `attempt_kwargs`, and the public signatures are unchanged.

`test_attempt_keywords_void` covers generic forwarding, empty packs, overlapping
keyword names, exact typed errors, `StopIteration`, explicit `Never`, the
distinction between native no-value returns and `NoneType`, and cleanup of
owned keyword values on success and failure. Ordinary zero-argument and
consuming wrappers in `test_attempt_generic` also use `attempt` again; those
four calls had been incorrectly renamed during the keyword split.

The native-library report at
`.cache/mojo12-attempt-adapters/native-qualification/report.json` precompiles
with `--Werror` and checks source/package imports at O0/O3. Nine of 24 selected
test modules pass in every combination (36/96 runs). The existing keyword
integration test is restored, and the new void regression passes; 15 modules
still crash during compilation. Previously passing selected cases remain
passing. Examples remain at 12/20 runs and rejections at 88/188 checks, with no
unexpected acceptance. A subsequent four-case run at
`.cache/mojo12-attempt-adapters/void-final/report.json` also verifies owned
keyword cleanup when the no-value callback raises.

### Convention adapters

`fp.data` now exports `mutating`, `consuming`, `mut_owned` and
`mut_owned_kwargs`, also available from the compatibility module
`fp.data.result`. They admit one signature family before `attempt` sees the
callback: one mutable argument, one owned argument, a mutable/owned pair, or
that pair followed by a native homogeneous keyword pack. Existing native
overloads remain available. The [reference](../reference/data.md#select-a-native-argument-convention)
shows the four call forms.

The private native views deliberately have no `__call__` method, so they do
not participate in competing native closure-trait matches. They borrow the
callback, retain its exact type and origin, and use the existing native unary
view for consuming calls. Copying a view copies only its borrowed handle.
The Result bridge transfers one consumed argument bundle from
`callables._arguments` through `_BoundThunk` to `data._attempt._attempt_once`. The thunk
borrows the callback and consumes the argument bundle. The same call
captures success or the declared error for library thunks.
Native invocation delegates to `callables.native`, including the literal
no-value and explicit `Never` signatures required by Mojo 1.2. The shared
owned unary dispatcher also serves `NativeUnary` and pipeline stages.

Separate pure and raising factories preserve native signature evidence.
Valid calls infer their argument, result and error types, including through
generic forwarders. A saved adapter may be reused while its callback remains
alive and unmoved. No ownership or origin checks are bypassed. Owned captures
that mutate still need the existing `@always_inline` workaround.

The prototype was qualified before promotion through source/package at O0/O3
in `.cache/mojo12-attempt-adapters/qualification-v2/report.json`: all 20
adapter-client runs, 36 supported-native controls and four `job_router` runs
passed. Rejection clients passed 32/36 checks; all four failures were compiler
crashes when applying `mutating` to a consuming callback. This reproducer is
now `tests/compile_fail/attempt_adapter_wrong_convention.mojo`. Its expected
diagnostic remains a normal type rejection; a compiler crash is a failure.

Permanent regressions cover reusable captured callbacks, exact errors,
mutation before failure, nested Results, `StopIteration`, no-value returns,
move-only cleanup and external origins. Rejection fixtures cover aliasing,
use-after-move, moving a callback while its view is live, read-only inputs,
and incompatible error origins. The two generic ownership clients and the
pipeline error client use the public adapters, as do the Result examples.

The promoted-library report at
`.cache/mojo12-attempt-adapters/promoted-qualification/report.json` precompiles
the whole package with `--Werror` and records these source/package O0/O3 results:

| Scope | Result |
|---|---|
| Six adapter modules, including generic ownership and origins | 24/24 runs pass |
| Thirteen existing native, callable and ownership controls | 52/52 runs pass |
| Adapter, generic transaction, Result and job-router examples | 16/16 runs pass, including their documented output |
| Nine rejection fixtures | 32/36 checks pass; the incompatible adapter fixture crashes in all four combinations |
| Migrated pipeline error client | 0/4 runs pass; it now reaches a separate native witness failure in the one-stage `pipe(2, same)` call, where `same` declares `raises Never` |

Inputs stayed unchanged during the run, and every passing case has a clean
audit. The normal grouped source suite at O3 also passes all five modules
selected by `--filter attempt_adapter`, with no audit failures. Documentation
checks and all 36 tooling tests pass. This is focused qualification, not a new
full-library baseline.

Additional probes confirm that storing a plain no-value callback with
`as_unary(f).call(...)` still loses native signature evidence, for both pure
and explicit `Never` callbacks. The isolated probes fail with both the original
owned unary dispatcher and the promoted dispatcher; the borrowed `consuming`
adapter passes. Reproducers and comparison logs are under
`.cache/mojo12-attempt-adapters/stored-void-*`. The no-value adapter fix does
not establish support for every stored native callback.

Full compatibility remains incomplete: these four adapters do not cover all
two-argument conventions or all keyword prefixes. Selecting an incompatible
adapter can still crash the compiler inside the factory. Runtime performance
has not been requalified. The adapter mechanism is a library workaround for
the pinned compiler, not a change to its overload rules.

### Compile-time convention selectors

`attempt` and `attempt_kwargs` support an optional named compile-time selector,
for example `attempt[owned_mut=True](function, first^, second)`. Only the
owned/mutable native overload pair declares that parameter name. In the tested
calls, unrelated families are excluded before incompatible native-signature
inference can crash. The selector is appended after existing parameters, so
the positional `F` binding is preserved. The selector must be `True`; a signature
constraint rejects `False`. Existing adapters remain supported. Selection does
not change callback borrowing, argument ownership, origins, evaluation order or
the exact result/error types. The following experiments established the design
before its promotion into the library.

The library-independent pilot passes correct read, mutable and owned selectors
at O0/O3, including a generic consuming forwarder and a captured read callback.
The same consuming forwarder crashes without a selector. Supplying `E=Never`
also fixes that small reproducer; this does not establish error hints as a
general replacement for convention selection. Unknown selector names receive
normal diagnostics, but selecting an incompatible existing convention still
crashes the compiler.

Adding selectors to copies of the twelve remaining `attempt` modules restores
seven at O0. Adding selectors at their overloaded `capture` and `forward`
boundaries restores two more. A library hint cannot repair inference that
already fails in the caller's own overload set. These copies also replace the
four existing adapters with direct selected calls, exercising the proposed
alternative without changing the original test sources.

Selection exposes separate no-value and explicit `Never` invocation failures.
A second prototype routes owned unary calls through `_call_native` and mutable
unary calls through `_NativeMutatingRef.invoke`. A private mutable/keyword view
uses the same literal-signature handling as the existing mixed keyword view.
These six overload-body adjustments restore two further modules. They are
invocation changes in addition to the selector experiment, not evidence that
selector parameters alone resolve all eleven modules.

The final `.cache/mojo12-attempt-selectors/qualification-v2/report.json`
precompiles the prototype package with `--Werror` and records:

| Scope | Source/package at O0/O3 |
|---|---|
| Twelve affected modules, with selectors and invocation adjustments | 44/48 runs pass; eleven modules pass in every combination |
| Ten unchanged controls, including adapters and inferred/positional bindings | 40/40 runs pass |
| Selected calls with external result/error origins and positional `F` bindings | 4/4 runs pass |
| Seven rejection clients | 24/28 checks pass; selecting the wrong convention crashes in all four combinations |

All inputs stayed unchanged during qualification, and every passing case has
a clean audit. Rejections cover use-after-move, mutable aliasing, captured
aliasing, read-only inputs, incompatible error origins and unknown selector
names. No rejection client is unexpectedly accepted or executed.

The remaining positive failure at this checkpoint was
`integration/test_attempt_forwarding.mojo`: a captured no-value callback with
a default-convention `Int` argument loses its native closure witness. Separate
O0 probes reproduce this through the existing `consuming` adapter as well as
the selected call. Explicit `var Int` callbacks pass, with either an omitted
result annotation or `-> None`. Direct admission through a literal no-value
signature also passes; forwarding from the generic `-> R` signature does not.
This narrows the remaining investigation to retaining native signature evidence
and does not justify changing the callback's public convention.

Scalar default arguments use the native owned signature family, and overloaded
user forwarders may need their own selectors. The promoted signatures validate
the Boolean value, unlike the original prototype. Neither these selectors nor
their focused qualification resolves the separate lazy observer failure or
establishes complete library compatibility.

### No-value register arguments and selector diagnostics

The shared owned unary dispatcher now preserves the register convention when
recovering a native no-value signature. A default `Int`, `Float64` or `Bool`
argument is passed in a register, whereas rebuilding `def(A)` with only a
generic `Movable` bound describes an argument passed in memory. The latter
signature can lose the callback's native closure witness on Mojo 1.2.

For a `TrivialRegisterPassable` argument, the dispatcher retains that bound
when checking and invoking the callback's literal no-value signature. Pure,
typed-error and explicit `Never` paths share `_call_native_register_void`.
The existing memory convention remains available for callbacks that use it.
No public signature, callback convention, ownership rule or result/error type
changes. In particular, a native no-value result remains distinct from
`NoneType`. Both this fix and the selector API are in the library.

`ownership/test_native_register_void.mojo` covers two generic forwarding
layers, reusable borrowed adapters, stored move-only captures, destruction
counts, default scalar arguments, mutation before an error, exact inferred
errors, thin functions, `NoneType` and explicit `Never` through `pipe`.

The promoted dispatcher passes all forty focused checks against the actual
library: seven positive modules and three ownership/origin rejection fixtures,
each through source and package imports at O0/O3 with `--Werror`. Package
precompilation succeeds, inputs remain unchanged during the run, and all audits
are clean. The report is
`.cache/mojo12-attempt-followup/canonical-qualification/report.json`.

The updated selector prototype was qualified with `--Werror` at O0/O3 through
source and package imports in
`.cache/mojo12-attempt-followup/qualification/report.json`:

| Scope | Result |
|---|---|
| All twelve affected modules | 48/48 runs pass |
| Fifteen existing controls | 60/60 runs pass |
| Register-argument and origin/positional-binding regressions | 8/8 runs pass |
| Seventeen rejection clients | 64/68 checks pass; the four failures remain wrong-convention compiler crashes without an explicit callback type |

Inputs remained unchanged and passing cases have clean audits. No rejection
was unexpectedly accepted or executed. These historical results include the
prototype's previous selectors and invocation changes, not just the register
fix. Those selector and invocation
changes are now promoted together; permanent tests retain all twelve affected
modules, positional bindings, origins and the diagnostic workaround.

There is a tested diagnostic workaround for an incompatible selector:
`attempt[mutable=True, F=type_of(function)](function, value)`. Supplying `F`
explicitly moves its validation into parameter binding, before runtime-operand
inference; the pinned compiler's
[inference order](https://github.com/modular/modular/blob/mojo/v1.2.0/Mojo/lib/MojoParser/ParamInf.cpp#L1858)
explains the distinction. All forty checks of ten explicit-type rejection
clients pass, covering pure, typed-error, `Never`, captured, binary, keyword,
no-value and generic callbacks. Valid calls can continue to infer `F`.

This does not make a wrong selector without the hint diagnose normally. Late
constraints, deferred signature parameters, extra literal no-value overloads,
trait composition and equality-based admission either still crash or reject
valid calls in the isolated probes. Scalar-specific public overloads were also
discarded. The library has no proven transparent guard for this compiler bug;
the original rejection remains a failing check. Compiler and standard-library
changes are outside the project scope, and the separate lazy observer failure
has not been resolved by this work.

### Promoted selector qualification

The selectors and six native invocation adjustments are now implemented in
the library. All 52 native signatures retain their existing parameters and
positional bindings, with a distinct optional selector appended at the end.
The new signature constraints reject `False`. The twelve affected modules
now call the supported selectors; their assertions and expected values are
unchanged. Existing adapters remain covered by unchanged control modules.

Mojo 1.2.0 (2016d0cd), Linux x86-64, with `--Werror`:

| Scope | Result | Report under `.cache/mojo12-attempt-promotion/` |
|---|---|---|
| Twelve affected modules, fifteen controls, two ownership/origin regressions and twenty rejection fixtures, source/package at O0/O3 | 196/196 checks pass | `qualification/report.json` |
| Seventeen older rejection fixtures migrated to selectors without changing expected diagnostics, source/package at O0/O3 | 68/68 checks pass | `rejection-qualification/report.json` |
| All 57 documentation examples, source/package at O0/O3 | 228/228 checks pass with their reviewed output | `docs-examples/report.json` |
| Full positive suite at O3, excluding diagnostic benchmarks | 328/329 programs pass when combined with the focused checks and separate verification of the blocked batch | `suite/report.json`, `blocked-batch/report.json` |

The full suite's runtime-1 batch cannot build because
`test_combinator_expansion.mojo` still loses its lazy observer destruction
witness. Twelve other programs in that batch pass in the focused matrix;
the remaining 47 pass in separate package builds. The other three batches
pass all 269 checked programs. Inputs stayed unchanged during each run, and
every passing case has a clean audit. Strict documentation and API checks pass.

The initial full rejection gate passes 629/704 fixtures. All 75 failures also
reproduce against the library before selector promotion, with the same
classification: 70 compiler crashes and five diagnostic mismatches
(`baseline-rejections/report.json`). Seventeen of those fixtures now select
their native convention and pass all four rechecks. Combining those results
leaves 58 existing failures: the known incompatible-adapter crash and 57
fixtures outside `attempt`. The original full rejection report remains failed;
these failures are not counted as successful rejections. No invalid client
was accepted or executed.

An incompatible selector without an explicit `F` hint also still crashes in
the promoted package; `known-compiler-issue/report.json` retains that failure.
The explicit-`F` workaround is covered by permanent rejection fixtures. This
promotion restores the twelve positive modules without claiming complete
Mojo 1.2 compatibility.

### Origin checks and one-stage pipelines

The `fold_until` origin discrepancy was a real admission defect. A stronger
compile-only reproducer returned a read-only `Span` of a local List through a
callback declaring a different break origin. The uncorrected library accepted
it; the reproducer was never executed. A direct return of that local Span was
rejected by native origin checking. Type equality evaluated in an ordinary
body did not distinguish the two borrowed Span types, so a body assertion
would not establish the required guarantee.

Both free and fluent native `fold_until` now infer the callback's actual break
type as `Q`, separately from the requested `B`, and require `Q == B` in their
public signature. `B` defaults to `Q`, keeping inferred calls, named `B=` and
existing positional callback type bindings. The driver runs with the exact
callback type, and only the final result is rebound under the checked equality.
Pure and raising local-escape fixtures exercise both entry points; valid tests
check pointer identity, empty input, errors and generic forwarding. The original
rejection fixture now constructs `Break` from the other origin instead of only
returning `Continue`.

One-stage `pipe` now sends explicit `raises Never` callbacks through
`callables.native._call_native_never`. The existing owned unary dispatcher uses
the same helper, which retains literal thin, closure and no-value signatures.
Its input/result bounds remain `Movable`, preserving the existing `pipe`
contract. Other error channels retain their existing dispatch. Regression
coverage includes generic forwarding, reusable move-only captures, owned
arguments, destruction counts and native no-value returns.

That migration pass also updated 45 calls in nine existing test modules to
the four approved `attempt` adapters. Those modules still contained other
conventions, including one-prefix keyword callbacks and additional binary
combinations, so migration of those calls alone did not qualify whole modules.
An exploratory invalid `Continue`-payload origin case also still crashes during
inference; it is not counted as a successful rejection. The stored no-value
`as_unary` limitation and generic terminal predicate conversion failure were
separate from the one-stage pipeline fix; the next pass below addresses them.

The focused report `.cache/mojo12-followups/qualification-v2/report.json`
precompiles the whole package with `--Werror`. All 24 selected positive modules
pass through source/package at O0/O3 (96/96 runs), including the previously
blocked pipeline integration test. Three examples pass with their documented
output in all four combinations (12/12). Rejection checks pass 44/48: the
original break-origin fixture and all four local-escape fixtures pass; the four
failures are the pre-existing compiler crash in
`terminal_fold_until_input.mojo`. No selected rejection is unexpectedly accepted.
All nine partially migrated modules still fail at unsupported calls at source
O0/O3 (0/18); their first blockers include owned/read or read/owned pairs,
mutable/read pairs, and one-prefix keyword callbacks. No tests or call shapes
were removed to obtain these results. Inputs stayed unchanged during the run,
and every passing case has a clean audit. Documentation, API metadata and all
36 tooling tests pass. This remains focused verification rather than a new
full-library baseline.

### Scan admission and remaining native callback boundaries

Native `scan` and `scan_map` now infer the entire callback result as `R`, then
constrain `R == Tuple[A, Y]` in the public signature. This avoids the Mojo 1.2
crash while inferring the tuple pack inside a native return type. The eager
bridges retain that same admitted `R` and rebind only under the equality
constraint. Explicit `raises Never` steps use the canonical native binary
dispatcher, preserving its literal error signature. The existing carry transition, scheduler, iterator driver and
cleanup paths are unchanged. Native inferred calls, `scan`'s positional
unroll/length bindings, `scan_map`'s positional type bindings and library
`Binary` calls remain available. Generic forwarding helpers that admitted
`F: def(var A, var X) -> Tuple[A, Y]` need the same whole-result spelling and
may need to pass `Y=Y` when forwarding the still-symbolic result.

Stored native callbacks with no return value now have literal thin admission
in `as_unary`, and the canonical unary dispatcher preserves their no-value
thin signatures. This is distinct from a callback explicitly returning
`NoneType`. Both remain supported, as do pure callbacks, typed errors and
explicit `raises Never`. Tests exercise copied plain callbacks, moved inputs,
repeated calls, borrowed and moved-out access, and move-only captures with
exact destruction counts.

`find`, `any` and `all`, including their fluent forms, now preserve plain
raising predicates as thin functions. This avoids Mojo 1.2's failing
thin-to-closure conversion when the caller explicitly binds `E=Never`.
A small thin invocation bridge feeds the existing terminal drivers. The
generic closure overloads and their positional `F` binding remain available.
User-written generic forwarding layers that admit plain functions also need
a thin overload if they explicitly bind `Never`; changing only the library
cannot repair a conversion that fails before reaching it. Integration tests
exercise two such layers, and separate tests retain captured predicates.

The separate lazy observer problem involving a callback that borrows an owner
and returns a span into it remains unresolved. Storage-only experiments did
not preserve both invocation and destruction witnesses and were not promoted.
The remaining `attempt` modules were subsequently restored by the convention
selectors above; the existing four adapters remain in place.

Verification for that earlier checkpoint:

- `.cache/mojo12-rest/source-matrix/report.json` passes 256/269 test modules at
  both O0 and O3. The same 13 modules fail at both levels: twelve `attempt`
  modules still encounter unsupported native convention combinations, and
  `test_combinator_expansion` encounters the lazy observer destruction witness.
  This checkpoint preceded the final explicit-`Never` scan dispatch change.
- `.cache/mojo12-rest/qualification/report.json` precompiles the package with
  `--Werror` and passes 54 positive package runs, 68 source/package rejection
  checks and 16 example runs, all at O0/O3.
- After adding the explicit-`Never` scan fix and its ownership test,
  `.cache/mojo12-rest/final-followup/report.json` precompiles the final package
  and passes all 32 positive runs, 24 rejection checks and four example runs
  across source/package and O0/O3. The scan tests include distinct external
  origins, incompatible carry/output origins, positional bindings, native
  generic forwarding, moves and destruction counts.

Every report records unchanged inputs, and every passing case has a clean
audit. Documentation, generated API/export metadata and all 36 tooling tests
pass. This is still partial Mojo 1.2 qualification: the remaining modules and
other previously recorded rejection crashes are not counted as successes.


### Callback admission simplification probes

Admitting native callbacks directly accounts for 2,930 of the 7,461 public
definitions in `src` at `2e802fd`; `Pipeline` alone has 1,317. These probes
ask which overloads Mojo 1.2 actually requires. They ran on scratch copies;
`src` is unchanged.

**What cannot collapse further.**

- A plain function keeps its exact thin type only in an unconstrained
  `F: AnyType`: there `F == def(Int) thin -> Int` is true and
  `conforms_to(F, def(Int) -> Int)` is false, and the reverse for a closure.
  Once bound to a closure-typed parameter, the two are indistinguishable.
- The signature cannot be read back from an opaque `F`: a generic body is
  checked before `F` is known, so `type_of(_result(f))` does not resolve. One
  generic overload per operation is therefore not possible.
- An `@implicit` constructor from a function type cannot infer the result
  type `R`, so a single callback type with implicit conversion does not work.

**Value-first free functions.** With the carrier before the callback
(`map[I](value, f)`, as in Cats' `Functor[F].map(fa)(f)`), the element type is
known when the callback is matched. The `Pipeline` spelling
`def(var _NativeOwnedArg[I.Element[V]]) thin -> R` then resolves, and the
argument register variants disappear. The callback-first order cannot use it.

**Required forms.** Each was found by removing it and observing a failure:

| Callback | Forms | Evidence |
|---|---|---|
| Library callable | one | — |
| Shared view | one (unary) | unchanged |
| Closure | pure and raising | The raising form does not infer `Never` for generic code forwarding `F: def(var T) -> U`. |
| Closure input | inferred, then related in `where` | Spelling the closure input with the value-dependent element (`C: def(var I.Element[V]) ...`) segfaults the compiler on a mismatched callback; inferring `A` and requiring `I.Element[V] == A` rejects it. The same holds for the binary accumulator. |
| `Pipeline` closure error | fixed: `raises Self.E` and `raises Never` | A single inferred-error closure form segfaults on wrong arity, convention or `mut` (19 rejection fixtures); the fixed forms reject them. |
| Plain function, pure | memory and register result | A stored pointer such as `var f: def(var Int) thin -> Int` fails with "function type conversions between closures not supported yet" without the register-result form. |
| Plain function, raising | one result bound | Stored raising pointers work with register and memory results. |
| Plain function, borrowing, pure | payload with and without `TrivialRegisterPassable` evidence | Without it, the shared borrowing invocation fails at instantiation. |

**Counts per operation.**

| Entry point | Now | Probed minimum |
|---|---|---|
| Free unary (`map`, `flat_map`, `traverse`, unary iteration traversals) | 12 | 7, value-first |
| Free borrowing (`any_effect` and the other borrowing reductions) | 11 | 8, value-first |
| Free binary (`fold_effect`) | 19 | 6, value-first |
| `Pipeline.map`, `Pipeline.flat_map` | 9 | 8 |
| `Iter.traverse` | 16 | 11 |
| `if_effect` | 33 | not probed |

The surfaces already know their element type, so value-first changes nothing
for them; only the raising register split and `Iter`'s argument-inferring
plain-function variants go. `Pipeline`'s size is its number of operations
times eight forms, so the lever there is generating every surface from one
callback catalog, not fewer forms.

**Verification.**

- Value-first free probe (`map`, `flat_map`, `traverse`, `any_effect`,
  `fold_effect`): register and memory payloads and results, raising functions
  in typed and untyped contexts, pure, raising and `raises Never` closures,
  library callables, stored pointers, generic forwarding of pure and raising
  callback types, `Optional`, `Result`, `List` and `IO`, at O0 and O3. `IO`
  accepts plain functions and rejects closures. Mismatched unary and binary
  callbacks are rejected. Build time matches the callback-first API (12–13 s
  for the same client with an empty cache).
- Surface probe: `Pipeline.map` and `flat_map` at 8 forms and `Iter.traverse`
  at 11, run against the 161 runtime tests and examples and 128 rejection
  fixtures that call these methods. All 160 runnable tests pass (the other file is a support module) and all 128 fixtures reject as declared.

**Existing defects found.** An arity-mismatched function passed to the free
`map` segfaults the compiler on the current callback-first API as well as on
the value-first probe, as does a consuming callback passed to a borrowing
reduction (recorded above). Both come from inferring a native error type and
predate these probes.


### Value-first free functions and the callback catalog

Decision, following the probes above.

**Argument order.** Free operations that take a carrier and callbacks put the
carrier first, then other data, then the callbacks, as Cats does
(`Functor[F].map(fa)(f)`, `foldLeft(fa, b)(f)`, `tailRecM(a)(f)`):

| Shape today | Value-first | Operations |
|---|---|---|
| `(f, source)` | `(source, f)` | `map`, `flat_map`, `traverse`, `filter`, `filter_map`, `filter_not`, the effectful traversals, folds and searches, and the iteration adapters, terminals and reductions |
| `(f, initial, source)` | `(source, initial, f)` | `fold_effect`, `fold_left`, `fold_until`, `scan_left`, `scan_map`, `map_accumulate` |
| `(step, source, *, initial)` | `(source, step, *, initial)` | `reduce` |
| `(f, source, other)` | `(source, other, f)` | `zip_with`, `align_with` |
| `(f, left, right)` | `(left, right, f)` | `map2_lazy` |
| `(on_true, on_false, condition)` | `(condition, on_true, on_false)` | `if_effect` |
| `(step, initial)` | `(initial, step)` | `tail_rec_m` |
| `(f, value)` | `(value, f)` | `local`, `censor` |

Keyword arguments keep their names. Excluded: `fp.control.scan` and
`while_loop`, which mirror JAX (`lax.scan(f, init, xs)`,
`lax.while_loop(cond_fun, body_fun, init_val)`), and helpers whose arguments
are only callbacks or call arguments (`compose`, `flow`, `partial`, `tupled`,
`merge`, `split`, `attempt`, `call_once`, `as_unary`, `as_binary`, `flip`).

**Callback catalog.** `scripts/native_signatures.py` owns one `admissions()`
catalog that yields every form an entry point needs for a callback shape:
library callable, shared view, closures (pure and raising, input inferred and
related in `where`), and plain functions (pure with memory and register
results, raising with one bound, with payload evidence for borrowing). Each
form comes from the required-forms table above. A surface chooses only the
error policy (`Pipeline` fixes it to `Self.E` and `Never`) and whether the
element type is known. Generators keep their per-operation contracts and
execution entries and take every callback form from the catalog, replacing
their own kind loops.

**Implementation.**

- `admissions()` is tested in `tests/tooling/test_callback_catalog.py`.
- The free `map`, `flat_map`, `traverse`, the free `fp.iteration` traversals,
  the effectful folds and searches, and `if_effect` take every native form from
  the catalog. Their library-callable overloads stay hand-written where they
  carry the documentation. Per operation: 7 overloads for `map`, `flat_map` and
  `traverse` (was 12), 6 for unary traversals and searches (was 7 to 11), 9 for
  borrowing ones (was 11), 6 for `fold_effect` (was 19), 24 for `if_effect` (was 33).
- `Pipeline` takes its closure and plain-function forms from the catalog with
  its selected error fixed, keeping its library and view records: `map` and
  `flat_map` have 8 overloads (was 9), and `context.mojo` has 1,874 methods
  (was 2,213). `Iter.traverse` and `Iter.traverse_void` take their
  plain-function forms from the catalog with the known element (`traverse` 11,
  was 16).
- `Iter`, `Piped` and the `Result` methods take every closure form from the
  catalog's `closure()`, whose fresh inputs a surface relates itself (an element
  of None). The traversal, effect, terminal, sequencing, iterator, container,
  n-ary and applicative generators, and the shared `callback()` description,
  no longer spell closure bounds; the change was spelling only (`_Unary[A, R]`
  became the `def(var A) -> R` it aliases). Documented hand-written overloads
  keep their text, and `tests/tooling/test_closure_catalog_conformance.py`
  holds every closure bound in `chaining.mojo` and `pipeline.mojo` to the
  catalog form for its shape. Mutating callbacks, the indexed map (read index,
  owned element) and three-to-eight-argument callbacks are not catalog shapes.
- The other free functions keep their native overloads and change order only.
  `scripts/value_first.py` holds the order rule; `generate_plain_overloads.py`
  passes every generated module through it, so emitters cannot drift.
- Public parameter names are kept for generic callers that bind them: `F` for a
  native callback, `C` for a borrowing library callback, `A` or `P` for its
  input, `B` for a fold element, `E` for its error and `X` for the forwarding
  hint.

Found while implementing:

- A closure parameter whose input is fixed by an earlier argument crashes on a
  mismatched callback, as above; `tail_rec_m`, `scan_left` and `scan_map` hit it
  once `initial` came first. `initial` now has its own type parameter, related
  to the closure input in `where` and rebound at the call.
- A plain function's error probe must not name the element expression: for a
  carrier whose payload is itself an unreduced alias (a `Result` after
  `map_err`), `_ErrorProbe[I.Element[V], R, E].Error` does not reduce in a raises
  clause. The probe uses `NoneType` as its input; each body asserts that it names
  the same family error as the stored callback.

### Further overload reduction probes

Probed on Mojo 1.2 after the catalog work, with library sources unchanged.

**Named stages for two-callback operations.** `ensure(result, predicate)`
returned a `not Deinitable` stage holding the predicate as the stored callback,
and `.or_error(make_error)` finished it. Plain functions, closures, library
callables and views worked at O0 and O3, including through generic forwarding
of symbolic closure types; a stored stage retained closure origins; an
unfinished stage was rejected with the stage's own message. Arity and `mut`
mismatches crashed the compiler, as the one-call `Result.ensure` does today.
Staging turns a product of forms into a sum (Pipeline `ensure`: 11 × 14 = 198
overloads, about 25 staged).

Decision: not adopted. Staged calls are more verbose and need naming
conventions users would have to learn. Two-callback operations keep one call;
their overloads are generated.

**Capture conventions.** Dropping three-operand mixed-convention bundles would
remove 1,342 `run` overloads but leave calls such as
`Capture[String].mutable(balance).borrow(price).take(item^).run(purchase)`
without a direct spelling. Decision: kept. The overloads are generated by
`scripts/generate_capture.py`, and each call resolves only against the bundle
it built.

**Piped carrier families.** One `filter_map` set whose family defaults to the
carrier's (`I: FunctorFilter = _PipedFilter[Self.Value]`, callback types in the
inferred region) matched the per-carrier methods for List, Optional, Deque and
LinkedList with plain, raising plain and closure callbacks at O0 and O3, and
explicit families still bound. Raising plain functions need the `_ErrorProbe`
bridge used by `_map_native`. A carrier without a family must fall back to a
family that admits no element, so it fails overload resolution instead of
reporting an internal family error. `_NativeFamily` does not recognize `Dict`
and `StringDict`. Decision: adopted, after family inference (next section).

### Family inference

Decision: operations infer their families, and an explicit family is an
override. Target families come first and source families second, both
defaulted: `traverse[G, S]`. Pipeline names the target as `.traverse[G]` and
selects its source family at construction, `pipeline[S](value)`.

- **Source** families default to `_SourceFamily[V]` (`fp.algebra.collections`):
  what `_NativeFamily` recognizes (declared effect families, `Result`, `List`,
  `Optional`) plus `Deque` and `LinkedList`. Other values, and families that
  lack the capability, get `_UnrecognizedCarrier`. The default is
  `downcast[_SourceFamily[V] if conforms_to(_SourceFamily[V], Trait) else _UnrecognizedCarrier, Trait]`; `source_default()` in
  `scripts/native_signatures.py` spells it for generators.
- **Target** families default to `_InferredApplicative[R]` from the callback
  result, or `_ViewTarget[F, o]` for a view, as `Iter` and `Pipeline` already did.
- Mojo rejects a required positional parameter after a defaulted one, so a
  native callback's explicit parameters follow the families and default to
  their own bounds (an error to `Never`), as `Pipeline` already did:
  `I: Functor = ..., E: Movable & Deinitable = Never, F: def(var A) raises E -> R = def(var A) raises E -> R`.
  Inference from the argument still selects the actual types. They keep their
  names and positions, so generic code can bind `E=` and `F=`, and binding
  `F=` before an invalid native signature still reports the conversion
  instead of crashing (see [known compiler defects](#known-compiler-defects)).
  A library callable bounded by a trait has no such default and is inferred
  before `//`. `split_explicit()` in `scripts/native_signatures.py` does the split.
  Moving the callback parameters into the inferred region instead was tried
  and rejected: an inferred parameter cannot be bound by keyword.
- A family default falls back to `_UnrecognizedCarrier` when the recognized
  family lacks the capability (`Result` has no `filter_map`), so the call is
  rejected rather than bound to a cast family.

Probed and found while implementing:

- A guard rejecting the unrecognized default by name
  (`conforms_to(_SourceFamily[V], T) or S != default`) cannot be proven for a
  generic caller that passes its own symbolic families, so it is not used.
  `_UnrecognizedCarrier` is instead a real family: it conforms to every
  capability, its element is the uninhabited `_NoElement` and every admission
  is `False`. The operation's own family constraint is then decidably false,
  also in generic code, so an unrecognized carrier reports `no matching
  function` as before and does not make a carrier's own methods (Array, Dict)
  ambiguous. A first version whose sentinel conformed to nothing left those
  constraints undecidable: unrecognized carriers reported `lacking evidence`
  and calls on Array and Dict became ambiguous.
- Plain functions whose signature names the defaulted family
  (`def(var _NativeOwnedArg[S.Element[V]]) thin -> R`) resolve.
- A defaulted family's error alias does not reduce for raising plain functions,
  the case `_ErrorProbe` solves for `map`. The explicit-family `filter`,
  `filter_map` and Piped generic forms had the same gap. Raising forms name the
  error through `_ErrorProbe` or `_BorrowErrorProbe` (for borrowing predicates)
  and execute through `_filter_map_as` or `_filter_native`'s `Raised`.
- A plain function that consumes its argument (`def f(var x: Int)`) bound the
  borrowed-closure form, which `fp.effects.IO` rejected at `run_io`. This
  predated inference and no longer reproduces once the callback parameters
  follow the defaulted families: consuming and borrowing plain functions and
  live closures all run, `tests/runtime/test_io_native_callbacks.mojo` checks
  it, and closure forms still borrow.

Implementation, phase 2: the free `fp.algebra` operations listed in the
[algebra reference](../reference/algebra.md#family-inference) default their
families; `pure`, `fail`, `empty` and `combine` have no source value and keep
explicit families.

Phase 3: the free `fp.iteration` traversals, searches and folds default their
target from the callback result (`_InferredApplicative` for Applicative
targets, `_SourceFamily` of the result for Monad targets), and the `sequence`
variants from the source's elements. `fold_map_effect` takes its Monoid first,
`[M, G]`, because the Monoid cannot be inferred. The free `traverse` names its
native error through `_ErrorProbe` and executes through `_traverse_as`. With
explicit or inferred targets alike, a raising plain function to the other
operations, and a raising borrowing closure to `traverse_tap`, `filter_effect`,
`any_effect`, `all_effect` and `find_effect`, needed its error named with `X=`:
their contract errors did not reduce from the callback. This predated
inference and is fixed: every raising native form in the traversal and effect
generators, on the free functions, `Piped` and `Iter`, spells its declared
error through a probe of the callback's shape (`error_probe()` and `probed()`
in `scripts/native_signatures.py`: `_ErrorProbe`, `_BorrowErrorProbe`,
`_BinaryErrorProbe`), asserts that it equals the stored
callback's error, and passes it to the execution. `_BorrowErrorProbe` is a
`BorrowCallable` whose `invoke` aborts, since search and predicate-fold
contracts name callables; it is never invoked. Piped's per-carrier
`traverse_void` forms also default their target now.

Phase 4: `Piped` methods default their families the same way, with targets
first, and List, Optional, Deque, LinkedList and Result no longer have native
copies of the methods that have a generic twin. Array, Dict, StringDict and
Validation keep theirs, as do the parallel traversals, discarding traversals
and terminals, which have no generic form. `pipeline.mojo` has 660 methods
(was 918). Found while collapsing:

- The generic transforms (`fill`, `replace`, `void`, `tuple_left`,
  `tuple_right`) named their element only in `where`, which Mojo does not
  infer from; they spell it as `I.Element[Self.Value]`.
- Generic `map2`, `product` and `ap` compare a held Result's stored error type
  with the other operand's at admission, as the native Result methods did, so
  mismatched error origins stay rejected. Generic `ap` also checks
  `ApContract.OperationCompatible`, so a copy requirement is rejected at the
  call rather than during instantiation.
- Generic `map`, `flat_map`, `filter_map` and `traverse` take owned plain
  functions, copied into `NativeUnary` like the free operations, so a deferred
  family can keep them.
- Copy and move violations in generic `product` and `ap` now report
  `invalid call ...: violated constraint` instead of `no matching method`.
- A Piped generic method did not accept a wrapper's forwarded contract as
  evidence about `Self.Value`, and neither form accepted evidence spelled for a
  concrete family. Generic wrappers take the family as a parameter and call
  the free operation, as the [contract-forwarding guide](../guides/generic-wrappers.md)
  shows: `map[I](values^, f^)` with `MapContract[I, V, F].Compatible`, or
  `pipeline[I]`. A native List method used to accept `V == List[F.Arg]`
  evidence directly.
- The callback type is no longer the first explicit parameter of List and
  Optional methods; bind it by keyword (`.filter[F=type_of(predicate)]`).

Phase 5: `Iter`'s explicit traversal methods default their target, so the
separate inferred-target overloads (`inferred_collect_methods()` and the
inferred `traverse_void` pass) are gone; `Iter.traverse` has 7 overloads (was
11) and `chaining.mojo` 250 methods (was 257). Iter's effectful searches and
folds default their target like the free functions, and `fold_map_effect`
takes its Monoid first, `[M, G]`.

### Native error inference probes

Probed on Mojo 1.2.0 (2016d0cd) whether Pipeline and Capture can infer the
native error from a callback instead of requiring `.raising[E]()` or
`Capture[E]`, joining it with the current error (Never joins anything;
otherwise the two must be equal).

- **Closures: blocked.** A method with `C: def(Self.V) raises X -> R` and `X`
  inferred accepts valid raising and pure closures and infers `X` correctly.
  Any closure with the wrong argument convention or arity crashes the compiler
  in `CallParamInf::inferForCall` instead of being rejected. This is the
  existing [inferred-error defect](#rejection-diagnostics). It still crashes
  when overloads cover every convention (`read`, `var`, `mut`), even if a
  matching candidate exists, and with `X` defaulted to Never after `//`. A
  zero-argument Capture closure given one argument crashes the same way. An
  error-type mismatch alone is rejected normally. Closure forms therefore keep
  their selected error.
- **Thin functions: buildable.** Thin forms (`def(var Self.V) raises X thin -> R`)
  already infer `X` and reject wrong conventions normally. Returning
  `Pipeline[J, R, _Join[Self.E, X]]` with
  `_Join = downcast[X if E == Never else E, ...]` and admitting
  `X == Never or Self.E == Never or X == Self.E` compiles, runs, and rejects a
  second, different error with `violated constraint`. Later closure stages see
  the joined error, so `pipeline(text).then(parse).map(closure)` needs no
  `.raising` when `parse` is a raising plain function.
- **Capture** defaults its error to `Error`, not Never, so a join needs an
  "unset" default that closure forms read as `Error` and thin forms replace.
  Closures still need `Capture[E]` for errors other than `Error`.

Built from these probes:

- **Pipeline.** `generate_context.py` rewrites each thin raising form after
  generation (`joined_thin_errors`): its admission becomes
  `_CommonErrorCompatible[Self.E, X]` and its returned Pipeline (or fold stage)
  carries `_CommonError[Self.E, X]`, the existing shared join. Terminals take
  the same admission. Overload counts are unchanged. Eight rejection fixtures
  that asserted the old `.raising` requirement now select a different error
  and check the mismatch instead.
- **Capture.** A sentinel default error spelled through a computed alias in
  closure signatures (`raises _Selected[Self.E]`) breaks generic forwarding:
  `Capture[E]().run(closure)` with a symbolic `E` no longer matches. Capture
  therefore keeps `Error` as its default and treats it as unselected for thin
  functions only: `_DefaultErrorAdmits[Self.E, X]` admits any thin error under
  `Error`, returning `Result[R, X]`. Closures still raise the selected error.
  An explicit `Capture[Error]` is consequently as lenient as the default for
  thin functions; the Result type stays exact.

### Canonical monoids and accumulating traversal

`_CanonicalMonoid[V]` (in `monoids.mojo`) selects `StringMonoid` for String and
`ListMonoid[T]` for `List[T]`, guarded like `_NativeFamily`; any other type
selects `_NoMonoid`, whose Value matches nothing, so the surface's existing
`M.Value` relation rejects the call. `_CanonicalEffectMonoid[R]` applies it to
an effect's payload through `_SourceFamily`. The generators default the
existing `M` parameter (`canonical_monoid`, `canonical_effect_monoid` in
`native_signatures.py`) in `fold_map`, `combine_all`, `fold_map_effect` and
`combine_all_effect` on every surface; native callback parameters after it
take the usual trailing defaults. `fold_map` additionally admits only when the
callback result equals `M.Value`, so a numeric projection without a monoid is
rejected at the call. Numbers stay explicit by design. `combine` stays
explicit because inferring `V` from its arguments turns literals into
`StringLiteral`; `collect_fold` keeps its explicit monoid.

`Accumulate` (in `accumulate.mojo`) is an Applicative target whose collection
delegates to `ValidationFamily[_ListErrors[F.Out]]`, the policy
`par_traverse` already infers. Collection is the only traversal step List and
the other sequence families use, so no traversal signature changes and generic
forwarding of `G` is unaffected. Its remaining Applicative members admit
nothing and delegate to `_UnrecognizedCarrier`. A substituted target such as
`X if G == Accumulate else G` in every traversal signature was rejected: it
would not reduce for a symbolic `G`, breaking generic wrappers.

### Removed surfaces

- **`Piped` and `piped`** were removed without deprecation in favor of
  `Pipeline` and `pipeline`. Piped inferred each closure's native error, and
  that inference crashes Mojo 1.2 on a closure with an invalid convention (see
  the closure probe above). Pipeline closures use the selected error instead.
  Pipeline covers every Piped method, has no stage limit, and
  `pipeline_values` covers Dict and StringDict values. Pipeline selects the
  family at construction, so per-call family brackets move to
  `pipeline[F](value)`, and per-call error hints become one `.raising[E]()`.
- **`fp.combinators`** was removed. It only re-exported `fp.iteration`
  operations and `fp.algebra.if_effect`; those packages remain their owners.
- **Operation contracts** moved from `fp.algebra` to `fp.algebra.contracts`.
  They exist for generic wrappers only, so everyday `fp.algebra` imports no
  longer list them.
- **`attempt`, `attempt_kwargs`, `attempt_once`** and the borrowed
  `mutating`, `consuming`, `mut_owned` and `mut_owned_kwargs` adapters were
  removed. `Capture` covers every convention they served, bound before callback
  admission by `args`, `borrow`, `mutable`, `take` and `kwargs`, and runs library
  thunks through `Capture().run(thunk^)`, `mut_ref(thunk)` or `shared_ref(thunk)`.
  The named convention selectors and `F=` adapter binding have no equivalent:
  they were workarounds for Mojo 1.2 inference crashes that argument-first
  binding avoids. The one-shot engine remains private as
  `fp.data._attempt._attempt_once` beneath Capture.

## Callables and argument packs

The table records the original Mojo 1.1 constraints. On Mojo 1.3, calls
can mix individual arguments and forwarded packs. The
[current partial application design](functions.md#why-the-limits-exist)
still uses fixed positions for the copied prefix and a read pack for
the remaining arguments.

| Mojo 1.1 behavior | Library consequence | Replacement trigger |
|---|---|---|
| Function types are traits: a capturing closure satisfies `F: def(var T) -> U`. A non-generic struct with `__call__` can conform to such a trait; a generic struct cannot conform to an inferable function-type trait. | Library callables conform to library protocols (`Unary`, `Binary`, `Thunk`), and native callbacks keep their own overloads. | Generic structs conforming to inferable function traits. |
| A function's signature is known only at a parameter of that exact function type; through a plain generic `F`, `conforms_to(F, def(Int) -> String)` is false even for an exact match. A non-raising closure does not match `def(A) raises E -> R` with `E` inferred. | Entry points that accept closures have one overload per arity, with separate non-raising and raising overloads. | Signature evidence for generic parameters, or `raises Never` inference for closures. |
| A plain function converts both to a read-pack signature and to a closure-typed parameter; with explicit parameters at the call, a two-parameter plain function is ambiguous between the two. Fixed-arity `thin` signatures are preferred over closure overloads without ambiguity. | Pipelines and match clauses take plain functions through fixed-arity `thin` signatures, one overload per count, instead of one pack overload. | Unambiguous ranking of pack and closure overloads. |
| A closure cannot be returned from the scope that declares it, and `Some[def(Int) -> Int]` is not a concrete return type. An existing callable can be returned unchanged through its concrete type. | `flow`, `compose`, `flip` and `partial` return concrete library structs. | Scope-safe closure return with the full residual signature. |
| A plain (`thin`) function converts to `def(var a: A, *args: *Rs) raises E thin -> R`, inferring every type, with `E = Never` when it does not raise. A capturing closure does not convert. | `partial` targets plain functions. | Closure conversion to pack-typed signatures. |
| No concatenation of unpacked positional arguments, no `Tuple` unpacking into a call, one variadic pack per signature, no public `VariadicPack` constructor. The private `_create_dynamic_pack` erases origins and crashed the compiler when used generically. | One `partial` overload per bound count (up to 8); no nested partials. | A way to supply fixed, owned arguments from a stored tuple while retaining the borrowed pack and its origins. |
| Converting a read parameter into an **owned** pack delivers a dangling value for types that are not `ImplicitlyCopyable`. | `partial` forwards remaining arguments as a read pack; owned delivery to plain functions uses fixed signatures. | Correct owned-pack conversion. |
| A pack-typed function and a fixed-arity function have different calling conventions; `rebind` between them is rejected. Pack-to-pack rebinding that agrees at instantiation works. | `Partial.call` rebinds to the one- or two-element pack type. | — |
| Keyword packs are homogeneous, cannot be forwarded into named parameters, and parameter names are not reflected. | No keyword binding in `partial`. A call needing keywords or defaults is written as a closure. `Capture.kwargs` forwards only native `**kwargs: K` packs. | Heterogeneous keyword packs forwarded into named parameters, or signature reflection. |
| `mut` parameters do not convert to pack-typed signatures. | `partial` rejects `mut` parameters. | — |
| A factory's `where` clause gives no evidence in its return type: a reference to a generic function with a closure-typed parameter fails there ("lacking evidence"), while a struct with that parameter works. Such a struct constructed inline as another constructor's argument is rejected ("cannot implicitly convert X to X"); built into a local first, it is accepted. | Delivery adapters are structs, and factories build them in a local first. | Where-clause evidence in signatures. |
| A conditional conformance whose `where` clause inspects a function type directly (`conforms_to(F, def(A) -> R)`) makes the struct's methods `capturing`, which breaks the conformance. | `Composition` takes its arity as an explicit parameter computed by `flow` and `compose`. | — |
| A fully concrete variadic callable constraint (`var *values: Int` returning `Int`) works; making its input or result generic loses conformance. | No generic positional-pack callable bridge. | Generic variadic callable conformance. |
| A variadic pack keeps a plain function's exact type (`Fs[i] == def(var Int) thin -> Int` holds) but no signature evidence, and a type cannot be pattern-matched to extract its result. Function reflection (`reflect_fn`) offers only names; its `parameter_types`, `return_type` and `is_raising` are listed as future work. | `pipe`, `flow` and `compose` accept plain functions through one overload per stage count (two to eight), each stage spelled as its own thin signature; longer or mixed chains promote with `as_unary`. `match` and `rewrite` have one generated overload per clause count, one to sixteen. `piped(value).then(f)` chains any number of stages, one inferred call each. | Signature evidence for pack elements, function reflection of parameter and return types, or type pattern matching. |
| A plain function whose parameter, result or error types are still symbolic converts only to a spelled thin signature, never to a closure trait such as `def(var A) -> R`; a thin function type has no witness for that trait at instantiation either. | The fixed-arity pipeline overloads store plain functions as `_ThinFunction` values, not `NativeUnary`. | Thin-to-closure conversion under symbolic types. |
| A member alias of a struct that stores a native function (`NativeUnary[...].Error`) is not reduced in a `raises` clause, so a caller whose context raises `Error` cannot propagate it. | Native algebra overloads name the instance's error through `_ErrorProbe`, a struct carrying only the callback's types, and check in the body that the stored callback gives the same error. | Reduction of such aliases in signatures. |
| The generic `Iterable` protocol only borrows a collection; consuming iteration is `IterableOwned`. | Iteration sources accept native iterators and `IterableOwned` collections, which are consumed; borrowed iteration stays the native `iter(values)`. | — |

## Generic code

| Mojo 1.1 behavior | What to do |
|---|---|
| Callback metadata such as `F.E`, `F.T` or `F.U` is not reliably exposed through a precompiled package. | In generic wrappers pass `E=E` explicitly at every call, and never read those attributes. `flat_map` checks its inner type inside the factory. |
| `rebind` accepts some distinct structs with identical layout. | Keep a `comptime assert type_of(x) == R` next to every `rebind_var[R]`, as in the pipeline wrapper pattern. |
| Embedded origins are compared only in signature constraints; a late `comptime assert` on type equality can admit types from different owners. | Put type and origin admission in `where` clauses (the `*Compatible` predicates). |
| Trait methods cannot have `where` clauses. | Trait hooks document their preconditions; public functions carry the constraints. |
| A default method in a derived trait cannot satisfy an ancestor requirement for a parametric struct under `mojo precompile`, and a conformer must spell its signatures with the trait's associated names. | Receiver modes are separate traits; always run a package precompile after changing traits. |
| Member aliases of structs instantiated with symbolic parameters are not reduced. | Spell result types structurally where generic code needs them. |
| `TypeList` slicing leaves a deferred bound that hides concrete results. | Pipelines use known-length `tabulate` before reducing. |
| A thin scan callback specialized over a symbolic pointer origin can fail conversion to a closure trait with `closure conformance alias A cannot reference parameter`. Native-only binary forwarding reproduces it. | Forward through a spelled thin `(var A, var T) -> Tuple[A,Y]` wrapper, explicitly passing `A`, `T`, `Y`, or use a library `Binary`/`MutableBinary` callable. The scan tests cover both paths without erasing origins. |
| Iterator wrapper parameter names matter: renaming `T`/`U` to `T`/`S` around the lazy callback loses conformance, and one combined heterogeneous map/scan factory loses the scan callback's metadata. | Keep the parameter names shown in the tutorial's generic examples. |
| A function-type trait is identified by the names it spells: `def(var T) -> R` and `def(var A0) -> R` are different traits. Forwarding a callback from one to the other inside generic code loses the `__deinit__` witness of the handler that stores it. | `as_unary` spells `def(var A) -> R`, so a wrapper promoting a callback typed `def(var B) -> R` must forward plain functions through thin signatures instead (see the [pipeline tutorial](../tutorial/pipelines.md#forward-through-a-generic-function)). |
| A capturing closure received through a generic function-typed parameter and then stored in a struct fails to instantiate ("rebind input type does not match"); plain functions work. | Generic wrappers that store callbacks accept plain functions; closures are passed to the library directly. |
| `type_of(call(...))` in a return annotation crashed the compiler. | Use the public iterator aliases and explicit result types. |
| One `try` block can only contain calls raising one error type. | Adapt errors with the `_as` helpers in `callables._receiver`. |
| A field cannot be moved out of a temporary, or partly out of a local. | Provide a consuming accessor (`def take(deinit self) -> T`). |
| `match` and `case` are keywords. A function named `` `match` `` in backticks is declared, imported and called as `fp.match` or `` `match`(...) ``. | `fp.match` is a backticked function; module access needs no backticks. |
| Inferring a non-raising function's error under a `Movable & Deinitable` bound yields an uninhabited type that is not equal to `Never`; a `try` around a call that raises it crashes the compiler. Under an `AnyType` bound the error is `Never`. | Signatures that catch a callback's error infer it as `AnyType` and normalize it with `_internal.errors._NativeError`; `_forward` is the one `try` around such calls. |
| Nested calls to an overloaded function are resolved by backtracking: compile time grows exponentially with the nesting depth. | Nested construction uses one function name per overload (`_push1`, `_push2`, `_push3` in matching). |
| A member alias reached through a chain of generic structs (a type computed from a list of sixteen clause types) takes compile time exponential in the chain's length when it appears in a signature. | Generated signatures spell such types flat over their parameters (`_Result<n>`, `_Error<n>`), and the engine takes them as explicit parameters. |

## Known compiler defects

For Mojo 1.2, the owned-capture workaround above also applies to stored borrowed
predicates; mutable access to the closure alone does not preserve those writes.
The following details record the earlier Mojo 1.1 qualification.

Mojo 1.1 can lose writes to an owned mutable closure capture at O3 when a
native callback consumes and returns non-trivial values. A direct binary call
reproduces this independently of the library. `@always_inline` on the callback
avoids the faulty receiver lowering; using a library callable with explicit
mutable receiver storage also avoids this native closure shape. The iterator
expansion ownership tests exercise the annotated closure at O0 and O3.

These are defects of Mojo 1.1.0 reproduced without importing the library. The
library works around them where it can; the remaining forms are excluded from its
supported API.

- **Lost updates at O3.** Calling a closure that owns mutable state through a
  read borrow can lose updates at O3 (a counter that reaches 14 at O0 reaches 12
  at O3; a closure with owned mutable state and a borrowed `String` produces
  `[11, 22]` at O0 and `[11, 12]` at O3). The lazy adapters call stored native
  callbacks through mutable access, and the terminal driver reaches callbacks
  through a typed `Pointer`, which avoids the shape. Closures with owned mutable
  captures are otherwise outside the supported forms; explicit mutable borrowed
  contexts work.
- **Callback convention at O0.** Passing a callable as a `ref` argument corrupts
  some captured layouts at O0. The terminal driver keeps the native read
  convention and passes identity through a `Pointer`.
- **Origin lowering.** Some closures that combine embedded origins with captured
  state fail to lower or crash: a captured closure whose error carries a `Span`
  origin, and a `Span` keyword argument combined with mutable captured state in
  generic forwarding. Argument-carried borrowed views work. Compiler crashes are
  never counted as valid rejections.
- **Owner reassignment.** Replacing the owner of a projected `Variant` while a
  reference into it is still used compiles, and so does moving an owner out
  (`x^`) while a `Pointer` to it is live. Subject stability, and keeping a
  callback that a deferred computation borrows alive until it runs, are
  therefore documented caller preconditions, not checked guarantees.
- **Always-raising scan callbacks** crashed Mojo 1.1 at O3 when the step
  was inlined. On Mojo 1.3.0, `fp.control.scan` leaves
  [inlining to the compiler](performance.md#scan-output-allocation-and-inlining).
  The always-raising `StopIteration` step in
  `tests/ownership/test_control_flow.mojo` checks that the scan reports a
  typed step error.
- **Owned mutable state in a raising loop body.** On Mojo 1.3.0 a native
  closure with an owned `Int` counter incremented it and raised on count 2.
  Four direct calls on input 10 without any `fp` imports each returned 11
  at O0 and O3. The expected second-call error never arrived. A
  `while_loop` body showed the same behavior before and after changing
  the scheduler. An owned List whose length served as the counter worked
  at O0 but lost updates at O3. Borrowing the counter with `{mut calls}`
  worked at both levels. The `while_callbacks` test in
  `tests/runtime/test_control_flow.mojo` checks the borrowed form,
  including reuse after a typed body error.
- **Owned mutable state in a raising scan closure.** On Mojo 1.3.0 at O3,
  an unannotated native closure moving its carry, item, output and error
  lost writes to its own move-only counter. Each call saw 1, so an error
  expected on call 2 never arrived. Two direct calls without importing
  `fp` reproduced it. Both rolled and fully unrolled scans showed the
  same failure on `77b4547`. Borrowing the counter with `{mut state}`
  preserved the updates. For an owned capture, marking the callback
  `@always_inline` fixed the direct calls. The scan also needs
  `@inline(.always)` on its native `_scan_raising` bridge. Forcing just
  `_scan_step` to inline did not suffice. The `resume_after_error` test
  in `tests/ownership/test_control_flow.mojo` checks the annotated form,
  including the next scan with the same closure and exact drop counts.
- **Function types across modules.** Two modules of one program that spell the
  same function type are given one type, even when the names in it mean
  different declarations. Two modules that each define a `Token` and a closure
  `def(var token: Token) -> Int` fail with `invalid redefinition of 'def(var
  Token) -> Int'`; with a generic parameter, `F: def() -> R` in one module can
  make `F.R` unknown in another. The library's own modules avoid such pairs. A
  program that imports several of its own modules, as the test suite's
  executables do, must give the declarations in colliding signatures distinct
  names.

## Private standard-library spellings

Native collection storage access is isolated in
`fp._internal.native_collections`; algebra operations delegate conversions to
it and retain their existing callback/error loops. The boundary is qualified
against Mojo 1.2.0 (`2016d0cd`) and the matching standard-library source at
[revision 527d069](https://github.com/modular/modular/tree/527d069ee11a41ac5320af1f9402db0a66b2b868/Mojo/stdlib/std/collections).

| Dependency | Why it remains | Replacement trigger |
|---|---|---|
| Deque `_capacity`, `_min_capacity`, `_maxlen`, `_shrink` | The public constructor accepts these settings, but there are no public getters. Transformations must preserve allocation/shrink policy and bounded eviction. | Public configuration accessors that pass the same settings and eviction checks. |
| StringDict `_dict` | Whole-storage transfer preserves key order, hasher type and move-only payloads without copying or reinserting entries. The source field is reinitialized before destruction. | Public owning conversion to/from the backing Dict with the same ownership and cost. |

StringDict has a public `deinit_with` that moves entries through a non-raising
callback. It does not transfer the backing Dict intact; using it with the
current fallible iterator driver would require rebuilding intermediate storage
or a different shared accumulation protocol. Borrowing `items`/`values` also
requires Copyable values. These are not equivalent replacements for the
current conversion boundary.

`test_context_collection_storage.mojo` qualifies configuration and eviction,
empty storage, insertion order, hasher type, move-only destruction, partial
failure cleanup and borrowed origins through source/package imports at O0/O3.
The existing native container mapping/filtering tests cover its consumers.

## Upgrading the compiler

On each proposed toolchain:

1. Review upstream changes to closures, errors, origins, reflection, `Variant`,
   `Optional`, tuples, packs, iterators and recursion, and the release notes.
2. Recheck each replacement trigger above with a small native program. A newly
   accepted program triggers a design review; it does not broaden the supported
   API by itself.
3. Recheck associated type and error equality, `Never` specialization, closure
   capture and movement, scoped and stable reference lifetimes, constructor
   extraction and package imports.
4. Run every [verification gate](verification.md) through source and package
   imports at O0 and O3, including the compile-time budget.
5. If a native replacement changes type identity, ownership, errors, ordering or
   empty-input behavior, publish it as a named breaking change with a migration.
   Never cast silently between representations.

Mojo 1.2.0.dev2026092305 (eea89a4d) was checked in an isolated environment and
reproduced the closure-return and pack limitations above. That historical probe
is separate from the stable 1.2.0 compatibility migration described above.

### Borrowed projection callbacks

`asks` and `inspect` infer the native callback input and check its exact equality
with the selected Project input. The borrowing contract has one fixed result type;
a function whose returned origin depends on its borrowed parameter is not an
admitted projection. It cannot let a temporary environment or state escape.
For such an unsupported function, Mojo 1.2 can crash during ordinary callback
inference. Binding `F=type_of(callback)` at the call produces the intended
signature rejection; `ergonomics_projection_input_escape.mojo` records that
boundary. This does not permit the dependent result or erase its origin.

A result borrowing an independently captured owner remains origin-bearing.
Explicit library borrowing callables support that case, as covered by
`test_borrowed_projections.mojo`. Native closures whose captured and declared
result origins cause the compiler's implicit-move alias check to fire remain
rejected; an explicit borrowing callable retains the same origins without
requiring that native closure encoding.
