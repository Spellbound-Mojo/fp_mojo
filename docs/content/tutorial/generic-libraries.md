# 16. Writing generic libraries with operation contracts

Everyday application code rarely needs to spell out family types:
`pipeline(xs^).map(f)` infers `ListFamily`, `OptionalFamily`, or `ResultFamily`
automatically. When you author a **reusable generic function**—one that works
identically on a `List`, an `Optional`, a `Result`, or a deferred `Reader` /
`ResultT` stack—you need to tell Mojo three things in your function signature:

1. Which containers and callbacks are valid (`Compatible` or
   `InvocationCompatible`).
2. What type the operation returns (`Out`, and `Family` if returning a
   `Pipeline`).
3. Which exact native error the operation can raise (`Error`).

`fp.algebra.contracts` bundles those three associated declarations into one
named contract struct per operation—`MapContract`, `FilterContract`,
`TraverseContract`, `RecoverContract`, `FoldContract`, and friends—so your
generic helpers stay readable without repeating internal trait projections.

## Forward `MapContract`, `TraverseContract`, and friends

Each contract takes the same type parameters as the underlying operation and
exposes `.Out`, `.Error`, and `.Compatible` / `.InvocationCompatible`:

<!-- example: docs/examples/operation_contracts.mojo -->

Walk through the pattern used by every wrapper in this file:

- **Pick the weakest capability trait your function needs.** `mapped`, `filled`,
  `discarded`, and `attached` require only `I: Functor`; `gather` and
  `observed` require `S: Traversable` and `G: Applicative`; `filtered` and
  `present` add `FunctorFilter`; `expanded` adds `Monad`.
- **Use `.InvocationCompatible` or `.Compatible` in `where`.** Every contract
  checks carrier compatibility, callback input/output alignment, and native
  error compatibility in one clause.
- **Name `.Error` in `raises` and `.Out` in the return type.** If the caller
  passes a non-raising callback over `OptionalFamily`, `.Error` resolves to
  `Never`; if the callback raises a typed domain error, `.Error` forwards that
  exact error type unchanged.

## Preserve fluent `Pipeline` continuation with `.Family`

Some operations change the container family—for example, filtering a
`NonEmptyList` produces a `List`, and mapping a `Result` keeps `ResultFamily`.
If your generic helper returns a `Pipeline` so callers can keep chaining
`.map(...)` or `.filter(...)`, name `Contract.Family` as the pipeline's family
parameter instead of assuming `I`:

<!-- example: docs/examples/fluent_contracts.mojo -->

`mapped` returns `Pipeline[MapContract[I, V, F].Family, MapContract[I, V, F].Out]`,
and `selected` returns `Pipeline[FilterContract[I, V, P].Family, FilterContract[I, V, P].Out]`.
That keeps fluent chaining accurate even when the output carrier belongs to a
different family than the input.

## Write one recovery helper for immediate and deferred stacks

Error contracts (`RecoverContract`, `OrElseContract`, `RedeemContract`,
`RedeemWithContract`) work identically on immediate values like `Result` and on
deferred transformer stacks like `ResultT[Reader[Int], String]`:

<!-- example: docs/examples/recovery_contract.mojo -->

The single generic `recovered` function handles both `ResultFamily[String]`
(producing `4` from `"lost"` immediately) and `ResultT[Reader[Int], String]`
(producing a deferred recipe that evaluates to `7` from `"offline"` when run
with environment `0`).

## Put it together: a small generic data-processing toolkit

Combine `MapContract`, `FilterContract` (returning a `Pipeline`),
`TraverseContract`, and `RecoverContract` into one reusable toolkit and call
each helper across concrete and deferred families:

<!-- example: docs/examples/generic_library_toolkit.mojo -->

- `transform_all` maps `triple` over both `Optional(7)` (`21`) and `[1, 2, 3]`
  (`[3, 6, 9]`) with one implementation.
- `keep_and_continue` filters `[-4, 2, 0, 5]` with `Positive()` and returns a
  fluent `Pipeline`, letting the caller append `.map(triple).get()` cleanly
  (`[6, 15]`).
- `validate_batch` traverses `[6, 15]` through `CheckLimit(20)` into
  `ResultFamily[String]`, returning `Ok([6, 15])`.
- `fallback_on_error` recovers both an immediate `Result` error (`"timeout"`)
  and a deferred `ResultT[Reader[Int], String]` failure (`"offline"`) into `-7`.

### Practical authoring tips

- **Prefer library callable traits (`UnaryContract`, `BorrowCallable`) at
  generic boundaries.** Callers pass `as_unary(fn)`, `BorrowSignature.capture(...)`,
  or a small struct, keeping generic signatures compact and predictable.
- **Avoid combining unrelated generic adapter factories inside one helper.**
  Keep each generic wrapper focused on one operation (or a small fixed
  composition) and let callers compose them at concrete call sites.

See [Generic wrappers](../guides/generic-wrappers.md) for a quick recipe sheet
and the [`fp.algebra.contracts` reference](../reference/algebra.contracts.md)
for the complete list of contracts (including `Map2Contract`, `ProductContract`,
`FoldContract`, `FindContract`, and `IfContract`).

That completes **Part III (Algebra, Pure Effects & Generic Libraries)**. Next,
begin **Part IV** by expressing position-independent, SIMD-capable jobs in
[17. Independent array jobs](arrays.md).
