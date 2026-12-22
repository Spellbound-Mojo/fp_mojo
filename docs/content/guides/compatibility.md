# Mojo compatibility and migration

Use `Pipeline` and `Capture` for all new native callback code—they fix the
family and native error context up front before matching your callbacks.

- **FP Mojo 1.0.3** (`nightly`) targets **Mojo 1.3.0** (`421b1046`), with full
  Linux x86-64 qualification recorded in the
  [Mojo 1.3 checkpoint](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64).
- **FP Mojo 1.0.2** (`main`) targets **Mojo 1.2.0** (`2016d0cd`) across Linux
  x86-64 and macOS arm64.
- **FP Mojo 1.0.0 / 1.0.1** targeted Mojo 1.1.0.

## Migrating from earlier FP Mojo versions

If you are upgrading from FP Mojo 1.0.0–1.0.1 (or older `Piped` / `attempt` code):

| Removed / older API | Current replacement |
|---|---|
| `piped(value)` / `Piped` | `pipeline(value)` (and `pipeline_values(dict^)` for `Dict`/`StringDict` values) |
| Per-method family (`.map[Family](f)`) | Select once at the start: `pipeline[Family](value).map(f)` |
| Per-stage error hints (`[R=R, X=E]`) | Call `.raising[E]()` once before the first raising closure |
| `fold_effect[G](step, initial)` | `fold_effect(initial).run(step)` (or `fold_effect[G](initial).run(step)`) |
| `attempt`, `attempt_kwargs`, `attempt_once`, `mutating`, `consuming` | `Capture[E]` (`.args`, `.borrow`, `.mutable`, `.take`, `.kwargs`, `.run`, `.stateful`) |
| `from fp.combinators import ...` | Import collection ops from `fp.iteration` and `if_effect` from `fp.algebra` |
| `MapContract`, `TraverseContract`, etc. in `fp.algebra` | Import from [`fp.algebra.contracts`](../reference/algebra.contracts.md) |

See [Migrate to the advanced runtime](async-migration.md) if you are migrating
synchronous `fp.effects.IO` programs to `fp.effects.async_runtime`.

## Qualification checkpoint { #qualification-checkpoint }

The catalog tables below track the reviewed Mojo 1.2.0 baseline qualification
matrix (Linux x86-64 and macOS arm64, source and precompiled `.mojoc` imports at
`-O0` and `-O3`). For the current Mojo 1.3.0 Linux x86-64 checkpoint (24,450
passing checks on `cb2a175`), see
[Stable Mojo 1.3 checkpoint](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64).

<!-- compatibility: current-qualification -->

### Historical baseline

<!-- compatibility: qualification -->

## Package coverage

Every public package's checked scope and known boundaries:

<!-- compatibility: packages -->

## Selected Pipeline contracts

`selected` methods honor the pipeline's selected family and `.raising[E]()`
context; `result_only` methods operate specifically on `Result` carriers.

<!-- compatibility: pipeline -->

### Pipeline migration inventory

Every retired `Piped` method has a `Pipeline` counterpart; the pending list is
empty:

<!-- compatibility: migration -->

For full verification commands, see
[Verification gates](../contributing/development.md#verification-gates).
