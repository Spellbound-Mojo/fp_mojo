# Generic wrappers

Everyday FP Mojo code uses `pipeline(value)` and direct package calls without
naming any contracts. Reach for **operation contracts** (`fp.algebra.contracts`)
only when you are writing a reusable generic helper over an abstract `Functor`,
`Monad`, `Traversable`, or `ApplicativeError` family and library callable types.

A contract is a zero-sized compile-time descriptor giving you the exact
projections to forward in your signature:

- `Compatible` (or `InvocationCompatible`) for your `where` clause.
- `Out` for the return type (and `Family` when returning a `Pipeline`).
- `Error` for the raised construction error type.

## Forward one operation contract

In this example, `mapped` forwards `MapContract.InvocationCompatible`, `gather`
forwards `TraverseContract.Compatible`, and `filled` / `discarded` forward
`FillContract` and `VoidContract` (moving a move-only `List` into an `Optional`)
without referencing any internal adapters:

<!-- example: docs/examples/operation_contracts.mojo -->

Keep the family as a generic parameter (`I: Functor`) and keep the complete
carrier type as `V` (rebuilding `V` from its element type can lose origins or
deferred representations). Forward owned values with `^`.

## Choosing the admission predicate

| Predicate | When to use it |
|---|---|
| `InvocationCompatible` | **Recommended for new wrappers** when available (`Map`, `Bind`, `Combine`, `Fill`, `Void`, `TupleLeft/Right`, `TraverseTap`, `FilterEffect`, `TraverseFilter`, `FlatTraverse`, `FlatTap`, `FlatPairWith`, `Before`, `FollowedBy`, `If`, `Ensure`, `AttemptTap`, `Redeem`, `RedeemWith`, `MapErr`, `MapBoth`, `Fold`). Checks both family admission and callable receiver availability at your wrapper boundary. |
| `Compatible` | Standard operation admission (already includes receiver checks on `ApContract`, `FoldMapContract`, `FindMapContract`, and `RecoverContract`). Keep this on existing wrappers to preserve exact symbolic proofs. |
| `ReceiverCompatible` | Checks callable receiver availability alone. |
| Component predicates | Individual input, carrier, output, error, or family checks when your wrapper already enforces part of the proof. |

Checking receiver availability never makes a single-use callback repeatable or
its captures copyable—branching families (`ListFamily`) still enforce those
requirements automatically.

## Contract directory

Import most descriptors from [`fp.algebra.contracts`](../reference/algebra.contracts.md).
`OrElseContract`, `RedeemContract`, and `RedeemWithContract` live in
[`fp.functions`](../reference/functions.md).

| Operation | Contract |
|---|---|
| `map`, `flat_map` | `MapContract`, `BindContract` |
| `fill`, `void`, `tuple_left`, `tuple_right` | `FillContract`, `VoidContract`, `TupleLeftContract`, `TupleRightContract` |
| `map2_lazy`, `map2`, `product`, `product_l`, `product_r`, `ap` | `CombineContract`, `Map2Contract`, `ProductContract`, `ProductLeftContract`, `ProductRightContract`, `ApContract` |
| `traverse`, `traverse_tap`, `traverse_filter`, `flat_traverse`, `filter_effect` | `TraverseContract`, `TraverseTapContract`, `TraverseFilterContract`, `FlatTraverseContract`, `FilterEffectContract` |
| `filter`, `filter_not`, `filter_map` | `FilterContract`, `FilterMapContract` |
| `flat_tap`, `flat_pair_with`, `before`, `followed_by`, `if_effect`, `tail_rec_m` | `FlatTapContract`, `FlatPairWithContract`, `BeforeContract`, `FollowedByContract`, `IfContract`, `TailRecContract` |
| `attempt`, `recover`, `recover_if`, `or_else`, `or_else_if` | `AttemptContract`, `RecoverContract`, `RecoverIfContract`, `OrElseContract`, `OrElseIfContract` |
| `ensure`, `attempt_tap`, `redeem`, `redeem_with` | `EnsureContract`, `AttemptTapContract`, `RedeemContract`, `RedeemWithContract` |
| `map_err`, `map_both`, `tap_err`, `flat_tap_err` | `MapErrContract`, `MapBothContract`, `TapErrContract`, `FlatTapErrContract` |
| `fold_effect`, `fold_map_effect`, `find_effect`, `find_map_effect`, `any_effect`, `all_effect` | `FoldContract`, `FoldMapContract`, `FindContract`, `FindMapContract`, `AnyContract`, `AllContract` |

Browse worked examples of every contract in
[`fp.algebra.contracts`](../reference/algebra.contracts.md).

## Forward recovery and error observation

Here one generic wrapper handles both an immediate `Result` and a deferred
`ResultT[Reader[...], E]` action—call sites pass only the family:

<!-- example: docs/examples/recovery_contract.mojo -->

- Use `RecoverIfContract` / `OrElseIfContract` for conditional recovery and
  `TapErrContract` / `FlatTapErrContract` for error observation.
- When forwarding a conditional capability (like `I: Functor` with
  `conforms_to(I, ApplicativeError)`), pass the exact same public
  `downcast[I, ApplicativeError]` witness to both the contract and
  `pipeline[...]` so Mojo treats their dependent error types as equal.
  (`TapErrContract` accepts `I: Functor` directly.)

## Preserve family, errors, and origins

- **Project `Family` and `Out` together** when returning a `Pipeline`: filtering
  a `NonEmptyList` transitions to `ListFamily`, and mapping a `Result` error
  selects a new `ResultFamily`.
- **Construction vs. execution errors:** `Contract.Error` is the construction
  error of `Out`. Deferred `Reader` and `State` recipes can construct with
  `Never` and still raise when `.run(...)` executes later.
- **Exact origins:** Forward `Out` and `Error` directly without stripping
  origins—owners must outlive any returned view or deferred computation.

## Forward a shared callback { #forward-a-shared-callback }

When a generic wrapper borrows a shared library callable (`ref[o] factory: F`)
and forwards it to an owning operation without copying captures, wrap it with
`shared_ref(factory)` and spell its type in the contract as `SharedRef[F, o]`:

```text
BeforeContract[I, V, SharedRef[F, o]]
pipeline[I](source^).before(shared_ref(factory)).get()
```

Use the same `SharedRef[F, o]` in both the contract and the call so deferred
return types match exactly. For your own mutable callback state, use
`mut_ref(callback)` instead.

## Diagnostics tip

If a constraint check fails at a wrapper call, inspect the contract's component
predicates (input equality, carrier membership, output policy, error
compatibility, and receiver availability). If construction succeeds but a
deferred `.run(...)` fails to compile, check the runner's environment/state
origin requirements and [Troubleshooting](troubleshooting.md).
