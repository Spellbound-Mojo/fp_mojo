# Async runtime guide

Use `fp.effects.async_runtime` to build structured async programs in pure Mojo—no
compiler coroutines or hidden global runtimes. It follows the design of Cats
Effect and Tokio: suspended `IO` programs, scoped `Resource` lifecycles,
cooperative coordination (`Ref`, `Deferred`, `Queue`, `Semaphore`), cancelable
fibers, `both`/`race`/timeouts, and deterministic virtual-time testing.

All examples run on **Mojo 1.3.0** (`main`). By default on multi-core machines,
the runtime runs fibers in parallel across a work-stealing pool with one worker
thread per logical CPU. On single-core machines—or when you want deterministic
execution and virtual-time tests—the current-thread profile runs fibers
cooperatively on one thread (see [Run programs on a runtime](#run-programs-on-a-runtime)).

Keep async callbacks short so they return promptly to the scheduler. Run short
synchronous work with `IO.delay` or `IO.eval_io`, and move blocking I/O or heavy
CPU work onto a worker pool with `IO.blocking` or `IO.interruptible` (see
[Run blocking calls](#run-blocking-calls)). Everything builds directly on Mojo
ownership, atomic memory ordering, and cooperative state machines.

Import async types from `fp.effects.async_runtime` (alias it as `ar` if
synchronous `fp.effects.IO` is also in scope). Low-level extension traits live
in `fp.effects.async_runtime.protocols`. Shared outcome types (`Outcome`,
`EffectFailure`, `ExitCase`, `CancellationToken`, `Permit`) stay in `fp.effects`,
while `pipeline` and `tail_rec_m` keep their usual imports. See
[`fp.effects.async_runtime`](../reference/effects.async_runtime.md) and
[`fp.effects.async_runtime.protocols`](../reference/effects.async_runtime.protocols.md)
for exact signatures.

## Sequence and iterate

An `IO[T, E]` describes async work that either produces `T` or fails with the
exact domain error `E`. Building an `IO` does nothing yet, and each `IO` value
runs once—to repeat work, construct a fresh `IO` (for example, by calling a
function that returns `IO`).

- `IO.pure(v)` wraps a value you already have.
- `IO.delay(fn)` runs a function when the program reaches that step (a procedure
  with no return value gives `IO[NoneType, E]`).
- `IO.defer(fn)` builds the next `IO` lazily when reached, which lets recursive
  programs build on demand without blowing the stack.

Pass plain functions or owned library callables to `flat_map`, `map`, and
`handle_error_with`. `pipeline` picks the `Async[E]` family automatically from
an `IO`. Chained steps run one after another; reach for `both` or `par_traverse`
when you want concurrent execution.

<!-- example: docs/examples/async_sequencing.mojo -->

Long chains run in constant native stack. Binds, error handlers, and finalizers
push frames onto a single heap run-loop stack, so deep `defer` recursion and
`tail_rec_m` loops of any length never overflow the native stack. Each step of
`tail_rec_m` consumes its state and returns `ControlFlow` (`Continue` for the
next state, `Break` for the final value). `traverse` into `Async[E]` and
`attempt` use the same iterative loop, yielding back to the host after a fixed
transition budget.

<!-- example: docs/examples/async_iteration.mojo -->

Because an `IO` tracks origins only through `T` and `E`, every callback stored
inside an `IO` must own its state. `IO` methods, `Pipeline`, `tail_rec_m`, and
every free operation returning an `IO` (`map`, `flat_map`, `traverse`,
`if_effect`, and `fp.iteration`'s effectful operations) copy plain functions and
accept owned library callables. Capturing closures and borrowed callback views
are rejected at compile time. (The compiler can't detect a raw pointer hidden
inside a struct—make sure any pointer outlives the `IO`.) Raising native
callbacks keep their exact error type, which must match `E`.

## Own resources and failures

`Resource[T, E].make(acquire, release)` pairs an acquisition `IO` with a release
function that borrows the acquired resource. When you call `use`, the runtime
acquires the resource inside a masked (uncancelable) region, lends it to your
body to build an `IO`, runs that `IO`, and then runs the release masked with the
exact exit outcome. Chained resources from `flat_map` always release in reverse
order.

Bodies and releases borrow the resource only while building their `IO`—the `IO`
can't hold onto that borrow across suspension points. When suspending work needs
to keep borrowing a move-only resource, use `use_scoped` with a `ScopedMachine`
body (which receives a fresh borrow on every poll). Use `make_case` with a
`CleanupMachine` when release needs to inspect the exact exit, just like Cats
Effect's `Resource.makeCase`.

<!-- example: docs/examples/async_resources.mojo -->

`handle_error_with` consumes a noncanceled `EffectFailure[E]` and returns a
replacement `IO`, while `attempt` turns ordinary failures into a `Result`.
Cancellation-only outcomes and failures flagged as canceled skip both recovery
operations. A `both` or `par_traverse` failure isn't flagged for the sibling
branches it stopped, so `handle_error_with` and `attempt` recover it just like
in Cats Effect. You can always inspect every error in order with `fold_outcome`.
`guarantee`, `guarantee_case`, and `on_cancel` run their cleanup masked after
the body, innermost first, keeping body errors ahead of cleanup errors.

<!-- example: docs/examples/async_error_recovery.mojo -->

Use `IO.uncancelable` to run a critical section with cancellation masked. Your
builder receives a `Poll[E]` handle; call `io.restore(poll)` on any inner step
that should stay cancelable. If cancellation arrives during a masked region,
the region finishes and the next cancelable checkpoint observes the request.
`IO.canceled` cancels the running fiber (deferred until any enclosing mask ends).

## Run work beside its owner

`io.start()` returns an `IO[Fiber[T, E], E]`: it launches `io` as a child fiber
running beside the fiber that started it (its owner) and hands you a handle.

- `fiber^.join()` consumes the handle, parks until the child and its cleanup
  finish, and returns its `Outcome[T, E]`.
- `join_with(fallback)` returns the child's value, propagates its errors, or
  runs `fallback` if it was canceled (`join_with_never()` and `join_with_unit()`
  wait forever or return unit instead).
- `fiber.cancel()` requests cancellation and waits—uncancelably, as in Cats
  Effect—for the child and its cleanup to finish. `fiber.request_cancel()` only
  sends the signal without waiting.

A child shares its owner's error type `E`; if you need a different error type,
run it as a leaf with its own fibers. Children start unmasked with their own
cancellation state, so canceling the owner doesn't directly flip a child's flag
until cleanup. Unlike Cats Effect, fibers **never outlive their owner**: when
the owner finishes, it cancels any live children and waits for their cleanup
before completing. Dropping a `Fiber` handle neither stops nor detaches the
child. An unjoined child doesn't change the owner's outcome, and a child
canceled before its first step runs nothing—not even its finalizers.

Every fiber failure is either joined or reported, exactly once. A failure is
reported as soon as nobody can join it anymore—when you drop its handle or
cancel a `join` (if the child is still running, reporting happens when it
finishes). Unjoined successes are dropped quietly. `IORuntimeConfig.reporter`
receives one formatted line (the errors when `E` is `Writable`, or their count
and type otherwise) and writes to stderr by default; set
`report_unhandled_fiber_errors = False` to disable it. A custom reporter can run
from any worker thread—and concurrently from several threads—so make sure it's
thread-safe. Joining your own fiber handle aborts immediately (longer join
cycles aren't detected).

Each fiber is a lightweight task in the root's scheduler, so deep fiber trees
cost no native stack. On the current-thread profile, all fibers run on the
root's thread and share one transition budget per poll. On the work-stealing
profile, ready fibers run in parallel across worker threads, each with its own
refilled transition budget.

`io.race_pair(other)` starts both programs as fibers and finishes as soon as the
first one completes. It returns a `RaceWinner` holding that side's outcome plus
the other side's live `Fiber` handle, which still belongs to your fiber and is
joined, canceled, or drained like any other child. `both`, `race`, `race_first`,
and timeouts build on the same primitive, so one owner always drains every child.

`Supervisor[E].scoped(body)` gives your body a `Supervisor` whose `supervise(io)`
starts fibers owned by the supervisor instead of the fiber that called it—so
those fibers can outlive the spawning fiber. When the body exits, a masked
release cancels still-running supervised fibers and waits for them (pass
`await_on_release=True` to wait for them to finish naturally instead). Release
closes the supervisor first: any `supervise` call that races with or follows
release returns an already-canceled fiber whose body never runs.

<!-- example: docs/examples/async_fibers.mojo -->

Call `Driver.fibers()` between polls to inspect live fibers (like Cats Effect's
fiber dump). Each `FiberInfo` reports an internal slot index, its owner's slot
(`0` is the root program), and a `FiberStatus` (`runnable`, `suspended`, or
draining children). It holds no payloads or finished fibers, and slots get
reused over time so an index isn't a permanent ID. Fibers started inside an
`IO.lift` leaf appear under the fiber running that leaf.

## Run a collection concurrently

`par_traverse(source, f)` runs each item's `IO` as a concurrent child fiber
(Cats Effect's `parTraverse`), and `par_sequence(programs)` does the same for an
existing sequence of `IO`s. Both infer the family `I` from your callback's
return type: `Async[E]` pairs with `AsyncPar[E]` (`IO.Par` in Cats Effect), an
applicative over the same `IO` type that executes concurrently.

- `par_traverse` keeps the source's shape and accepts plain functions and owned
  library callables (closures are rejected, as everywhere in `IO`).
- `SyncIO[E]` has no `Parallel` instance and fails at compile time.
- On `Pipeline` and `Iter`, `par_traverse`, `par_sequence`, `par_map_n`, and
  `par_product_n` pick `AsyncPar[E]` automatically for `IO` values while keeping
  error-accumulating `ValidationFamily` for `Result` values.
- `fp.iteration.par_traverse_void` runs every element concurrently and discards
  the results.

```text
from fp.algebra import par_traverse, par_traverse_n

def fetch(var id: Int) -> IO[Page, Error]   # a plain function

var pages = par_traverse(ids^, fetch)          # IO[List[Page], Error]
var gentle = par_traverse_n(8, ids^, fetch)    # at most 8 requests at once
```

Concurrent traversal follows the same rules as `both`:

- **Order:** Your callback runs on the parent fiber in source order when the
  `IO` executes, and results come back in source order.
- **Failure:** The first failing or canceled element cancels the rest. Every
  started child finishes its cleanup before the `IO` completes, and the failure
  collects every observed error in **element order** (not completion time order,
  and unlike Cats Effect which reports only the first). A child canceled before
  its first step runs nothing. Stopping siblings doesn't flag the error as
  canceled, so `handle_error_with` and `attempt` still recover it; an element
  that cancels itself cancels the whole traversal. Errors raised directly by
  your callback fail that element, and items not yet pulled never start.
- **Cancellation:** Canceling the traversal cancels every live child and waits
  for all of them to finish before completing canceled (or with any failures
  seen while draining). An outer `uncancelable` still masks it.
- **Empty sources:** Return an empty result immediately without starting a fiber.

<!-- example: docs/examples/async_par_traverse.mojo -->

Use `par_traverse_n(limit, source, f)`, `par_sequence_n`, or
`par_traverse_void_n` to cap concurrency at `limit` live fibers at a time. As
soon as one element finishes, the next one starts—no semaphore needed, and at
most `limit` children are ever live regardless of input size. Collecting
variants return a `List` in source order (so a slow early element can hold later
values until it finishes), whereas `par_traverse_void_n` frees each completed
value right away and reuses the slot. All three accept owned iterables and
iterators. A limit of `1` runs sequentially in order; a limit below `1` aborts.

Each concurrent element costs about one fiber start (~5 µs), compared with ~70 ns
for sequential `traverse`. Reach for `par_traverse` when each element waits or
works for at least tens of microseconds, and batch tiny items together. On the
work-stealing profile, CPU-bound items run across cores; on the current-thread
profile, waits overlap while CPU work stays single-threaded.

### Through OptionalT and ResultT

`OptionalT[Async[E]]` and `ResultT[Async[E], S]` implement `Parallel`, so you
can name the layer explicitly:

```text
var found = par_traverse[OptionalT[Async[Error]]](ids^, lookup)   # IO[Optional[List[Page]], Error]
var both = pipeline[ResultT[Async[Error], String]](a^).par_product_n((b^,)).get()
```

Following Cats' `Parallel` for `OptionT` and `EitherT`, these differ from
sequential `traverse`: **absence (`None`) and stored `Err` values do not
short-circuit.** Every element runs to completion with all its effects and
finalizers; only then does the combined result become `None` or the first stored
error in element order. A failed or canceled `IO` still stops and drains the
other elements as usual. Without an explicit layer name, `par_traverse` over a
callback returning `IO[Optional[A], E]` infers `Async[E]` and returns
`IO[List[Optional[A]], E]`.

`ReaderT`, `StateT`, and `WriterT` have no `Parallel` instance (a borrowed
reader environment can't live inside child fibers, states can't merge, and logs
would be lost on failure). Unwrap or run those layers first, then traverse their
`IO` concurrently.

## Write programs generic over the family

You can write generic code against only the effect capabilities you need, just
like Cats Effect's type classes. Each capability is a compile-time dictionary
that delegates to an existing operation:

| Capability | Operations | Providers |
|---|---|---|
| `Defer` | `delay[I](f)`, `defer[I](factory)` | `Async[E]`, `SyncIO[E]` |
| `Raise` | `raise_error[I, A](e)` | `Async[E]`, `SyncIO[E]` |
| `Cancel` (`MonadCancel`) | `canceled[I]()`, `guarantee[I]`, `on_cancel[I]`, `guarantee_case[I]`, `uncancelable[I]`, `restore[I]` | `Async[E]`, `SyncIO[E]` |
| `Spawn` (`GenSpawn`) | `start[I]`, `join[I, T]`, `cancel[I, T]`, `never[I, A]`, `cede[I]`, `background[I]` | `Async[E]` |
| `Concurrent` (`GenConcurrent`) | `make_ref[I]`, `get_ref[I, T]`, `set_ref[I]`, `update_ref[I]`, `modify_ref[I, A]`, `make_deferred[I, T]`, `complete_deferred[I]`, `get_deferred[I, T]` | `Async[E]` |
| `Timing` (`Clock`) | `monotonic[I]()`, `real_time[I]()`, `timed[I](program)` | `Async[E]`, `SyncIO[E]` |
| `Temporal` (`GenTemporal`) | `sleep[I]`, `timeout_to[I]`, `timeout_after[I]`, `timeout[I]`, `delay_by[I]`, `and_wait[I]` | `Async[E]` |
| `Blocking` (`Sync`'s `blocking`, `interruptible`) | `blocking[I](f)`, `interruptible[I](f)` | `Async[E]` on the blocking pool, `SyncIO[E]` inline |
| `EvalOn` (`Async`'s `evalOn`, `startOn`, `backgroundOn`, `executionContext`) | `eval_on[I](program, target)`, `start_on[I](program, target)`, `background_on[I](program, target)`, `execution_context[I]()` | `Async[E]`, with `ExecutionContext` targets |

`Async[E]` backs `IO[T, E]`, while `SyncIO[E]` backs synchronous `fp.effects.IO`
(which has no fibers). A function typed as `def protect[I: Defer & Cancel](...)`
works with both; passing a provider that lacks a required capability fails at
compile time. `raise_error` always builds a recoverable failure (never flagged
canceled). Generic functions share the same names as the synchronous functions
and take the capability dictionary as their first explicit type parameter.

`Concurrent` gives you `Ref` and `Deferred`:

- **`Ref[T]`** is a synchronized shared cell whose updates run atomically under
  its guard without suspending. `get`, `get_and_update`, and `update_and_get`
  copy the value; `modify`, `update`, `set`, `get_and_set`, and `inspect` also
  work on move-only types. Update callbacks can't raise, because failing after
  consuming the old value would leave the cell empty.
- **`Deferred[T]`** is a single-assignment promise: once completed, every waiting
  reader receives a copy.

`make_ref` and `make_deferred` create a fresh handle each time the `IO` runs.
The free functions include `_ref` / `_deferred` in their names because `ref` is
a Mojo keyword and `get`/`put`/`modify` already belong to `Stateful`. Pass plain
functions or owned library callables (no closures).

<!-- example: docs/examples/async_coordination.mojo -->

Each root owns one monotonic clock. Every fiber, sleep, timeout, and `monotonic`
reading under that root uses either the system monotonic clock or the manual
clock passed to its `Driver`. Compare `Instant` values only from the same clock;
`later.since(earlier)` gives a `Duration`, and `to_nanoseconds()` reads it.
`timed` pairs the elapsed `Duration` with a program's result (failures have no
duration).

<!-- example: docs/examples/async_capabilities.mojo -->

Wall-clock time is a separate type: `real_time[I]()` and `IO[T, E].real_time()`
return a `SystemTime` (signed nanoseconds since the Unix epoch, like Rust's
`SystemTime`). Because `CLOCK_REALTIME` can jump backward when the system clock
is adjusted, never use `SystemTime` for elapsed timeouts—use `monotonic`
instead. `later.since(earlier)` returns `None` if the wall clock stepped
backward. Build one with `SystemTime.seconds(n)` or `.nanoseconds(n)`, read it
with `to_seconds()` (rounded down) or `to_nanoseconds()`, and format it as
RFC 3339 UTC (such as `2023-11-14T22:13:20Z`). Adding or subtracting a
`Duration` raises outside years 1677–2262. Under `TestControl`, wall time starts
at `1970-01-01T00:00:00Z` and advances with virtual time.

`SyncIO` implements `Timing` but not `Temporal`: synchronous `sleep_io` blocks
its OS thread, and running it inside `IO.eval_io` would stall the cooperative
scheduler.

Monad transformers lift these capabilities with explicit positional adapters,
just like `LiftAsk`. `LiftDefer`, `LiftRaise`, `LiftTiming`, and `LiftBlocking`
work through any layer, while `LiftCancel`, `LiftSpawn`, `LiftConcurrent`,
`LiftTemporal`, and `LiftEvalOn` forward through `OptionalT` and `ResultT`:

```text
comptime Opt = OptionalT[Async[Int]]
var noted = delay[LiftDefer[Opt, Async[Int]]](Note())
var program = guarantee[LiftCancel[Opt, Async[Int]]](lookup(), noted^)
```

Inside `OptionalT` or `ResultT`, an absent value or stored `Err` is still a
successful base `IO`: it runs `guarantee` finalizers and isn't treated as
cancellation. Finalizers are layer-level unit programs whose results are
discarded, while `guarantee_case` receives the base exit case (see
[`LiftSpawn`](../reference/effects.md#LiftSpawn) for methods shared with
`LiftConcurrent` and `LiftEvalOn`). A fiber spawned through
`LiftSpawn[OptionalT[Async[E]], Async[E]]` has type `Fiber[Optional[T], E]`.
Timeouts wrap the layer's program so absence beats the deadline, while `timed`,
`delay_by`, and `and_wait` bind through the layer (so absence skips the sleep).
`ReaderT`, `StateT`, and `WriterT` lift only `Defer`, `Raise`, and `Timing`
(and `ReaderT` binds over `Async` are rejected at run time because an `IO`
cannot hold onto a borrowed environment).

## Run blocking calls

`IO[T, E].blocking(f)` runs an owned function on a worker thread and resumes
your fiber with its result or error while other fibers keep running. Like Cats
Effect's `IO.blocking`, the call itself can't be canceled: cancellation or a
timeout waits for `f` to return, and `timeout_to` then prefers its drained
result. Pass a plain `def() thin` function or an owned library callable (such as
`OnceThunk`) raising `E` or nothing; closures are rejected.

`IO[T, E].interruptible(f)` lends your function a borrowed `Interruption`
handle:

- `requested()` checks whether cancellation was requested (it stays `True` once
  set, so no separate `interruptibleMany` is needed). When canceled, the fiber
  completes canceled as soon as `f` returns, destroying any late result on the
  worker thread.
- `sleep(duration)` parks until either the duration elapses (`True`) or
  cancellation arrives (`False`).
- `await_readable(fd, timeout)` and `await_writable(fd, timeout)` wait on a
  `RawFileDescriptor` that you own and keep open. They return `True` when ready
  (including hang-up or error conditions) and `False` on cancellation or timeout
  (check `requested()` to tell them apart), raising `OSError` if `poll` fails.

No POSIX signal is sent (matching Cats Effect on Scala Native), so a blocking OS
call that doesn't go through the handle won't wake early. Because `Interruption`
is borrowed and neither copyable nor movable, it can't escape the call.

<!-- example: docs/examples/async_blocking.mojo -->

**What you guarantee.** Your function, its return value, and its error move to a
worker thread and back, and can be destroyed on either thread (for instance, on
the worker when a late result is discarded). Because Mojo doesn't have `Send` or
`Sync` proofs yet, you're promising that those values are safe to move, use, and
destroy on another thread (see [Share state across threads](#share-state-across-threads)).
Share mutable data with blocking calls only through atomics or the library's
synchronized owners.

Blocking calls run on a `BlockingPool` (modeled on Cats Effect's blocking
context and Erlang's dirty I/O schedulers). Workers spin up on demand, stay
around for reuse until `idle_timeout`, and cap concurrency at `max_workers`
(extra calls wait in a queue). `BlockingPool(max_workers=64, idle_timeout=60 s)`
raises if `max_workers <= 0`. Each root uses `IORuntimeConfig.blocking_pool` if
you set one, or lazily creates a private pool on the first blocking call (so a
program that never blocks pays zero overhead). Copying a `BlockingPool` shares
the same underlying pool across roots:

```text
var config = IORuntimeConfig()
config.blocking_pool = Optional(BlockingPool(8, Duration.seconds(5)))
var outcome = run(program^, config)
```

A pool lives as long as any copy exists. When a root finishes, it waits for its
in-flight calls and drops its copy; when the last copy drops, the pool drains
queued and running calls, then joins its workers. (If the last copy drops on one
of its own workers, that worker exits cleanly on its own.) Calling `blocking`
outside `Driver`, `run`, or `TestControl` aborts.

**On the work-stealing profile** (the default on multi-core hosts), a root
without a custom `blocking_pool` avoids an extra queue hop: the worker running
your fiber hands its fiber queue to a replacement thread and runs the blocking
call directly on its own thread (like Cats Effect's `prepareForBlocking`). Once
the call finishes, the thread rejoins the idle pool and retires after 60 seconds
idle. At most 64 calls hand off concurrently; beyond that, calls queue on the
root's private pool so thread counts stay bounded. If you pass an explicit
`IORuntimeConfig.blocking_pool` (such as `BlockingPool(max_workers=1)` to
serialize work), the runtime always honors it instead of handing off. Either
way, your call and any rejected late result can still run or drop on a different
thread from the one that resumes the fiber.

`SyncIO[E]` runs `blocking[SyncIO[E]]` inline on the calling thread and passes
`interruptible[SyncIO[E]]` a handle wired to the program's cancellation token,
so `sleep` and descriptor waits wake immediately when cancellation is requested.

To run an entire sub-program on another thread pool rather than a single call,
use [execution contexts](#run-work-on-another-execution-context) (`io.eval_on(pool)`).
See the [provider matrix](#provider-matrix) for the full Cats Effect comparison.

## Share state across threads

By default on multi-core hosts, fibers run in parallel on the work-stealing
profile (`Profile.work_stealing`; see [Run programs on a runtime](#run-programs-on-a-runtime)).
A fiber can park on one worker thread and resume on another, and values also
cross threads through blocking calls and `Completion.complete`. The contract
below applies to every program on both profiles.

**What must be transferable.** Every value the runtime holds on your behalf can
move to another thread, run there, and be destroyed there:

- everything inside an `IO`: callbacks passed to `delay`, `map`, `flat_map`,
  `handle_error_with`, `guarantee`, etc., values in `pure`, custom leaves, and
  `Resource` handles/finalizers;
- fiber state between steps: values bound by continuations, pending `Outcome`s,
  failure payloads, and custom `Machine`s;
- outcomes sent to `Completion.complete`, plus the functions, results, and
  errors of `IO.blocking` and `IO.interruptible`;
- values stored inside `Ref`, `Deferred`, and `Queue`.

Plain data (`Int`, `String`, `List`, `Dict`, `Optional`, and structs built from
them) and uniquely owned `OwnedPointer` values are transferable whenever their
elements are. A raw `Pointer` whose target another thread might access or free
without synchronization, a borrowed view of external state, and a thread-local
resource handle are not.

**How fibers share mutable state.** Share mutable state only through the
library's synchronized owners (`Ref`, `Deferred`, `Queue`, `Semaphore`,
`Completion`, `CancellationToken`, `Fiber`, `Supervisor`), through explicitly
synchronized types (an `Atomic` or a lock-guarded struct), or as read-only data
behind an `ArcPointer`. Keep callbacks running under an owner's lock (like
`Ref.modify`) short and never re-enter the same owner from inside its callback.

!!! warning "An `ArcPointer` to mutable data is a data race"
    `ArcPointer` counts references atomically, but its target is **not**
    synchronized. If two fibers hold copies and mutate the target (`arc[] += 1`,
    `arc[].append(x)`), they race as soon as they run on different workers.
    Share a `Ref` instead, or an `ArcPointer[Atomic[Int64]]`.

If you intentionally share unsynchronized state between fibers, switch to the
current-thread profile (`config.profile = Profile.current_thread()`), which runs
every fiber on one thread.

**What the compiler checks.** Since Mojo doesn't have `Send`/`Sync` traits yet,
the library inspects what compile-time reflection can see. Every payload erased
into an `IO`, fiber, or coordination cell is rejected if its field tree reaches
a raw or borrowed `Pointer` through a struct that doesn't implement
`ThreadTransferable`:

```text
constraint failed: cannot erase `app.Raw`: it reaches a `Pointer` field of
`app.Raw`, which is not ThreadTransferable. An erased payload must own its
state and be safe to move to, use on and destroy on another thread. ...
```

Implementing `ThreadTransferable` (from `fp.effects`) is your explicit promise
that a type is safe anyway—for example, a container that uniquely owns heap
memory through a raw pointer, or a struct that synchronizes every access. The
walk stops at a conforming type. Never add `ThreadTransferable` to a borrowed
view.

```text
from fp.effects import ThreadTransferable, assert_thread_transferable

struct Counter(Movable, ThreadTransferable):
    # Every access to the shared target is atomic.
    var count: ArcPointer[Atomic[Int64]]
```

The default check allows `ArcPointer` because immutable sharing and shared
atomics are common and safe. Call the stricter opt-in
`assert_thread_transferable[T]()` on your own state types to also reject bare
`ArcPointer` and `WeakPointer` fields outside a `ThreadTransferable` wrapper.
All synchronized library owners pass; `IOContext` doesn't, because it belongs
only to a single poll and shouldn't be stored.

Both checks are compile-time heuristics, not formal proofs. They trust standard
library types, walk `List` and `Optional` elements, and can't see inside `Dict`
values, `Variant`/`Tuple`/`OwnedPointer` payloads, or closure captures. Views
like `Span` still pass, so make sure you never let a view outlive its owner.
Synchronous `fp.effects.IO` isn't erased and doesn't run this check.

## Provider matrix

How every Cats Effect `Sync` and `Async` operation maps onto `IO[T, E]`
(`Async[E]`) and synchronous `SyncIO[E]` on both qualified platforms (Linux
x86-64 and macOS arm64). Operations inherited from `MonadCancel`, `GenSpawn`,
`GenConcurrent`, and `GenTemporal` appear in the
[capability table](#write-programs-generic-over-the-family).

| Cats Effect operation | `IO[T, E]`, `Async[E]` | `SyncIO[E]` | Contract | Current thread vs. pool |
|---|---|---|---|---|
| `Sync.delay`, `Defer.defer` | `IO.delay`, `IO.defer`; `delay[I]`, `defer[I]` | `delay[I]`, `defer[I]` | Callbacks own their state | Same on both; on the pool a callback may run on any worker |
| `Sync.blocking` | `IO.blocking`, `blocking[I]` on the root's `BlockingPool` | `blocking[I]`, inline | Uncancelable, as in Cats Effect | Current thread: root's `BlockingPool`. Pool: calling thread (handing off fiber queue) up to `max_blocking_threads`, then `BlockingPool`. An explicit `blocking_pool` always wins |
| `Sync.interruptible`, `interruptibleMany` | `IO.interruptible`, `interruptible[I]` | `interruptible[I]`, inline | Single operation: cancellation stays visible through borrowed `Interruption`; no thread signal | Same routing as `blocking`; handle waits wake on cancellation on both |
| `Sync.suspend(hint)`, `Sync.Type` | None | None | Excluded: each hint is its own explicit operation | — |
| `Clock.monotonic` | `IO.monotonic`, `monotonic[I]` | `monotonic[I]` | `Instant` from the root's clock | Same on both: one clock per root |
| `Clock.realTime`, `realTimeInstant` | `IO.real_time`, `real_time[I]` | `real_time[I]` | `SystemTime`; `TestControl` starts at the Unix epoch | Same on both |
| `Unique.unique` | None | None | Excluded: fiber identity stays private | — |
| `Async.async`, `async_` | `IO.async`, `IO.async_` | None | Synchronous `IO` can't suspend; `complete` works from any thread | `complete` from any thread on both; on the pool the continuation runs on any worker |
| `Async.asyncCheckAttempt` | None | None | Excluded: a registration can complete its `Completion` before returning and `IO.async` sees it on the next poll | — |
| `Async.cont` | None | None | Excluded: Cats Effect's internal primitive behind `async` | — |
| `Async.never` | `IO.never`, `never[I, A]` | None | `Spawn` | Same on both |
| `Async.evalOn`, `startOn` | `io.eval_on(target)`, `io.start_on(target)`; `eval_on[I]`, `start_on[I]` | None | Target is an `ExecutionContext` (`Runtime` or `BlockingPool`). Runs as its own root and resumes on your original root; children drain at region exit; `Fiber`, `Supervisor`, and `Poll` can't cross ([execution contexts](#run-work-on-another-execution-context)) | Works across any combination of profiles; a current-thread target runs the region on a blocking thread |
| `GenSpawn.background`, `Async.backgroundOn` | `io.background()`, `io.background_on(target)`; `background[I]`, `background_on[I]` | None | `Resource[Background[T, E], E]`: `use` starts the fiber, release cancels and drains it; `Background.join` takes the outcome once ([background fibers](#background-fibers)) | Same on both |
| `Async.executionContext` | `IO.execution_context()`, `execution_context[I]` | None | `Optional[ExecutionContext]`: target inside a region, runtime inside `runtime.run`, `None` under free `run`, `Driver`, and `TestControl` | Same on both |
| `Async.fromFuture`, `fromFutureCancelable`, `fromCompletableFuture` | None | None | Not applicable: complete an `IO.async` `Completion` from your callback instead | — |
| Runtime parking | `run` parks in the root's poller | `sleep_io` and `Interruption` waits park on a token-interrupted poller | No busy-spin: an idle program sleeps until its next deadline, external wake, or ready descriptor; a program nothing can wake waits forever | Current thread: root thread parks. Pool: each idle worker parks in its own poller |
| Embedding host loops | `Driver.park(timeout)`, or a notifier passed to `Driver` | Not applicable | `park` sleeps until deadline, wake, ready descriptor, or timeout; may wake spuriously; raises `OSError`; `TestControl` has no `park` | Current thread only: `Driver` ignores the profile |
| `FileDescriptorPoller.awaitRead`, `awaitWrite` | `await_readable[E]`, `await_writable[E]` | `Interruption.await_readable`, `await_writable` inside `interruptible[I]` | You own the `RawFileDescriptor` and keep it open and nonblocking; reports readiness once per wait (including hang-up and errors) | Current thread: root's poller. Pool: running worker's poller; cross-thread cancellation cleans up on that worker |

### Profiles compared

Outcomes, algebraic laws, ownership, and error ordering are identical on both
profiles. Here is where the current-thread and work-stealing profiles differ:

| Area | Current thread | Work-stealing pool |
|---|---|---|
| A fiber's own steps | In order, one at a time | In order, one at a time, even when migrating between workers |
| `Queue` values | FIFO | FIFO |
| `Deferred` readers | Every waiting reader gets the value | Same |
| Ready fibers and waiter order (`Queue`, `Semaphore`, `Ref`) | Unspecified by contract (FIFO in practice) | Unspecified; varies across runs |
| A race whose sides finish together | Left side wins deterministically | First observed completion wins (either side may win) |
| Determinism | Same input produces the same schedule | Driven by OS thread scheduling |
| `TestControl` and `Driver` | Always current thread, regardless of config | Not available (profile is ignored) |
| `IO.blocking`, `IO.interruptible` | Root's `BlockingPool` (created lazily unless configured) | Calling thread with queue hand-off up to `max_blocking_threads`, then `BlockingPool`; explicit `blocking_pool` always wins |
| `blocking[SyncIO[E]]` | Inline on the calling thread | Same |
| Descriptor waits | Root's poller | Running worker's poller |
| Timers | One heap per root | One heap per worker (idle workers steal expired timers) |
| Idle parking | Root thread parks in its poller | Each idle worker parks in its own poller |
| `Completion.complete` and foreign wakes | From any thread; continuation runs on root thread | From any thread; continuation runs on any worker |
| Payload check | Checked at compile time | Same check |
| Contended coordination locks (`Ref.modify`) | Never contended | Contended worker polls (see [Known limits](#known-limits)) |
| `runtime.run` from inside a program | Current-thread runtime has no worker threads | Calling from one of the runtime's own workers aborts; use `start` and `join` |
| `Runtime.fibers()`, `Driver.fibers()` | Snapshot between polls | Point-in-time snapshot per fiber during the call |

## Run programs on a runtime

A `Runtime` owns the threads that run your programs—like Cats Effect's
`IORuntime`, except it is an explicit value with no hidden global singleton.
`IORuntimeConfig.profile` picks how fibers execute:

- **`Profile.work_stealing(workers)`** (default on multi-core hosts, one worker
  per logical CPU; single-CPU hosts default to current-thread to avoid pool
  overhead): runs fibers in parallel across `workers` threads that steal queued
  work from one another. Worker count must be in `1..32768` or it raises `Error`.
  Follow [Share state across threads](#share-state-across-threads) for shared state.
- **`Profile.current_thread()`**: runs every fiber deterministically on the
  calling thread with zero extra worker threads—handy when you need deterministic
  order or share unsynchronized state between fibers:

  ```text
  var config = IORuntimeConfig()
  config.profile = Profile.current_thread()
  var outcome = run(program^, config)
  ```

Both profiles keep the same outcomes, laws, ownership rules, FIFO queues, and
`Deferred` broadcasts. Only race ties differ: current-thread always picks the
left side, while work-stealing picks whichever completion arrives first.

`Runtime(config)` launches its worker threads (raising `OSError` if thread
creation fails). Call `runtime.run(program^)` or `runtime.run(program^, token)`
from any number of host threads concurrently. On the work-stealing profile, your
calling thread spins briefly (up to 50 µs), then parks until the program
finishes. Don't call `runtime.run` from inside a program running on that same
runtime's workers—it aborts to prevent deadlock; use `start` and `join` inside
`IO` instead.

The free `run(program^, config)` also respects `config.profile`. On the
work-stealing profile, it builds a pool for the call, uses your calling thread
as worker 0, and spawns extra workers only if work is actually queued to steal
(so single-fiber programs spawn no threads). For long-running services, create
one `Runtime` and reuse it across programs—and group short steps inside one `IO`
with `start`/`join` rather than making thousands of tiny `runtime.run` calls
(each `runtime.run` crosses threads and costs ~30 µs on an idle 4-core host vs.
~4 µs for free `run`). `Driver` and `TestControl` always run current-thread.

**Shutdown.** Copying a `Runtime` shares the same underlying pool, with no
manual `close()`. When the last copy drops, the runtime cancels any still-live
fibers, waits for them to drain, and joins its threads. Because every active
`run` holds a copy until it returns, shutdown normally only joins idle workers.
(If the last copy drops on one of the runtime's own workers, that worker
finishes its current turn and exits cleanly on its own.)

**Fiber dumps.** `runtime.fibers()` lists all live fibers across every program
running on that runtime, safe to call from any thread at any time.
`FiberInfo.root` numbers programs from `1` in submission order (`0` under a
`Driver`), and `index`/`owner` identify slots within that program.

`IORuntimeConfig` also exposes `max_blocking_threads` (default 64) and
`blocking_idle_timeout` (default 60 s), which control work-stealing blocking
hand-offs whenever `blocking_pool` is `None`.

<!-- example: docs/examples/async_runtime.mojo -->

## Run work on another execution context

`io.eval_on(target)` runs `io` on a different execution context and resumes your
fiber back on its original context when it finishes (like Cats Effect's `evalOn`).
`ExecutionContext` accepts either a `Runtime` or a `BlockingPool`:

```text
var compute = Runtime()                     # a work-stealing runtime
var files = BlockingPool(max_workers=4)
var sum = parse(text^).eval_on(compute)     # runs on compute's workers
var data = read_all(path^).eval_on(files)   # runs on one of files' threads
```

**How a region executes.** `io` runs as its own root on `target`, while your
calling fiber waits as it would for an `IO.async` callback—fibers never migrate
between schedulers, and nested `eval_on` calls return cleanly to each outer
context:

- On a **work-stealing `Runtime`**, the region runs as one of that runtime's
  programs (visible in `runtime.fibers()`).
- On a **current-thread `Runtime`** (which has no worker threads of its own),
  the region runs on one thread of that runtime's blocking pool in
  current-thread order.
- On a **`BlockingPool`**, the region runs on one of the pool's threads using
  your current interpreter settings (and uses a separate private pool for any
  nested `IO.blocking` calls so it never deadlocks behind itself).

**Outcomes and cancellation.** Success, failure, and cancellation flow straight
back to your fiber. Canceling your fiber cancels the region and waits for its
finalizers to finish on `target` before cancellation completes. Inside
`uncancelable`, the region finishes unless you restore cancelability with `Poll`.
If `io` cancels itself, your fiber cancels too.

**Ownership.** Child fibers spawned inside `io` belong to the region and drain
when the region ends (unlike Cats Effect, where `evalOn` stays on the same
fiber). Because `Fiber`, `Supervisor`, and `Poll` belong to the root that
created them, `eval_on` rejects them at compile time in the region's return or
error types (including inside `List`, `Optional`, and struct fields). Don't pass
an outer `Fiber`, `Supervisor`, or `Poll` into an `eval_on` region through
captured state or containers—using an outer `Fiber`/`Supervisor` there is
unsupported, and an outer `Poll` has no effect.

**Lifetime.** The region holds a copy of `target` until it completes, so
dropping your last reference to `target` won't cut off an in-flight region.
`io`, its result, and its error follow the
[thread-safety contract](#share-state-across-threads).

**`start_on`** is shorthand for `io.eval_on(target).start()`: it launches an
ordinary child fiber whose work executes on `target`. **`execution_context()`**
returns `Optional[ExecutionContext]` for the current program (`target` inside a
region, the runtime inside `runtime.run`, and `None` under free `run`, `Driver`,
or `TestControl`). Generic code gets all of these through `EvalOn` and
`LiftEvalOn`.

### Background fibers

`io.background()` returns a `Resource` that runs `io` in a child fiber alongside
your `use` body and automatically cancels and drains it on exit (matching Cats
Effect's `background`). `io.background_on(target)` runs that background fiber on
`target`.

```text
var summed = ticker^.background().use(watch)   # watch borrows a Background[T, E]
```

Because `Resource.use` lends its value by borrow and `IO` is move-only, `watch`
borrows a `Background[T, E]` handle instead of a raw `IO`: call `join()` to wait
for the fiber and claim its outcome once (a second `join()` aborts), or
`cancel()` to stop and drain it. If you never join it and it fails, the failure
is reported when the resource releases. `background` belongs to `Spawn` and
`background_on` to `EvalOn` (and both lift through `OptionalT` and `ResultT`).

**Cost.** Switching contexts via `eval_on` costs tens of microseconds (one root
submission and cross-thread wake), and holds a blocking thread while running on
a current-thread runtime or `BlockingPool`. Use it for coarse chunks of work
like a dedicated CPU pool or blocking I/O subsystem rather than tiny steps.

## Drive external work and shutdown

When you embed async `IO` inside your own event loop, `Driver` gives you linear
control over the root program. Poll it until `Progress.completed`, then call
`finish()` to consume the driver and get the `Outcome`. Call `request_cancel()`
to start cancellation, then keep polling until entered work and masked cleanup
finish—there is no detach or abandoning destructor. A negative poll budget
raises a setup `Error` without advancing work and leaves the driver usable so
you can catch it and keep going. A budget of `0` only inspects status; the
non-raising `poll()` overload uses a budget of 64 transitions.

Pass `IORuntimeConfig` to `Driver(...)` or `run(...)` to tune transition budgets:
`auto_yield_threshold` (default 1,024 transitions per poll) controls how much
work runs before yielding, and `cancelation_check_threshold` (default 1, every
bind/recovery) controls how often cancellation is checked. Both must be
positive, and `auto_yield_threshold` must be a multiple of
`cancelation_check_threshold` (otherwise construction raises `Error`).

A transition is one step of the run loop (evaluating a head, applying a bind,
map, or recovery, unwinding a finalizer, or polling a leaf). Every `IO` loop
under one root draws from one budget per poll, including masked cleanup (which
yields cleanly without becoming cancelable). Native callback bodies, custom
`Machine.poll` calls, and destructors aren't counted or preempted.

`Progress.transitions` tells you how many transitions a poll used, and
`Progress.quiescent` is `True` when nothing is completed, runnable, or waiting
on a timer—meaning the program is waiting for external input. With
`auto_yield_threshold = 1`, `Driver.poll(1)` single-steps one transition at a
time. Treat quiescence as deadlock only when you know no external event will
arrive.

`IO.async(register, withdrawal)` bridges callback-based APIs. Unlike Cats Effect
(which runs the finalizer only on cancellation), `withdrawal` runs after
**every** entered registration—on normal completion, failure, or cancellation—so
it is the single place to release whatever you registered. Use `IO.async_` when
no cleanup is needed. Copies of `Completion` share one decision, and you can
call `complete` safely from any thread (all prior memory writes are visible to
the resuming fiber). Late or duplicate completions are discarded and destroyed
on the completing thread. `timeout_to` cancels and drains the source before
choosing a surviving source outcome or your fallback—it never cuts off masked
work or cleanup.

<!-- example: docs/examples/async_callback_timeout.mojo -->

`Duration` validates nonnegative nanoseconds, milliseconds, or seconds up to
$10^{18}$ ns before multiplying. `Instant` is an opaque point on one clock; add
a `Duration` with `after` or `+`. `Clock.now()`, `Context.now()`, `Wait.until`,
and `Progress.deadline` all share `Instant`.

Copying a manual clock shares its synchronized time. `Clock.manual(initial)`
takes a nonnegative `Int`; `advance_to(instant)` raises a setup `Error` on
backward steps or system clocks, leaving the clock unchanged. Setup errors stay
separate from your program's domain error `E`.

<!-- example: docs/examples/async_host_cancel.mojo -->

`TestControl[P]` lets you test timed programs instantaneously on a virtual clock
starting at zero (like Cats Effect's `TestControl`):

- `tick()` runs everything currently runnable without moving virtual time;
  `tick_one()` runs a single root poll.
- `advance(d)` and `advance_and_tick(d)` jump virtual time forward;
  `next_interval()` tells you how far away the next timer is.
- `tick_for(d)` steps through every timer within `d`, and `tick_all()` runs
  until the program finishes or nothing is left scheduled.
- `is_deadlocked()` reports an incomplete program with nothing runnable, no
  timers, and no pending `IO.async` registration (note: like Cats Effect, a
  fiber waiting on a `Deferred` you haven't completed yet counts as deadlocked).
- `results()` consumes the controller once the program finishes and returns its
  `Outcome`. To stop a stuck program, call `request_cancel()` and tick again.

<!-- example: docs/examples/async_test_control.mojo -->

External events you trigger between ticks (completing an `IO.async` callback or
updating a shared `Deferred`, `Queue`, or `Ref`) take effect on the next tick.

An `eval_on` region under `TestControl` or `Driver` still executes in real time
on its target and reports completion as a foreign wake. While it runs,
`TestControl` sees an active registration (neither completed nor deadlocked), so
tick again until the result arrives.

**Orderings guaranteed on both profiles:**

- A fiber's own steps always run in order, one at a time, even across worker
  threads.
- `Queue` delivers values in FIFO order.
- Every waiting `Deferred` reader receives the completed value.

Race ties depend on the profile: current-thread (`TestControl` and `Driver`)
always picks the left side on a tie, while work-stealing picks whichever side
completes first and cancels/drains the loser. Which ready fiber runs next—or
which waiter a `Queue`, `Semaphore`, or `Ref` wakes first—is intentionally
unspecified on both profiles.

**Exploring concurrent schedules with seeds.** By default, `TestControl` runs
ready fibers in FIFO order, which can hide schedule-dependent bugs. Pass a seed—
`TestControl(program^, seed=s)`—to vary the order of fibers ready at the same
moment, just like Loom and CHESS:

- **What varies:** Which ready fiber runs first, which waiter a `Queue`,
  `Semaphore`, or `Ref` wakes first, which simultaneous timer or signal
  subscriber resumes first, and where cancellation lands relative to other steps.
- **What stays fixed:** All guaranteed orderings above (a fiber's own steps,
  FIFO queues, `Deferred` broadcasts, and left-wins race ties within the same
  phase).
- **What doesn't vary:** Virtual time, external events you inject manually, and
  real multi-threaded interleavings on the work-stealing pool.

Call `trace()` before `results()` to get a `ScheduleTrace` (printed as
`seed=7 choices=2/3,0/2`). If a test fails, print that trace, parse it back with
`ScheduleTrace.parse`, and replay the exact failing schedule with
`TestControl(program(), replay=trace)` (passing the same `seed` replays it too).
If the program changes and no longer offers the recorded choices, replay aborts
naming the first diverging step.

```text
for seed in range(1000):
    var control = TestControl(program(), seed=UInt64(seed))
    control.tick_all()
    var trace = control.trace().value().copy()
    if not promised(control^.results()):
        abort(String("failed; replay with ", trace))
```

`run` blocks until the program finishes, parking the thread in the root's poller
whenever nothing is runnable—zero busy-spinning, waking for deadlines, external
signals, or ready file descriptors. Use `Driver` when your own host loop needs
to inject events or drive manual time. You can park your loop cleanly with
`driver.park(timeout)` (it returns right away if work is ready, and may wake
spuriously, so re-poll in a loop; raises `OSError` on poller failure and leaves
the driver usable):

```text
var progress = driver.poll()
while not progress.completed:
    if not progress.runnable:
        driver.park(host_timeout)
    progress = driver.poll()
```

`OSError` names the failed OS call and `errno`, with `is_again()` for `EAGAIN`.

If your host has its own event loop, pass a repeatable non-raising `Thunk`
notifier as the last argument to `Driver(program, token, clock, config, notifier)`:
the driver invokes it whenever an external event makes a parked program runnable.
Keep the notifier short, thread-safe, and non-reentrant; it never fires after
`finish()` returns.

### Wait for file descriptors

Library authors can build non-blocking pipes, sockets, and process I/O on
`await_readable[E](fd)` and `await_writable[E](fd)` in
`fp.effects.async_runtime.protocols`. Each takes a `RawFileDescriptor` and
returns an `IO[NoneType, E]` that suspends your fiber until the descriptor is
ready (hang-up, error, and invalid-descriptor events count as ready so your next
read/write reports them). Readiness fires once per wait, so wait again before
retrying:

```text
var program = await_readable[E](RawFileDescriptor(fd)).flat_map(ReadChunk(fd))
```

You own the file descriptor and must keep it open and nonblocking until the `IO`
completes (remember that Mojo closes an owned descriptor after its last use, so
keep its owner alive past the wait). Cancellation cleans up the registration and
cancels the wait, while a masked wait waits for readiness. The wait never fails
with `E`; invalid setup (a negative fd, running outside a host, or poller open
failure) aborts. `Driver.poll` checks watched descriptors without blocking, so
non-parking hosts and `TestControl` still see readiness on the next poll or tick.

<!-- example: docs/examples/async_descriptors.mojo -->

## Known limits

- **Qualified platforms:** Linux x86-64 and macOS arm64 are qualified for OS
  threads (`run`, `Runtime`, `BlockingPool`). Linux ARM64 compiles, but its
  threaded runtime isn't qualified yet. Worker threads get glibc's default stack
  on Linux and 8 MiB on macOS (overriding macOS's 512 KiB secondary-thread
  default).
- **Held coordination locks poll:** If a fiber tries to enter a `Ref`,
  `Deferred`, `Queue`, or `Semaphore` locked by another worker, it reschedules
  and retries immediately. Keep callbacks inside locks short.
- **No fire-and-forget:** Every `run` holds a reference to its `Runtime` until
  completion, so the last copy only drops once all programs finish. Even
  `eval_on` regions hold a reference to their target until they leave its
  registry.
- **Execution contexts are separate roots:** Children spawned inside `eval_on`
  drain when that region ends, and passing an outer `Fiber`, `Supervisor`, or
  `Poll` inside a closure or container isn't caught at compile time (see
  [Run work on another execution context](#run-work-on-another-execution-context)).
- **`Parallel` through transformers covers `OptionalT` and `ResultT` only:**
  `ReaderT`, `StateT`, and `WriterT` are rejected at compile time. Through
  `OptionalT` and `ResultT`, absence or stored errors don't short-circuit
  siblings.
- **Ceding pairs on the pool:** Fibers that repeatedly `cede` back and forth pay
  cross-worker wake overhead on the work-stealing pool. Use
  `Profile.current_thread()`, or hand off via a `Deferred` or `Queue`.
- **Schedule replay is current-thread only:** Work-stealing order comes from OS
  threads; use `TestControl` with seeds for deterministic schedule exploration.

## Cats and Cats Effect mapping

| Scala concept | Mojo spelling | Contract |
|---|---|---|
| `IO[A]` | `IO[T, E]` | Exact domain error; each value runs once |
| `IO.pure`, `IO.delay`, `IO.defer`, `IO.raiseError` | `IO[T, E].pure`, `.delay`, `.defer`, `.raise_error` | `defer` builds recursive programs lazily |
| `flatMap`, `map`, `tailRecM` | `flat_map`, `map`, `tail_rec_m[Async[E]]` | Constant native stack |
| `attempt`, `handleErrorWith` | `attempt`, `handle_error_with` | Recovers complete noncanceled failures (including `both`/`par_traverse` failures that stopped siblings); skips failures flagged canceled |
| `guarantee`, `guaranteeCase`, `onCancel`, `uncancelable` | `guarantee`, `guarantee_case`, `on_cancel`, `IO.uncancelable` | Masked cleanup with the exact exit |
| `IO.async`, `IO.async_` | `IO.async`, `IO.async_` | Withdrawal runs after every entered registration (not only cancellation); `complete` from any thread |
| `IO.cede`, `IO.never`, `IO.sleep`, `IO.canceled` | Same names on `IO[T, E]` | |
| `FileDescriptorPoller` readiness | `await_readable[E](fd)`, `await_writable[E](fd)` in `async_runtime.protocols` | Once per `IO`; hang-up/errors count as ready; you own the descriptor |
| `IO.blocking` | `IO[T, E].blocking(f)`, `blocking[I](f)` | Uncancelable; runs on `BlockingPool` (or hand-off on pool); inline in `SyncIO[E]` |
| `IO.interruptible`, `IO.interruptibleMany` | `IO[T, E].interruptible(f)`, `interruptible[I](f)` | Borrows an `Interruption` handle; request stays visible; no POSIX signal; completes when `f` returns |
| Blocking execution context | `BlockingPool`, `IORuntimeConfig.blocking_pool` | Per root unless shared; no global pool; bounded by `max_workers` |
| `IO.evalOn`, `startOn`, `executionContext`, `Async.evalOn` | `io.eval_on(target)`, `io.start_on(target)`, `IO.execution_context()`; `EvalOn` | Target is an `ExecutionContext` (`Runtime` or `BlockingPool`); region runs as its own root and drains its children at exit |
| `IO.monotonic`, `timed`, `timeout`, `delayBy`, `andWait` | `IO[T, E].monotonic()`, `timed`, `timeout`, `delay_by`, `and_wait` | Monotonic `Instant` |
| `IO.realTime`, `realTimeInstant` | `IO[T, E].real_time()`, `real_time[I]()` | Wall-clock `SystemTime`, never `Instant`; `since` returns `None` on backward jump |
| `both`, `race`, `timeoutTo` | `both`, `race`, `timeout_to` | Cancels and drains; surviving source outcomes can win |
| `IO.Par`, `Parallel[IO]` | `AsyncPar[E]`, `Async[E].Par`; `Parallel` trait | Same `IO` carrier (no natural transformations); not a `Monad` |
| `parTraverse`, `parSequence`, `parTraverse_`, `parMapN`, `parTupled` | `par_traverse`, `par_sequence`, `par_traverse_void` (`fp.iteration`), `par_map_n`, `par_product_n` | Callbacks run in source order; first failure stops the rest; collects all observed errors in element order |
| `parTraverseN`, `parSequenceN`, `parTraverseN_` | `par_traverse_n`, `par_sequence_n`, `par_traverse_void_n` | Live concurrency limit (no semaphore); limit `< 1` aborts |
| Earlier selection policies | `race_first`, `timeout_after` | First terminal outcome, or timer-selected fallback after clean draining |
| `Resource.make`, `makeCase`, `use` | `Resource.make`, `make_case`, `use`, `use_scoped` | Scoped borrowing; reverse release order |
| `MonadCancel`, `GenSpawn`, `Sync` | `Cancel`, `Spawn`, `Defer`, `Raise`, `Blocking`: `Async[E]`, `SyncIO[E]` | Narrower capabilities stay narrower (`SyncIO` has no `Spawn`) |
| Transformer instances | `LiftDefer`, `LiftRaise`, `LiftTiming`, `LiftBlocking`, `LiftCancel`, `LiftSpawn`, `LiftConcurrent`, `LiftTemporal`, `LiftEvalOn` | `Cancel`, `Spawn`, `Concurrent`, `Temporal`, and `EvalOn` forward through `OptionalT` and `ResultT` only |
| `Ref.of`, `Deferred[F, A]`, `GenConcurrent` | `Ref(value)`, `Deferred[T]()`, `Concurrent` (`make_ref[I]`, `make_deferred[I, T]`) | Updates can't raise; reads copy (`get` needs `Copyable`) |
| `Clock`, `GenTemporal` | `Timing` and `Temporal` | `SyncIO[E]` implements `Timing` only |
| `fa.start`, `fiber.join`, `fiber.cancel` | `io.start()`, `fiber^.join()`, `fiber.cancel()`, `fiber.request_cancel()` | Owners drain unjoined children before finishing |
| `fa.background`, `fa.backgroundOn(ec)` | `io.background()`, `io.background_on(target)` | `Resource[Background[T, E], E]` lending a handle whose `join()` takes the outcome once |
| `Supervisor(await).use(f)`, `supervise` | `Supervisor[E].scoped(f, await_on_release)`, `supervisor.supervise(io)` | Release cancels live supervised fibers unless `await_on_release=True` |
| `racePair` | `io.race_pair(other)` | Returns `RaceWinner` with the first outcome and the other fiber |
| `joinWith`, `joinWithNever`, `joinWithUnit` | `join_with`, `join_with_never`, `join_with_unit` | Canceled child runs fallback, waits forever, or returns unit |
| `TestControl` | `TestControl(program)` (`tick`, `tick_one`, `tick_for`, `tick_all`, `advance`, `advance_and_tick`, `next_interval`, `is_deadlocked`, `results`) | Linear owner: `results()` consumes a completed program |
| Schedule exploration (Loom / CHESS) | `TestControl(program, seed=s)`, `TestControl(program, replay=trace)`, `trace`, `ScheduleTrace` | Explores ready-fiber orderings while preserving guaranteed orderings (current-thread only) |
| `IORuntime`, `unsafeRunSync` | `Runtime(config)`, `runtime.run(program)`, free `run` | Explicit value (no global); last copy cancels, drains, and joins; no fire-and-forget |
| `WorkStealingThreadPool` | `Profile.work_stealing(workers)`, `Profile.current_thread()` | Work-stealing default on multi-core hosts; `Driver` and `TestControl` always run current-thread |
| `IORuntimeConfig` | `IORuntimeConfig(cancelation_check_threshold, auto_yield_threshold)` | Checks cancellation every bind by default (vs. 512 in Cats Effect); yields every 1,024 transitions |
| `reportUnhandledFiberErrors`, `reportFailure` | `IORuntimeConfig.report_unhandled_fiber_errors`, `.reporter` | On by default; reports once no handle or join can claim the failure |
| Fiber dump | `Driver.fibers()`, `Runtime.fibers()` returning `FiberInfo` | Live fibers with owner and status (no payloads); thread-safe on `Runtime` |

Operations use `snake_case`. `async` is declared with backticks because it is a
Mojo keyword, and called as `IO[T, E].async(...)`. `Async[E]` provides
sequencing and error recovery rather than the full Cats Effect `Async[F]`
hierarchy. `Queue` delivers values FIFO without waiter fairness guarantees. Only
documented public types and metadata are stability commitments—internal layouts,
ABI, and allocation counts may change.

## Extension and accelerator boundary

Implement `Machine` (declaring `Value` and `Error`) and lift it with
`IO[T, E].lift` to integrate custom cooperative async leaves. Return
`Step.ready` when done or `Step.pending` when waiting. Read a `Signal` revision
before checking readiness, then wait with `Wait.changed(revision)` so concurrent
notifications are never missed. Use `context.now() + duration` with `Wait.until`
for timers.

Returning a terminal step promises that all entered work and cleanup have
finished (or ownership has transferred into the result). Device submission alone
isn't completion: custom accelerator leaves must keep their buffers alive,
synchronize with the device, and drain in-flight work before releasing storage.

See [`fp.effects.async_runtime`](../reference/effects.async_runtime.md) and
[`fp.effects.async_runtime.protocols`](../reference/effects.async_runtime.protocols.md)
for the complete API reference.
