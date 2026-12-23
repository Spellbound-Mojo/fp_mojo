# Using Mojo 1.3 in FP Mojo

You can pass a lambda directly to FP Mojo. The amount of type information
you can omit depends on the operation. For example, these calls work on
stable Mojo 1.3.0 (`421b1046`).

| Task | Call | Types you can omit |
|---|---|---|
| Sum a nonempty list of integers | `iterated(xs^).reduce(lambda a, b: a + b)` | Both inputs and the result |
| Double an integer | `pipeline(21).then(lambda (x) -> Int: x * 2).get()` | The input |
| Keep positive integers | `iterated(xs^).filter(lambda (x: Int): x > 0).to_list()` | The predicate result |
| Square each integer lazily | `iterated(xs^).map(lambda (x: Int) -> Int: x * x).to_list()` | Neither |

Each row stands alone. Import `iterated` from `fp.iteration` and `pipeline`
from `fp.functions`. The iterator calls consume `xs`, a `List[Int]`.
When an empty input should give zero, use
`iterated(xs^).fold_left(lambda (a: Int, b: Int): a + b, 0)`.
Without a seed, `reduce` raises `EmptyReductionError` on empty input.

## How to choose the annotations

Start with what the caller knows. In `pipeline(21).then(...)`, the input is
an `Int`, but the stage can return another type. Mojo rejected
`lambda x: x * 2` and `lambda (x: Int): x * 2` at this call. Adding
`-> Int` resolved the output and the program printed `42`.
Changing the stage to `lambda (x) -> String: String(x)` also worked.

For a chain, choose annotations independently for each stage. With
`xs = [3, -1, 4]`, this expression gives `25`.

```text
(
    iterated(xs^)
    .filter(lambda (x: Int): x > 0)
    .map(lambda (x: Int) -> Int: x * x)
    .fold_left(lambda (a: Int, b: Int): a + b, 0)
)
```

The native controls explain part of the difference. A callback of type
`def(Int) thin -> Int` accepted `lambda x: x * 2`. So did a generic
callback where an argument fixed both the input and the result. With
`def(Int) thin -> T` and no other source for `T`, only the forms that
named the result worked inline. A separate local binding also changes
how Mojo converts a closure. Use a named function when its name explains
the operation or when several callers share it.

## Implementation plan

The plan targets [Mojo 1.3.0](https://mojolang.org/releases/v1.3.0/) on
`main`. The [Linux checkpoint](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64)
provides a baseline. Each new change needs its own evidence.

| Phase | Work | Completion criterion |
|---|---|---|
| 1. [Measure inference](#phase-1-results) | Probe the existing public API with isolated client programs. Compare fully typed, partially typed and inferred lambdas. | A reproducible matrix distinguishes accepted calls, missing type information and unrelated errors across both imports and optimization levels. |
| 2. Improve callback inference | Investigate signatures where the receiver or another argument already determines a callback input. Start with pipelines, lazy iteration and reductions. | Each accepted change preserves existing callers, overload selection, captures, ownership, origins and exact error types. Review any public contract change first. |
| 3. Modernize examples | Apply the verified forms to the README, quick reference, tutorials and runnable examples. Introduce guards and typed handlers where they clarify control flow. | Reviewed output stays the same. Verify the examples on both runtime profiles and check the rendered site. |
| 4. Simplify implementations | Check conditional type refinement, tuple ownership, pack expansion and parameter inference in their existing owners. | Remove redundant conversions or overloads only after proving equivalent behavior for borrowed, owned, move-only and raising calls. |
| 5. Compare native sums | Compare a small state machine and a payload-bearing sum with the same programs using the existing ADT facilities. Evaluate interoperability separately. | Document when to choose each representation and which guarantees a native alternative can preserve. |
| 6. Qualify the result | Measure representative build times, code size and run times against the baseline. Freeze the candidate and repeat the [verification gates](../contributing/development.md#verification-gates). | Record the exact inputs, routes, results and any remaining platform limits. Keep sustained-load qualification separate. |

## Phase 1 results

Of the 34 library examples that tried a lambda without type annotations,
two worked in that form, **unseeded `reduce` and the `while_loop` body**.
All 34 worked with fully typed lambdas.

On December 22, 2026, we checked 196 programs against the library at
`e494e71` on High-RAM Colab CPUs running Linux x86-64. Source and
precompiled imports at O0 and O3 agreed on every program. Of the
**784 checks**, 312 ran
with the expected output, 12 reported ambiguous overloads, 96 reported
unsupported closure conversions and 364 produced other compile errors.
All fully typed controls ran. There were no crashes, timeouts or incorrect
outputs. The rejected forms describe the current compiler and signatures.
They are useful candidates for improvement.

Each probe changes one callback in isolation, except for the chain tests.
The `reduce` example is particularly sensitive to partial annotations.
Omit both sides or specify both. Specifying only the inputs or only the
result made the call ambiguous. The eager list `filter` also had an
ambiguous overload with only `-> Bool`.

Two other distinctions matter when choosing a form.

- For a `Result[Int, String]` value, direct `map` needed
  `lambda (x: Int) -> Int: x * 2`. A pipeline over the same value accepted
  `lambda (x) -> Int: x * 2`.
- With a named `test` that checks whether an integer is below ten,
  `while_loop(test, lambda x: 2 * x, 1)` returned `16`. The separate
  predicate probe used a named step and needed both annotations on the
  predicate.

<details markdown="1">
<summary>Which forms worked for each callback?</summary>

All rows accepted explicit input and result types. **Inputs** and
**Result** keep just that side of the inline signature. **Neither**
omits types and `var`. **Local** binds the inputs-only lambda before
the call, using `comptime` for `fp.when`. **Conversion** means Mojo
reported an unsupported closure conversion. **No** groups the remaining
compile errors.

| Callback | Inputs | Result | Neither | Local |
|---|---|---|---|---|
| Native fixed signature or same type fixed by a value | Yes | Yes | Yes | Conversion |
| Native generic result | No | Yes | No | Conversion |
| Native fixed closure constraint | Yes | Yes | Yes | No |
| `then` returning `Int` or `String`, `then` with `raises Bad`, eager list `map` | No | Yes | No | Conversion |
| `then` consuming a move-only value | No | Yes | No | Yes |
| Eager list `filter` | No | Ambiguous | No | Yes |
| Lazy `filter` | Yes | No | No | Conversion |
| Lazy `filter` capturing a threshold | Yes | No | No | Yes |
| Lazy `map`, lazy `flat_map`, uniform filter–map–fold chain | No | No | No | Conversion |
| `fold_left` | Yes | No | No | No |
| Unseeded `reduce` | Ambiguous | Ambiguous | Yes | No |
| Direct `Result.map` and `Result.flat_map` | No | No | No | No |
| `map` and `flat_map` on a pipeline over `Result` or `Optional` | No | Yes | No | Conversion |
| `fori_loop` body, `scan` step, `while_loop` predicate | No | No | No | No |
| `while_loop` body | Yes | Yes | Yes | No |
| `IO.map` from `NoneType` or `Int`, `IO.flat_map` | No | Yes | No | Conversion |
| Pipeline `traverse` returning a `Result` per element | No | Yes | No | Conversion |
| `ap` via `as_unary`, `flow`, `compose`, `partial`, `fp.match` clause | No | No | No | Conversion |
| `fp.when` predicate | Yes | No | No | Yes |
| `fp.rewrite` replacement with a typed guard | No | Yes | No | Yes |

The mixed chain at the top of the page and `sequence()` also ran.
`sequence` takes a container of values. In the `ap` example the lambda
goes to `as_unary` before the resulting callable goes into an `Optional`.

The ownership probe used `lambda (var x) -> Owner: x^`. The raising
probe retained `raises Bad` and read the original error payload `-2`.
The capturing predicate retained `{imm k}` in each spelling.
Four extra probes kept `var` without any type annotations. Only the
`while_loop` body ran in this form. The move-only stage, `fori_loop`
and `scan` still needed types.

In a match, the input type identifies the pattern. The guard accepted
`lambda (x: Ok[Int]): x.value > 0`. In the rewrite, the guard already
specified `Plus[E]`, so the replacement could say `lambda (a) -> E: a.right`.

</details>

### Reproduce the comparison

On a High-RAM Linux x86-64 CPU host, run the following from the repository
root with a fresh output directory.

```bash
pixi run --locked python experiments/lambda-inference/probe.py --output .cache/inference --jobs 6
```

The runner builds a fresh package and compiles each client with
`--Werror`. It checks exact output and saves the generated programs, logs,
`report.json` and `matrix.json`. A failed control, an unrecognized diagnostic,
a crash, a timeout, incorrect output, changed inputs or a disagreement
across configurations makes the run fail. To compare two versions, diff
their `matrix.json` files. Review each changed call against its source and
diagnostics.

The two runs on separate hosts produced the same `matrix.json` with
SHA-256 `f36b74b454586364375e8501e3836e4bc0a7a6891a9fe893eda0c46ca15f6ee1`.
The [first program](../index.md#run-a-first-program) also printed `42` in
all four configurations on both the work-stealing and current-thread
runtimes. The mixed chain printed `25` in all four configurations.

### Where to try improving inference

Start with lazy `filter`. The receiver determines the element type and the
predicate returns `Bool`. Yet the compiler reports an unresolved `T` in
`def(T) thin -> Bool`. Test whether the receiver can supply the parameter
type directly. Try the same idea for lazy `map`, keeping the result free
to change type. For `fold_left`, also check how the seed determines the
accumulator type. Check the generated eager predicate overloads separately
for ambiguity. Preserve explicit type arguments, borrowing, captures,
move-only inputs and exact errors in each experiment.

## Design constraints for later phases

- **Callback signatures.** Locate the native signature and its generator
  before editing an overload. Use the existing invocation and traversal
  code. A missing inference context at one boundary calls for testing
  alternative argument or receiver types before proposing new public APIs.
- **Early exits.** In the configuration parser, a successful `guard` can
  establish that a split produced exactly two fields. Use `guard case`
  when a successful binding should remain in scope. Preserve the first
  reported error, short-circuiting and destruction order.
- **Typed handlers.** Use separate `except IOError as error` and
  `except ParseError as error` clauses when recovery differs. A function
  raising one `Variant` still exposes one error type. Preserve the
  [scan error contract](../reference/control-flow.md) and the distinction
  between raised errors and `Result` values.
- **Generic code.** Start with the conditional `ScanError` alias and check
  which branches of `comptime if` or `comptime guard` refine it enough to
  remove a rebind. Test destructuring transferred tuples and borrowing
  independent tuple elements in state and carry updates. Check mixed
  variadic packs, nested `_` parameters and dependent defaults against
  the existing composition and partial-application generators.
- **Data and matching.** Try native `enum` for light states and `union`
  for events carrying data. Compare `match` and `case` with the
  [traffic light example](../reference/matching.md#match-several-values-at-once).
  Keep [`Choice`](../reference/adt.md) for
  generic inline sums participating in FP protocols. Preserve the
  explicit stack in `Node` traversals, shared DAG memoization, multi-subject
  matching, `Next` short-circuiting and bottom-up `fp.rewrite`. Avoid
  dependencies on generated native union members or layout.
- **Release metadata.** Before publication, reconcile the package version,
  branch instructions, compiler pin and supported-platform claims. A
  compiler upgrade alone does not establish a published package version.
