# fp.algebra

`fp.algebra` defines Mojo's functional typeclasses—`Functor`, `Filterable`,
`FunctorFilter`, `Applicative`, `Monad`, `Traversable`, `ApplicativeError`,
`ErrorMapping`, `ErrorRecovery`, `Semigroup`, and `Monoid`—along with built-in
instances for native `Optional`, `Result`, `List`, `Array`, `Deque`,
`LinkedList`, `NonEmptyList`, and `Ior`.

```text
from fp.algebra import (
    map, flat_map, filter, filter_map, traverse, sequence,
    par_traverse, par_traverse_n, par_sequence, par_sequence_n,
    pure, fail, tail_rec_m, if_effect, map2, map2_lazy, product, ap,
    OptionalFamily, ResultFamily, ValidationFamily, Accumulate, ListFamily,
    IntSumMonoid, IntProductMonoid, StringMonoid, ListMonoid, ProductMonoid, DictMonoid,
)
```

For a gentle introduction to when to use `map`, `map2`, `flat_map`, and
`traverse`, read the [Algebra & Monads tutorial](../tutorial/algebra.md). For
writing reusable generic wrappers over these traits, see
[Generic wrappers](../guides/generic-wrappers.md) and
[`fp.algebra.contracts`](algebra.contracts.md).

## Quick lookup

| What you want to do | Use |
|---|---|
| Transform or sequence any container or effect | [`map`](#map), [`flat_map`](#flat_map), [`pure`](#pure), [`flatten`](#flatten) |
| Filter or compact payloads across containers | [`filter`](#filter), [`filter_not`](#filter_not), [`filter_map`](#filter_map), [`compact`](#compact) |
| Traverse a collection into `Optional`, `Result`, `List`, `Reader`, `State`, or `IO` | [`traverse`](#traverse), [`sequence`](#sequence) |
| Accumulate validation errors or run async effects concurrently | [`par_traverse`](#par_traverse), [`par_traverse_n`](#par_traverse_n), [`par_sequence`](#par_sequence), [`par_sequence_n`](#par_sequence_n) |
| Combine independent effects (`map2`, `product`, `ap`) | [Combining & parallel traversal](#api-combining-parallel-traversal) |
| Loop in constant stack inside any `Monad` | [`tail_rec_m`](#tail_rec_m) |
| Branch conditionally on an effectful `Bool` | [`if_effect`](#if_effect) |
| Combine values with built-in monoids & semigroups | [Built-in monoids & semigroups](#api-built-in-monoids-semigroups) |

## Family inference { #family-inference }

Free operations infer their container or effect family automatically in most
calls (`map(values^, f)`, `filter(values^, pred)`, `traverse(values^, f)`):

| Family | Inferred from | Operations |
|---|---|---|
| Source | The value's type (`List`, `Optional`, `Result`, `Deque`, `LinkedList`, `NonEmptyList`, or declared effect) | `map`, `flat_map`, `filter`, `filter_not`, `filter_map`, `compact`, `flatten`, `map2_lazy`, `product`, `product_l`, `product_r`, `ap`, `if_effect`, `or_else_absent`, `get_or_else_effect` |
| Source | The step's return type | `tail_rec_m` |
| Target, then source | Callback return type (`G`), then source (`S`) | `traverse`, `par_traverse` |
| Target, then source | Element type (`G`), then source (`S`) | `sequence`, `par_sequence` |

Pass a family explicitly in brackets when you want a different policy:

- `traverse[Accumulate](values^, f)` — accumulates `List[E]` errors across a
  collection without naming a semigroup.
- `traverse[ValidationFamily[MySemigroup]](values^, f)` — accumulates custom
  errors in source order.
- `pure[Family](x)`, `fail[Family, A](err)`, `empty[Monoid]()`, and
  `combine[Monoid](a, b)` take no source carrier and always name their family.
- Monoid folds (`fold_map`, `combine_all`) infer `StringMonoid` for `String` and
  `ListMonoid[T]` for `List[T]`; numeric monoids (`IntSumMonoid`,
  `IntProductMonoid`) stay explicit.

## Use one set of operations over four carriers { #use-one-set-of-operations-over-four-carriers }

The same `map`, `flat_map`, and `traverse` calls work uniformly across
`IdentityFamily`, `Optional`, `Result`, and `List`, keeping each carrier's
native Mojo type:

<!-- example: docs/examples/algebra_core.mojo -->

### Generic `pure` and single-value traversals

Use `pure[I](value^)` in generic code to construct a value cleanly across all
families (including `Writer` over `Optional`). Single-value `Optional` and
`Result` traversals invoke callbacks at most once—supporting consuming callbacks,
move-only results, and deferred targets like `Reader` and `State`:

<!-- example: docs/examples/pure_construction.mojo -->

<!-- example: docs/examples/single_value_traversal.mojo -->

<!-- example: docs/examples/single_value_deferred.mojo -->

## Fill absence and repeat effectful steps { #fill-absence-and-repeat-effectful-steps }

- `or_else_absent[Base](factory, source)` provides a lazy fallback for an
  `Optional` inside a base effect; `get_or_else_effect[Base]` unwraps the
  `Optional` layer using a fallback effect.
- `tail_rec_m(initial, step)` loops in constant native stack over any `Monad`
  using `ControlFlow` (`Continue` for the next state, `Break` for the result):

<!-- example: docs/examples/absence_and_looping.mojo -->

## Accumulate several outputs together { #accumulate-several-outputs-together }

Combine multiple independent accumulators with `ProductMonoid`, add an identity
to any `Semigroup` with `OptionalMonoid`, or merge duplicate keys with
`DictMonoid`:

<!-- example: docs/examples/composable_monoids.mojo -->

Note that floating-point SIMD sums follow IEEE 754 evaluation order rather than
reassociating.

<!-- api: algebra -->
