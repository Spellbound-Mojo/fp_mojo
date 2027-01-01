# Quick reference

Keep this page open for everyday FP Mojo patterns. For details on ownership,
error contracts, and edge cases, follow the links to each package reference.

## Common imports

```text
from fp import pipeline, iterated, indexed
```

Add imports as you need them. `Result`, `Ok`, `Err` and `Capture` come from
`fp`. [Composable folds](../tutorial/iteration.md#get-several-answers-from-one-stream)
come from `fp.iteration`. Array stages and execution controls live in
`fp.arrays`. The [API chooser](../start/choosing-api.md) shows when to use each.

## Pipelines & function composition (`fp.functions`)

| Task | Call |
|---|---|
| Keep positive integers | `pipeline(xs^).filter(lambda x: x > 0).get()` |
| Drop even integers | `pipeline(xs^).filter_not(lambda x: x % 2 == 0).get()` |
| Square each integer | `pipeline(xs^).map(lambda (x) -> Int: x * x).get()` |
| Pipeline over a list literal | `pipeline[List[Int]]([1, 2, 3]).map(fn).get()` |
| Map fixed-size `Array` elements | `pipeline(arr^).elements().map(fn).get()` |
| Map `Dict` / `StringDict` values (keeping keys) | `pipeline(d^).values().map(fn).get()` |
| Transform the whole container (not its elements) | `pipeline(xs^).then(summarize).get()` |
| Use a raising native closure in a pipeline | `pipeline(x).raising[MyError]().then(closure).get()` |
| Short 2–8 stage function chain in one call | `pipe(x, parse, twice, format)` |
| Build a reusable function chain | `var f = flow(twice, label)` (or `compose(label, twice)`) |
| Bind leading positional arguments | `var triple = partial(scale, 3)` |
| Compose functions returning `Result` / `Optional` / `Reader` | `var chain = kleisli[ResultFamily[E]](parse).then(check)` |

For a `List[Int]`, the filter knows the input and expects a `Bool`.
A mapper can change the type, so give its result. If the eager predicate
captures a threshold, write `.filter(lambda (x: Int) {imm k} -> Bool: x > k)`.

See [`fp.functions`](../reference/functions.md).

## Lazy iteration & folds (`fp.iteration`)

| Task | Call |
|---|---|
| Sum positive squares lazily | `iterated(xs^).filter(lambda x: x > 0).map(lambda (x) -> Int: x * x).sum()` |
| Collect a lazy chain into a `List` | `iterated(xs^).map(fn).to_list()` |
| Sum integers, returning zero for an empty list | `iterated(xs^).sum()` |
| Sum a nonempty list of integers | `iterated(xs^).reduce(lambda a, b: a + b)` |
| Split a stream into two summaries | `iterated(xs^).fold(partition(even, sum(), count()))` |
| Compute one answer per key | `iterated(xs^).fold(group_by(key, make_consumer))` |
| Compute an Int sum and count together | `iterated(xs^).fold(sum(), count())` |
| [Transform a consumer](../tutorial/iteration.md#get-several-answers-from-one-stream) | `(sum() & count()).contramap(amount).filter(is_paid).map(summarize)` |
| Fold with early stop (`Continue` / `Break`) | `iterated(xs^).fold_until(init, step)` |
| First match or first mapped `Optional` | `iterated(xs^).find(pred)` / `.find_map(parse)` |
| Slice a prefix lazily | `iterated(xs^).drop_while(pred).take(5)` |
| Split into two lazy branches with bounded buffer | `iterated(xs^).partition(pred, buffer=BoundedFail(64))` |
| Keep carry and outputs separately | `iterated(xs^).map_accumulate(init, step)` |
| Traverse a sequence into `Result` / `Optional` / `IO` | `iterated(xs^).traverse(check)` |

A non-raising fold can omit the types when the accumulator and elements
have the same type. See the [runnable chain](../tutorial/iteration.md#chain-operations-with-methods)
and [`fp.iteration`](../reference/iteration.md).

## Independent array jobs (`fp.arrays`)

Use `job.run(xs)` for lists and spans. Import `indexed` from
`fp.numax` to run supported jobs on a tensor's own CPU or GPU context.
Use `Executor()` from `fp.arrays` for host diagnostics.

| Goal | Expression |
|---|---|
| Read one position of a borrowed list or span | `indexed(xs).map[transform]().at(i)` |
| Define a reusable job | `var job = indexed().filter(Above(Int32(0))).map(add(Int32(5)))` |
| Keep just the matching results | `job.run(xs)` |
| Skip a header and keep at most 100 positions | `indexed().drop(1).take(100)` |
| Reuse a count with a fixed threshold | `var counts = indexed().filter[above](limit).count()` |
| Run the count | `counts.run(xs)` |
| Count without the final map | `ex.run(job, Count(), xs)` |
| Combine two lists through the shorter one | `indexed().zip_with[combine](indexed[1]()).run(xs, ys)` |
| Apply named static functions | `indexed().filter[positive]().map[transform]()` |
| Sum integers when every subset sum fits | `indexed().sum().run(xs)` |
| Reduce under an explicit parallel algebra | `indexed().reduce[Sum]()` |
| Compute per-row suffixes | `indexed().prefix[Sum, reverse=True](rows=2)` |
| Run a seeded scan | `indexed().scan[advance](rows=2).run(seeds, xs)` |
| Inspect placement without running | `ex.explain(job, xs)` |
| Read a tensor result on the host | `values.to_host()` |

Use pure, non-raising stages. See [`fp.arrays`](../reference/arrays.md) for
host execution, input lifetimes, and `Executor` diagnostics, and
[`fp.numax`](../reference/numax.md) for GPU tensors, queued calls, and Metal
optimization requirements.

## Functional loops & scans (`fp.control`)

| Task | Call |
|---|---|
| Repeat while a predicate holds, returning final carry | `while_loop(cond, body, init)` |
| Loop over `[lower, upper)` threading a carry | `fori_loop(lower, upper, body, init)` |
| Thread a carry across a sequence and collect outputs | `var (carry, outs) = scan(step, init, xs^)` |
| Reverse scan (outputs kept in original positions) | `scan(step, init, xs^, reverse=True)` |
| Unroll a statically bounded loop completely | `fori_loop[0, 8, unroll=0](body, init)` |
| Keep a named mutable library body's state after the loop | `while_loop_mut(cond, body, init)` / `fori_loop_mut(lo, hi, body, init)` |

See [`fp.control`](../reference/control-flow.md).

## Errors, validation & native capture (`fp.data`)

| Task | Call |
|---|---|
| Build a `Result[T, E]` | `Ok(value)` / `Err(error)` (or `ok[E](v)` / `err[T](e)`) |
| Chain dependent `Result` steps (fail-fast) | `res^.flat_map(validate).map(format)` |
| Recover or provide a fallback | `res^.recover(on_err)` / `res^.or_else(fallback)` |
| Extract value or raise stored error | `res^.get_or(0)` / `res^.get_or_else(make)` / `res^.raise_on_err()` |
| Accumulate **all** independent validation errors | `pipeline(a).accumulate_errors().map_n((b, c), combine).get()` |
| Accumulate errors across a list | `pipeline(xs^).par_traverse(validate).get()` |
| Catch a raising function with owned args | `Capture[MyErr].args(x^, y^).run(fn)` |
| Catch a raising function with mixed borrows | `Capture[MyErr].take(n).mutable(bal).run(deposit)` |
| Keep mutable state across captured calls | `var owner = Capture[MyErr]().stateful(step, init^)` |
| Carry a value alongside non-fatal warnings | `Ior[NonEmptyList[String], Int]` (`Left`, `Right`, `Both`) |

Use [`guard` for early returns](../tutorial/application.md#parse-and-validate-configuration).
When two calls can raise different errors, use
[typed handlers](../reference/functions.md#handle-checkout-errors) for different recovery paths.

See [`fp.data`](../reference/data.md).

## Algebraic data types & pattern matching (`fp.adt`, `fp.matching`)

| Task | Call |
|---|---|
| Declare a data type's constructors | `struct Expr(Data): comptime Layer[R: Value] = Cases[Num, Add[R]]` |
| Stack-allocated non-recursive sum | `comptime Shape = Choice[ShapeData]` |
| Shared heap-safe recursive tree / DAG | `comptime E = Node[Expr]` |
| Exhaustive pattern match (1–3 subjects) | `fp.match(val, lambda (a: A) -> Int: ..., lambda (b: B) -> Int: ...)` |
| Guarded clause | `fp.when[lambda (x: A): x.n > 0, lambda (x: A) -> Int: ...]` |
| Short-circuit a recursive branch | Return `Next(chosen_child)` from a clause |
| Bottom-up rewrite of a `Node[F]` | `fp.rewrite(tree, fp.when[guard, rule])` |

See [`fp.adt`](../reference/adt.md) and [`fp.matching`](../reference/matching.md).

## Pure effects & transformers (`fp.effects`)

| Task | Call |
|---|---|
| Read or scope config without passing it everywhere | `ask[Reader[Cfg]]()`, `asks[Reader[Cfg]](proj)`, `.local(fn)` |
| Thread state and extract `(val, state)` / val / state | `get[State[S]]()`, `modify[State[S]](fn)`, `.run(s)` / `.run_value(s)` / `.run_state(s)` |
| Accumulate structured logs | `tell[Writer[ListMonoid[String]]](log)`, `.listen()`, `.censor(fn)`, `.run()` |
| Keep updated state on failure | `ResultT[State[S], E]` (vs. `StateT[ResultFamily[E], S]` to drop state) |
| Synchronous guaranteed resource cleanup | `resource[E](acquire, release).use(body)` |

See [`fp.effects`](../reference/effects.md).

## Async `IO`, fibers & virtual time (`fp.effects.async_runtime`)

| Task | Call |
|---|---|
| Construct an async `IO[T, E]` | `IO[T, E].pure(v)`, `IO[T, E].delay(fn)`, `IO[T, E].defer(fn)` |
| Sequence, recover, and finalize | `io^.flat_map(f).handle_error_with(h).guarantee(cleanup)` |
| Run two `IO`s concurrently / race them | `a^.both(b^)` / `a^.race(b^)` / `a^.race_pair(b^)` |
| Spawn a child fiber or supervised background task | `io^.start()`, `io^.background()`, `Supervisor[E].scoped(body)` |
| Sleep or apply a timeout fallback | `IO[NoneType, E].sleep(Duration.seconds(5))`, `io^.timeout_to(dur, fallback)` |
| Bounded concurrent collection traversal | `par_traverse_n(limit, items^, fn)` (from `fp.algebra`) |
| Offload blocking syscalls / CPU work | `IO[T, E].blocking(fn)`, `io^.eval_on(blocking_pool)` |
| Synchronize fibers cooperatively | `Ref[T]`, `Deferred[T]`, `Queue[T]`, `Semaphore` |
| Run on the work-stealing pool or current thread | `run(program^)` or `Runtime(config).run(program^)` |
| Test timed programs instantaneously (no real sleep) | `var tc = TestControl(program^); tc.tick_all(); var out = tc^.results()` |

See [`fp.effects.async_runtime`](../reference/effects.async_runtime.md) and the
[Async runtime guide](async-runtime.md).
