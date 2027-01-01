# Choose an API for your task

Start with how you need to read the data.

- **`pipeline(value)`** composes operations on a value. Use it when each step
  needs the previous result as a whole.
- **`iterated(source)`** pulls a sequence in order. Use it to stop at
  the first match or carry state between elements.
- **`indexed`** describes independent positions. Use `indexed(xs)` to
  borrow a list or span now, or `indexed()` to supply inputs later.

Import `pipeline`, `iterated` and `indexed` from `fp`.
For [NuMax tensor jobs](../reference/arrays.md#one-job-over-spans-and-tensors),
import the same `indexed` from `fp.numax` to enable tensor overloads.

## Use the same operation in different contexts

<!-- example: docs/examples/everyday.mojo -->

The job borrows `xs`, so the pipeline can still consume it. The brackets in
`.map[square]()` fix the operation at compile time. The pipeline accepts
`square` as an argument. The final search stops after the second item.

## Choose a starting point and a result

| What you want to do | Start with | Finish with |
|---|---|---|
| Transform or recover one `Result` | Direct `Result` methods (`map`, `flat_map`, `recover`, `fill`, `void`) | `get_or`, `get_or_else`, `value_or`, `to_optional`, or `raise_on_err` |
| Chain eager steps over a collection, `Optional`, `Result`, or effect | `pipeline(value)` | `.get()`, `.run(...)`, or a Result terminal (`.get_or`, `.raise_on_err`) |
| Stream a sequence lazily without intermediate lists | `iterated(source)` | `.to_list()`, `.fold_left`, `.sum_by`, `.find`, or a `for` loop |
| Run a carry-threading loop or ordered scan as an expression | `while_loop`, `fori_loop`, or `scan` (`fp.control`) | Returns the final carry (or `(carry, outputs)` for `scan`) |
| Reuse independent operations on lists | `indexed()` from `fp` | `job.run(xs)` |
| Read a borrowed list or span directly | `indexed(xs)` | `.at(i)` |
| Run a numerical map on a NuMax tensor | `indexed()` from `fp.numax` | `job.run(x)`, then `result.to_host()` for a host copy |
| Catch a raising Mojo call into a `Result` | `Capture[E]` (`.args`, `.borrow`, `.mutable`, `.take`, `.kwargs`) | `.run(callback)` |
| Keep mutable state across repeated captured calls | `Capture[E]().stateful(step, state^)` | Pass `mut_ref(owner)` to `.map` / `.traverse`; read `state()` or consume `into_state()` |
| Store a reusable function or effect chain | `flow`, `compose`, `partial`, or `kleisli[Family]` | Pass by name directly to `pipeline`, `iterated`, or `Result` |
| Guarantee synchronous resource cleanup | `resource[E](acquire, release)` | `.use(callback)` or `.use_void()` |
| Describe sync `IO` with masked finalization | `pipeline(delay[E](fn)).guarantee(cleanup)` | `.run_io()` or `.run_io(token)` |
| Coordinate async fibers, timers, and parallel work | `IO[T, E].delay(...)` / `IO[T, E].pure(...)` | `run(program^)`, `Runtime(config).run(...)`, or `TestControl(program^)` |

## Work directly with a Result

When you have a single `Result[T, E]`, call its methods directly: `map`
transforms `Ok`, `flat_map` chains dependent `Result` steps, `recover` turns
`Err` into `Ok`, and `fill` / `void` / `tuple_left` / `tuple_right` reshape the
success payload without copying.

Switch to `pipeline(result^)` when you need multi-operand combination (`map_n`,
`product_n`), independent error accumulation (`accumulate_errors().map_n`), or traversal—see
[Accumulate independent validation errors](../reference/combinators.md#accumulate-independent-validation-errors).

## Choose eager pipelines vs. lazy iteration

- **`pipeline(values^)` (eager):** Runs each stage completely before starting
  the next. `List`, `Optional`, `Result`, `Deque`, `LinkedList`, and
  `NonEmptyList` select their element family automatically; `Array` uses
  `.elements()`, and `Dict` uses `pipeline(d^).values()`. List literals need an
  explicit type: `pipeline[List[Int]]([1, 2])`. Use `.then(fn)` when you want to
  transform the whole container rather than its elements.
- **`iterated(values^)` (lazy):** Pulls one element at a time on demand—ideal
  when chaining multiple maps/filters or stopping early with `find`, `any`, or
  `take`. Passing an existing iterator resumes from its current position; pass
  `values^` to move an owned collection (or `.copy()` to keep the original).
  Lazy callbacks cannot raise; return `Result` elements to carry errors to a
  terminal.

## Reuse independent array work

Start with `indexed().filter(Above(Int32(0))).map(add(Int32(5)))` for a list
of independent Int32 values. A job can run many times with different lists.
Call `job.run(xs)` with a list or span, or `job.run_into(out, xs)` to
reuse output storage. Import `indexed` from `fp.numax` for NuMax
tensors. Use `job.run(x)` to keep the result on the tensor's device.

Use pure, repeatable operations. A plan may skip an operation, evaluate it
again or process positions in parallel. Keep ordered effects, mutable
callbacks and early stops in an iterator. The [array examples](../reference/arrays.md)
show how to inspect placement and how to reuse the job.

## Compose effect recipes with `pipeline`

`Reader`, `State`, `Writer`, and `IO` recipes declare their own family, so
`pipeline(recipe).map(fn).flat_map(next)` keeps execution deferred automatically
(see [Inference for effect recipes](../reference/functions.md#inference-for-effect-recipes)):

- **Reader:** `.local(fn)` scopes the environment; finish with `.run(env)`.
- **State:** Finish with `.run(s)` for `(value, state)`, `.run_value(s)` for
  the value, or `.run_state(s)` for the final state.
- **Writer:** `.listen()` and `.censor(fn)` observe or rewrite logs; finish with
  `.run()`, `.run_value()`, or `.run_log()`.
- **Sync IO:** `.guarantee(cleanup)` and `.on_cancel(cleanup)` attach finalizers;
  finish with `.run_io()`.

## Choose how to handle errors

FP Mojo keeps three failure channels cleanly separated:

1. **Stored domain errors (`Result.Err`):** Ordinary data. Flows through `map`
   and `flat_map` untouched until you handle it with `recover`, `or_else`,
   `get_or`, or `raise_on_err`.
2. **Native raised exceptions (`raises E`):** Propagate immediately out of eager
   stages. On a `Pipeline`, call `.raising[E]()` once before raising closures
   (plain raising functions infer `E` automatically). To catch a raising call
   into a `Result`, use `Capture[E]`.
3. **Async failure & cancellation (`IO` `Outcome`):** Distinguishes success,
   `EffectFailure[E]`, and cancellation. Finalizers registered with `guarantee`
   or `Resource` run reliably in all three cases.

See [Ownership and errors](ownership.md) for the full rules on callbacks,
borrowing, and moves.

## When to move to generic wrappers

Everyday code rarely needs explicit families. Pass an explicit `[Family]` only
when selecting a non-default policy (like `ValidationFamily` or `ResultT`), or
when writing a library function generic over `Functor` / `Monad` / `Traversable`.
For reusable generic wrappers, use the descriptors in
[`fp.algebra.contracts`](../reference/algebra.contracts.md) and follow the
[Generic wrappers guide](../guides/generic-wrappers.md).
