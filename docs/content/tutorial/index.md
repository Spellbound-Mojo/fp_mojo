# Tutorials

Learn FP Mojo through fourteen runnable lessons. Every code example is a
complete Mojo program under `docs/examples/` that compiles and runs against
Mojo 1.3.0.

## Prerequisites

[Check out `main` and install the locked environment](../start/installation.md#work-from-a-checkout).
Keep [Ownership and errors](../start/ownership.md) handy if you want a quick
refresher on `var`, `ref`, `mut`, and how stored errors differ from raised
exceptions.

## Pick a learning path

- **Everyday functional Mojo (start here):** Lessons **1 → 2 → 3 → 4 → 7**.
  Covers pipelines, lazy zero-allocation iteration, typed `Result` recovery,
  exhaustive `fp.match`, and putting them together in a real config processor.
- **Data modeling & algebraic composition:** Lessons **4 → 5 → 6 → 8 → 9 → 10 → 11**.
  Covers stack-allocated `Choice`, deep recursive `Node`, `Functor`/`Monad`/
  `Traversable`, `Reader`/`State`/`Writer` transformers, error accumulation, and
  capability-based design.
- **Structured async concurrency:** Lessons **12 → 13 → 14** (after lessons 1
  and 3). Covers suspended `IO` programs, cancelable fibers, supervision,
  work-stealing execution, and deterministic virtual-time testing with
  `TestControl`.

## All lessons

| # | Lesson | What you will build & learn |
|---|---|---|
| 1 | [Eager pipelines](pipelines.md) | Chain functions, closures, and `partial`s with `pipeline`, select native errors with `.raising[E]()`, and run inferred traversals. |
| 2 | [Folds and lazy iteration](iteration.md) | Stream elements one at a time with `iterated(...)`, fold without allocations, and short-circuit searches early. |
| 3 | [Results and recovery](results.md) | Handle domain failures as values with `Result`, catch native exceptions with `Capture`, and recover selectively. |
| 4 | [Algebraic data and pattern matching](matching.md) | Model domain types with `Cases` and match them exhaustively at compile time with `fp.match` and `fp.when`. |
| 5 | [Algebraic data types stored in place](choices.md) | Store non-recursive sum types on the stack with `Choice` and zero heap allocation. |
| 6 | [Inductive data types](recursion.md) | Build shared recursive trees (`Node`), fold and rewrite them bottom-up safely at arbitrary depth. |
| 7 | [A configuration processor](application.md) | Combine pipelines, lazy iteration, `Result`, and `fp.match` in one end-to-end application. |
| 8 | [Functors, applicatives and monads](algebra.md) | Know when to reach for `map`, `map2`, `flat_map`, `traverse`, and `sequence`. |
| 9 | [Reader, State and Writer](effects.md) | Compose dependency injection, state transitions, and logging—and see how transformer stacking order affects failure. |
| 10 | [Accumulating errors](accumulation.md) | Collect every independent validation error with `accumulate_errors().map_n`, `ValidationFamily`, `NonEmptyList`, and `Ior`. |
| 11 | [Programming against capabilities](capabilities.md) | Write effectful code against `Ask`, `Stateful`, and `Tell` capabilities instead of concrete transformer stacks. |
| 12 | [Programs with IO](io.md) | Describe suspended side effects, guaranteed cleanup (`guarantee`), and scoped `Resource` lifecycles. |
| 13 | [Concurrency with fibers](fibers.md) | Spawn cancelable fibers, combine work with `both` and `race`, enforce timeouts, and supervise background tasks. |
| 14 | [Running and testing async programs](running.md) | Configure work-stealing vs. current-thread runtimes, offload blocking calls, and test timers instantly with `TestControl`. |

Ready to start? Jump into [1. Eager pipelines](pipelines.md).
