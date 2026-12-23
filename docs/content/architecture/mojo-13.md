# Using Mojo 1.3 in FP Mojo

You can pass a lambda directly to FP Mojo. The amount of type information
you can omit depends on the operation. For example, these calls work on
stable Mojo 1.3.0 (`421b1046`).

| Task | Call | Types you can omit |
|---|---|---|
| Sum a nonempty list of integers | `iterated(xs^).reduce(lambda a, b: a + b)` | Both inputs and the result |
| Double an integer | `pipeline(21).then(lambda (x) -> Int: x * 2).get()` | The input |
| Keep positive integers in a list | `pipeline(xs^).filter(lambda x: x > 0).get()` | The input and predicate result |
| Keep positive integers lazily | `iterated(xs^).filter(lambda x: x > 0).to_list()` | The input and predicate result |
| Square each integer lazily | `iterated(xs^).map(lambda (x) -> Int: x * x).to_list()` | The input |

Each row stands alone. Import `iterated` from `fp.iteration` and `pipeline`
from `fp.functions`. Each call that uses `xs` consumes a `List[Int]`.
When an empty input should give zero, use
`iterated(xs^).fold_left(lambda a, b: a + b, 0)`.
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
    .filter(lambda x: x > 0)
    .map(lambda (x) -> Int: x * x)
    .fold_left(lambda a, b: a + b, 0)
)
```

Here `filter` expects a predicate returning `Bool`. The mapper can change
the element type, so keep its result annotation. The fold can omit all
types when the step is non-raising and the accumulator has the element
type. For a different accumulator type, write the step's input types.

The native controls explain part of the difference. A callback of type
`def(Int) thin -> Int` accepted `lambda x: x * 2`. So did a generic
callback where an argument fixed both the input and the result. With
`def(Int) thin -> T` and no other source for `T`, only the forms that
named the result worked inline. A separate local binding also changes
how Mojo converts a closure. Use a named function when its name explains
the operation or when several callers share it.

## Implementation plan

The plan targets [Mojo 1.3.0](https://mojolang.org/releases/v1.3.0/) on
`main`. The [December 22 Linux checkpoint](../contributing/development.md#december-22-linux-baseline)
(`cb2a175`) provides the baseline.

| Phase | Work | Completion criterion |
|---|---|---|
| 1. [Measure inference](#phase-1-results) | Probe the existing public API with isolated client programs. Compare fully typed, partially typed and inferred lambdas. | A reproducible matrix distinguishes accepted calls, missing type information and unrelated errors across both imports and optimization levels. |
| 2. [Improve callback inference](#phase-2-lazy-iterators) | Use the iterator's element type to infer callback inputs. Check [eager pipelines](#phase-2-eager-pipelines) separately. | Each accepted change preserves existing callers, overload selection, captures, ownership, origins and exact error types. Review any public contract change first. |
| 3. [Modernize examples](#phase-3-examples) | Apply the verified forms to the README, quick reference, tutorials and runnable examples. Introduce guards and typed handlers where they clarify control flow. | Reviewed output stays the same. Verify the examples on both runtime profiles and check the rendered site. |
| 4. [Simplify implementations](#phase-4-implementations) | Check conditional type refinement, tuple ownership, pack expansion and parameter inference in their existing owners. | Remove redundant conversions or overloads only after proving equivalent behavior for borrowed, owned, move-only and raising calls. |
| 5. [Compare native sums](#phase-5-native-sums) | Compare a small state machine and a payload-bearing sum with the same programs using the existing ADT facilities. Evaluate interoperability separately. | Document when to choose each representation and which guarantees a native alternative can preserve. |
| 6. [Qualify the result](#phase-6-qualification) | Measure representative build times, code size and run times against the baseline. Freeze the candidate and repeat the [verification gates](../contributing/development.md#verification-gates). | Record the exact inputs, routes, results and any remaining platform limits. Keep sustained-load qualification separate. |

## Phase 1 results

This baseline predates the [lazy iterator changes](#phase-2-lazy-iterators).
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
outputs. The rejected forms describe the signatures at that commit.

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

The chain with a typed predicate input, a fully typed mapper and typed
step inputs also ran, as did `sequence()`.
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

## Phase 2. Lazy iterators { #phase-2-lazy-iterators }

`Iter.filter` and `Iter.map` can supply the input from the iterator
itself. `Iter.fold_left` can supply both inputs and the result for a
non-raising fold over the same type. These signatures also work for
captures. For example, `.filter(lambda (x) {imm threshold}: x > threshold)`
borrows the threshold and tests each element when the iterator advances.

Mojo checks a lambda before it uses the equality `I.Element == T`.
Defaulting `T` alone left the callback unresolved. Replacing `T` everywhere
broke generic callers that forward a function and an iterator under that
equality. The original overloads remain available for those callers and
for explicit type arguments.

The new signatures name `Self.Element` directly. Both a thin function
and a closure signature are needed for each lazy adapter. Adding only a
closure signature made ordinary named functions ambiguous. Each overload
delegates to the same free operation, so the iterator still stores the
original callback and preserves its captures. The fold still borrows its
step. This change left free functions and raising overloads unchanged.

### What changed for callers

On December 23, 2026, we repeated 31 of the [Phase 1 programs](#phase-1-results)
on Mojo 1.3.0. The same 12 programs still ran and eight more produced
their expected output. All four configurations agreed.

| Iterator operation | Before | After | Newly accepted inline forms |
|---|---:|---:|---|
| `filter` | 2/5 | 4/5 | No types or just `-> Bool` |
| `filter` with a captured threshold | 3/5 | 5/5 | No types or just `-> Bool`, keeping the capture list |
| `map` | 1/5 | 2/5 | Result only |
| `fold_left` with an integer seed and elements | 2/5 | 4/5 | No types or just the result |
| Filter, map and fold with one annotation style | 1/5 | 2/5 | Result only at each stage |
| Unseeded `reduce` | 2/5 | 2/5 | Unchanged |
| Previously working chain with mixed annotations | 1/1 | 1/1 | Unchanged |

The [shorter chain above](#how-to-choose-the-annotations) is a separate
regression test in `tests/runtime/test_iterated.mojo`. It combines the
shortest working form at each stage. The same test covers an empty source,
captured values, a type-changing mapper and an explicitly typed fold with
a different accumulator type.

The focused Linux x86-64 run covered 15 test programs, 41 rejection
fixtures, four documentation examples and the 31 probes above. Source
and precompiled imports at O0 and O3 agreed on all 91 programs. All 240
test, fixture and example checks passed. The 124 probe checks recorded
80 successful executions and 44 compiler rejections. The probes measure
which spellings work, so accepting a new spelling is a useful result.

## Phase 2. Eager pipelines { #phase-2-eager-pipelines }

With `xs = [3, -1, 4]`, `pipeline(xs^).filter(lambda x: x > 0).get()`
returns `[3, 4]`. On a fresh copy of that input, `filter_not` with the
same predicate returns `[-1]`. The pipeline knows the element type and
both operations require a `Bool` result. A mapper can change the result
type, so keep its return annotation, as in `.map(lambda (x) -> Int: x * x)`.

For an eager predicate that captures a threshold, keep both annotations
and the capture list, as in `.filter(lambda (x: Int) {imm k} -> Bool: x > k)`.
On Mojo 1.3.0, fixing the result type on the borrowed closure overload
prevented a previously valid named closure from compiling. Keeping the
generic closure signature preserves the borrow and its origin. Raising
predicates also keep their existing signatures and exact error types.

Mojo checks a lambda before it uses the constraint `R == Bool`. For a
noncapturing predicate, the generated thin function signatures now
supply both types directly. The native calling convention requires
separate signatures for register inputs such as `Int` and memory inputs
such as `String`. A single conditional input type failed for stored
function pointers. Both signatures use the existing callback adapter
and family filtering operation. The family still determines the output
carrier, evaluation order and construction error.

### Which forms worked?

On December 23, 2026, we repeated the ten eager list programs from
[Phase 1](#phase-1-results) on High-RAM Colab CPUs with Mojo 1.3.0.
Source and precompiled imports at O0 and O3 agreed on every program.

| Operation | Before | After | Newly accepted forms |
|---|---:|---:|---|
| `filter` | 2/5 | 5/5 | No types, input only or result only |
| `map` | 2/5 | 2/5 | Unchanged |

The 40 checks produced 28 successful executions and 12 rejections.
The three rejected `map` forms were the bare lambda, the inputs-only
lambda and the local binding. All three had the same outcomes in Phase 1.

The same four configurations passed all 404 checks covering 41 test
programs, 54 rejection fixtures and six documentation examples. The
regression tests include `filter_not`, register and memory inputs,
typed captures, explicit type arguments and a lambda returning `Int`
where the predicate requires `Bool`.

## Phase 3. Examples { #phase-3-examples }

Use the [quick reference](../guides/quick-reference.md) to choose the
shortest form that preserves the operation's contract. Keep a named
function when several stages share it or when its name explains the
operation. The [lazy fold](../tutorial/iteration.md#chain-operations-with-methods)
uses inline lambdas, while the [collection example](../tutorial/pipelines.md#map-sequence-elements)
reuses the same named conversion for an array and a queue.

The [configuration parser](../tutorial/application.md#parse-and-validate-configuration)
uses `guard` to check the field count before indexing. It still parses
every line before validating values unless a parse error stops it.
The [virtual-time example](../tutorial/running.md#test-timeouts-on-virtual-time)
takes the outcome before a `guard case` can exit, so the controller is
consumed on every path.

The [checkout example](../reference/functions.md#handle-checkout-errors)
handles two native error types in one `try` block. A stored validation
error reaches a handler only when `raise_on_err()` raises it. A function
raising one `Variant` still exposes one error type, as in the
[scan error contract](../reference/control-flow.md).

### Example verification

On December 23, 2026, two High-RAM Colab CPU hosts ran Mojo 1.3.0
(`421b1046`) on Linux x86-64. All 141 documentation programs produced
their reviewed output on the work-stealing and current-thread profiles,
using source and precompiled imports at O0 and O3. All **1,128 checks**
passed with warnings treated as errors. Both complete README programs
also passed across those eight configurations, printing
`sum of squares = 50` and `result: 7`.

## Phase 4. Implementations { #phase-4-implementations }

### Moving a tuple

An owned tuple can transfer all its elements in one pattern. The shared
carry in eager and lazy scans now updates its state in three lines.

```text
var (carry, output) = pair^
self.value = Optional(carry^)
return output^
```

This works for move-only carries and outputs. The slot stays empty while
the step owns the carry, including when it raises. The same tuple pattern
replaces the private pair splitter in State, Writer, resource finalizers
and iterator adapters. The generated native callbacks for `map_n` use it
for fixed arities through eight. The two-argument case still delegates to
[`_call_pair_as`](functions.md#pair-adaptation).

When the caller keeps the tuple, separate elements can be borrowed
mutably together. The scan ownership test swaps `result[0]` with
`result[1][0]` and checks both move-only tokens before swapping them
back. The original destruction counts still apply. A separate State
probe swapped the returned value and state in place, taking the pair
from `(11, 10)` to `(10, 11)`.

### Narrowing a conditional type

`ScanError[E]` is a length error when `E == Never` and a variant for a
raising step. A compile-time guard lets each path construct its exact
error directly.

```text
var failure = ScanLengthError(expected, actual)
comptime guard E == Never else:
    raise ScanError[E](failure^)
raise failure^
```

The step-error path similarly raises `ScanError[E](ScanStepError[E](error^))`.
An equality constraint such as `where R == Tuple[A, Y]` still requires
an explicit conversion from the callback result `R` to the tuple type.
For a conditional tuple input, binding the selected tuple type to a local
before destructuring it avoids a spurious uninitialized-value diagnostic.

### Stored callables

- **Composition.** A nested `_` for the pointer origin and a dependent
  default for the stage index both compiled. Moving access into
  `Composition._cell` removes the pointer parameter and field reflection
  altogether. The returned `ref[self]` follows the receiver's origin.
  A checked rebind still connects the mapped cell type to the indexed
  stage type. Extending a composition still uses `Tuple.concat`.
- **Partial application.** The inferred argument pack must match the
  stored signature. A dependent default alone did not establish that
  equality. `Partial._call` checks the signature and rebinds the function
  before branching. Each branch passes copied arguments and `*rest`.
  Mixing arguments with a forwarded pack worked. Expanding a stored tuple
  into the same call failed. The [prefix overloads](functions.md#why-the-limits-exist)
  retain the native signatures and copy policy.

### Implementation verification

On December 23, 2026, two High-RAM Colab CPUs ran Mojo 1.3.0
(`421b1046`) on Linux x86-64. All **976 focused checks** passed with
warnings treated as errors. Each configuration covered 110 test programs,
120 expected compiler rejections and 14 documentation examples.
Source and precompiled imports agreed at O0 and O3. The public export
inventory and the generated API reference stayed unchanged.

## Phase 5. Native sums { #phase-5-native-sums }

For a local state machine, use a native [`enum` or `union`](https://mojolang.org/docs/reference/enum-union-declarations/).
The [traffic light](../reference/matching.md#match-several-values-at-once)
uses an `enum` for the three light states and a `union` to distinguish a
tick from an outage carrying a code. Native tuple patterns express the
transitions and queue guard directly. The same example uses `Choice`
and `fp.match` to implement the rules with named constructor types.
It checks both events in every state and compares reports at queue
lengths three and four, on either side of the guard.

Use [`Choice`](../reference/adt.md#choosing-a-representation) when generic
code needs a list of constructors, a tag and a borrowed constructor through
`SumView`. For shared recursive data, `Node` keeps the explicit traversal
stack, DAG memoization for copyable results, `Next` short-circuiting and
bottom-up `fp.rewrite`. The traversal engine decides which children to
visit and which results to reuse.

### Passing values between representations

`fp.match` can borrow an ordinary native sum as a whole value. Use a native
`match` inside that clause to inspect the payload. In
`tests/runtime/test_native_sums.mojo` a native light and a `Choice` event
share a guarded tuple match. After the borrow ends, `Choice.unwrap` moves
the outage into a native union. The whole union then moves into a `Result`.
The test checks that the move-only payload survives both moves and drops
exactly once. A separate compiler rejection test checks that a clause taking
the payload type cannot select a native union case.

Two direct conversions failed on stable Mojo 1.3.0 (`421b1046`).
In a `SumView` implementation on a native union, the pattern-bound
payload had a narrower origin than the reference promised by `get`.
In a consuming `match event^`, binding a bare move-only payload with
`var` still required a copy. Taking the payload from an `Optional` field
worked, but that model also allowed an outage with no payload. The
library keeps the borrow contract and uses no generated union fields
or assumptions about layout.

### Inside the matcher

The [inline dispatcher](matching.md) uses a private native `enum` for
subject kinds and a `union` for parameter selection. This removes integer
sentinels and lets compile-time coverage checks and runtime dispatch
share the same test. Public signatures and recursive traversal stay unchanged.

### Native sum verification

On December 23, 2026, two High-RAM Colab CPUs running Mojo 1.3.0
(`421b1046`) on Linux x86-64 passed **432 focused checks** with warnings
treated as errors. Each combination of source or precompiled imports
and O0 or O3 covered 68 test programs, 32 expected compiler rejections
and eight runnable examples. The public export inventory and generated
API reference stayed unchanged.

## Phase 6. Qualification { #phase-6-qualification }

All **24,470 checks** passed on Linux x86-64 for
[`9f728b7`](https://github.com/Spellbound-Mojo/fp_mojo/commit/9f728b7032534c9c2af091bf00d8e973ee5326d4)
on `main`. This commit includes the first five phases and pins Mojo
1.3.0 (`421b1046`). The reports and documentation follow the freeze in
a separate commit.

The [performance comparison](performance.md#mojo-13-release-comparison)
uses six unchanged clients from the December 22 baseline. Executable
sizes stayed the same. Median cold build times changed by less than a
quarter of a second. The runtime measurements showed no consistent regression.

The [Linux checkpoint](../contributing/development.md#stable-mojo-13-checkpoint-on-linux-x86-64)
records the input hashes, test coverage and remaining limits. For this
candidate, use the [source checkout](../start/installation.md#work-from-a-checkout).
Package publication and [overnight qualification](async-qualification.md)
remain separate steps.

## Follow-up changes

- **Callback signatures.** Locate the native signature and its generator
  before editing an overload. Use the existing invocation and traversal
  code. If a callback lacks inference context, test alternative argument
  or receiver types before proposing a new public API.
- **Release metadata.** Before publication, check the package version,
  branch instructions, compiler pin and supported platforms against the
  actual release artifact.
