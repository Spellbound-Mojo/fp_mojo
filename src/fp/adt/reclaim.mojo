"""Shared child-shape classification, hidden-child admission, atomic refcounting, and iterative worklist release.

This module is the single owner of:
- Structural child-field classification (`_shape_of[Child, T]`, `_is_array_of`, `_array_len`,
  `_has_child_fields[Child, C]`) across `Child`, `List[Child]`, `Optional[Child]`, and `Array[Child, N]`.
- Compile-time hidden-child admission (`_admit_inductive[S]`, `_admit_handle_target[H, T]`)
  rejecting handles hidden inside wrapper structs, maps, or nested unsupported containers
  without false positives on phantom-typed structs or non-owning `Pointer`/`Span` fields.
- Atomic 32-bit reference counting (`_retain_count`, `_release_count`).
- Reflection-based iterative steal-and-drop-ref worklist destruction
  (`_ReclaimableHandle`, `ReclaimQueue`, `Reclaimable`, `_steal_fields`,
  `_steal_target`, `_drain_worklist`), backed by `_SmallStack` (zero heap
  allocation for depth <= 64) and supporting heterogeneous/mutually-recursive
  handles, inline `SumView` fields, and native Mojo `union`s.
"""
from std.atomic import Atomic, Ordering, fence
from std.builtin.rebind import downcast
from std.os import abort
from std.sys.info import size_of
from fp.adt.protocols import InductiveUnion, SumView, Value, _subject_field_of
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack

comptime _FIELD = 0
comptime _ONE = 1
comptime _MANY = 2
comptime _MAYBE = 3
comptime _FIXED = 4

comptime _MAX_COUNT = Int(UInt32.max)
"""The most shared handles one value can have."""


def _is_array_of[Child: Value, T: AnyType]() -> Bool:
    """Whether `T` is `Array[Child, N]` for some `N >= 0`."""
    comptime if size_of[Child]() > 0 and size_of[T]() % size_of[Child]() == 0:
        comptime N = size_of[T]() // size_of[Child]()
        return T == Array[Child, N]
    return False


def _array_len[Child: Value, T: AnyType]() -> Int:
    """The fixed length `N` of `Array[Child, N]` (0 when not an array of `Child`)."""
    comptime if size_of[Child]() > 0 and size_of[T]() % size_of[Child]() == 0:
        return size_of[T]() // size_of[Child]()
    return 0


def _shape_of[Child: Value, T: AnyType]() -> Int:
    """How a stored field of type `T` holds structural children of handle type `Child`."""
    comptime if T == Child:
        return _ONE
    elif T == List[Child]:
        return _MANY
    elif T == Optional[Child]:
        return _MAYBE
    elif _is_array_of[Child, T]():
        return _FIXED
    return _FIELD


def _has_child_fields[Child: Value, C: AnyType]() -> Bool:
    """Whether `C` directly contains any `Child`, `List[Child]`, `Optional[Child]`, or `Array[Child, N]` field."""
    comptime if not reflect[C].is_struct() or _is_std_opaque[C]():
        return False
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime if _shape_of[Child, Fs[f]]() != _FIELD:
            return True
    return False


def _has_case_children[Child: Value, C: AnyType]() -> Bool:
    """Whether case payload `C` either is itself a structural child/container or has struct fields holding children."""
    return _shape_of[Child, C]() != _FIELD or _has_child_fields[Child, C]()


# ----------------------------------------------------------------- hidden-child detection

def _is_non_owning_or_primitive[T: AnyType]() -> Bool:
    """Whether `T` is a primitive or non-owning view that cannot own recursive handles."""
    comptime base = reflect[T].base_name()
    return (
        base == "SIMD"
        or base == "String"
        or base == "StringSpan"
        or base == "Pointer"
        or base == "Span"
        or base == "Bool"
        or base == "NoneType"
    )


def _is_native_union_storage[T: AnyType]() -> Bool:
    """Whether `T` is a Mojo native `union` whose sole reflected field is compiler-internal `__union_storage`."""
    comptime if reflect[T].is_struct() and reflect[T].field_count() == 1:
        return reflect[T].field_names()[0] == "__union_storage"
    return False


def _is_std_opaque[T: AnyType]() -> Bool:
    """Whether `T` is a standard-library primitive/container or native `union` whose internal fields must not be walked."""
    comptime base = reflect[T].base_name()
    comptime name = reflect[T].name()
    return (
        name.startswith("std.")
        or _is_non_owning_or_primitive[T]()
        or _is_native_union_storage[T]()
        or base == "List"
        or base == "Dict"
        or base == "Optional"
        or base == "Array"
        or base == "Tuple"
        or base == "Variant"
        or base == "ArcPointer"
        or base == "OwnedPointer"
        or base == "Deque"
        or base == "Set"
        or base == "LinkedList"
    )


def _contains_child[Child: Value, T: AnyType, depth: Int = 0]() -> Bool:
    """Whether `T` hides `Child` inside a wrapper struct, nested `SumView`, unsupported owning container, or homogeneous tuple.

    Non-owning `Pointer`/`Span` views, other `_ReclaimableHandle` types, and
    phantom-typed user structs whose actual fields do not contain `Child`
    return False.

    Note:
        Because Mojo 1.3 reflection prints variadic parameter packs in
        `Tuple[...]` and `Variant[...]` as `<unprintable>` and `Dict[K, V]`
        exposes only its key type via `Iterable`, non-`Data` custom
        `InductiveUnion` types cannot statically detect `Child` hidden inside
        heterogeneous `Tuple`, bare `Variant`, plain non-`SumView` native
        `union`, or non-parametric `Dict` values. `Data` types (`Node[F]` /
        `OwnedNode[F]`) catch all of those via `Layer[_Probe]`.
    """
    comptime if T == Child:
        return True
    elif depth >= 8:
        return False
    comptime if _is_non_owning_or_primitive[T]():
        return False
    comptime if conforms_to(T, _ReclaimableHandle):
        return False
    comptime if conforms_to(T, SumView):
        comptime S = downcast[T, SumView]
        comptime for i in range(S.Cases.count):
            comptime if _contains_child[Child, S.Cases.Case[i], depth + 1]():
                return True
        comptime if reflect[T].is_struct() and not _is_std_opaque[T]():
            comptime sf = _subject_field_of[S, S.Cases.Subject]()
            comptime Fs = reflect[T].field_types()
            comptime for f in range(reflect[T].field_count()):
                comptime if f != sf:
                    comptime if _contains_child[Child, Fs[f], depth + 1]():
                        return True
        return False
    comptime if not reflect[T].is_struct():
        return False
    comptime if (
        T == Tuple[Child]
        or T == Tuple[Child, Child]
        or T == Tuple[Child, Child, Child]
        or T == Tuple[Child, Child, Child, Child]
    ):
        return True
    comptime if _is_std_opaque[T]():
        comptime if conforms_to(T, Iterable):
            comptime It = downcast[T, Iterable]
            comptime Elem = It.IteratorType[ImmUntrackedOrigin].Element
            comptime base = reflect[T].base_name()
            comptime if (
                base == "List"
                or base == "Optional"
                or base == "Array"
                or base == "Deque"
                or base == "LinkedList"
                or base == "Set"
            ):
                return _contains_child[Child, Elem, depth + 1]()
            comptime if _contains_child[Child, Elem, depth + 1]():
                return True
        comptime name = reflect[T].name()
        comptime child_name = reflect[Child].name()
        return child_name in name
    comptime Fs = reflect[T].field_types()
    comptime for f in range(reflect[T].field_count()):
        comptime if _contains_child[Child, Fs[f], depth + 1]():
            return True
    return False


def _admit_case_fields[
    Child: Value, C: AnyType, caller: String, allow_reclaimable: Bool = False
]() -> Bool:
    comptime if _shape_of[Child, C]() != _FIELD:
        return True
    comptime if not reflect[C].is_struct() or _is_std_opaque[C]():
        comptime if allow_reclaimable and _is_reclaimable_sum_field[Child, C]():
            return True
        comptime hidden = _contains_child[Child, C]()
        comptime assert not hidden, (
            caller
            + ": case "
            + reflect[C].name()
            + " hides "
            + reflect[Child].name()
            + "; structural child cases must have type Child, List[Child], Optional[Child], Array[Child, N], or a constructor struct with those field types"
        )
        return True
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime if _shape_of[Child, Fs[f]]() == _FIELD:
            comptime if allow_reclaimable and _is_reclaimable_sum_field[Child, Fs[f]]():
                pass
            else:
                comptime hidden = _contains_child[Child, Fs[f]]()
                comptime assert not hidden, (
                    caller
                    + ": field "
                    + String(reflect[C].field_names()[f])
                    + " of "
                    + reflect[C].base_name()
                    + " hides "
                    + reflect[Child].name()
                    + "; structural child fields must have type Child, List[Child], Optional[Child], or Array[Child, N]"
                )
    return True


def _admit_inductive[S: InductiveUnion, caller: String]() -> Bool:
    """Verify `S.Child.Target == S` and reject constructors with hidden `S.Child` handles."""
    comptime target_ok = S.Child.Target == S
    comptime assert target_ok, caller + ": InductiveUnion.Child.Target must equal Self"
    comptime for i in range(S.Cases.count):
        comptime assert _admit_case_fields[S.Child, S.Cases.Case[i], caller]()
    return target_ok


def _admit_handle_target[H: Value, T: Value, caller: String]() -> Bool:
    """Verify `T` does not hide `H` handles in unsupported wrappers or containers at construction time."""
    comptime assert not _target_needs_reclaimable[H, T](), (
        caller
        + ": custom SumView holding child handles without an inline Cases.Subject must conform to Reclaimable for stack-safe teardown"
    )
    comptime if conforms_to(T, Reclaimable):
        return True
    comptime if conforms_to(T, SumView):
        comptime S = downcast[T, SumView]
        comptime sf = _subject_field_of[S, S.Cases.Subject]()
        comptime for i in range(S.Cases.count):
            comptime assert _admit_case_fields[H, S.Cases.Case[i], caller, True]()
        comptime if reflect[T].is_struct() and not _is_std_opaque[T]():
            comptime Fs = reflect[T].field_types()
            comptime for f in range(reflect[T].field_count()):
                comptime if f != sf and _shape_of[H, Fs[f]]() == _FIELD:
                    comptime if not _is_reclaimable_sum_field[H, Fs[f]]():
                        comptime hidden = _contains_child[H, Fs[f]]()
                        comptime assert not hidden, (
                            caller
                            + ": field "
                            + String(reflect[T].field_names()[f])
                            + " of "
                            + reflect[T].base_name()
                            + " hides "
                            + reflect[H].name()
                            + "; store handles directly, in List/Optional/Array, or conform to Reclaimable"
                        )
        return True
    comptime if _is_std_opaque[T]() and not _field_has_reclaimable[T]():
        comptime hidden = _contains_child[H, T]()
        comptime assert not hidden, (
            caller
            + ": target "
            + reflect[T].name()
            + " hides "
            + reflect[H].name()
            + "; store handles directly, in List/Optional/Array, or conform to Reclaimable"
        )
    comptime if reflect[T].is_struct() and not _is_std_opaque[T]():
        comptime Fs = reflect[T].field_types()
        comptime for f in range(reflect[T].field_count()):
            comptime if _shape_of[H, Fs[f]]() == _FIELD:
                comptime if not _is_reclaimable_sum_field[H, Fs[f]]():
                    comptime hidden = _contains_child[H, Fs[f]]()
                    comptime assert not hidden, (
                        caller
                        + ": field "
                        + String(reflect[T].field_names()[f])
                        + " of "
                        + reflect[T].base_name()
                        + " hides "
                        + reflect[H].name()
                        + "; store handles directly, in List/Optional/Array, or conform to Reclaimable"
                    )
    return True


def _slot_hides_unreclaimable[H: Value, U: AnyType, depth: Int]() -> Bool:
    """Whether a slot of type `U` inside an inline `SumView` hides `H` in a non-reclaimable way."""
    comptime if depth >= 8:
        return False
    comptime if _shape_of[H, U]() != _FIELD:
        return False
    comptime if conforms_to(U, Reclaimable) or conforms_to(U, _ReclaimableHandle):
        return False
    comptime if _is_reclaimable_sum_field[H, U, depth + 1]():
        return False
    return _contains_child[H, U]()


def _sum_case_hides_unreclaimable[H: Value, C: AnyType, depth: Int]() -> Bool:
    """Whether case payload `C` of an inline `SumView` hides `H` in a non-reclaimable way."""
    comptime if depth >= 8 or _shape_of[H, C]() != _FIELD:
        return False
    comptime if not reflect[C].is_struct() or _is_std_opaque[C]():
        return _slot_hides_unreclaimable[H, C, depth]()
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime if _slot_hides_unreclaimable[H, Fs[f], depth + 1]():
            return True
    return False


def _is_reclaimable_sum_field[H: Value, T: AnyType, depth: Int = 0]() -> Bool:
    """Whether `T` is a `Reclaimable`, safe inline `SumView`, or `List`/`Optional`/`Array` thereof handled iteratively."""
    comptime if depth >= 8:
        return False
    comptime if conforms_to(T, Reclaimable):
        return True
    comptime if conforms_to(T, SumView):
        comptime S = downcast[T, SumView]
        comptime sf = _subject_field_of[S, S.Cases.Subject]()
        comptime if sf < 0:
            return False
        comptime for i in range(S.Cases.count):
            comptime if _sum_case_hides_unreclaimable[H, S.Cases.Case[i], depth + 1]():
                return False
        comptime if reflect[T].is_struct() and not _is_std_opaque[T]():
            comptime Fs = reflect[T].field_types()
            comptime for f in range(reflect[T].field_count()):
                comptime if f != sf:
                    comptime if _slot_hides_unreclaimable[H, Fs[f], depth + 1]():
                        return False
        return True
    comptime if conforms_to(T, Iterable):
        comptime if _is_non_owning_or_primitive[T]():
            return False
        comptime It = downcast[T, Iterable]
        comptime Elem = It.IteratorType[ImmUntrackedOrigin].Element
        comptime if conforms_to(Elem, Value):
            comptime V = downcast[Elem, Value]
            comptime if T == List[V] or T == Optional[V] or _is_array_of[V, T]():
                return _is_reclaimable_sum_field[H, Elem, depth + 1]()
    return False


# ----------------------------------------------------------------- atomic refcounting

@always_inline
def _retain_count(count: Pointer[Atomic[UInt32], MutUntrackedOrigin]):
    """Increment an atomic reference count, aborting on 32-bit overflow."""
    if count[].fetch_add[ordering=Ordering.relaxed](1) == UInt32(_MAX_COUNT):
        abort("fp.adt: more than 4,294,967,295 handles to one value")


@always_inline
def _release_count(count: Pointer[Atomic[UInt32], MutUntrackedOrigin]) -> Bool:
    """Drop one reference; True when it was the last, so the caller owns the cell.

    A count of one seen by the holder of a reference cannot change: no other
    handle exists to copy it. The ACQUIRE load (or fence) orders every earlier
    release of the value before its destruction.
    """
    if count[].load[ordering=Ordering.acquire]() == 1:
        return True
    if count[].fetch_sub[ordering=Ordering.release](1) != 1:
        return False
    fence[ordering=Ordering.acquire]()
    return True


# ----------------------------------------------------------------- heterogeneous iterative worklist

comptime _StealFn = def(Int, Pointer[UInt8, MutUntrackedOrigin]) thin -> None


struct _PendingCell(Movable, Deinitable):
    """One deferred last-reference allocation to steal children from and free (16 bytes)."""

    var raw: Int
    var steal: _StealFn

    @always_inline
    def __init__(out self, raw: Int, steal: _StealFn):
        self.raw = raw
        self.steal = steal


trait _ReclaimableHandle(Movable, Deinitable):
    """An owning handle whose last-owner destruction participates in iterative worklist release."""

    def _steal_raw(mut self) -> Int:
        """Detach this slot's raw handle, leaving the slot inert (`0`) for normal cell destruction."""
        ...

    def _into_raw(deinit self) -> Int:
        """Consume an owned handle without releasing its reference."""
        ...

    @staticmethod
    def _drop_raw(raw: Int) -> Bool:
        """Release one reference on `raw`; True when `raw` became the last reference."""
        ...

    @staticmethod
    def _steal_cell(raw: Int, mut queue: ReclaimQueue):
        """Steal children from the last-reference cell `raw`, destroy its payload, and free it."""
        ...


def _steal_trampoline[H: _ReclaimableHandle](raw: Int, queue_ptr: Pointer[UInt8, MutUntrackedOrigin]):
    var q = queue_ptr.unsafe_bitcast[ReclaimQueue]()
    H._steal_cell(raw, q[])


struct ReclaimQueue:
    """Stack-resident worklist passed to `Reclaimable.reclaim_children` during iterative teardown.

    Holds up to 64 deferred cells inline on the stack (zero heap allocation for
    depth <= 64) and spills to the heap automatically for deeper structures.
    Supports heterogeneous and mutually recursive `Owned`, `Indirect`, `Node`,
    and `OwnedNode` handles within a single loop.
    """

    var _pending: _SmallStack[_PendingCell, _SMALL_STACK_DEFAULT]

    @always_inline
    def __init__(out self, *, _internal: NoneType):
        self._pending = _SmallStack[_PendingCell, _SMALL_STACK_DEFAULT]()

    @always_inline
    def _push[H: _ReclaimableHandle](mut self, raw: Int):
        self._pending.push(_PendingCell(raw, _steal_trampoline[H]))

    def _drain(mut self):
        var self_ptr = Pointer(to=self).unsafe_bitcast[UInt8]().unsafe_origin_cast[MutUntrackedOrigin]()
        while self._pending:
            var cell = self._pending.pop()
            cell.steal(cell.raw, self_ptr)

    def reclaim[T: AnyType](mut self, mut value: T):
        """Detach and enqueue any recursive child handles inside `value`.

        Accepts a single handle (`Owned`, `Indirect`, `Node`, `OwnedNode`), a
        supported container (`List`, `Optional`, `Array` of handles), a
        `Reclaimable` value, an inline `SumView`, or a constructor struct
        containing any combination of those fields.

        Parameters:
            T: The handle, container, `SumView`, or constructor payload type.

        Args:
            value: The value whose child handles should be detached into this queue.
        """
        _steal_value(value, self)


trait Reclaimable:
    """Opt-in hook for stack-safe iterative teardown of custom recursive representations.

    Types that store their active constructor inside a native Mojo `union` or
    custom tagged layout (rather than an inline `Cases.Subject` field) conform
    to `Reclaimable` so `Owned[Self]` and `Indirect[Self]` can steal child
    handles iteratively during destruction without overflowing the native stack.
    Implement `reclaim_children` by matching the active case and calling
    `queue.reclaim(payload)` on each payload carrying child handles.
    """

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        """Detach all owned child handles from `self` into `queue` before destruction.

        Args:
            queue: The iterative teardown worklist receiving detached handles.
        """
        ...


@always_inline
def _steal_one_handle[H: _ReclaimableHandle](mut handle: H, mut queue: ReclaimQueue):
    var raw = handle._steal_raw()
    if H._drop_raw(raw):
        queue._push[H](raw)


def _steal_inline_sum[S: SumView, depth: Int = 0](mut value: S, mut queue: ReclaimQueue):
    """Steal reclaimable handles from the active case and any sibling fields of an inline `SumView`."""
    comptime if depth >= 8:
        return
    comptime sf = _subject_field_of[S, S.Cases.Subject]()
    comptime if sf >= 0:
        ref subject = rebind[S.Cases.Subject](reflect[S].field_ref[sf](value))
        var tag = S.Cases.tag(subject)
        comptime for i in range(S.Cases.count):
            comptime if _field_has_reclaimable[S.Cases.Case[i], depth + 1]():
                if tag == i:
                    _steal_field_any[S.Cases.Case[i], depth + 1](S.Cases.get[i](subject), queue)
                    break
    comptime if reflect[S].is_struct() and not _is_std_opaque[S]():
        comptime Fs = reflect[S].field_types()
        comptime for f in range(reflect[S].field_count()):
            comptime if f != sf:
                _steal_field_any[Fs[f], depth + 1](reflect[S].field_ref[f](value), queue)


def _steal_field_any[T: AnyType, depth: Int = 0](mut field: T, mut queue: ReclaimQueue):
    """Detach any reclaimable handle(s) held in a single field of type `T` (recursing up to depth 8)."""
    comptime if depth >= 8 or not _field_has_reclaimable[T, depth]():
        return
    comptime if conforms_to(T, _ReclaimableHandle):
        comptime H = downcast[T, _ReclaimableHandle]
        _steal_one_handle[H](rebind[H](field), queue)
    elif conforms_to(T, Reclaimable):
        rebind[downcast[T, Reclaimable]](field).reclaim_children(queue)
    elif conforms_to(T, SumView):
        _steal_inline_sum[downcast[T, SumView], depth](rebind[downcast[T, SumView]](field), queue)
    elif conforms_to(T, Iterable):
        comptime It = downcast[T, Iterable]
        comptime Elem = It.IteratorType[ImmUntrackedOrigin].Element
        comptime if conforms_to(Elem, _ReclaimableHandle):
            comptime H = downcast[Elem, _ReclaimableHandle]
            comptime if T == List[H]:
                ref items = rebind[List[H]](field)
                while items:
                    var raw = items.pop()._into_raw()
                    if H._drop_raw(raw):
                        queue._push[H](raw)
            elif T == Optional[H]:
                ref opt = rebind[Optional[H]](field)
                if opt:
                    var raw = opt.take()._into_raw()
                    if H._drop_raw(raw):
                        queue._push[H](raw)
            elif _is_array_of[H, T]():
                comptime N = _array_len[H, T]()
                ref arr = rebind[Array[H, N]](field)
                for k in range(N):
                    _steal_one_handle[H](arr[k], queue)
        elif conforms_to(Elem, Value):
            comptime V = downcast[Elem, Value]
            comptime if T == List[V]:
                ref items = rebind[List[V]](field)
                for idx in range(len(items)):
                    _steal_field_any[V, depth + 1](items[idx], queue)
            elif T == Optional[V]:
                ref opt = rebind[Optional[V]](field)
                if opt:
                    _steal_field_any[V, depth + 1](opt.unsafe_value(), queue)
            elif _is_array_of[V, T]():
                comptime N = _array_len[V, T]()
                ref arr = rebind[Array[V, N]](field)
                for k in range(N):
                    _steal_field_any[V, depth + 1](arr[k], queue)
    elif reflect[T].is_struct() and not _is_std_opaque[T]():
        _steal_fields_any[T, depth + 1](field, queue)


def _steal_value[T: AnyType](mut value: T, mut queue: ReclaimQueue):
    """Detach handles from a handle, container, `Reclaimable`, inline `SumView`, or struct payload."""
    _steal_field_any[T, 0](value, queue)


def _steal_fields_any[C: AnyType, depth: Int = 0](mut value: C, mut queue: ReclaimQueue):
    """Move every reclaimable handle (same-sort or mutually recursive) out of `value`."""
    comptime if depth < 8 and reflect[C].is_struct() and not _is_std_opaque[C]():
        comptime Fs = reflect[C].field_types()
        comptime for f in range(reflect[C].field_count()):
            _steal_field_any[Fs[f], depth](reflect[C].field_ref[f](value), queue)


def _steal_fields[H: _ReclaimableHandle, C: AnyType](mut value: C, mut queue: ReclaimQueue):
    """Move every reclaimable handle out of `value` into `queue` (same-sort and mutually recursive)."""
    _steal_fields_any[C, 0](value, queue)


def _drain_worklist[H: _ReclaimableHandle](raw: Int):
    """Iteratively destroy a last-reference cell and every descendant whose release reaches zero."""
    var queue = ReclaimQueue(_internal=None)
    H._steal_cell(raw, queue)
    queue._drain()


def _sum_has_reclaimable[S: SumView, depth: Int = 0]() -> Bool:
    comptime if depth >= 8:
        return False
    comptime sf = _subject_field_of[S, S.Cases.Subject]()
    comptime if sf >= 0:
        comptime for i in range(S.Cases.count):
            comptime if _field_has_reclaimable[S.Cases.Case[i], depth + 1]():
                return True
    comptime if reflect[S].is_struct() and not _is_std_opaque[S]():
        comptime Fs = reflect[S].field_types()
        comptime for f in range(reflect[S].field_count()):
            comptime if f != sf:
                comptime if _field_has_reclaimable[Fs[f], depth + 1]():
                    return True
    return False


def _field_has_reclaimable[T: AnyType, depth: Int = 0]() -> Bool:
    """Whether a field of type `T` holds any reclaimable handle, container, `Reclaimable`, inline `SumView`, or wrapper struct."""
    comptime if depth >= 8:
        return False
    comptime if conforms_to(T, _ReclaimableHandle):
        return True
    elif conforms_to(T, Reclaimable):
        return True
    elif conforms_to(T, SumView):
        return _sum_has_reclaimable[downcast[T, SumView], depth]()
    elif conforms_to(T, Iterable):
        comptime if _is_non_owning_or_primitive[T]():
            return False
        comptime It = downcast[T, Iterable]
        comptime Elem = It.IteratorType[ImmUntrackedOrigin].Element
        comptime if conforms_to(Elem, Value):
            comptime V = downcast[Elem, Value]
            comptime if T == List[V] or T == Optional[V] or _is_array_of[V, T]():
                return _field_has_reclaimable[Elem, depth + 1]()
        return False
    elif reflect[T].is_struct() and not _is_std_opaque[T]():
        return _struct_has_reclaimable[T, depth + 1]()
    return False


def _struct_has_reclaimable[C: AnyType, depth: Int = 0]() -> Bool:
    """Whether struct `C` has any direct or nested reclaimable handle, container, `Reclaimable`, or inline `SumView` field."""
    comptime if depth >= 8 or not reflect[C].is_struct() or _is_std_opaque[C]():
        return False
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime if _field_has_reclaimable[Fs[f], depth]():
            return True
    return False


def _target_needs_reclaimable[H: Value, T: Value]() -> Bool:
    """Whether `T` is a custom `SumView` without inline `Cases.Subject` or `Reclaimable` whose cases hold handles."""
    comptime if conforms_to(T, Reclaimable):
        return False
    comptime if conforms_to(T, SumView):
        comptime S = downcast[T, SumView]
        comptime if _subject_field_of[S, S.Cases.Subject]() < 0:
            comptime for i in range(S.Cases.count):
                comptime if _has_case_children[H, S.Cases.Case[i]]() or _field_has_reclaimable[S.Cases.Case[i]]():
                    return True
    return False


def _target_has_children[H: Value, T: Value]() -> Bool:
    """Whether `T` can contain reclaimable children directly, via `Reclaimable`, via inline `SumView`, or via nested structs/containers."""
    return _has_child_fields[H, T]() or _field_has_reclaimable[T]()


def _steal_target[H: _ReclaimableHandle, T: Value](mut value: T, mut queue: ReclaimQueue):
    """Steal reclaimable children from `value` via `Reclaimable`, inline `SumView`, containers, or struct fields."""
    _steal_field_any[T, 0](value, queue)
