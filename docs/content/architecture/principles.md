# Design principles

These principles guide the library's scope, public contracts and implementation.
Changing one requires an explicit design decision and updated documentation.

## Mojo, as native as possible

1. **Ordinary Mojo only.** The library is used through normal imports,
   functions, closures, structs, traits and parameters. There is no parser,
   transpiler, source rewriting or mandatory code generation.
   [Python-free execution](#python-free-execution) applies to every backend.
   The multithreaded runtime pools use public Mojo FFI for POSIX thread
   management qualified on 64-bit Linux and macOS arm64; core functional operations
   require no foreign runtime.
   Its [payload thread-safety contract](../guides/async-runtime.md#share-state-across-threads)
   is an explicit, narrowly scoped boundary.
2. **Add the smallest missing piece.** When a native capability covers part of
   a contract, add only the missing adapter or specialization, reuse native
   control flow, ownership and storage, and state the exact gap it fills.
3. **Converge.** When Mojo adds an equivalent capability, adopt it and delete
   the library's version. A library component disappearing because the
   language caught up is a success. A replacement that changes ownership,
   errors, ordering or empty-input behavior is published as a named breaking
   change with a migration, never as a silent cast between representations.
4. **Accept native limits.** The library does not emulate another language's
   features where Mojo cannot express them. For example, `partial` binds a
   positional prefix of a plain function, and keyword binding is a native
   closure (see [`partial`](../reference/functions.md#bind-leading-arguments-with-partial)).
5. **No compiler or standard-library changes.** Work that requires modifying
   Mojo itself is outside the project.

## Python-free execution

**Every supported FP Mojo computation must run without Python.** This
includes scalar CPU, SIMD, GPU and optional integrations. The rule covers
building and simplifying a plan, choosing a backend, preparing and submitting
work, completing it, handling failures and releasing resources.

An application must be able to use these features without a Python
interpreter, `libpython`, Python packages or a Python service. Moving a
required Python step offline to generate a graph for the application would
still violate this rule. Python may drive development builds, tests,
benchmarks and documentation, or run an independent comparison in an
experiment. None of those tools may be necessary to execute a library job.

Use the public native Mojo and MAX operations that preserve the job's
contract. If a MAX feature requires Python, leave that feature unsupported.
Do not build a replacement graph compiler, fusion pass or kernel to recover
it.

## CPU and GPU compatibility

**Every pure, non-allocating, non-raising computational primitive should be designed for CPU and GPU compatibility, subject to native Mojo support and device-compatible inputs.**

Keep the computation independent of how its inputs arrive and where its
results are stored. For example, a scan step can update a local carry on
either processor. The caller owns length checks, output allocation and
any device submission. Both callers should use the same step.

Review the concrete specialization, including captured values, callbacks,
temporary storage and destructors. A callback with error type `Never` can
still allocate or access host state. Preserve ownership, evaluation order
and short-circuiting on both targets.

When the operation is known at compile time, preserve its identity through
composition and keep runtime data separate. For example,
`stage[scale](factor)` stores the scalar `factor`. The type identifies
`scale`, so a caller can change the factor without storing a function
pointer. A callback chosen at runtime must retain that choice and any
captured state.

The [compatibility audit](overview.md#gpu-compatibility-audit) separates
code callable inside a kernel from operations that launch tensor jobs.

## One implementation per concept

Each shared concept has one implementation in the lowest layer that can own it.
Before adding a mechanism, find its owner and every consumer, including those in
other packages. Reuse or generalize that implementation. If two mechanisms
serve the same purpose, move their consumers to one implementation and remove
the duplicate. The [overview](overview.md#shared-mechanisms) lists the owners.
The [composition audit](composition-audit.md) traces public operations to
those owners and identifies which guarantees still need separate checks.

## Preserve types, ownership and origins

Operations keep the native payload types, typed errors, origins and resource
constraints of their inputs. Unsafe lifetime erasure, implicit dynamic boxing,
runtime registries, erased callback storage and hidden consumption are not used
to make an API more convenient. When sharing code would weaken one of these
guarantees, the code stays separate and the reason is written next to it.

## Observable behavior is specified

For every operation the documentation states evaluation order, laziness, how
often each callback runs, short-circuiting, failure behavior, and what is
borrowed, copied, moved or destroyed. [Ownership and errors](../start/ownership.md)
gives the shared conventions; each reference chapter states the specifics.

Callbacks are not required to be pure. Internal mutation is allowed when the
documented observable behavior is preserved. Algebraic laws hold under stated
purity and termination assumptions (see [laws](laws.md)).

## Measured performance

The library makes no general zero-overhead claim. Each performance statement
names the operation, the compiler, the optimization level and how it was
measured. Compile time is a cost like run time
and is [measured cold](../contributing/benchmarks.md#measuring-compile-time).

## Scope

The library covers eager function composition, positional partial application, sequential
folds and lazy streaming iteration, algebraic results, in-place and inductive sum types
with exhaustive pattern matching, functional control flow, pure algebraic interfaces
with monad transformers, and structured asynchronous concurrency with cancelable
fibers, resource scopes, and shared coordination primitives.
Recursion is over finite acyclic data; general
well-founded recursion is outside this contract. The scope also includes
documented laws and device-compatible specializations of the non-allocating,
non-raising core.

Out of scope for now: automatic currying, persistent collections, optics, memoization,
implicit parallelism, a distributed runtime, a GPU kernel
framework, open-world runtime class matching, regular-expression matching,
iterator backtracking, dependent pattern matching, proof checking and automatic
termination proofs. Conveniences such as `partial_right`, `curry`, `juxt` and
predicate combinators wait until the core callable contracts settle.

Some words have deliberately narrow meanings:

- **Partial application** binds a positional prefix of a native function. It
  does not reproduce Python's keyword binding, placeholders, object identity or
  introspection.
- **Generic** means one algorithm specialized over compatible types and
  callables, not an untyped container that holds any runtime type.
- **GPU-compatible** means a specialization is usable inside a device context.
  It does not imply implicit data transfer, automatic kernel launch or
  reordering a sequential fold.

## Compiler pin

Each checkout pins one exact compiler through Pixi. See the
[checkout instructions](../start/installation.md#work-from-a-checkout) for the
branch pins. The supported range grows only after the full verification gates pass on
a new compiler. Checking a newer compiler for new features or breakage never
silently changes the compiler used to qualify a release.
