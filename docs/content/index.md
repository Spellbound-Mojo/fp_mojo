# Functional programming for Mojo

<div class="hero" markdown="1">

FP Mojo is a functional programming toolkit and structured asynchronous runtime
for Mojo. Write fluent pipelines, zero-allocation lazy iterators, typed error
recovery, compile-time exhaustive pattern matching, pure effects, and cancelable
async fibers—without giving up Mojo's native ownership (`var`, `ref`, `mut`) or
exact compiler error types.

The examples use **Mojo 1.3.0** on `main`.
[Run them from a source checkout](start/installation.md#work-from-a-checkout)
or [build a local package](start/installation.md#install-the-package).

<div class="hero-actions" markdown="1">
[Get started](start/installation.md){ .button .primary }
[Quick reference](guides/quick-reference.md){ .button }
[Tutorials](tutorial/index.md){ .button }
[API reference](reference/index.md){ .button }
</div>

</div>

<div class="cards" markdown="1">
<div class="card" markdown="1">
[Pipelines & lazy iteration](tutorial/pipelines.md)

Transform collections and values fluently with `pipeline` and zero-allocation
`iterated(...)` chains, composing plain functions, closures, and `partial`s.
</div>
<div class="card" markdown="1">
[Arrays, NuMax & GPU](tutorial/arrays.md)

Describe independent maps, filters, and zips once. Run jobs on host lists with
`fp.arrays`, on CPU and GPU NuMax tensors with [`fp.numax`](tutorial/numax.md),
or call pure `fp` code directly inside [MAX GPU kernels](tutorial/gpu.md).
</div>
<div class="card" markdown="1">
[Typed errors & validation](tutorial/results.md)

Handle failures as `Result[T, E]` values, catch native Mojo exceptions with
`Capture`, or collect every independent error with `accumulate_errors().map_n`.
</div>
<div class="card" markdown="1">
[Pattern matching & ADTs](tutorial/matching.md)

Model stack-allocated sums (`Choice`) and deep recursive trees (`Node`), with
compile-time exhaustive `fp.match`, guards, and bottom-up `fp.rewrite`.
</div>
<div class="card" markdown="1">
[Pure effects & transformers](tutorial/effects.md)

Compose configuration (`Reader`), state (`State`), and logs (`Writer`), stack
monad transformers predictably, or code against MTL capabilities.
</div>
<div class="card" markdown="1">
[Structured async concurrency](guides/async-runtime.md)

Coordinate cancelable fibers, `both`/`race`/timeouts, `Supervisor`, `Resource`,
and blocking offload—and test timers instantaneously with `TestControl`.
</div>
<div class="card" markdown="1">
[Quick reference](guides/quick-reference.md)

Need a fast reminder? Grab everyday imports, pipeline idioms, `Capture` calls,
and async `IO` snippets from one scannable cheat sheet.
</div>
</div>

## Your first program { #run-a-first-program }

After following the [checkout steps](start/installation.md#work-from-a-checkout),
run this program from the repository root:

<!-- example: docs/examples/pipeline_quickstart.mojo -->

The lambda doubles `21` and `.get()` returns `42`. Mojo infers the type of
`x` from the pipeline. Keep `-> Int` here because a stage can change the
type of the value. See [choosing lambda annotations](start/ownership.md#choosing-lambda-annotations).

Use `.then(...)` for the whole value and `.map(...)` or `.filter(...)` for
elements inside a `List`, `Optional`, or `Result`. Mojo infers the error type
of plain raising functions. For raising closures, call `.raising[MyError]()`
once before the first raising closure.

## I want to…

| Goal | Start here |
|---|---|
| Look up everyday syntax on one page | [Quick reference](guides/quick-reference.md) |
| Pick the right API for a task | [Choose an API](start/choosing-api.md) |
| Learn step by step through one 24-lesson course | [Tutorials](tutorial/index.md) |
| Understand borrowing, moves, lambdas, and error channels | [Ownership and errors](start/ownership.md) |
| Write functional loops and carry/output scans | [4. Functional loops and scans](tutorial/control-flow.md) |
| Build move-only inductive trees and arena DAGs | [10. Custom inductive unions and DAGs](tutorial/inductive-unions.md) |
| Run array jobs, NuMax tensors, and MAX GPU kernels | [17. Independent array jobs](tutorial/arrays.md), [18. NuMax](tutorial/numax.md), [19. GPU](tutorial/gpu.md) |
| Write async fibers, resources, and `TestControl` tests | [Async runtime guide](guides/async-runtime.md) |
| Look up a package, struct, or function | [API reference](reference/index.md) |
| Browse the verified example programs | [Example gallery](examples/index.md) |
| Check supported platforms and compiler limits | [Support and limitations](guides/status.md) |
| Read how FP Mojo works under the hood | [Architecture](architecture/overview.md) |
| Build, test, or contribute | [Development](contributing/development.md) |
