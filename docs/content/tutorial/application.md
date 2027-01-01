# 11. Capstone 1 — A configuration processor

This capstone puts Parts I and II (Lessons 1–10) together in two end-to-end
programs: a configuration parser that stops cleanly at the first bad line, and
a job router that dispatches commands with guarded clauses and typed errors.

## Parse and validate configuration

The configuration processor runs in five steps:

1. Parse each `key=value` line into `Result[Entry, ConfigError]`.
2. Stop at the first parse error with `collect_results`.
3. Validate the full entry list with `parsed^.flat_map(validate)`.
4. Format a valid `Config` with `checked^.map(describe)`.
5. Turn the final `Ok` or `Err` into one message with `fp.match`.

<!-- example: docs/examples/config_parser.mojo -->

For `["batch=12", "workers=4"]`, both lines parse, `validate` checks each entry
with `fold_until`, and `complete` accepts the finished config, returning
`"ready: batch=12, workers=4"` after reading two lines.

Notice `guard len(parts) == 2 else:` at the top of `parse`: it rejects missing
or extra `=` separators before indexing either side, so integer parsing runs
only on well-formed pairs.

Here is how each test case behaves:

| Input | Result | Lines parsed |
|---|---|---|
| `["bad", "workers=4"]` | `error: syntax` | 1 |
| `["batch=12=3", "workers=4"]` | `error: syntax` | 1 |
| `["batch=0", "workers=no"]` | `error: integer` | 2 |
| `["batch=12", "workers=no", "ignored=99"]` | `error: integer` | 2 |
| `["batch=12", "batch=4"]` | `error: unknown or duplicate key` | 2 |
| `["batch=12", "workers=0"]` | `error: positive values required` | 2 |
| `["batch=2", "workers=4"]` | `error: workers exceeds batch` | 2 |
| `[]` | `error: missing key` | 0 |

Because `collect_results` pulls from a lazy `map` and stops at the first `Err`,
`"ignored=99"` is never parsed. And because validation runs only after every
line parses, `workers=no` reports `"integer"` ahead of `batch=0`. Inside
`validate`, `record` returns `Break` on the first invalid entry and `fp.match`
over `ControlFlow` turns it into `Err`. `parse` catches the native `Int(...)`
exception at its own boundary and converts it to `ConfigError("integer")`.

## Route commands with guarded clauses

The job router dispatches `Submit` and `Retry` commands when their guard passes
and defers everything else. Guards and dispatch handlers append to a shared
trace passed through `context=`, and one dispatch raises a typed error.

<!-- example: docs/examples/job_router.mojo -->

Across the four queued commands, the program prints
`dispatched 1; deferred; deferred; dispatch failed for job 3`:

1. `Submit(Job(1, 4))` passes the guard (`cost <= 5`) and dispatches.
2. `Retry(Job(2, 6))` fails the guard, so the catch-all clause defers it.
3. `Cancel(Job(4, 1))` has no guarded clause and defers.
4. `Submit(Job(3, 5))` passes the guard, and `dispatch` raises
   `DispatchFailure(3)`.

Because a lazy `map` callback can't raise directly, `routed` wraps `route` in
`Capture.borrow(command).borrow(trace).run(route)`, turning the exception into
an `Err` for `outcome` to format. The trace records the exact call order:
`check 1, dispatch 1, check 2, defer, defer, check 3, dispatch 3`.

To look up any symbol from Parts I and II, use the
[API reference](../reference/index.md), or browse all runnable programs in the
[example gallery](../examples/index.md).

That completes **Part II (Algebraic Data & Inductive Types)**. Next, start
**Part III** by generalizing `map`, `flat_map`, and `traverse` across
containers and effects in
[12. Functors, applicatives and monads](algebra.md).
