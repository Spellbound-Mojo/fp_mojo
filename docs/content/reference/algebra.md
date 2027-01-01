# fp.algebra

Functional typeclasses (`Functor`, `Filterable`, `FunctorFilter`, `Applicative`,
`Monad`, `Traversable`, `ApplicativeError`, `ErrorMapping`, `ErrorRecovery`,
`Parallel`, `Semigroup`, `Monoid`) and built-in instances for native `Optional`,
`Result`, `List`, `Array`, `Deque`, `LinkedList`, `NonEmptyList`, and `Ior`.
Start with [12. Functors, applicatives and monads](../tutorial/algebra.md) for a
gentle introduction.

```text
from fp.algebra import (
    map, flat_map, filter, filter_map, traverse, sequence,
    par_traverse, par_traverse_n, par_sequence, par_sequence_n,
    pure, fail, tail_rec_m, if_effect, map2, map2_lazy, product, ap,
    OptionalFamily, ResultFamily, ValidationFamily, Accumulate, ListFamily,
    IntSumMonoid, IntProductMonoid, StringMonoid, ListMonoid, ProductMonoid, DictMonoid,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Transform or sequence any container or effect** | [`map`](#map), [`flat_map`](#flat_map), [`pure`](#pure), [`flatten`](#flatten) |
| **Filter or compact payloads across containers** | [`filter`](#filter), [`filter_not`](#filter_not), [`filter_map`](#filter_map), [`compact`](#compact) |
| **Traverse a collection into an effect** | [`traverse`](#traverse), [`sequence`](#sequence) |
| **Accumulate validation errors or run async work concurrently** | [`par_traverse`](#par_traverse), [`par_traverse_n`](#par_traverse_n), [`par_sequence`](#par_sequence), [`par_sequence_n`](#par_sequence_n) |
| **Combine independent effects** | [`map2`](#map2), [`map2_lazy`](#map2_lazy), [`product`](#product), [`ap`](#ap) ([Combining & parallel traversal](#api-combining-parallel-traversal)) |
| **Loop in constant native stack inside any `Monad`** | [`tail_rec_m`](#tail_rec_m) |
| **Branch conditionally on an effectful `Bool`** | [`if_effect`](#if_effect) |
| **Combine values with built-in monoids & semigroups** | [Built-in monoids & semigroups](#api-built-in-monoids-semigroups) |

## Family inference { #family-inference }

Free operations infer their container or effect family automatically in most
calls (`map(values^, f)`, `filter(values^, pred)`, `traverse(values^, f)`):

| Family | Inferred from | Operations |
|---|---|---|
| **Source** | The value's type (`List`, `Optional`, `Result`, `Deque`, `LinkedList`, `NonEmptyList`, or declared effect) | `map`, `flat_map`, `filter`, `filter_not`, `filter_map`, `compact`, `flatten`, `map2_lazy`, `product`, `product_l`, `product_r`, `ap`, `if_effect`, `or_else_absent`, `get_or_else_effect` |
| **Source** | The step's return type | `tail_rec_m` |
| **Target, then source** | Callback return type (`G`), then source (`S`) | `traverse`, `par_traverse` |
| **Target, then source** | Element type (`G`), then source (`S`) | `sequence`, `par_sequence` |

- Pass `[Accumulate]` or `[ValidationFamily[S]]` explicitly to accumulate errors
  instead of stopping at the first.
- `pure[Family](x)`, `fail[Family, A](err)`, `empty[Monoid]()`, and
  `combine[Monoid](a, b)` take no source carrier and always name their family.
- Monoid folds infer `StringMonoid` for `String` and `ListMonoid[T]` for
  `List[T]`; numeric monoids (`IntSumMonoid`, `IntProductMonoid`) stay explicit.
  Floating-point SIMD sums preserve IEEE 754 evaluation order.
- See [12. Functors, applicatives and monads](../tutorial/algebra.md) for a
  four-carrier tour (`algebra_core.mojo`)
  <span id="use-one-set-of-operations-over-four-carriers" class="api-anchor"></span>,
  and [Generic wrappers](../guides/generic-wrappers.md) +
  [`fp.algebra.contracts`](algebra.contracts.md) for writing generic wrappers.

## Runnable examples

### Fill absence and repeat effectful steps { #fill-absence-and-repeat-effectful-steps }

`or_else_absent` and `get_or_else_effect` provide lazy fallbacks for `Optional`
layers, while `tail_rec_m` loops in constant stack over any `Monad`:

<!-- example: docs/examples/absence_and_looping.mojo -->

<details class="api-examples" id="generic-pure-and-single-value-traversals" markdown="1">
<summary>More examples: generic <code>pure</code>, single-value traversals, and composable monoids (4 programs)</summary>

**Generic `pure[I]` construction across transformer stacks:**

<!-- example: docs/examples/pure_construction.mojo -->

**Single-value traversals (move-only payloads and deferred `Reader` targets):**

<!-- example: docs/examples/single_value_traversal.mojo -->

<!-- example: docs/examples/single_value_deferred.mojo -->

<span id="accumulate-several-outputs-together" class="api-anchor"></span>**Composable monoids (`ProductMonoid`, `OptionalMonoid`, `DictMonoid`):**

<!-- example: docs/examples/composable_monoids.mojo -->

</details>

<!-- api: algebra -->
