# fp.callables

Most FP Mojo operations accept plain functions and native closures directly.
Reach for `fp.callables` when you want to **store** a callback in a struct,
**reuse** a capturing closure by name across multiple pipelines, or **preserve
mutable state** inside a callable without closure-capture workarounds.

```text
from fp.callables import (
    as_unary, as_binary, shared_ref, mut_ref,
    BinarySignature, BorrowSignature,
    Unary, MutableUnary, OnceUnary, Binary, MutableBinary,
    Thunk, BorrowCallable, BorrowMutableCallable, BorrowOnceCallable,
)
```

Read [Ownership and errors](../start/ownership.md#keep-callable-state) for a
mental model of shared, mutable, and consuming callable receivers.

## Quick lookup

| What you want to do | Use |
|---|---|
| Wrap a plain function, closure, or thin pointer as a reusable 1-arg callable | [`as_unary`](#as_unary) |
| Wrap a plain 2-arg function or thin pointer as a reusable binary callable | [`as_binary`](#as_binary) |
| Capture a 2-arg closure without spelling its closure type | [`BinarySignature`](#BinarySignature) |
| Capture a borrowing predicate, observer, or key projection for reuse | [`BorrowSignature`](#BorrowSignature) |
| Lend a named callable mutably so you can inspect its state afterward | [`mut_ref`](#mut_ref) |
| Lend a named shared callable explicitly (e.g., to `Capture().run`) | [`shared_ref`](#shared_ref) |
| Implement a custom stateful or single-use callable struct | [Callable traits](#api-callable-traits) |

## Essential rules

- **Receiver priority:** When a struct implements several receiver modes,
  single-call operations prefer consuming (`call_once`), then mutable
  (`call_mut`), then shared (`call`). Repeated operations prefer mutable, then
  shared, and reject consuming-only callables.
- **Lending state with `mut_ref` and `shared_ref`:**
  - `mut_ref(cb)` lets an owning operation (like `iterated(xs).filter(mut_ref(pred))`)
    update a named mutable callable in place so you can inspect or reuse it
    afterward. It is non-copyable and keeps `cb`'s mutable origin alive.
  - `shared_ref(cb)` lends a named shared callable (even with non-copyable
    captures) and is implicitly copyable. In generic wrappers, its public type
    is `SharedRef[F, o]` (see [Forward a shared callback](../guides/generic-wrappers.md#forward-a-shared-callback)).
- **Capturing closures for reuse:**
  - Unary closures: `as_unary(closure^)`.
  - Binary closures: `BinarySignature[A, B, R, E].capture(closure^)` (`E` defaults to `Never`).
  - Borrowing predicates/observers: `BorrowSignature[A, R, E].capture(callback)`.
  - Stored thin pointers passed to any of these are copied into the adapter, so
    reassigning the pointer variable later does not change the adapter.
- **No-return procedures vs. `NoneType`:** A procedure with no return annotation
  has type `type_of(None)` rather than `NoneType`. Add `-> NoneType` explicitly
  when a pipeline stage expects a unit payload.

## Reuse native and stateful callbacks by name

This example adapts native functions and closures once, reuses them across
`Pipeline`, `Result`, and `Iter`, and updates a named `BorrowMutableCallable`
predicate in place via `mut_ref`:

<!-- example: docs/examples/native_callback_reuse.mojo -->

<!-- api: callables -->
