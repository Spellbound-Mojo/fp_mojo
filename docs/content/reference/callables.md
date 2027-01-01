# fp.callables

Most FP Mojo operations accept plain functions and native closures directly.
Reach for `fp.callables` when you want to **store** a callback in a struct,
**reuse** a capturing closure by name across multiple pipelines, or **preserve
mutable state** inside a callable. Start with [6. Reusable callables, Capture, and Kleisli](../tutorial/callables.md)
for a hands-on walkthrough, or see
[Ownership and errors](../start/ownership.md#keep-callable-state) for the
shared/mutable/consuming receiver mental model.

```text
from fp.callables import (
    as_unary, as_binary, shared_ref, mut_ref,
    BinarySignature, BorrowSignature,
    Unary, MutableUnary, OnceUnary, Binary, MutableBinary,
    Thunk, BorrowCallable, BorrowMutableCallable, BorrowOnceCallable,
)
```

## Quick lookup

| What you want to do | Use |
|---|---|
| **Use a known, non-raising function without storing a pointer** | [`stage[fn]()` from `fp.arrays`](arrays.md#stage) works with ordinary `Unary` and `Binary` consumers. |
| **Wrap a function, closure, or thin pointer as a reusable 1-arg callable** | [`as_unary`](#as_unary), [`NativeUnary`](#NativeUnary) |
| **Wrap a plain 2-arg function or thin pointer for reuse** | [`as_binary`](#as_binary), [`NativeBinary`](#NativeBinary) |
| **Capture a 2-arg or borrowing closure without spelling its closure type** | [`BinarySignature`](#BinarySignature), [`BorrowSignature`](#BorrowSignature) |
| **Lend a named mutable callable so you can inspect its state afterward** | [`mut_ref`](#mut_ref), [`MutableRef`](#MutableRef) |
| **Lend a named shared callable explicitly (e.g., to `Capture().run`)** | [`shared_ref`](#shared_ref), [`SharedRef`](#SharedRef) |
| **Implement a custom stateful or single-use callable struct** | [Callable traits](#api-callable-traits) |

## Essential rules

- **Receiver priority:** Single-call operations prefer consuming (`call_once`),
  then mutable (`call_mut`), then shared (`call`). Repeated operations prefer
  mutable, then shared, and reject consuming-only callables.
- **Lending with `mut_ref` and `shared_ref`:** `mut_ref(cb)` lets owning
  operations mutate `cb` in place (non-copyable; preserves mutable origin);
  `shared_ref(cb)` lends a shared callable (implicitly copyable; public type
  `SharedRef[F, o]` for [generic wrappers](../guides/generic-wrappers.md#forward-a-shared-callback)).
- **Capturing closures for reuse:** Use `as_unary(closure^)` for unary closures,
  `BinarySignature[A, B, R, E].capture(closure^)` for binary closures, and
  `BorrowSignature[A, R, E].capture(cb)` for borrowing predicates/observers.
- **Unit return type:** A procedure with no return annotation has type
  `type_of(None)` rather than `NoneType`; write `-> NoneType` explicitly when a
  pipeline stage expects a unit payload.

## Reuse native and stateful callbacks by name

<!-- example: docs/examples/native_callback_reuse.mojo -->

<!-- api: callables -->
