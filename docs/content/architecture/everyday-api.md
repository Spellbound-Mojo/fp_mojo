# Everyday API

The three starting points describe how FP may read the input. A pipeline
transforms a whole value or follows its selected family. An iterator pulls
in order and can stop early. An indexed expression reads independent positions.
The input owns placement. A reusable indexed job can accept its inputs later.

## Implementation passes

Each pass updates the examples, signatures and callers it affects. A removal
has one replacement spelling. No compatibility forwarding layer is planned.

| Pass | Decision | Checks |
|---|---|---|
| 261 | Start the streaming example with the existing ordered sum. Use the same example in the quick reference. | Positive squares, empty sum and unchanged reviewed output |
| 262 | Export the existing host indexed entry from FP. Select dictionary values on a pipeline, just as arrays select elements. | Mid-chain selection, selected callback error, key order, hash builder, moves and module dependencies |
| 263 | Retire the initialized iterator reduction overloads. The seeded fold already implements their full contract. | Empty inputs, typed failures, repeatable steps and rejected old calls |
| 264 | Put the seed immediately after the source or receiver for left folds, stopping folds, left scans and accumulating maps. | Free and fluent parity, callback inference, origins, move-only accumulators, early stop and scan snapshots |
| 265 | Compose multiple consumers into a single fold with a flat result tuple. Keep explicit pairs nested. | One traversal, independent demand, left-to-right errors and cleanup, heterogeneous outputs and move-only inputs |
| 266 | Select error accumulation for an independent Result combination. Resume ordinary sequential composition on the combined Result. | All stored errors in input order, skipped constructor on failure, exact raised errors and dependent checks |
| 267 | Describe indexed summation through the existing parallel algebra for eligible types. | Empty identity, guarded partial maps, input dtype, backend and completion contracts |
| 268 | Teach the shortest correct path first, then composition and extension. | Reviewed examples, source and package clients, rejected programs and site links |

## Constraints

Selecting a context moves the carrier once, preserving its native ownership,
origins and selected error. It performs no traversal. Ordinary dictionary
pipelines retain their whole-value behavior. A seeded fold consumes its items.
A fold consumer borrows each item and owns its own state. Pairing consumers
must never duplicate an input or require a second traversal.

A change to argument order also changes evaluation order for calls that
construct both arguments with side effects. Bind such expressions in the
desired order before making the call. Keep explicit fallible reduction from
the first element and optional reduction distinct on empty input.

Indexed operations must respect explicit regrouping permission. An ordered
iterator sum still adds in order. Keep native MAX and NuMax optional and all
library execution Python-free. No convenience operation may insert device
transfers or waits.

## Migration

For both native dictionaries, change `pipeline_values(d^)` to
`pipeline(d^).values()`. A chain can now select the values of a dictionary
returned by `.then(build)` without extracting the dictionary first.
Use `from fp import indexed` for host jobs. Import the same declaration
from `fp_numax` when its numerical extensions are needed.

Use `fold_left(xs^, seed, step)` in place of `reduce(xs^, step, initial=seed)`.
A raised step error retains its type. Empty input returns the supplied seed.
Use `reduce(step)` on an iterator when the first item should seed the calculation.

For `fold_left`, `fold_until`, `scan_left`, `scan_map`, `map_accumulate` and
iterator `fold_effect`, write `stream^.operation(seed, step)` in place of
`stream^.operation(step, seed)`. Pipeline left and stopping folds follow
the same rule. Its staged effect fold already takes the seed first.
Free function calls retain their argument order.

Pass multiple consumers to an iterator, a pipeline or the free `fold` for
a flat tuple. Explicit `a & b` still constructs one consumer returning a
pair. Only argument boundaries flatten. For example,
`fold(xs^, sum(), count() & maximum())` returns a total and a pair.

The compiler specializes a product of the existing pair and result-map
combinators before reading any input. Each extra consumer appends a single
answer using the same tuple operation as applicative products. The product
owns one slot per consumer. The ordinary consumer loop remains the sole
owner of source traversal, demand and failure handling. Increasing arity
increases the number of static product types and the width of the tuple
prefixes moved during finishing.

Select `accumulate_errors()` before `map_n` or `product_n` for one
independent combination of Results. With list errors the default policy
concatenates in operand order. Write `accumulate_errors[S]()` for an
explicit semigroup. The next dependent step uses the original family.
This selection never schedules work.

Replace `par_map_n` and `par_product_n` on Results with
`accumulate_errors().map_n` and `accumulate_errors().product_n`.
Move an explicit error policy to the selector. Concurrent effect
combinations and the two traversal operations keep their existing names.

Indexed `sum()` selects the same integral addition witness used by MAX
codecs. Callers must bound all subset sums. Dense slots pick the result
dtype at binding through the existing host argument description. Guarded
plans already know the projection type and use their existing
`combine_all` lowering. Neither needs a new traversal or kernel.
The host job accepts lists and spans. NuMax's completing vector sum and
explicit resident MAX terminals keep their own execution contracts.
