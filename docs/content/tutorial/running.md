# 22. Running and testing async programs

So far, you ran `IO` programs by calling `run(...)`, which spins up a fresh
runner, evaluates the program, drains its finalizers, and tears everything down.
Real services and test suites need finer control: a reusable runtime shared
across requests, dedicated pools for blocking system calls, host-driven
cancellation, and virtual time so timeout tests finish in milliseconds instead
of waiting out real clocks.

This lesson shows how to configure, run, and test async programs on 64-bit
Linux and macOS arm64. Runtimes, profiles, and `TestControl` live in
`fp.effects.async_runtime`; `Outcome`, `CancellationToken`, `Interruption`, and
`fold_outcome` live in `fp.effects`.

## Keep a runtime for many programs

`run(program)` builds everything from scratch and tears it down when the
program finishes. For a long-running service, create one `Runtime` from an
`IORuntimeConfig` and reuse it across many programs, just like Cats Effect's
`IORuntime`. There is no global runtime—a `Runtime` is a regular value you pass
where you need it.

<!-- example: docs/examples/async_runtime.mojo -->

`Runtime(config)` launches the two worker threads requested by
`Profile.work_stealing(2)` (raising `OSError` if a thread fails to start). Each
`runtime.run(program(n))` consumes its program, dispatches it onto those
workers, parks the calling thread until it finishes, and returns its `Outcome`.
Here, `program(n)` spawns a fiber to square `n`, joins it, and adds `n`, so the
three runs print `2`, `6`, and `12`. Afterward, `runtime.fibers()` confirms no
live fibers are left behind.

The config's `profile` controls where fibers execute:

| Profile | Where fibers run | What it promises |
|---|---|---|
| `Profile.work_stealing(n)` | In parallel across `n` worker threads that steal queued work from each other | Each fiber's own steps still run in order, one at a time, even when it migrates between workers. Ready fibers can interleave in any order |
| `Profile.current_thread()` | On the thread calling `run`, one step at a time | The same per-fiber order, plus deterministic FIFO scheduling: one input always gives one schedule |

By default, `IORuntimeConfig()` picks `Profile.work_stealing` with one worker
per logical core—or `Profile.current_thread()` on a single-core machine.
`Profile.work_stealing()` detects the core count when called; passing a worker
count outside `1..32768` raises `Error`. The example explicitly asks for `2` so
the printed profile name is consistent across machines. Outcomes, laws,
ownership, and error order match on both profiles; the only observable
differences are ready-fiber interleaving and tie-breaking in a simultaneous
race (`current_thread` picks the left side, while `work_stealing` picks
whichever completion it observes first).

Pick `Profile.current_thread()` when you want deterministic scheduling or when
fibers share unsynchronized state. On `work_stealing`, share mutable state only
through `Ref`, `Deferred`, `Queue`, `Semaphore`, or another synchronized owner
(see the [thread-safety contract](../guides/async-runtime.md#share-state-across-threads)).
The same config works for both free `run` and `Runtime`:

```text
var config = IORuntimeConfig()
config.profile = Profile.current_thread()
var outcome = run(program^, config)
```

Free `run(program, config)` respects the profile too: on `work_stealing`, it
uses the calling thread as the first worker and only spawns extra workers if
there is work to steal. Because `runtime.run` hands work to another thread and
waits for it to come back, group many small steps inside one `IO` program
rather than calling `runtime.run` in a tight loop. Multiple threads can call
`runtime.run` concurrently, but never call it from *inside* a program running
on that same runtime—that would deadlock a worker, so the runtime aborts with a
message. Use `start` and `join` inside a program instead.

You don't need to call `close()`. Copies of a `Runtime` share the same workers,
and every active `run` holds a copy until it finishes. When the last copy drops
(at the end of `main` above), the runtime cancels any remaining fibers, waits
for their cleanup, and joins its worker threads. `Driver` and `TestControl`
always run on the current thread regardless of profile.

## Call blocking code without stalling other fibers

Callbacks passed to `IO.delay` or `map` run directly on a fiber worker thread,
so they must return quickly. If a call blocks on the operating system, wrap it
in `IO.blocking` or `IO.interruptible` so it runs on a dedicated thread while
your fiber suspends:

<!-- example: docs/examples/async_blocking.mojo -->

`IO[Int, Int].blocking(slow_read)` runs `slow_read` once when reached and
resumes the fiber with `42`, letting other fibers keep making progress. As in
Cats Effect, plain `blocking` calls can't be canceled—a timeout or cancellation
waits for `slow_read` to return.

When you *do* want cancellation to cut a wait short, use
`IO.interruptible(wait_for_a_minute)`, which passes an `Interruption` handle
into your function. Here, the 20 ms `timeout_to` triggers cancellation,
`interruption.sleep` immediately returns `False`, the function returns `0`, and
the runtime discards that late value and marks the fiber canceled—so the
fallback `IO.pure(-1)` wins and prints `-1`. You can also poll `requested()` or
wait with `await_readable` and `await_writable`, which wake on cancellation
just like `sleep`. Note that no OS signal is sent: a raw system call that
doesn't go through the `Interruption` handle won't wake up early.

Both helpers take a plain `def() thin` function (or `def(Interruption) thin`
for `interruptible`) or an owned library callable like `OnceThunk`, raising `E`
or nothing. Closures are rejected at compile time because the callable, its
result, and its error cross to another thread and may be destroyed there—just
like any value stored in `IO`.

By default, each root lazily creates a private `BlockingPool` on its first
blocking call. On `work_stealing`, a blocking call actually runs on the current
worker after handing that worker's fiber queue to a replacement thread, up to
`IORuntimeConfig.max_blocking_threads` concurrent calls (64 by default). If you
configure your own `BlockingPool`, it is always used on both profiles. Above,
`BlockingPool(1, Duration.seconds(5))` creates one worker that retires after 5
idle seconds, so both calls under `both` run back to back and sum to `84`. A
nonpositive thread limit raises. Copies of a pool share its workers across
roots; when the last copy drops, it drains queued and active calls and joins
its threads.

## Run part of a program somewhere else

Use `io.eval_on(target)` to run one piece of work on a different
`ExecutionContext` and automatically return to the previous context afterward,
just like Cats Effect's `evalOn`. Both `Runtime` and `BlockingPool` convert
implicitly to `ExecutionContext`. Keep `eval_on` for coarse boundaries—like
sending a CPU-heavy batch to a compute pool or isolating blocking I/O on its
own pool.

<!-- example: docs/examples/running_contexts.mojo -->

`IO.execution_context()` returns the current context as an
`Optional[ExecutionContext]`. In that example, `where` formats what it sees:

- Under free `run`, `Driver`, or `TestControl`, there is no `Runtime`, so it
  prints `none`.
- Inside `compute.run`, it sees `runtime(work_stealing(2))`.
- Inside `where().eval_on(compute)`, it sees `runtime(work_stealing(2))` even
  though the outer program runs under free `run`.
- Inside `where().eval_on(files).flat_map(ThenHere())`, the inner region prints
  `blocking_pool`, and `ThenHere` runs back on the outer context (`none`).
- Inside `compute.run`, that same program prints
  `blocking_pool, then runtime(work_stealing(2))`—nested regions always hop
  back to the context that entered them.

Under the hood, the region runs as its own root on `target` while the outer
fiber waits for it—a fiber never migrates between schedulers. On a
`work_stealing` runtime, it runs as one of that runtime's programs; on a
`current_thread` runtime or `BlockingPool`, it holds one thread for the
duration of the region and schedules its inner fibers in FIFO order.

Two helpers combine `eval_on` with concurrency:

- **`start_on(target)`** is shorthand for `eval_on(target).start()`: it spawns
  a normal child fiber whose work executes on `target`. Above, it sums `1..1000`
  on `compute` while the outer fiber sums `1..100`; `JoinAndAdd` joins it with
  `join_with` (running its fallback only on cancellation) and adds
  `500500 + 5050 = 505550`.
- **`background_on(target)`** is shorthand for `eval_on(target).background()`.
  Calling `io.background()` gives you a `Resource[Background[T, E], E]` that
  starts `io` alongside your body and cancels + drains it on release. Inside
  the body, you borrow a `Background` handle with `join()` (wait and take the
  outcome once; a second join aborts) and `cancel()` (cancel and wait). Above,
  the background fiber reads its context on `files` and prints `blocking_pool`.
  If the fiber fails and nothing joins it, that failure is reported at resource
  release just like a dropped `Fiber`.

Keep these five region rules in mind:

- **Outcomes:** Success, failure, and cancellation pass straight back. If `io`
  cancels itself, the waiting fiber is canceled too.
- **Cancellation:** Canceling the waiting fiber cancels `io` and waits for its
  finalizers to run once on `target`. Under `uncancelable`, the region runs to
  completion.
- **Children:** Fibers spawned inside `io` belong to the region and are
  canceled and drained when the region ends—not when the outer fiber ends.
  (This is the one difference from Cats Effect, where `evalOn` stays on the
  same fiber.)
- **Ownership:** `io`, its result, and its error move to `target`'s threads and
  back. Putting a `Fiber`, `Supervisor`, or `Poll` in the result or error type
  is a compile error because each belongs to its originating root. (The check
  can't inspect values captured inside callables—don't smuggle those handles
  across regions.)
- **Lifetime:** The region keeps a copy of `target` alive until it finishes, so
  `target` won't shut down underneath it.

Because entering a region costs roughly as much as `runtime.run` (compared to
nanoseconds for `flat_map`), use `eval_on` for coarse chunks of work.

## Wait for a file descriptor

If you're building pipes, sockets, or process I/O, `fp.effects.async_runtime.protocols`
gives you two nonblocking readiness primitives—`await_readable[E](fd)` and
`await_writable[E](fd)`—which return an `IO[NoneType, E]` that suspends the
fiber until the OS poller says the descriptor is ready:

<!-- example: docs/examples/async_descriptors.mojo -->

The reader parks directly in the OS poller without busy-looping on a timer. The
writer sleeps 5 ms and writes byte `42`; the pipe wakes the reader, and
`ReadByte` reads `42` without blocking. Hang-ups and descriptor errors count as
ready too so your next read or write surfaces them. Readiness triggers once
per `IO`, so wait again before retrying after `EAGAIN`.

You stay responsible for the file descriptor: keep it open and nonblocking
until the `IO` finishes, then close it as `main` does above. Canceling the
fiber removes the registration and completes canceled. The wait itself never
fails with `E`; passing a negative descriptor or calling it outside `run`,
`Driver`, or `TestControl` aborts.

## Cancel a program from the host and wait for its cleanup

To cancel a running program from outside, pass a `CancellationToken` to
`run(program, token)` or `runtime.run(program, token)`. Any thread holding a
copy can call `token.cancel()`. That call returns immediately without blocking,
while `run` waits until the program, all child fibers, and all finalizers have
finished before returning the outcome.

If your host application drives its own event loop, wrap the program in a
`Driver` instead so you can poll, request cancellation, and keep polling until
cleanup finishes:

<!-- example: docs/examples/async_host_cancel.mojo -->

`Driver(program^, CancellationToken(), clock)` takes ownership of the program
and does nothing until you poll it. The first `poll()` advances the program
into its 30-second sleep on a manual clock. `request_cancel()` requests
cancellation without waiting. Subsequent polls cancel the sleep and run the
`guarantee` finalizer (`released`), stopping once `poll()` sets
`Progress.completed`. Finally, `finish()` consumes the driver and returns the
outcome—canceled—so `fold_outcome` prints `canceled: True`.

`Driver` is a linear owner with no destructor that silently abandons work: you
must drive it to completion and call `finish()`. Masked regions and running
finalizers delay completion because cancellation never skips cleanup. When no
fibers are runnable, call `driver.park(timeout)` to sleep cleanly until the
next deadline, an external wakeup, a ready descriptor, or your timeout:

```text
var progress = driver.poll()
while not progress.completed:
    if not progress.runnable:
        driver.park(host_timeout)
    progress = driver.poll()
```

## Test timeouts on virtual time

Tests shouldn't sleep for five real seconds just to verify a five-second
timeout. `TestControl` runs your `IO` on a manual clock that starts at zero and
advances only when your test tells it to—just like Cats Effect's `TestControl`:

<!-- example: docs/examples/async_test_control.mojo -->

`tick()` launches the 60-second sleep and its 5-second timeout without moving
the clock. Saving `next_interval()` inspects the earliest pending deadline
(`5000` ms). Then `tick_all()` jumps virtual time straight to each deadline
until the timeout cancels the sleep and the fallback returns `7`.

Call `control^.results()` *before* asserting on the saved deadline so the
linear `TestControl` is consumed even if an assertion fails.
`guard case .some(interval) = deadline else:` unwraps `interval` into scope and
reports if the deadline was missing, printing `5000` ms and `7`.

Other clock controls step the same virtual timeline:

- `tick_one()` runs a single poll step.
- `advance(d)` and `advance_and_tick(d)` move the clock forward by `d`.
- `tick_for(d)` steps through every deadline within `d`.
- `is_deadlocked()` returns `True` when the program isn't done yet has nothing
  runnable, no pending timers, and no active callbacks.

Like `Driver`, `TestControl` is a linear owner: finish with `results()` once
complete, or call `request_cancel()` and keep ticking if a program wouldn't
otherwise terminate. `TestControl` always uses `current_thread` regardless of
config. If the program hits an `eval_on` region, that region runs on its target
in real time and wakes the controller on a later tick.

## Explore and replay scheduling orders

The runtime intentionally leaves some interleavings unspecified—such as which
ready fiber runs next, or which waiter a `Queue`, `Semaphore`, or `Ref` wakes
first. By default, `TestControl` runs ready fibers in FIFO order, which means a
flaky concurrency assumption can pass every time by coincidence.

Pass a `seed` to `TestControl(program, seed=s)` to explore alternative
schedules: whenever multiple fibers are ready at once, the seed picks which one
runs next. Loop over a range of seeds to test your invariants across many legal
schedules:

```text
for seed in range(1000):
    var control = TestControl(program(), seed=UInt64(seed))
    control.tick_all()
    var trace = control.trace().value().copy()
    if not promised(control^.results()):
        abort(String("failed; replay with ", trace))
```

Build a fresh program on each iteration because an `IO` runs once, and grab
`trace()` before `results()` consumes the control. A `ScheduleTrace` records
its `seed()` and every `choices()` index where more than one fiber was ready,
printing as `seed=7 choices=2/3,0/2` (chosen index over candidate count). Parse
that string back with `ScheduleTrace.parse` and pass
`TestControl(program(), replay=trace)`—or the same `seed` alone—to replay the
exact failure. If the program later changes and no longer offers the recorded
candidate counts, replay aborts and names the first diverging choice. (A
control created without a seed returns `None` from `trace()`.)

Seeded exploration still respects every guarantee the runtime promises: each
fiber's own step order, FIFO `Queue` items, every `Deferred` reader getting the
value, and left-wins on simultaneous races. It doesn't vary virtual time,
manually delivered test events, or OS thread scheduling on `work_stealing`
(use stress tests for the real thread pool). Replaying a trace that crosses an
`eval_on` region is exact up to the end of that region.

## Where to go next

Next, put `Resource`, `Supervisor`, `Semaphore`, `Queue`, `par_traverse_n`,
`timeout_to`, and `TestControl` together in one end-to-end service in
[23. Capstone 2 — An async worker service](async-application.md).

For task-oriented reference material covering generic capability dictionaries,
the Cats Effect mapping, profile trade-offs, thread safety, and custom
cooperative machines, see the [async runtime guide](../guides/async-runtime.md),
the [fp.effects.async_runtime reference](../reference/effects.async_runtime.md),
and its [protocols](../reference/effects.async_runtime.protocols.md).
