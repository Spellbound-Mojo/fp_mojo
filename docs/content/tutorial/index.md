# Tutorials

Learn FP Mojo from first principles through one progressive **24-lesson
course** organized into five parts. Every core lesson uses complete,
output-checked Mojo programs under `docs/examples/` compiled against Mojo
1.3.0; optional NuMax and GPU programs live under `docs/examples/numax/` and
`docs/examples/device/`.

## Prerequisites

[Check out `main` and install the locked environment](../start/installation.md#work-from-a-checkout).
Keep [Ownership and errors](../start/ownership.md) handy if you want a quick
refresher on `var`, `ref`, `mut`, and how stored errors differ from raised
exceptions.

## How to follow the course

- **Read straight through (Lessons 1 → 24):** Each lesson builds directly on
  the previous one, with two hands-on capstones at **Lesson 11** (synchronous
  configuration processor & router) and **Lesson 23** (bounded async worker
  service).
- **Or jump into a part once you have its prerequisites:**
  - **Part I (Lessons 1–6):** No prerequisites—everyday pipelines, streams,
    loops, `Result`, and reusable callables.
  - **Part II (Lessons 7–11):** After Part I—ADTs, exhaustive matching,
    recursive trees, custom `InductiveUnion`s, arena DAGs, and Capstone 1.
  - **Part III (Lessons 12–16):** After Part I (and Lesson 7)—`Functor`/
    `Monad`/`Traversable`, `Reader`/`State`/`Writer`, error accumulation,
    MTL capabilities, and generic library contracts.
  - **Part IV (Lessons 17–19):** After Lessons 1, 2, 4, and 8—reusable
    `indexed()` array plans, SIMD inspection, NuMax tensors, and MAX GPU
    kernels.
  - **Part V (Lessons 20–24):** After Lessons 1, 5, and 12–15—suspended `IO`,
    fibers, runtimes & `TestControl`, Capstone 2, and custom cooperative
    `Machine`s.

---

## Part I — Everyday functional Mojo

| # | Lesson | What you will build & learn |
|---|---|---|
| 1 | [Eager pipelines](pipelines.md) | Chain functions, closures, and `partial`s with `pipeline`, select native errors with `.raising[E]()`, and run inferred traversals. |
| 2 | [Folds and lazy iteration](iteration.md) | Stream elements one at a time with `iterated(...)`, combine single-pass `Fold` consumers, and short-circuit searches early. |
| 3 | [Advanced lazy streams and composable folds](streams.md) | Split streams with `partition`/`partition_map` and explicit buffering, align unequal inputs, thread move-only carries in `scan_map`, and run total `NonEmptyList` reductions. |
| 4 | [Functional loops and scans](control-flow.md) | Thread move-only carries through `while_loop`, `fori_loop`, `_mut` stateful callbacks, reverse `scan`, `ScanError`, and compile-time `unroll`. |
| 5 | [Results and recovery](results.md) | Handle domain failures as values with `Result`, catch native exceptions with `Capture`, and recover selectively. |
| 6 | [Reusable callables, Capture, and Kleisli](callables.md) | Reuse closures and plain functions with `as_unary`/`as_binary`/`BorrowSignature`, wrap stateful native APIs with `Capture.stateful`, and compose `kleisli` chains. |

## Part II — Algebraic data, inductive types & Capstone 1

| # | Lesson | What you will build & learn |
|---|---|---|
| 7 | [Algebraic data and pattern matching](matching.md) | Model domain types with `Cases` and match them exhaustively at compile time with `fp.match` and `fp.when`. |
| 8 | [Algebraic data types stored in place](choices.md) | Store non-recursive sum types on the stack with `Choice` and zero heap allocation. |
| 9 | [Inductive data types](recursion.md) | Build shared recursive trees (`Node`), fold and rewrite them bottom-up safely at arbitrary depth. |
| 10 | [Custom inductive unions and DAGs](inductive-unions.md) | Build move-only `Owned` trees and shared `Indirect` DAGs via `InductiveUnion`, propagate typed fold errors, prune subtrees, and traverse arena-backed `GraphView` DAGs with `GraphScratch`. |
| 11 | [Capstone 1 — A configuration processor](application.md) | Combine Parts I and II (pipelines, lazy iteration, `Result`, `Capture`, and `fp.match`) in two end-to-end applications. |

## Part III — Algebra, pure effects & generic libraries

| # | Lesson | What you will build & learn |
|---|---|---|
| 12 | [Functors, applicatives and monads](algebra.md) | Know when to reach for `map`, `map2`, `flat_map`, `traverse`, and `sequence`. |
| 13 | [Reader, State and Writer](effects.md) | Compose dependency injection, state transitions, and logging—and see how transformer stacking order affects failure. |
| 14 | [Accumulating errors](accumulation.md) | Collect every independent validation error with `accumulate_errors().map_n`, `ValidationFamily`, `NonEmptyList`, and `Ior`. |
| 15 | [Programming against capabilities](capabilities.md) | Write effectful code against `Ask`, `Stateful`, and `Tell` capabilities instead of concrete transformer stacks. |
| 16 | [Writing generic libraries with operation contracts](generic-libraries.md) | Author generic wrappers over any `Functor`, `Filterable`, `Traversable`, or `ApplicativeError` using `fp.algebra.contracts`. |

## Part IV — Data-parallel arrays, NuMax & GPU programming

| # | Lesson | What you will build & learn |
|---|---|---|
| 17 | [Independent array jobs](arrays.md) | Build reusable `indexed()` plans and borrowed views, inspect SIMD execution with `Executor`/`Report`, reuse output buffers, and run per-row prefixes and scans. |
| 18 | [Numerical tensor jobs with NuMax](numax.md) | Run generic `[T: FloatLike]` maps, fused `.sum(x)`, `Dual` autodiff, `softmax`/`rfft` composition, ordered reductions, scans, and guarded selection on NuMax tensors. |
| 19 | [GPU programming with FP Mojo](gpu.md) | Run `fp.numax` plans on a GPU `DeviceContext` and call pure, allocation-free `fp` code inside custom MAX `DeviceContext` and `elementwise` kernels. |

## Part V — Structured async concurrency & Capstone 2

| # | Lesson | What you will build & learn |
|---|---|---|
| 20 | [Programs with IO](io.md) | Describe suspended side effects, guaranteed cleanup (`guarantee`), and scoped `Resource` lifecycles. |
| 21 | [Concurrency with fibers](fibers.md) | Spawn cancelable fibers, combine work with `both` and `race`, enforce timeouts, and supervise background tasks. |
| 22 | [Running and testing async programs](running.md) | Configure work-stealing vs. current-thread runtimes, offload blocking calls, and test timers instantly with `TestControl`. |
| 23 | [Capstone 2 — An async worker service](async-application.md) | Build and deterministically test a bounded concurrent worker service combining `Resource`, `Supervisor`, `Semaphore`, `Queue`, `par_traverse_n`, `timeout_to`, and `TestControl`. |
| 24 | [Custom cooperative machines](machines.md) | Implement `Machine`, `ScopedMachine`, and `CleanupMachine` with `Wait()`, `Wait.changed`, and `Wait.until` for zero-allocation async primitives. |

Ready to start? Jump into [1. Eager pipelines](pipelines.md).
