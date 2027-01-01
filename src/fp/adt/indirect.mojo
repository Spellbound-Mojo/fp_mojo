"""Recognizable recursive handles (`Indirect[T]` and `Owned[T]`) with iterative teardown.

Both handles implement `ChildHandle` with immutable origin-preserving `deref`
and delegate reflection-based iterative worklist destruction to
`fp.adt.reclaim`:

- `Indirect[T]`: shared atomic-refcounted owning handle (`Identifiable`,
  `ImplicitlyCopyable`).
- `Owned[T]`: uniquely-owned move-only handle with zero reference-count
  overhead (single pointer, no header, `deref_mut()`, `take()`).
"""
from std.atomic import Atomic, Ordering
from std.sys.info import size_of
from fp.adt._alloc import _alloc_aligned, _dealloc_aligned
from fp.adt.protocols import ChildHandle, Identifiable, MutChildHandle, OwnedChildHandle, Value, _StrictTreeHint
from fp.adt.reclaim import (
    ReclaimQueue,
    _ReclaimableHandle,
    _admit_handle_target,
    _drain_worklist,
    _release_count,
    _retain_count,
    _steal_target,
    _target_has_children,
)


struct _IndirectCell[T: Value](Movable):
    """Single allocation storing an atomic reference count and the target value."""

    var count: Atomic[UInt32]
    var value: Self.T

    def __init__(out self, var value: Self.T):
        self.count = Atomic[UInt32](1)
        self.value = value^


@always_inline
def _indirect_count[T: Value](ptr: Int) -> Pointer[Atomic[UInt32], MutUntrackedOrigin]:
    var cell = Pointer[_IndirectCell[T], MutUntrackedOrigin](unsafe_from_address=ptr)
    return Pointer(to=cell[].count).unsafe_origin_cast[MutUntrackedOrigin]()


struct Indirect[T: Value](
    ChildHandle,
    Identifiable,
    _ReclaimableHandle,
    ImplicitlyCopyable,
    Movable,
):
    """A recognizable shared owning handle to a recursive value with iterative teardown.

    `Indirect[T]` stores `T` behind a single atomic-refcounted allocation and
    implements `ChildHandle` and `Identifiable`. Its `deref` method binds the
    returned reference to an immutable borrow origin so a mutable `Indirect`
    binding cannot mutate its shared target.

    When `T` contains `Indirect[T]`, `List[Indirect[T]]`, `Optional[Indirect[T]]`,
    `Array[Indirect[T], N]`, mutually-recursive handles, inline `SumView`s, or
    `Reclaimable` types—either directly on a recursive struct or inside the
    unique inline `Cases.Subject` of a `SumView`—`__deinit__` steals child
    handles via compile-time reflection and releases last-reference descendants
    in a loop, so deep chains and repeated-child DAGs tear down in constant
    native stack space without allocating a work list when children remain
    shared elsewhere. Because child handles are detached before `T`'s destructor
    runs, a custom `__deinit__` on `T` or its constructors must not inspect or
    copy those stolen recursive child fields.

    Examples:
        ```mojo
        var shared = Indirect(Leaf(5))
        var second = shared.copy()
        assert_equal(second.deref().label, 5)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        T: The stored target value type.
    """

    comptime Target = Self.T
    """The stored target value type."""
    var _ptr: Int

    def __init__(out self, var value: Self.T):
        """Allocate a new shared cell storing `value`.

        Args:
            value: The target value, moved into shared storage.
        """
        comptime assert _admit_handle_target[Self, Self.T, "Indirect"]()
        var cell = _alloc_aligned[_IndirectCell[Self.T]](1)
        cell.unsafe_write(_IndirectCell[Self.T](value^))
        self._ptr = Int(cell)

    def __init__(out self, *, copy: Self):
        """Share the underlying allocation in constant time.

        Args:
            copy: The handle to share.
        """
        debug_assert[assert_mode="safe"](copy._ptr != 0, "Indirect: cannot copy a handle detached during iterative teardown")
        _retain_count(_indirect_count[Self.T](copy._ptr))
        self._ptr = copy._ptr

    def __deinit__(deinit self):
        """Release this handle; stolen `Indirect[T]` descendants are freed iteratively."""
        if self._ptr == 0:
            return
        if not _release_count(_indirect_count[Self.T](self._ptr)):
            return
        comptime if not _target_has_children[Self, Self.T]():
            var cell = Pointer[_IndirectCell[Self.T], MutUntrackedOrigin](unsafe_from_address=self._ptr)
            cell.unsafe_deinit_pointee()
            _dealloc_aligned[_IndirectCell[Self.T]](cell, 1)
            return
        _drain_worklist[Self](self._ptr)

    @always_inline
    def _steal_raw(mut self) -> Int:
        var ptr = self._ptr
        self._ptr = 0
        return ptr

    @always_inline
    def _into_raw(deinit self) -> Int:
        return self._ptr

    @staticmethod
    @always_inline
    def _drop_raw(raw: Int) -> Bool:
        if raw == 0:
            return False
        return _release_count(_indirect_count[Self.T](raw))

    @staticmethod
    def _steal_cell(raw: Int, mut queue: ReclaimQueue):
        var cell = Pointer[_IndirectCell[Self.T], MutUntrackedOrigin](unsafe_from_address=raw)
        _steal_target[Self](cell[].value, queue)
        cell.unsafe_deinit_pointee()
        _dealloc_aligned[_IndirectCell[Self.T]](cell, 1)

    @always_inline
    def deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow the stored target immutably with the handle's borrow origin.

        Parameters:
            o: The immutable origin of the borrow.

        Returns:
            An immutable reference to the target value.
        """
        debug_assert[assert_mode="safe"](self._ptr != 0, "Indirect.deref: handle was detached during iterative teardown")
        var cell = Pointer[_IndirectCell[Self.T], MutUntrackedOrigin](unsafe_from_address=self._ptr)
        return Pointer(to=cell[].value).as_imm().unsafe_origin_cast[o]()[]

    @always_inline
    def identity(self) -> Int:
        """Return the stable address of the shared allocation while alive.

        Returns:
            The allocation address of the cell.
        """
        return self._ptr

    @always_inline
    def shared(self) -> Bool:
        """Report whether another handle currently shares this allocation.

        Returns:
            True when the atomic reference count exceeds one.
        """
        debug_assert[assert_mode="safe"](self._ptr != 0, "Indirect.shared: handle was detached during iterative teardown")
        return _indirect_count[Self.T](self._ptr)[].load[ordering=Ordering.relaxed]() > 1

    @always_inline
    def __is__(self, other: Self) -> Bool:
        """Whether both handles refer to the same shared allocation."""
        return self._ptr == other._ptr


struct _OwnedZeroBox[T: Value](Movable):
    """Non-zero-sized box for zero-sized targets stored behind `Owned[T]`."""

    var _pad: UInt8
    var value: Self.T

    def __init__(out self, var value: Self.T):
        self._pad = UInt8(0)
        self.value = value^


struct Owned[T: Value](
    ChildHandle,
    MutChildHandle,
    OwnedChildHandle,
    _ReclaimableHandle,
    _StrictTreeHint,
    Movable,
):
    """A uniquely-owned, move-only recursive handle with iterative teardown and zero refcount overhead.

    `Owned[T]` allocates `T` directly on the heap with no reference-count
    header, conforms to `ChildHandle` with immutable origin-preserving `deref`,
    and supports consuming extraction with `take()`.

    When `T` contains `Owned[T]`, `List[Owned[T]]`, `Optional[Owned[T]]`,
    `Array[Owned[T], N]`, mutually-recursive handles, inline `SumView`s, or
    `Reclaimable` types—either directly on a recursive struct or inside the
    unique inline `Cases.Subject` of a `SumView`—`__deinit__` steals child
    handles via compile-time reflection and frees descendants in a loop in
    constant native stack space with zero atomic operations. Because child
    handles are detached before `T`'s destructor runs, a custom `__deinit__` on
    `T` or its constructors must not inspect or take those stolen recursive
    child fields.

    Examples:
        ```mojo
        var unique = Owned(Leaf(7))
        assert_equal(unique.deref().label, 7)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        T: The stored target value type.
    """

    comptime Target = Self.T
    """The stored target value type."""
    var _ptr: Int

    def __init__(out self, var value: Self.T):
        """Allocate storage on the heap and move `value` into it.

        Args:
            value: The target value, moved into unique heap storage.
        """
        comptime assert _admit_handle_target[Self, Self.T, "Owned"]()
        comptime if size_of[Self.T]() > 0:
            var cell = _alloc_aligned[Self.T](1)
            cell.unsafe_write(value^)
            self._ptr = Int(cell)
        else:
            var cell = _alloc_aligned[_OwnedZeroBox[Self.T]](1)
            cell.unsafe_write(_OwnedZeroBox[Self.T](value^))
            self._ptr = Int(cell)

    def __deinit__(deinit self):
        """Destroy the owned value; `Owned[T]` descendants are freed iteratively."""
        if self._ptr == 0:
            return
        comptime if not _target_has_children[Self, Self.T]():
            comptime if size_of[Self.T]() > 0:
                var cell = Pointer[Self.T, MutUntrackedOrigin](unsafe_from_address=self._ptr)
                cell.unsafe_deinit_pointee()
                _dealloc_aligned[Self.T](cell, 1)
            else:
                var cell = Pointer[_OwnedZeroBox[Self.T], MutUntrackedOrigin](unsafe_from_address=self._ptr)
                cell.unsafe_deinit_pointee()
                _dealloc_aligned[_OwnedZeroBox[Self.T]](cell, 1)
            return
        _drain_worklist[Self](self._ptr)

    @always_inline
    def _steal_raw(mut self) -> Int:
        var ptr = self._ptr
        self._ptr = 0
        return ptr

    @always_inline
    def _into_raw(deinit self) -> Int:
        return self._ptr

    @staticmethod
    @always_inline
    def _drop_raw(raw: Int) -> Bool:
        return raw != 0

    @staticmethod
    def _steal_cell(raw: Int, mut queue: ReclaimQueue):
        comptime if size_of[Self.T]() > 0:
            var cell = Pointer[Self.T, MutUntrackedOrigin](unsafe_from_address=raw)
            _steal_target[Self](cell[], queue)
            cell.unsafe_deinit_pointee()
            _dealloc_aligned[Self.T](cell, 1)
        else:
            var cell = Pointer[_OwnedZeroBox[Self.T], MutUntrackedOrigin](unsafe_from_address=raw)
            _steal_target[Self](cell[].value, queue)
            cell.unsafe_deinit_pointee()
            _dealloc_aligned[_OwnedZeroBox[Self.T]](cell, 1)

    @always_inline
    def _may_share(self) -> Bool:
        return False

    @always_inline
    def _value_ptr(self) -> Pointer[Self.T, MutUntrackedOrigin]:
        comptime if size_of[Self.T]() > 0:
            return Pointer[Self.T, MutUntrackedOrigin](unsafe_from_address=self._ptr)
        else:
            var cell = Pointer[_OwnedZeroBox[Self.T], MutUntrackedOrigin](unsafe_from_address=self._ptr)
            return Pointer(to=cell[].value).unsafe_origin_cast[MutUntrackedOrigin]()

    @always_inline
    def deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow the stored target immutably with the handle's borrow origin.

        Parameters:
            o: The immutable origin of the borrow.

        Returns:
            An immutable reference to the target value.
        """
        debug_assert[assert_mode="safe"](self._ptr != 0, "Owned.deref: handle was detached during iterative teardown")
        return self._value_ptr().as_imm().unsafe_origin_cast[o]()[]

    @always_inline
    def deref_mut[o: MutOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow the uniquely-owned stored target mutably.

        Unlike `deref` (which keeps an immutable `ImmOrigin` for `ChildHandle`),
        `deref_mut` requires a mutable binding on `Owned` and exposes mutable
        access safe under unique ownership.

        Parameters:
            o: The mutable origin of the handle borrow.

        Returns:
            A mutable reference to the target value.
        """
        debug_assert[assert_mode="safe"](self._ptr != 0, "Owned.deref_mut: handle was detached during iterative teardown")
        return self._value_ptr().unsafe_origin_cast[o]()[]

    def take(deinit self) -> Self.T:
        """Consume this handle, move out the stored value, and free the allocation.

        Returns:
            The stored value, moved out.
        """
        debug_assert[assert_mode="safe"](self._ptr != 0, "Owned.take: handle was detached during iterative teardown")
        comptime if size_of[Self.T]() > 0:
            var cell = Pointer[Self.T, MutUntrackedOrigin](unsafe_from_address=self._ptr)
            var value = cell.unsafe_take_pointee()
            _dealloc_aligned[Self.T](cell, 1)
            return value^
        else:
            var cell = Pointer[_OwnedZeroBox[Self.T], MutUntrackedOrigin](unsafe_from_address=self._ptr)
            var value = Pointer(to=cell[].value).unsafe_take_pointee()
            _dealloc_aligned[_OwnedZeroBox[Self.T]](cell, 1)
            return value^

    @always_inline
    def take_target(deinit self) -> Self.Target:
        """Consume this handle and move out its target value, implementing `OwnedChildHandle`.

        Returns:
            The stored value, moved out.
        """
        return self^.take()

    @always_inline
    def _detach_target(mut self) -> Self.Target:
        debug_assert[assert_mode="safe"](self._ptr != 0, "Owned._detach_target: handle already detached")
        var ptr = self._ptr
        self._ptr = 0
        comptime if size_of[Self.T]() > 0:
            var cell = Pointer[Self.T, MutUntrackedOrigin](unsafe_from_address=ptr)
            var value = cell.unsafe_take_pointee()
            _dealloc_aligned[Self.T](cell, 1)
            return value^
        else:
            var cell = Pointer[_OwnedZeroBox[Self.T], MutUntrackedOrigin](unsafe_from_address=ptr)
            var value = Pointer(to=cell[].value).unsafe_take_pointee()
            _dealloc_aligned[_OwnedZeroBox[Self.T]](cell, 1)
            return value^
