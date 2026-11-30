"""Shared child-shape classification, atomic reference counting, and iterative worklist release.

This private module is the single owner of:
- Structural child-field classification (`_shape_of[Child, T]`, `_has_child_fields[Child, C]`).
- Atomic 32-bit reference counting (`_retain_count`, `_release_count`).
- Reflection-based iterative steal-and-drop-ref worklist destruction
  (`_ReclaimableHandle`, `_steal_fields`, `_steal_target`, `_drain_worklist`),
  shared by `Node`, `Indirect`, and `Owned`.
"""
from std.atomic import Atomic, Ordering, fence
from std.builtin.rebind import downcast
from std.os import abort
from fp._internal.native_collections import _unsafe_pop
from fp.adt.protocols import SumView, Value, _subject_field_of

comptime _FIELD = 0
comptime _ONE = 1
comptime _MANY = 2
comptime _MAYBE = 3

comptime _MAX_COUNT = Int(UInt32.MAX)
"""The most shared handles one value can have."""


def _shape_of[Child: Value, T: AnyType]() -> Int:
    """How a stored field of type `T` holds structural children of handle type `Child`."""
    comptime if T == Child:
        return _ONE
    elif T == List[Child]:
        return _MANY
    elif T == Optional[Child]:
        return _MAYBE
    return _FIELD


def _has_child_fields[Child: Value, C: AnyType]() -> Bool:
    """Whether `C` directly contains any `Child`, `List[Child]`, or `Optional[Child]` field."""
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime if _shape_of[Child, Fs[f]]() != _FIELD:
            return True
    return False


@always_inline
def _retain_count(count: Pointer[Atomic[UInt32], MutUntrackedOrigin]):
    """Increment an atomic reference count, aborting on 32-bit overflow."""
    if count[].fetch_add[ordering=Ordering.RELAXED](1) == UInt32(_MAX_COUNT):
        abort("fp.adt: more than 4,294,967,295 handles to one value")


@always_inline
def _release_count(count: Pointer[Atomic[UInt32], MutUntrackedOrigin]) -> Bool:
    """Drop one reference; True when it was the last, so the caller owns the cell.

    A count of one seen by the holder of a reference cannot change: no other
    handle exists to copy it. The ACQUIRE load (or fence) orders every earlier
    release of the value before its destruction.
    """
    if count[].load[ordering=Ordering.ACQUIRE]() == 1:
        return True
    if count[].fetch_sub[ordering=Ordering.RELEASE](1) != 1:
        return False
    fence[ordering=Ordering.ACQUIRE]()
    return True


trait _ReclaimableHandle(Movable, Deinitable):
    """A refcounted handle whose last-owner destruction participates in iterative worklist release."""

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
    def _steal_cell(raw: Int, mut pending: List[Int]):
        """Steal children from the last-reference cell `raw`, destroy its payload, and free it."""
        ...


def _steal_fields[H: _ReclaimableHandle, C: AnyType](mut value: C, mut pending: List[Int]):
    """Move every `H` child out of `value`, releasing each once and queueing last-reference children."""
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime shape = _shape_of[H, Fs[f]]()
        comptime if shape == _ONE:
            ref child = rebind[H](reflect[C].field_ref[f](value))
            var raw = child._steal_raw()
            if H._drop_raw(raw):
                pending.append(raw)
        elif shape == _MANY:
            ref children = rebind[List[H]](reflect[C].field_ref[f](value))
            while children:
                var raw = _unsafe_pop(children)._into_raw()
                if H._drop_raw(raw):
                    pending.append(raw)
        elif shape == _MAYBE:
            ref child = rebind[Optional[H]](reflect[C].field_ref[f](value))
            if child:
                var raw = child.take()._into_raw()
                if H._drop_raw(raw):
                    pending.append(raw)


def _drain_worklist[H: _ReclaimableHandle](raw: Int):
    """Iteratively destroy a last-reference cell and every descendant whose release reaches zero."""
    var pending = List[Int]()
    H._steal_cell(raw, pending)
    while pending:
        H._steal_cell(_unsafe_pop(pending), pending)


def _target_has_children[H: Value, T: Value]() -> Bool:
    """Whether `T` can contain `H` children directly or via a unique inline `SumView.Cases.Subject`."""
    comptime if _has_child_fields[H, T]():
        return True
    comptime if conforms_to(T, SumView):
        comptime S = downcast[T, SumView]
        comptime if _subject_field_of[S, S.Cases.Subject]() >= 0:
            comptime for i in range(S.Cases.count):
                comptime if _has_child_fields[H, S.Cases.Case[i]]():
                    return True
    return False


def _steal_target[H: _ReclaimableHandle, T: Value](mut value: T, mut pending: List[Int]):
    """Steal `H` children from `value` (via unique inline `SumView` and/or direct struct fields)."""
    comptime if conforms_to(T, SumView):
        comptime S = downcast[T, SumView]
        comptime sf = _subject_field_of[S, S.Cases.Subject]()
        comptime if sf >= 0:
            var tag = rebind[S](value).tag()
            ref subject = rebind[S.Cases.Subject](reflect[T].field_ref[sf](value))
            comptime for i in range(S.Cases.count):
                if tag == i:
                    _steal_fields[H](S.Cases.get[i](subject), pending)
                    break
    comptime if _has_child_fields[H, T]():
        _steal_fields[H](value, pending)
