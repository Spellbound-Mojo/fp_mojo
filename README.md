# FP Mojo

FP Mojo is a functional programming library and structured asynchronous runtime
for Mojo. Build fluent pipelines, zero-allocation lazy iterators, typed `Result`
workflows, compile-time exhaustive pattern matching, pure effects (`Reader`,
`State`, `Writer`), and cancelable async fibers with work-stealing scheduling
and virtual-time tests. Every API keeps Mojo's native ownership (`var`, `ref`,
`mut`) and exact typed errors intact.

![Mojo 1.3.0](https://img.shields.io/badge/Mojo-1.3.0-orange)
![Platforms](https://img.shields.io/badge/platforms-Linux%20x86--64%20%7C%20macOS%20arm64-blue)
![License](https://img.shields.io/badge/license-Apache%202.0-green)

> The examples use **Mojo 1.3.0**. See
> [installation](docs/content/start/installation.md) to run them and
> [Support and limitations](docs/content/guides/status.md)
> for supported platforms and compiler boundaries.

## A quick taste

Start with `from fp import pipeline, iterated, indexed`. Use `pipeline(x)`
to transform a value, `iterated(xs^)` to pull items in order, or `indexed()`
to describe reusable work over independent positions.
[One runnable example](docs/examples/everyday.mojo) shows all three.

### Lazy streaming & pipelines

```mojo
from fp import iterated


def sum_of_squares(var values: List[Int]) -> Int:
    return (
        iterated(values^)
        .filter(lambda x: x > 0)
        .map(lambda (x) -> Int: x * x)
        .sum()
    )


def main():
    var values: List[Int] = [3, -1, 4, -1, 5]
    print(sum_of_squares(values^))  # 50
```

The filter and sum infer their types. The mapper can change the
element type, so it declares `-> Int`. The sum pulls one element at a
time without building intermediate lists.

### Structured async concurrency & instant virtual-time tests

```mojo
from fp.effects import EffectFailure, fold_outcome
from fp.effects.async_runtime import IO, Duration, TestControl

def success(value: Int) -> Int: return value
def failure(var errors: EffectFailure[Int]) -> Int: return -1
def canceled() -> Int: return 0

def main() raises:
    var slow = IO[NoneType, Int].sleep(Duration.seconds(60)).map(lambda (unit) -> Int: 42)
    var program = slow^.timeout_to(Duration.seconds(5), IO[Int, Int].pure(7))

    var control = TestControl(program^)
    control.tick_all()   # Advances virtual time instantly—no wall-clock sleep
    print("result:", fold_outcome(control^.results(), success, failure, canceled))  # result: 7
```

## What FP Mojo gives you

- **Fluent pipelines & composition (`fp.functions`):** Chain functions, closures,
  and `partial`s with `pipeline`, `pipe`, `flow`, `compose`, and `kleisli` with
  automatic container/effect inference and exact raised error types.
- **Zero-allocation lazy iteration (`fp.iteration`):** Pull elements on demand
  with `iterated(...)`, composable folds (`Fold`, `&`, `group_by`), reductions,
  scans, `partition`, `align`, and effectful traversals.
- **Independent array jobs (`fp.arrays`):** Define reusable plans over
  independent positions with `indexed()`, run them on host lists/spans with
  scalar or SIMD execution, or inspect placement with `Executor`.
- **Functional loops & scans (`fp.control`):** Express carry-threading loops
  (`while_loop`, `fori_loop`) and ordered `scan`s as expressions without
  mutating local state, with optional compile-time unrolling.
- **Typed errors & validation (`fp.data`):** Keep failures as stack-allocated
  `Result[T, E]` values, catch raising Mojo calls via `Capture[E]`, accumulate
  independent errors with `accumulate_errors().map_n`, or attach warnings with `Ior`.
- **Exhaustive pattern matching (`fp.adt`, `fp.matching`):** Model stack sums
  (`Choice`) and heap-safe recursive trees (`Node`), matched exhaustively at
  compile time with `fp.match`, guards (`fp.when`), and `fp.rewrite`.
- **Pure effects & transformers (`fp.effects`):** Compose `Reader`, `State`,
  `Writer`, monad transformers (`ResultT`, `StateT`, `WriterT`, `OptionalT`),
  MTL capabilities, and scoped resources.
- **Structured async runtime (`fp.effects.async_runtime`):** Pure-Mojo `IO[T, E]`
  with cancelable fibers, `both`/`race`/timeouts, `Supervisor`, `BlockingPool`,
  `Ref`/`Deferred`/`Queue`/`Semaphore`, bounded `par_traverse_n`, and
  deterministic `TestControl` testing.

## Install

The [Mojo Forge package](docs/content/start/installation.md#install-with-pixi)
is named `fp_mojo`. Import `fp` in your program. Add `numax` for tensor jobs
and use `from fp.numax import indexed`.

To try the examples from the checkout with [Pixi](https://pixi.sh), run

```sh
git clone --branch main https://github.com/Spellbound-Mojo/fp_mojo.git
cd fp_mojo
pixi install --locked
pixi run mojo run -I src docs/examples/pipeline_quickstart.mojo # prints 42
pixi run mojo run -I src docs/examples/async_sequencing.mojo    # prints 42
```

To reuse the compiled library across programs,
[build a local package](docs/content/start/installation.md#install-the-package).

## Documentation

Read the full documentation at
**[spellbound-mojo.github.io/fp_mojo](https://spellbound-mojo.github.io/fp_mojo/)**:

| Want to… | Read |
|---|---|
| Install and run your first program | [Installation](docs/content/start/installation.md) |
| Look up everyday syntax on one page | [Quick reference](docs/content/guides/quick-reference.md) |
| Pick the right API for a task | [Choose an API](docs/content/start/choosing-api.md) |
| Learn step by step through 14 runnable lessons | [Tutorials](docs/content/tutorial/index.md) |
| Write async fibers, timers, and virtual-time tests | [Async runtime guide](docs/content/guides/async-runtime.md) |
| Look up any package, type, or function | [API reference](docs/content/reference/index.md) |
| Run a reusable array or tensor job on CPU or GPU | [fp.arrays](docs/content/reference/arrays.md) & [fp.numax](docs/content/reference/numax.md) |
| Browse the verified runnable examples | [Example gallery](docs/content/examples/index.md) |
| Check supported platforms and compiler limits | [Support and limitations](docs/content/guides/status.md) |

To browse the documentation locally:

```sh
pixi install --locked -e docs
pixi run -e docs docs-serve
```

## Packages at a glance

| Package | Purpose |
|---|---|
| `fp.functions` | `pipeline`, `pipe`, `flow`, `compose`, `partial`, `kleisli` |
| `fp.iteration` | Lazy `iterated(...)` chains, composable folds, scans, `partition`, `align`, effectful traversals |
| `fp.arrays` | Reusable `indexed()` jobs, borrowed spans, host SIMD execution, and `Executor` placement |
| `fp.numax` | The same `indexed()` jobs on NuMax tensors, using the input's CPU or GPU context |
| `fp.data` | `Result`, `Ok`, `Err`, `Capture`, `NonEmptyList`, `Ior`, `ControlFlow` |
| `fp.control` | Functional `while_loop`, `fori_loop`, and carry/output `scan` |
| `fp.adt` | `Choice`, `Node`, `Cases`, `Data`, `Indirect`, `Owned`, `GraphView`/`GraphScratch` |
| `fp.matching` | `fp.match`, `fp.rewrite`, `fp.when`, `Next` |
| `fp.effects.async_runtime` | Async `IO`, `Fiber`, `Supervisor`, `Resource`, `Runtime`, `TestControl`, `Ref`, `Deferred`, `Queue`, `Semaphore` |
| `fp.effects.async_runtime.protocols` | Low-level cooperative `Machine`, `ScopedMachine`, and `CleanupMachine` traits |
| `fp.effects` | `Reader`, `State`, `Writer`, transformers (`ResultT`, `StateT`, `WriterT`, `OptionalT`), MTL capabilities, sync `IO` |
| `fp.algebra` | `Functor`, `Applicative`, `Monad`, `Traversable`, `Monoid`, `par_traverse_n`, `tail_rec_m` |
| `fp.algebra.contracts` | Compile-time operation contracts (`MapContract`, `TraverseContract`, …) for generic wrappers |
| `fp.callables` | Callable protocols, `as_unary`, `as_binary`, `shared_ref`, `mut_ref` |

## Development & verification

```sh
pixi run build --format precompiled --output .cache/package-run
pixi run suite --package .cache/package-run
pixi run compile-fail --package .cache/package-run
pixi run -e docs docs-check
```

See the [development guide](docs/content/contributing/development.md) for the
full verification matrix and contributor workflow.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
