# 14. Accumulating errors

When you validate a signup form or an incoming config file, stopping at the
first bad field forces users to fix one error, resubmit, hit the next error,
and repeat. Monadic `flat_map` ([Lesson 5](results.md)) is right when step two
depends on step one's output, but independent checks should all run and report
every problem together.

This lesson shows how to combine independent `Result`s so errors accumulate
into a `List[String]` or `NonEmptyList`, when to switch to `ValidationFamily`,
and how to keep non-fatal warnings alongside a valid result with `Ior`.

| Combinator | How it runs | Error behavior |
|---|---|---|
| `flat_map` | Sequential; runs the next step only if the previous succeeded | Stops at the first `Err` |
| `map_n`, `product_n` | Evaluates all operands up front | Keeps the first `Err` (receiver first) |
| `accumulate_errors().map_n`, `accumulate_errors().product_n` | Evaluates all operands up front | Combines every `Err` using a semigroup |
| `traverse` (into `ResultFamily`) | Walks a collection step by step | Stops at the first `Err` |
| `par_traverse` | Checks every element in the collection | Collects every `Err` in source order |

## Report the first error or every error

In this example, each field validator returns `Result[T, List[String]]`: `Ok`
with the clean value, or `Err` with a one-item list of problems. The test form
has an empty name, a five-byte password, and age `12`, so all three checks
fail.

<!-- example: docs/examples/accumulate_signup.mojo -->

Plain `map_n` uses the normal `Result` `Applicative` from [Lesson 12](algebra.md). Because
Mojo evaluates function arguments before the call, all three checks have
already run—yet `map_n` keeps only the receiver's error (`name is empty`),
drops the other two, and skips `signup`.

`accumulate_errors().map_n` takes the exact same arguments and concatenates all
three error lists in receiver-first order, reporting every problem at once.
When every operand is `Ok`, it moves all three values into `signup` once.
`product_n` and `accumulate_errors().product_n` do the same thing without a
combiner callback, returning a tuple: for a valid name and age,
`accumulate_errors().product_n` returns `Ok(("ana", 30))`, which `show_fields`
prints as `ana, 30`.

Both methods run immediately on the current thread. `accumulate_errors()`
switches the policy for that one combination, then returns the pipeline to its
original `Result` family. It borrows `signup` for the call and moves the
successful payloads into it.

### Select the validation family

Under the hood, `accumulate_errors().map_n` is just `map_n` with a different
`Applicative` instance. `ValidationFamily[S]` uses the exact same `Result`
type, changing only one rule: when two operands fail, it combines their errors
with `S`. Above, `pipeline[Validation]` selects
`ValidationFamily[ListMonoid[String]]` explicitly and gets the exact same three
errors. Because `accumulate_errors()` infers `ListMonoid[E]` automatically for
`List[E]` errors, you only need to name `ValidationFamily` in generic code or
when picking another combiner.

## Run a dependent check after the independent ones

`ValidationFamily` is an `Applicative`, not a `Monad`—it intentionally has no
`flat_map`. A dependent step needs the output of earlier steps, and if any
field failed there is no form to inspect and no second error to combine. So
`register` combines the three independent checks with
`accumulate_errors().map_n` and then chains `flat_map(distinct)` right on the
resulting `Result` pipeline:

- `"ana"`, `"correct-horse"`, and `30` pass all three field checks. `distinct`
  runs, prints its line, and returns `welcome ana, age 30`.
- `"ana"`, `"ana-secret"`, and `30` pass all three field checks too, then
  `distinct` catches the name inside the password and returns
  `password contains the name`.
- `""`, `"short"`, and `12` fail all three field checks. `flat_map` skips
  `distinct` completely (no `comparing` line prints) and keeps all three
  accumulated errors.

Structure your own validators the same way: accumulate independent field checks
first, then chain cross-field checks with `flat_map`.

## Validate every element of a source

`par_traverse` runs a validator on every element of a finite collection and
collects every stored error in source order. `par_sequence` does the same for a
collection of `Result`s you already have.

<!-- example: docs/examples/parallel_validation.mojo -->

`positive` rejects non-positive numbers. The first two lines recap n-ary
combination: `2, 3, 4` produce `total: 9`, while `-2` and `-4` are both
reported.

`check` is a Kleisli chain that validates a number and squares it.
`pipeline(List[Int]([2, -3, 4, -5])).par_traverse(check)` runs on all four
numbers and reports `-3` and `-5` together (it squares `2` and `4` along the
way, then returns only the collected errors because the traversal failed). By
contrast, `traverse` with `ResultFamily` would have stopped at `-3` and never
checked `4` or `-5`. On a lazy iterator,
`iterated(range(1, 4)).par_traverse(check)` collects `1`, `4`, and `9` into a
`List`, reusing the exact same `check` chain by borrow. Finally,
`accumulate_errors().product_n` keeps `(2, 3)`, and `par_sequence` gathers both
errors from three already-computed `Result`s.

`List` and iterator sources need a repeatable validator; `Optional` and
`Result` sources call it at most once. An empty source succeeds with an empty
collection without calling the validator. If the validator raises a native
error, traversal stops immediately and propagates that exact exception—raised
errors never turn into stored validation errors.

## Choose how errors combine

Error accumulation only requires a *semigroup*: an associative `combine` over
two values, with no empty identity needed. Validation only ever combines errors
when two failures meet, so it never needs to invent an empty error.
`ListMonoid[E]` concatenates `List[E]` automatically; for any other error
combiner, pass it explicitly:

```text
.accumulate_errors[Policy]().map_n((second, third), construct)
.accumulate_errors[Policy]().product_n((second, third))
.par_traverse[Policy](validate)
.par_sequence[Policy]()
traverse[ValidationFamily[Policy], SourceFamily](source^, validate)
```

A policy is any struct conforming to `Semigroup` with a `Value` type and a
consuming `combine(left, right)`—for instance, `StringMonoid` concatenates
plain `String` errors. If `combine` can raise, its declared `Error` type
propagates natively rather than becoming a stored error. Order is always
preserved (receiver first), and associativity guarantees you get the same
result no matter how failures are grouped.

## Guarantee at least one error with NonEmptyList

`List[String]` has one awkward loophole: you can return `Err(List[String]())`—a
failure with zero error messages. That compiles, and `accumulate_errors().map_n`
keeps it as an `Err`, so `report` above would print `rejected: ` with nothing
after it.

`NonEmptyList[T]` closes that loophole at the type level. Every constructor
requires a first element (`NonEmptyList(first)` or `NonEmptyList(first, rest)`).
To convert an ordinary `List`, `NonEmptyList[T].from_list(values^)` returns an
`Optional` (`None` if empty) and `NonEmptyList[T](values=values^)` raises
`Error` on empty input. Because nothing can remove all elements, `first()`
returns a direct reference instead of an `Optional` and `len` is always at
least `1`.

`NonEmptyListSemigroup[E]` concatenates two non-empty lists in order by moving
their elements. It's a semigroup, not a monoid (there's no empty
`NonEmptyList`), which fits validation cleanly. Since `accumulate_errors()` and
`par_*` only infer `ListMonoid` automatically, pass `NonEmptyListSemigroup`
explicitly:

<!-- example: docs/examples/non_empty_validation.mojo -->

Here `positive` returns `Err(NonEmptyList(message))`. With
`accumulate_errors[Errors]().map_n`, both `-1` and `-2` fail, and `show_errors`
consumes the list with `for error in errors^` to print both messages.

The traversal names both families—`ValidationFamily[Errors]` as the target and
`NonEmptyListFamily` as the source. Since every element is positive, you get
back `Ok(NonEmptyList[Int])`, keeping the non-empty guarantee so `first()`
returns `2` directly. Reductions like `reduce_non_empty` and
`minimum_by_non_empty` use the same guarantee to skip an initial seed (see
[non-empty sources](../reference/iteration.md#use-a-non-empty-source-guarantee)).

## Keep a value with its warnings

Sometimes bad input can be cleaned up rather than rejected—say, trimming
whitespace around a username or clamping an out-of-range age—while still
recording a warning for the caller. `Ior[E, A]` (inclusive-or) models all three
outcomes:

| Constructor | Holds | Meaning here |
|---|---|---|
| `Left(E)` | Diagnostics only | Input rejected |
| `Right(A)` | Value only | Input accepted cleanly |
| `Both(E, A)` | Diagnostics and value | Input accepted with warnings |

Because `Ior` has two distinct families, neither is inferred—name the one you
want on `pipeline` or algebra calls:

| Family | On a `Left` (no value) | On `Both` (value + warnings) |
|---|---|---|
| `IorFamily[S]` | Skips dependent steps and stops a traversal | Continues and carries warnings forward |
| `IorValidationFamily[S]` | Keeps checking remaining operands | Produces a value only if every operand has one |

Both families combine diagnostics with a `Semigroup` `S`, so
`NonEmptyListSemigroup` plugs straight in here too.

<!-- example: docs/examples/accumulate_warnings.mojo -->

`checked_name` trims whitespace (`"ana"` -> `Right`, `" ana "` -> `Both` with
`name trimmed`, `" "` -> `Left`). `checked_age` clamps `150` down to `120` with
a warning and rejects `-4`. Combining both under `IorValidationFamily`:

- `"ana"` and `30` both return `Right`, so `profile` runs once and returns
  `Right`: `accepted ana, 30`.
- `" ana "` and `150` both return `Both`: `profile` gets `"ana"` and `120`, and
  both warnings accumulate in order (`name trimmed` first).
- `" ana "` and `-4` have no valid age: `profile` never runs and the trimmed
  name is dropped, yet the name warning still merges with the age error inside
  `Left`.
- `" "` and `-4` are both `Left`, reporting both errors together.

`describe` checks the active branch with `isa`. The `Left` branch unwraps and
moves the diagnostics out via `into_payload`, while the other branches borrow
fields with constructor indexing (`outcome[Both[Notes, Profile]]`) and read
`first()` with no `Optional` check. You can also match all three cases
exhaustively with `fp.match` (see [Lesson 7](matching.md)).

### Stop at the first rejection or check every input

The contrast between the two `Ior` families shows up most clearly when
traversing a collection:

<!-- example: docs/examples/ior_validation.mojo -->

`checked(0)` returns `Both` with `zero accepted`; mapping it under `IorFamily`
doubles `0` while keeping the warning. Traversing `[0, -2, -3]` under
`IorValidationFamily` checks all three values and returns `Left` holding all
three diagnostics (the warning plus both errors). Under `IorFamily`, traversal
stops at the first `Left` (`-2`), keeping only the warning and the first error
and never checking `-3`. When every element produces a value, both families
return `Both` with all collected warnings—or `Right` if there were none.

`IorFamily` also implements `flat_map` (running dependent steps on `Right` or
`Both` and keeping earlier diagnostics before later ones), while
`IorValidationFamily` is an `Applicative` only for the same reason as
`ValidationFamily`. Native raised errors stop either family immediately and
never become `Left` or `Both`. `Ior` can't be a traversal source and doesn't
implement error recovery like `recover` or `or_else`. See
[success with warnings](../reference/data.md#success-with-warnings) for the
full contract.

Next, [15. Programming against capabilities](capabilities.md) shows how to write
effectful logic once without hardcoding a transformer stack.
