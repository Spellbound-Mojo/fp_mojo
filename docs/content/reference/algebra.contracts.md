# fp.algebra.contracts

Compile-time operation descriptors for authors writing reusable generic wrappers
over `fp.algebra` and `Pipeline`. Everyday application code never needs to
import this package—ordinary calls infer everything automatically. Start with
[16. Writing generic libraries with operation contracts](../tutorial/generic-libraries.md)
or the [Generic wrappers guide](../guides/generic-wrappers.md) for walkthroughs.

```text
from fp.algebra.contracts import MapContract, BindContract, TraverseContract
```

## Quick lookup

| What your generic wrapper forwards | Use |
|---|---|
| **`map`, `filter`, `filter_map`, `fill`, `void`, `tuple_left/right`** | [Mapping & filtering contracts](#api-mapping-filtering-contracts) |
| **`flat_map`, `ap`, `map2`, `product`, `flat_tap`, `before`, `followed_by`, `if_effect`, `tail_rec_m`** | [Sequencing & combining contracts](#api-sequencing-combining-contracts) |
| **`traverse`, `traverse_tap`, `traverse_filter`, `flat_traverse`, `filter_effect`** | [Traversal contracts](#api-traversal-contracts) |
| **`attempt`, `recover`, `recover_if`, `or_else_if`, `map_err`, `map_both`, `tap_err`, `ensure`, `attempt_tap`** | [Error handling & absence contracts](#api-error-handling-absence-contracts) |
| **`fold_effect`, `fold_map_effect`, `find_effect`, `find_map_effect`, `any_effect`, `all_effect`** | [Fold & query contracts](#api-fold-query-contracts) |

## How contracts work

Every contract is a zero-sized compile-time struct exposing standard aliases so
your wrapper signature stays concise and never references private internals:

- **`Compatible`** — checks carrier membership, input/output types, origins, and family admission.
- **`InvocationCompatible`** — adds callback receiver availability (`ReceiverCompatible`) so metadata-only callbacks fail cleanly at your wrapper boundary.
- **`Family`** — the output family for continuing a `Pipeline[Contract.Family, Contract.Out, E]`.
- **`Out` and `Error`** — the exact return type and construction error type.
- For conditional capabilities (such as `I: Functor` with `conforms_to(I, ApplicativeError)`), pass the same public `downcast[I, Trait]` witness to both the contract and `pipeline[...]` so Mojo sees identical dependent types.

## Worked contract examples

<details class="api-examples" id="mapping-filtering-and-fluent-continuation" markdown="1">
<summary>Mapping, filtering, and fluent continuation (2 programs)</summary>

<!-- example: docs/examples/selection_contracts.mojo -->

<!-- example: docs/examples/fluent_contracts.mojo -->

</details>

<details class="api-examples" id="combining-sequencing-and-conditionals" markdown="1">
<summary>Combining, sequencing, and conditionals (5 programs)</summary>

<!-- example: docs/examples/map2_contracts.mojo -->

<!-- example: docs/examples/product_contracts.mojo -->

<!-- example: docs/examples/ap_contracts.mojo -->

<!-- example: docs/examples/sequencing_contracts.mojo -->

<!-- example: docs/examples/if_contracts.mojo -->

</details>

<details class="api-examples" id="effectful-folds-and-searches" markdown="1">
<summary>Effectful folds and searches (5 programs)</summary>

<!-- example: docs/examples/fold_contracts.mojo -->

<!-- example: docs/examples/fold_map_contracts.mojo -->

<!-- example: docs/examples/find_contracts.mojo -->

<!-- example: docs/examples/find_map_contracts.mojo -->

<!-- example: docs/examples/boolean_contracts.mojo -->

</details>

<!-- api: algebra.contracts -->
