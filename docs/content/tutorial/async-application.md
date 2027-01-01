# 23. Capstone 2 — An async worker service

[Lesson 11](application.md) brought synchronous pipelines, iterators, `Result`,
and `fp.match` together in a configuration processor. This capstone does the
same for structured async concurrency—combining `Resource`, `Supervisor`,
`Deferred`, `Semaphore`, `Queue`, `Ref`, `par_traverse_n`, `timeout_to`, and
`TestControl` into one bounded job-processing service.

## Architecture of the service

Every piece has a single clear responsibility:

| Piece | Role in the service |
|---|---|
| **`Resource[ServiceEnv, String]`** | Acquires the shared concurrency primitives (`Semaphore`, `Queue`, `Ref`s, `Deferred`) and guarantees `release_service` runs when the service ends or cancels |
| **`Supervisor[String].scoped`** | Owns the background readiness/heartbeat fiber so it can never outlive the batch scope |
| **`Deferred[Int]`** | Signals readiness from the supervised background fiber before the batch begins |
| **`par_traverse_n(2, ...)`** | Processes incoming job IDs in parallel with at most 2 fibers in flight while preserving source order |
| **`Semaphore(2).with_permit`** | Guards active worker slots and releases permits automatically even on timeout or cancellation |
| **`timeout_to(50 ms, fallback)`** | Bounds each job individually so a 30-second stall turns into a clean `-job_id` fallback instead of hanging the batch |
| **`Queue[Int]` + `Ref[Int]`** | Records completed outputs in FIFO order and tracks `processed` / `timed_out` counters atomically |
| **`TestControl`** | Drives the whole program on virtual time so the 30-second timeout runs deterministically in microseconds |

## Build and test the service

<!-- example: docs/examples/async_worker_service.mojo -->

Walk through what happens when `control.tick_all()` executes the program:

1. **Scoped startup and teardown.** `Resource.make` runs `AcquireService`
   inside a masked region, hands a borrowed `ServiceEnv` to `UseService`, and
   guarantees `release_service` sets `closed` to `True` once the batch finishes
   (whether it succeeds, fails, or is canceled).
2. **Supervised readiness handshake.** Inside `Supervisor[String].scoped`,
   `supervisor.supervise` launches the background `Heartbeat` fiber, which
   cedes once and completes `env.ready`. The foreground waits on
   `env.ready.get[String]()` before starting `par_traverse_n`.
3. **Bounded parallelism with per-job timeouts.** `jobs` is `[1, 12, 2, 3]`:
   - Jobs `1`, `2`, and `3` sleep `10 ms`, record their result (`10`, `20`,
     `30`) in the audit `Queue`, increment `processed` (`3`), and return.
   - Job `12` sleeps for `30 s`, hits its `50 ms` `timeout_to` deadline,
     cancels its sleep cleanly, increments `timed_out` (`1`), releases its
     `Semaphore` permit via `with_permit`, and returns `-12`.
   - `par_traverse_n(2, ...)` preserves the original list order:
     `[10, -12, 20, 30]`.
4. **Instant deterministic verification.** Because `TestControl` advances the
   virtual clock directly from `10 ms` to `50 ms` instead of sleeping in real
   time, the entire test completes in microseconds and verifies `results`,
   `processed == 3`, `timed_out == 1`, `queued == 3`, and `resource closed: True`.

To run the exact same `program^` on a real thread pool in production, swap
`TestControl(program^)` for `run(program^)` or `Runtime(config).run(program^)`—no
service code changes.

Next, learn how to build zero-allocation custom async leaves and event sources
directly against the runtime's cooperative protocol in
[24. Custom cooperative machines](machines.md).
