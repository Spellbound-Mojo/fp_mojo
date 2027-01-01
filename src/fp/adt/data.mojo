"""Compact shared `Node[F]`, uniquely-owned `OwnedNode[F]`, and inline `Choice[F]` algebraic data representations."""
from std.atomic import Atomic, Ordering
from std.builtin.rebind import downcast, rebind_var
from std.memory import MaybeUninit
from std.os import abort
from std.sys.info import align_of, size_of
from fp.adt._alloc import _alloc_aligned, _dealloc_aligned
from fp.adt._stack import _SMALL_STACK_DEFAULT, _SmallStack, _small_inline_cap
from fp.adt.protocols import (
    CaseList,
    Cases,
    ChildHandle,
    ConsumableInductive,
    Data,
    Identifiable,
    InductiveUnion,
    LayeredInductive,
    MutChildHandle,
    MutInductiveUnion,
    OwnedChildHandle,
    SumView,
    Value,
    _StrictTreeHint,
)
from fp.adt.reclaim import (
    ReclaimQueue,
    _FIELD,
    _FIXED,
    _MANY,
    _MAYBE,
    _ONE,
    _ReclaimableHandle,
    _admit_case_fields,
    _array_len,
    _drain_worklist,
    _release_count,
    _retain_count,
    _shape_of,
    _steal_fields,
    _struct_has_reclaimable,
)


# ----------------------------------------------------------------- shapes

def _shape[F: Data, T: AnyType]() -> Int:
    """How a stored field of type `T` holds `Node[F]` children."""
    return _shape_of[Node[F], T]()


struct _Probe(Movable):
    """A stand-in for `R` that no user field can mention."""
    pass


def _index[S: CaseList, C: AnyType]() -> Int:
    comptime for i in range(S.count):
        comptime if S.Case[i] == C:
            return i
    return -1


def _admit_data[F: Data]() -> Bool:
    """A declaration's rules: distinct constructor names; `R` only in recursive positions."""
    comptime Stored = F.Layer[Node[F]]
    comptime Probe = F.Layer[_Probe]
    comptime assert Stored.count == Probe.count, "Data: the layer must list the same constructors for every R"
    comptime for i in range(Stored.count):
        comptime C = Stored.Case[i]
        comptime assert reflect[C].is_struct(), "Data: constructor " + reflect[C].name() + " must be a struct"
        comptime for k in range(i):
            comptime assert reflect[Stored.Case[k]].base_name() != reflect[C].base_name(), (
                "Data: two constructors are named " + reflect[C].base_name())
        comptime In = reflect[C].field_types()
        comptime Out = reflect[Probe.Case[i]].field_types()
        comptime for f in range(reflect[C].field_count()):
            comptime if In[f] != Out[f]:
                comptime assert _shape[F, In[f]]() != _FIELD, (
                    "Data: field " + String(reflect[C].field_names()[f]) + " of " + reflect[C].base_name()
                    + " uses R; a recursive field has type R, List[R], Optional[R] or Array[R, N]")
            else:
                comptime assert _shape[F, In[f]]() == _FIELD, (
                    "Data: field " + String(reflect[C].field_names()[f]) + " of " + reflect[C].base_name()
                    + " names Node[" + reflect[F].base_name() + "] directly; use the layer parameter R instead")
                comptime assert _shape_of[OwnedNode[F], In[f]]() == _FIELD, (
                    "Data: field " + String(reflect[C].field_names()[f]) + " of " + reflect[C].base_name()
                    + " names OwnedNode[" + reflect[F].base_name() + "] directly; use the layer parameter R instead")
        comptime assert _admit_case_fields[Node[F], C, "Data"]()
        comptime assert _admit_case_fields[OwnedNode[F], F.Layer[OwnedNode[F]].Case[i], "Data"]()
    return True


comptime _MAY_SHARE_BIT = UInt32(1) << 31
"""Bit 31 of `_Header.height`: conservatively set whenever any internal descendant may be shared."""
comptime _HEIGHT_MASK = _MAY_SHARE_BIT - 1
"""Bits 0..30 of `_Header.height`: up to 2,147,483,647 levels."""
comptime _MAX_HEIGHT = Int(_HEIGHT_MASK)


@always_inline
def _accumulate_child[F: Data](child: Node[F], mut best: Int, mut may_share: Bool):
    """Read height and sharing status from one child's 8-byte header in a single word load."""
    var hdr = child._header()
    var hw = hdr[].height
    var h = Int(hw & _HEIGHT_MASK)
    if h > best:
        best = h
    if (hw & _MAY_SHARE_BIT) != 0 or hdr[].count.load[ordering=Ordering.relaxed]() > 1:
        may_share = True


def _header_word[F: Data, C: AnyType](value: C) -> UInt32:
    """Encode `(height, may_share)` for a new `Node[F]` holding `value`.

    Because `Node[F]` is immutable and acyclic, any node reachable via two
    distinct paths from a root has a lowest common ancestor whose construction
    observed either `count > 1` on a direct child or `_MAY_SHARE_BIT` on a
    child. Consequently `_MAY_SHARE_BIT == 0` guarantees the subgraph is a
    strict tree with zero internal sharing.
    """
    var best = 0
    var may_share = False
    comptime Fs = reflect[C].field_types()
    comptime for f in range(reflect[C].field_count()):
        comptime shape = _shape[F, Fs[f]]()
        comptime if shape == _ONE:
            _accumulate_child[F](rebind[Node[F]](reflect[C].field_ref[f](value)), best, may_share)
        elif shape == _MANY:
            for item in rebind[List[Node[F]]](reflect[C].field_ref[f](value)):
                _accumulate_child[F](item, best, may_share)
        elif shape == _MAYBE:
            ref item = rebind[Optional[Node[F]]](reflect[C].field_ref[f](value))
            if item:
                _accumulate_child[F](item.unsafe_value(), best, may_share)
        elif shape == _FIXED:
            comptime N = _array_len[Node[F], Fs[f]]()
            ref items = rebind[Array[Node[F], N]](reflect[C].field_ref[f](value))
            for k in range(N):
                _accumulate_child[F](items[k], best, may_share)
    if best >= _MAX_HEIGHT:
        abort("Node: a value may be at most 2,147,483,647 levels high")
    return UInt32(best + 1) | (_MAY_SHARE_BIT if may_share else UInt32(0))


# ----------------------------------------------------------------- cells
#
# A Node is one allocation, its cell: a header with a 32-bit reference count and
# a 32-bit height, then the one constructor it holds, sized to that constructor
# rather than to the largest. The handle is the cell's address. Cells are
# 16-byte aligned, so for a data type of at most 16 constructors the handle's
# low 4 bits hold the constructor's index and dispatch reads no memory; a wider
# type keeps the index in the cell after the header (`_TaggedCellOf`).

comptime _TAG_BITS = 4
"""The low handle bits that hold the constructor's index."""
comptime _TAG_MASK = (1 << _TAG_BITS) - 1
comptime _CELL_ALIGN = 1 << _TAG_BITS


struct _Header(Movable):
    """The start of every cell: the reference count and the encoded (height, may_share) word."""

    var count: Atomic[UInt32]
    var height: UInt32

    def __init__(out self, height_word: UInt32):
        self.count = Atomic[UInt32](1)
        self.height = height_word


struct _CellOf[C: Value](Movable):
    """One value's cell: the header, then the one constructor it holds."""

    var header: _Header
    var value: Self.C

    def __init__(out self, height_word: UInt32, var value: Self.C):
        self.header = _Header(height_word)
        self.value = value^


struct _TaggedHeader(Movable):
    """The header of a cell of a data type with more than 16 constructors."""

    var header: _Header
    var tag: Int

    def __init__(out self, height_word: UInt32, tag: Int):
        self.header = _Header(height_word)
        self.tag = tag


struct _TaggedCellOf[C: Value](Movable):
    """A cell that records its constructor's index after the header."""

    var head: _TaggedHeader
    var value: Self.C

    def __init__(out self, height_word: UInt32, tag: Int, var value: Self.C):
        self.head = _TaggedHeader(height_word, tag)
        self.value = value^


def _tags_in_handle[F: Data]() -> Bool:
    """Whether the handle's low bits can name every constructor of `F`."""
    return F.Layer[Node[F]].count <= _TAG_MASK + 1


@always_inline
def _drop_reference(header: Pointer[_Header, MutUntrackedOrigin]) -> Bool:
    """Drop one reference on a `Node` cell header."""
    return _release_count(Pointer(to=header[].count).unsafe_origin_cast[MutUntrackedOrigin]())


@always_inline
def _header_at(bits: Int) -> Pointer[_Header, MutUntrackedOrigin]:
    return Pointer[_Header, MutUntrackedOrigin](unsafe_from_address=_address_of(bits))


@always_inline
def _tag_of[F: Data](bits: Int) -> Int:
    comptime if _tags_in_handle[F]():
        return bits & _TAG_MASK
    return Pointer[_TaggedHeader, MutUntrackedOrigin](unsafe_from_address=_address_of(bits))[].tag


@always_inline
def _address_of(bits: Int) -> Int:
    return bits & ~_TAG_MASK


def _layer_has_reclaimable[S: CaseList]() -> Bool:
    comptime for i in range(S.count):
        comptime if _struct_has_reclaimable[S.Case[i]]():
            return True
    return False


def _free_cell[F: Data](bits: Int):
    """Destroy the constructor in `bits`' cell and free the last-reference cell."""
    comptime S = F.Layer[Node[F]]
    var tag = _tag_of[F](bits)
    var address = _address_of(bits)
    comptime for i in range(S.count):
        if tag == i:
            comptime if _tags_in_handle[F]():
                comptime Cell = _CellOf[S.Case[i]]
                comptime A = max(_CELL_ALIGN, align_of[Cell]())
                var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                cell.unsafe_deinit_pointee()
                _dealloc_aligned[Cell, A](cell, 1)
            else:
                comptime Cell = _TaggedCellOf[S.Case[i]]
                comptime A = max(_CELL_ALIGN, align_of[Cell]())
                var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                cell.unsafe_deinit_pointee()
                _dealloc_aligned[Cell, A](cell, 1)
            return


trait _NodeType:
    """Implemented by `Node` alone, so generic code can recognize a value of a data type."""

    comptime Of: Data


struct Node[F: Data](
    LayeredInductive,
    ChildHandle,
    Identifiable,
    _ReclaimableHandle,
    _StrictTreeHint,
    ImplicitlyCopyable,
    Movable,
    _NodeType,
):
    """An immutable value of data type `F`: one constructor whose recursive fields hold Nodes.

    A Node can only refer to Nodes that already exist and cannot change after
    construction, so a Node and everything it reaches form a finite acyclic
    graph. Copying a Node shares it in constant time. Each Node stores its
    height, the longest path to a leaf, and is released in a loop, so values of
    any depth can be built and dropped.

    A value is one allocation holding an atomic reference count, its height and
    its one constructor. At most 4,294,967,295 handles may refer to one value,
    and a value may be at most 2,147,483,647 levels high; exceeding either aborts.
    Because recursive child handles are detached before a constructor's
    destructor runs during iterative release, a custom `__deinit__` on a
    constructor must not inspect or copy its recursive `Node` child fields.

    Examples:
        ```mojo
        var tree = Node[Tree](Branch(Node[Tree](Leaf(5)), Node[Tree](Leaf(7))))
        var leaves = Leaves(0)
        borrowed_visit(tree, leaves)
        assert_equal(leaves.count, 2)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        F: The data type.
    """

    comptime Layer = Self.F.Layer[Node[Self.F]]
    """The stored constructors, with recursive fields holding Nodes."""
    comptime Cases = Self.F.Layer[Node[Self.F]]
    """The stored constructors, implementing `SumView`."""
    comptime Child = Node[Self.F]
    """The structural child handle type, implementing `InductiveUnion`."""
    comptime Target = Node[Self.F]
    """The target value type, implementing `ChildHandle`."""
    comptime Of: Data = Self.F
    """The data type."""
    var _bits: Int
    """The cell's address, with the constructor's index in the low bits when they can hold it."""

    @implicit
    def __init__[C: Value](out self, var value: C):
        """Store one constructor; its recursive fields hold existing Nodes.

        Parameters:
            C: The constructor, with recursive fields of type `Node[F]`.

        Args:
            value: The constructor value, moved in.
        """
        comptime assert _admit_data[Self.F]()
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, (
            "Node: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
            + " with Node children")
        comptime Stored = Self.Layer.Case[i]
        var hw = _header_word[Self.F](value)
        comptime if _tags_in_handle[Self.F]():
            comptime Cell = _CellOf[Stored]
            comptime A = max(_CELL_ALIGN, align_of[Cell]())
            var cell = _alloc_aligned[Cell, A](1)
            cell.unsafe_write(Cell(hw, rebind_var[Stored](value^)))
            self._bits = Int(cell) | i
        else:
            comptime Cell = _TaggedCellOf[Stored]
            comptime A = max(_CELL_ALIGN, align_of[Cell]())
            var cell = _alloc_aligned[Cell, A](1)
            cell.unsafe_write(Cell(hw, i, rebind_var[Stored](value^)))
            self._bits = Int(cell)

    def __init__(out self, *, copy: Self):
        """Share `copy`."""
        debug_assert[assert_mode="safe"](copy._bits != 0, "Node: cannot copy a handle detached during iterative teardown")
        _retain_count(Pointer(to=copy._header()[].count).unsafe_origin_cast[MutUntrackedOrigin]())
        self._bits = copy._bits

    def __deinit__(deinit self):
        """Release the value; stolen child references are released in a loop."""
        if self._bits == 0:
            return
        if not _drop_reference(self._header()):
            return
        comptime if _recursive_field[Self.F]() == "" and not _layer_has_reclaimable[Self.Layer]():
            _free_cell[Self.F](self._bits)
            return
        _drain_worklist[Self](self._bits)

    @always_inline
    def _steal_raw(mut self) -> Int:
        var bits = self._bits
        self._bits = 0
        return bits

    @always_inline
    def _into_raw(deinit self) -> Int:
        """Consume a handle without releasing its reference."""
        return self._bits

    @staticmethod
    @always_inline
    def _drop_raw(raw: Int) -> Bool:
        if raw == 0:
            return False
        return _drop_reference(_header_at(raw))

    @staticmethod
    def _steal_cell(raw: Int, mut queue: ReclaimQueue):
        comptime S = Self.F.Layer[Node[Self.F]]
        var tag = _tag_of[Self.F](raw)
        var address = _address_of(raw)
        comptime for i in range(S.count):
            if tag == i:
                comptime if _tags_in_handle[Self.F]():
                    comptime Cell = _CellOf[S.Case[i]]
                    comptime A = max(_CELL_ALIGN, align_of[Cell]())
                    var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                    _steal_fields[Self](cell[].value, queue)
                    cell.unsafe_deinit_pointee()
                    _dealloc_aligned[Cell, A](cell, 1)
                else:
                    comptime Cell = _TaggedCellOf[S.Case[i]]
                    comptime A = max(_CELL_ALIGN, align_of[Cell]())
                    var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                    _steal_fields[Self](cell[].value, queue)
                    cell.unsafe_deinit_pointee()
                    _dealloc_aligned[Cell, A](cell, 1)
                return

    @always_inline
    def _header(self) -> Pointer[_Header, MutUntrackedOrigin]:
        return _header_at(self._bits)

    @always_inline
    def _tag(self) -> Int:
        """The index of the constructor the value holds."""
        debug_assert[assert_mode="safe"](self._bits != 0, "Node: handle was detached during iterative teardown")
        return _tag_of[Self.F](self._bits)

    @always_inline
    def _address(self) -> Int:
        """The cell's address: the value's identity."""
        return _address_of(self._bits)

    @always_inline
    def _height(self) -> Int:
        return Int(self._header()[].height & _HEIGHT_MASK)

    @always_inline
    def _may_share(self) -> Bool:
        """Whether any internal descendant may be shared (False proves strict tree)."""
        return (self._header()[].height & _MAY_SHARE_BIT) != 0

    @always_inline
    def _raw_bits(self) -> Int:
        """Borrowed raw handle bits without modifying reference counts."""
        return self._bits

    @staticmethod
    @always_inline
    def _borrow_raw(ref raw: Int) -> ref[raw] Self:
        """View a borrowed raw handle word as a `Node[F]` without touching reference counts."""
        return Pointer(to=raw).unsafe_bitcast[Self]()[]

    @always_inline
    def _shared(self) -> Bool:
        """Whether another handle refers to the value too."""
        return self._header()[].count.load[ordering=Ordering.relaxed]() > 1

    @always_inline
    def tag(self) -> Int:
        """Return the declaration-order index of the active constructor.

        Returns:
            The zero-based constructor index.
        """
        return self._tag()

    @always_inline
    def _get_unchecked[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        comptime if _tags_in_handle[Self.F]():
            var cell = Pointer[_CellOf[Self.Cases.Case[i]], MutUntrackedOrigin](unsafe_from_address=self._address())
            return Pointer(to=cell[].value).as_imm().unsafe_origin_cast[o]()[]
        else:
            var cell = Pointer[_TaggedCellOf[Self.Cases.Case[i]], MutUntrackedOrigin](unsafe_from_address=self._address())
            return Pointer(to=cell[].value).as_imm().unsafe_origin_cast[o]()[]

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        """Borrow stored constructor `i` immutably; the value must hold constructor `i`.

        Parameters:
            o: The immutable origin of the borrow.
            i: The constructor's declaration-order index.

        Returns:
            An immutable reference to the stored constructor.
        """
        debug_assert[assert_mode="safe"](self._tag() == i, "Node.get: wrong constructor")
        return self._get_unchecked[i]()

    @always_inline
    def deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow this `Node` immutably, implementing `ChildHandle`.

        Parameters:
            o: The immutable origin of the borrow.

        Returns:
            An immutable reference to `self`.
        """
        debug_assert[assert_mode="safe"](self._bits != 0, "Node.deref: handle was detached during iterative teardown")
        return self

    @always_inline
    def identity(self) -> Int:
        """Return the cell address identifying this allocation while live.

        Returns:
            The stable allocation address.
        """
        return self._address()

    @always_inline
    def shared(self) -> Bool:
        """Report whether another handle currently shares this allocation.

        Returns:
            True when the reference count exceeds one.
        """
        debug_assert[assert_mode="safe"](self._bits != 0, "Node.shared: handle was detached during iterative teardown")
        return self._shared()

    @always_inline
    def _get[i: Int](self) -> ref[self] Self.Layer.Case[i]:
        """The stored constructor `i`; the value must hold it."""
        return self._get_unchecked[i]()

    def isa[C: AnyType](self) -> Bool:
        """Whether the value is constructor `C` (with Node children).

        Parameters:
            C: A constructor of `F`.

        Returns:
            True when the value holds `C`.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Node.isa: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return self._tag() == i

    def __getitem_param__[C: AnyType](self) -> ref[self] C:
        """The constructor the value holds, which must be `C`.

        Parameters:
            C: A constructor of `F`, with Node children.

        Returns:
            A reference to the stored constructor.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Node: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        debug_assert[assert_mode="safe"](self._tag() == i, "Node: wrong constructor")
        return rebind[C](self._get[i]())

    def __eq__[C: Equatable & Value](self, other: C) -> Bool:
        """Whether the value is constructor `C` and equal to `other`.

        Parameters:
            C: An `Equatable` constructor of `F`.

        Args:
            other: The constructor value to compare with.

        Returns:
            True when the constructor matches and its value equals `other`.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Node: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return self._tag() == i and rebind[C](self._get[i]()) == other

    def __is__(self, other: Self) -> Bool:
        """Whether both are the same shared value."""
        return self._address() == other._address()


# ----------------------------------------------------------------- uniquely-owned recursive nodes

struct _OwnedZeroCell[C: Value](Movable):
    """Non-zero-sized cell wrapper for zero-sized constructors in `OwnedNode`."""

    var _pad: UInt8
    var value: Self.C

    def __init__(out self, var value: Self.C):
        self._pad = UInt8(0)
        self.value = value^


struct _OwnedTaggedCellOf[C: Value](Movable):
    """Cell for `OwnedNode` when the data type has more than 16 constructors."""

    var tag: Int
    var value: Self.C

    def __init__(out self, tag: Int, var value: Self.C):
        self.tag = tag
        self.value = value^


def _owned_tags_in_handle[F: Data]() -> Bool:
    return F.Layer[OwnedNode[F]].count <= _TAG_MASK + 1


@always_inline
def _owned_tag_of[F: Data](bits: Int) -> Int:
    comptime if _owned_tags_in_handle[F]():
        return bits & _TAG_MASK
    return Pointer[Int, MutUntrackedOrigin](unsafe_from_address=_address_of(bits))[]


def _free_owned_cell[F: Data](bits: Int):
    """Destroy the constructor in `bits`' cell and free the uniquely-owned cell."""
    comptime S = F.Layer[OwnedNode[F]]
    var tag = _owned_tag_of[F](bits)
    var address = _address_of(bits)
    comptime for i in range(S.count):
        if tag == i:
            comptime C = S.Case[i]
            comptime if _owned_tags_in_handle[F]():
                comptime if size_of[C]() > 0:
                    comptime A = max(_CELL_ALIGN, align_of[C]())
                    var cell = Pointer[C, MutUntrackedOrigin](unsafe_from_address=address)
                    cell.unsafe_deinit_pointee()
                    _dealloc_aligned[C, A](cell, 1)
                else:
                    comptime Cell = _OwnedZeroCell[C]
                    comptime A = max(_CELL_ALIGN, align_of[Cell]())
                    var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                    cell.unsafe_deinit_pointee()
                    _dealloc_aligned[Cell, A](cell, 1)
            else:
                comptime Cell = _OwnedTaggedCellOf[C]
                comptime A = max(_CELL_ALIGN, align_of[Cell]())
                var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                cell.unsafe_deinit_pointee()
                _dealloc_aligned[Cell, A](cell, 1)
            return


trait _OwnedNodeType:
    """Implemented by `OwnedNode` alone, for consuming `fp.rewrite` dispatch."""

    comptime Of: Data


struct OwnedNode[F: Data](
    LayeredInductive,
    MutInductiveUnion,
    ConsumableInductive,
    ChildHandle,
    MutChildHandle,
    OwnedChildHandle,
    _ReclaimableHandle,
    _StrictTreeHint,
    _OwnedNodeType,
    Movable,
):
    """A uniquely-owned, move-only recursive value of data type `F` with zero reference-count overhead.

    `OwnedNode[F]` mirrors `Node[F]`'s ergonomics for any `Data` declaration
    without atomic reference counting or sharing: each value is one 16-byte-aligned
    allocation sized strictly to its active constructor (with zero header bytes for
    data types of up to 16 constructors), and constructors convert implicitly.

    `OwnedNode[F]` conforms to `LayeredInductive`, `MutInductiveUnion`,
    `ConsumableInductive`, `ChildHandle`, `MutChildHandle`, and `OwnedChildHandle`,
    so it participates directly in `fp.match`, consuming `fp.rewrite`, `bottom_up_fold`,
    `consume_fold`, `mut_visit`, `mut_rewrite`, `structural_eq`, and `structural_hash`,
    with constant-stack iterative teardown.

    Examples:
        ```mojo
        var owned_tree = OwnedNode[Tree](Branch(OwnedNode[Tree](Leaf(5)), OwnedNode[Tree](Leaf(7))))
        assert_equal(bottom_up_fold(owned_tree, Size()), 3)
        ```

    See also:
        `docs/examples/graph_traversal.mojo`

    Parameters:
        F: The data type.
    """

    comptime Layer = Self.F.Layer[OwnedNode[Self.F]]
    """The stored constructors, with recursive fields holding `OwnedNode`s."""
    comptime Cases = Self.F.Layer[OwnedNode[Self.F]]
    """The stored constructors, implementing `SumView`."""
    comptime Child = OwnedNode[Self.F]
    """The structural child handle type, implementing `InductiveUnion`."""
    comptime Target = OwnedNode[Self.F]
    """The target value type, implementing `ChildHandle`."""
    comptime Of: Data = Self.F
    """The data type."""
    var _bits: Int
    """The cell's address, with the constructor's index in the low bits when they can hold it."""

    @implicit
    def __init__[C: Value](out self, var value: C):
        """Store one constructor in uniquely-owned heap storage.

        Parameters:
            C: A constructor of `F` with `OwnedNode[F]` children.

        Args:
            value: The constructor value, moved in.
        """
        comptime assert _admit_data[Self.F]()
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, (
            "OwnedNode: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
            + " with OwnedNode children"
        )
        comptime Stored = Self.Layer.Case[i]
        comptime if _owned_tags_in_handle[Self.F]():
            comptime if size_of[Stored]() > 0:
                comptime A = max(_CELL_ALIGN, align_of[Stored]())
                var cell = _alloc_aligned[Stored, A](1)
                cell.unsafe_write(rebind_var[Stored](value^))
                self._bits = Int(cell) | i
            else:
                comptime Cell = _OwnedZeroCell[Stored]
                comptime A = max(_CELL_ALIGN, align_of[Cell]())
                var cell = _alloc_aligned[Cell, A](1)
                cell.unsafe_write(Cell(rebind_var[Stored](value^)))
                self._bits = Int(cell) | i
        else:
            comptime Cell = _OwnedTaggedCellOf[Stored]
            comptime A = max(_CELL_ALIGN, align_of[Cell]())
            var cell = _alloc_aligned[Cell, A](1)
            cell.unsafe_write(Cell(i, rebind_var[Stored](value^)))
            self._bits = Int(cell)

    def __deinit__(deinit self):
        """Destroy the uniquely-owned value; descendants are freed iteratively with zero atomics."""
        if self._bits == 0:
            return
        comptime if _recursive_field[Self.F]() == "" and not _layer_has_reclaimable[Self.Layer]():
            _free_owned_cell[Self.F](self._bits)
            return
        _drain_worklist[Self](self._bits)

    @always_inline
    def _steal_raw(mut self) -> Int:
        var bits = self._bits
        self._bits = 0
        return bits

    @always_inline
    def _into_raw(deinit self) -> Int:
        return self._bits

    @staticmethod
    @always_inline
    def _drop_raw(raw: Int) -> Bool:
        return raw != 0

    @staticmethod
    def _steal_cell(raw: Int, mut queue: ReclaimQueue):
        comptime S = Self.F.Layer[OwnedNode[Self.F]]
        var tag = _owned_tag_of[Self.F](raw)
        var address = _address_of(raw)
        comptime for i in range(S.count):
            if tag == i:
                comptime C = S.Case[i]
                comptime if _owned_tags_in_handle[Self.F]():
                    comptime if size_of[C]() > 0:
                        comptime A = max(_CELL_ALIGN, align_of[C]())
                        var cell = Pointer[C, MutUntrackedOrigin](unsafe_from_address=address)
                        _steal_fields[Self](cell[], queue)
                        cell.unsafe_deinit_pointee()
                        _dealloc_aligned[C, A](cell, 1)
                    else:
                        comptime Cell = _OwnedZeroCell[C]
                        comptime A = max(_CELL_ALIGN, align_of[Cell]())
                        var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                        _steal_fields[Self](cell[].value, queue)
                        cell.unsafe_deinit_pointee()
                        _dealloc_aligned[Cell, A](cell, 1)
                else:
                    comptime Cell = _OwnedTaggedCellOf[C]
                    comptime A = max(_CELL_ALIGN, align_of[Cell]())
                    var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                    _steal_fields[Self](cell[].value, queue)
                    cell.unsafe_deinit_pointee()
                    _dealloc_aligned[Cell, A](cell, 1)
                return

    @always_inline
    def _tag(self) -> Int:
        debug_assert[assert_mode="safe"](self._bits != 0, "OwnedNode: handle was detached during teardown or consume_fold")
        return _owned_tag_of[Self.F](self._bits)

    @always_inline
    def _address(self) -> Int:
        return _address_of(self._bits)

    @always_inline
    def _may_share(self) -> Bool:
        return False

    @always_inline
    def tag(self) -> Int:
        """Return the declaration-order index of the active constructor.

        Returns:
            The zero-based constructor index.
        """
        return self._tag()

    @always_inline
    def _ptr_of[i: Int](self) -> Pointer[Self.Cases.Case[i], MutUntrackedOrigin]:
        comptime C = Self.Cases.Case[i]
        comptime if _owned_tags_in_handle[Self.F]():
            comptime if size_of[C]() > 0:
                return Pointer[C, MutUntrackedOrigin](unsafe_from_address=self._address())
            else:
                var cell = Pointer[_OwnedZeroCell[C], MutUntrackedOrigin](unsafe_from_address=self._address())
                return Pointer(to=cell[].value).unsafe_origin_cast[MutUntrackedOrigin]()
        else:
            var cell = Pointer[_OwnedTaggedCellOf[C], MutUntrackedOrigin](unsafe_from_address=self._address())
            return Pointer(to=cell[].value).unsafe_origin_cast[MutUntrackedOrigin]()

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        """Borrow stored constructor `i` immutably; the value must hold constructor `i`.

        Parameters:
            o: The immutable origin of the borrow.
            i: The constructor's declaration-order index.

        Returns:
            An immutable reference to the stored constructor.
        """
        debug_assert[assert_mode="safe"](self._tag() == i, "OwnedNode.get: wrong constructor")
        return self._ptr_of[i]().as_imm().unsafe_origin_cast[o]()[]

    @always_inline
    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        """Borrow stored constructor `i` mutably; the value must hold constructor `i`.

        Parameters:
            o: The mutable origin of the borrow.
            i: The constructor's declaration-order index.

        Returns:
            A mutable reference to the stored constructor.
        """
        debug_assert[assert_mode="safe"](self._tag() == i, "OwnedNode.get_mut: wrong constructor")
        return self._ptr_of[i]().unsafe_origin_cast[o]()[]

    def take_case[i: Int](deinit self) -> Self.Cases.Case[i]:
        """Consume this `OwnedNode`, move out constructor `i`, and free its cell.

        Parameters:
            i: The constructor's declaration-order index.

        Returns:
            The stored constructor, moved out.
        """
        debug_assert[assert_mode="safe"](self._tag() == i, "OwnedNode.take_case: wrong constructor")
        comptime C = Self.Cases.Case[i]
        var address = self._address()
        comptime if _owned_tags_in_handle[Self.F]():
            comptime if size_of[C]() > 0:
                comptime A = max(_CELL_ALIGN, align_of[C]())
                var cell = Pointer[C, MutUntrackedOrigin](unsafe_from_address=address)
                var value = cell.unsafe_take_pointee()
                _dealloc_aligned[C, A](cell, 1)
                return value^
            else:
                comptime Cell = _OwnedZeroCell[C]
                comptime A = max(_CELL_ALIGN, align_of[Cell]())
                var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
                var value = Pointer(to=cell[].value).unsafe_take_pointee()
                _dealloc_aligned[Cell, A](cell, 1)
                return value^
        else:
            comptime Cell = _OwnedTaggedCellOf[C]
            comptime A = max(_CELL_ALIGN, align_of[Cell]())
            var cell = Pointer[Cell, MutUntrackedOrigin](unsafe_from_address=address)
            var value = Pointer(to=cell[].value).unsafe_take_pointee()
            _dealloc_aligned[Cell, A](cell, 1)
            return value^

    @always_inline
    def deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow this `OwnedNode` immutably, implementing `ChildHandle`.

        Parameters:
            o: The immutable origin of the borrow.

        Returns:
            An immutable reference to `self`.
        """
        debug_assert[assert_mode="safe"](self._bits != 0, "OwnedNode.deref: handle was detached")
        return self

    @always_inline
    def deref_mut[o: MutOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow this `OwnedNode` mutably, implementing `MutChildHandle`.

        Parameters:
            o: The mutable origin of the handle borrow.

        Returns:
            A mutable reference to `self`.
        """
        debug_assert[assert_mode="safe"](self._bits != 0, "OwnedNode.deref_mut: handle was detached")
        return self

    @always_inline
    def __init__(out self, *, _raw_bits: Int):
        self._bits = _raw_bits

    @always_inline
    def take_target(deinit self) -> Self.Target:
        """Move this `OwnedNode` out, implementing `OwnedChildHandle`.

        Returns:
            This `OwnedNode`, moved out.
        """
        return self^

    @always_inline
    def _detach_target(mut self) -> Self.Target:
        debug_assert[assert_mode="safe"](self._bits != 0, "OwnedNode._detach_target: handle already detached")
        var bits = self._bits
        self._bits = 0
        return Self(_raw_bits=bits)

    def isa[C: AnyType](self) -> Bool:
        """Whether the value is constructor `C` (with `OwnedNode` children).

        Parameters:
            C: A constructor of `F`.

        Returns:
            True when the value holds `C`.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "OwnedNode.isa: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return self._tag() == i

    def __getitem_param__[C: AnyType](self) -> ref[self] C:
        """The constructor the value holds, which must be `C`.

        Parameters:
            C: A constructor of `F`, with `OwnedNode` children.

        Returns:
            An immutable reference to the stored constructor.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "OwnedNode: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        debug_assert[assert_mode="safe"](self._tag() == i, "OwnedNode: wrong constructor")
        return rebind[C](self.get[i]())

    def unwrap[C: Value](deinit self) -> C:
        """Consume the value and return its constructor, which must be `C`.

        Parameters:
            C: A constructor of `F`, with `OwnedNode` children.

        Returns:
            The stored constructor, moved out.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "OwnedNode.unwrap: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return rebind_var[C](self^.take_case[i]())

    def __eq__[C: Equatable & Value](self, other: C) -> Bool:
        """Whether the value is constructor `C` and equal to `other`.

        Parameters:
            C: An `Equatable` constructor of `F`.

        Args:
            other: The constructor value to compare with.

        Returns:
            True when the constructor matches and its value equals `other`.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "OwnedNode: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return self._tag() == i and rebind[C](self.get[i]()) == other


# ----------------------------------------------------------------- inline values

def _recursive_field[F: Data]() -> String:
    """The first recursive field of `F`'s constructors, for a diagnostic; empty when there is none."""
    comptime Stored = F.Layer[Node[F]]
    comptime Probe = F.Layer[_Probe]
    comptime for i in range(Stored.count):
        comptime C = Stored.Case[i]
        comptime In = reflect[C].field_types()
        comptime Out = reflect[Probe.Case[i]].field_types()
        comptime for f in range(reflect[C].field_count()):
            comptime if In[f] != Out[f]:
                return String(reflect[C].field_names()[f]) + " of " + reflect[C].base_name()
    return ""


def _admit_choice[F: Data]() -> Bool:
    """A declaration's rules, and no recursive field: a value stored in place holds no children."""
    comptime assert _admit_data[F]()
    comptime field = _recursive_field[F]()
    comptime assert field == "", (
        "Choice: field " + field + " is recursive; a value of a recursive data type is a Node")
    return True


trait _ChoiceType:
    """A value that holds one constructor of a non-recursive `Data` type in place.

    Conforming types (`Choice`, `Result`) also implement `SumView` for
    active-constructor inspection.
    """

    comptime Of: Data


struct Choice[F: Data](
    SumView,
    _ChoiceType,
    Movable,
    Copyable where conforms_to(F.Layer[Node[F]].Subject, Copyable),
    ImplicitlyCopyable where conforms_to(F.Layer[Node[F]].Subject, ImplicitlyCopyable),
):
    """A value of a non-recursive data type `F`, stored in place: one of its constructors.

    Unlike a `Node`, a Choice is owned, not shared: copying it copies the
    constructor, and moving it moves it. It needs no allocation, and its
    constructors need not be copyable; it is `Copyable`, or `ImplicitlyCopyable`,
    when all of them are. A constructor converts to a Choice implicitly.

    Examples:
        ```mojo
        struct Shape(Data):
            comptime Layer[R: Value] = Cases[Circle, Rect, Dot]


        comptime S = Choice[Shape]
        ```

    See also:
        `docs/examples/shapes.mojo`

    Parameters:
        F: The data type; none of its fields is recursive.
    """

    comptime Layer = Self.F.Layer[Node[Self.F]]
    """The constructors."""
    comptime Cases = Self.F.Layer[Node[Self.F]]
    """The constructors, implementing `SumView`."""
    comptime Of: Data = Self.F
    """The data type."""
    var _value: Self.Layer.Subject

    @implicit
    def __init__[C: Value](out self, var value: C):
        """Store one constructor.

        Parameters:
            C: A constructor of `F`.

        Args:
            value: The constructor value, moved in.
        """
        comptime assert _admit_choice[Self.F]()
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Choice: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        self._value = Self.Layer.make[i](rebind_var[Self.Layer.Case[i]](value^))

    @always_inline
    def tag(self) -> Int:
        """Return the declaration-order index of the active constructor.

        Returns:
            The zero-based constructor index.
        """
        return Self.Cases.tag(self._value)

    @always_inline
    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        """Borrow constructor `i` immutably; the value must hold constructor `i`.

        Parameters:
            o: The immutable origin of the borrow.
            i: The constructor's declaration-order index.

        Returns:
            An immutable reference to the stored constructor.
        """
        return Self.Cases.project[i](self)

    def isa[C: AnyType](self) -> Bool:
        """Whether the value is constructor `C`.

        Parameters:
            C: A constructor of `F`.

        Returns:
            True when the value holds `C`.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Choice.isa: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return Self.Layer.is_case[i](self._value)

    def __getitem_param__[C: AnyType](ref self) -> ref[origin_of(self._value)._get_owned_interior["value"]] C:
        """The constructor the value holds, which must be `C`.

        Parameters:
            C: A constructor of `F`.

        Returns:
            A reference to the stored constructor.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Choice: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        debug_assert[assert_mode="safe"](Self.Layer.is_case[i](self._value), "Choice: wrong constructor")
        return rebind[C](Self.Layer.get[i](self._value))

    def unwrap[C: Value](deinit self) -> C:
        """Consume the value and return its constructor, which must be `C`.

        Parameters:
            C: A constructor of `F`.

        Returns:
            The stored constructor, moved out.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Choice: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return rebind_var[C](Self.Layer.take[i](self._value^))

    def __eq__[C: Equatable & Value](self, other: C) -> Bool:
        """Whether the value is constructor `C` and equal to `other`.

        Parameters:
            C: An `Equatable` constructor of `F`.

        Args:
            other: The constructor value to compare with.

        Returns:
            True when the constructor matches and its value equals `other`.
        """
        comptime i = _index[Self.Layer, C]()
        comptime assert i >= 0, "Choice: " + reflect[C].name() + " is not a constructor of " + reflect[Self.F].name()
        return Self.Layer.is_case[i](self._value) and rebind[C](Self.Layer.get[i](self._value)) == other


# ----------------------------------------------------------------- OwnedNode <-> Node conversions

struct _OwnedNodeFrame[F: Data](Movable):
    var node: OwnedNode[Self.F]
    var sub: UInt32
    var ctor: UInt16
    var field: UInt16

    @always_inline
    def __init__(out self, var node: OwnedNode[Self.F], ctor: Int, field: Int, sub: Int):
        self.node = node^
        self.sub = UInt32(sub)
        self.ctor = UInt16(ctor)
        self.field = UInt16(field)

    @always_inline
    def into_node(deinit self) -> OwnedNode[Self.F]:
        return self.node^


@always_inline
def _detach_owned_node_child[F: Data, Stored: AnyType](
    mut payload: Stored, mut field: Int, mut sub: Int
) -> Optional[OwnedNode[F]]:
    comptime Fs = reflect[Stored].field_types()
    comptime count = reflect[Stored].field_count()
    comptime for f in range(count):
        comptime shape = _shape_of[OwnedNode[F], Fs[f]]()
        comptime if shape == _ONE:
            if field <= f:
                field = f + 1
                sub = 0
                return Optional(rebind[OwnedNode[F]](reflect[Stored].field_ref[f](payload))._detach_target())
        elif shape == _MANY:
            if field <= f:
                ref items = rebind[List[OwnedNode[F]]](reflect[Stored].field_ref[f](payload))
                if field < f:
                    field = f
                    sub = 0
                if sub < len(items):
                    var idx = sub
                    sub += 1
                    return Optional(items[idx]._detach_target())
                field = f + 1
                sub = 0
        elif shape == _MAYBE:
            if field <= f:
                field = f + 1
                sub = 0
                ref maybe = rebind[Optional[OwnedNode[F]]](reflect[Stored].field_ref[f](payload))
                if maybe:
                    return Optional(maybe.unsafe_value()._detach_target())
        elif shape == _FIXED:
            if field <= f:
                comptime N = _array_len[OwnedNode[F], Fs[f]]()
                ref fixed = rebind[Array[OwnedNode[F], N]](reflect[Stored].field_ref[f](payload))
                if field < f:
                    field = f
                    sub = 0
                if sub < N:
                    var idx = sub
                    sub += 1
                    return Optional(fixed[idx]._detach_target())
                field = f + 1
                sub = 0
    field = count
    sub = 0
    return None


@always_inline
def _freeze_build_case[F: Data, i: Int, val_cap: Int](
    var src_payload: F.Layer[OwnedNode[F]].Case[i], mut values: _SmallStack[Node[F], val_cap]
) -> Node[F]:
    comptime SrcCase = F.Layer[OwnedNode[F]].Case[i]
    comptime DstCase = F.Layer[Node[F]].Case[i]
    comptime SrcFs = reflect[SrcCase].field_types()
    comptime DstFs = reflect[DstCase].field_types()
    comptime fields = reflect[SrcCase].field_count()
    var raw_src = MaybeUninit[SrcCase](src_payload^)
    var src_mem = raw_src.unsafe_ptr().unsafe_bitcast[UInt8]()
    var dst_slot = MaybeUninit[DstCase]()
    var dst_mem = dst_slot.unsafe_ptr().unsafe_bitcast[UInt8]()
    comptime for fr in range(fields):
        comptime f = fields - 1 - fr
        comptime shape = _shape_of[OwnedNode[F], SrcFs[f]]()
        comptime SrcT = downcast[SrcFs[f], Movable]
        comptime DstT = downcast[DstFs[f], Movable]
        var src_ptr = src_mem.unsafe_offset(reflect[SrcCase].field_offset[index=f]()).unsafe_bitcast[SrcT]()
        var dst_ptr = dst_mem.unsafe_offset(reflect[DstCase].field_offset[index=f]()).unsafe_bitcast[DstT]()
        comptime if shape == _FIELD:
            dst_ptr.unsafe_write(rebind_var[DstT](src_ptr.unsafe_take_pointee()))
        elif shape == _ONE:
            src_ptr.unsafe_bitcast[OwnedNode[F]]().unsafe_deinit_pointee()
            dst_ptr.unsafe_write(rebind_var[DstT](values.pop()))
        elif shape == _MANY:
            var src_list = src_ptr.unsafe_bitcast[List[OwnedNode[F]]]()
            var count = len(src_list[])
            src_list.unsafe_deinit_pointee()
            var items = List[Node[F]](capacity=count)
            for _ in range(count):
                items.append(values.pop())
            items.reverse()
            dst_ptr.unsafe_write(rebind_var[DstT](items^))
        elif shape == _MAYBE:
            var src_opt = src_ptr.unsafe_bitcast[Optional[OwnedNode[F]]]()
            var present = Bool(src_opt[])
            src_opt.unsafe_deinit_pointee()
            var item = Optional[Node[F]]()
            if present:
                item = Optional(values.pop())
            dst_ptr.unsafe_write(rebind_var[DstT](item^))
        else:
            comptime N = _array_len[OwnedNode[F], SrcFs[f]]()
            src_ptr.unsafe_bitcast[Array[OwnedNode[F], N]]().unsafe_deinit_pointee()
            var fixed = Array[Node[F], N](uninitialized=True)
            var k = N
            while k > 0:
                k -= 1
                fixed.unsafe_ptr().unsafe_offset(k).unsafe_write(values.pop())
            dst_ptr.unsafe_write(rebind_var[DstT](fixed^))
    raw_src^.unsafe_forget()
    return Node[F](dst_slot^.unsafe_assume_init())


def freeze[F: Data](var root: OwnedNode[F]) -> Node[F]:
    """Consume a uniquely-owned `OwnedNode[F]` tree into an immutable shared `Node[F]` in constant stack space.

    Moves all constructor payloads (including move-only non-copyable fields)
    directly into shared `Node[F]` cells with zero payload copying. Use this to
    build or mutate a tree uniquely with zero atomic overhead, then freeze it
    into a shareable `Node[F]` for downstream passes.

    Parameters:
        F: The `Data` declaration.

    Args:
        root: The uniquely-owned tree, consumed.

    Returns:
        An immutable shared `Node[F]` with identical structure and moved payloads.
    """
    comptime assert _admit_data[F]()
    comptime S = F.Layer[OwnedNode[F]]
    comptime frame_cap = _small_inline_cap[_OwnedNodeFrame[F], _SMALL_STACK_DEFAULT]()
    comptime val_cap = _small_inline_cap[Node[F], _SMALL_STACK_DEFAULT]()
    var frames = _SmallStack[_OwnedNodeFrame[F], frame_cap]()
    var values = _SmallStack[Node[F], val_cap]()
    var current = Optional[OwnedNode[F]](root^)
    while True:
        while True:
            var node = current.take()
            var ctor = node.tag()
            var pushed = False
            var matched = False
            comptime for i in range(S.count):
                if ctor == i:
                    matched = True
                    var field = 0
                    var sub = 0
                    var first_child = _detach_owned_node_child[F, S.Case[i]](node.get_mut[i](), field, sub)
                    if first_child:
                        frames.push(_OwnedNodeFrame[F](node^, ctor, field, sub))
                        current = first_child^
                        pushed = True
                    else:
                        values.push(_freeze_build_case[F, i](node^.take_case[i](), values))
                    break
            if not matched:
                abort("freeze: invalid constructor tag")
            if not pushed:
                break
        while True:
            if not frames:
                return values.pop()
            ref top = frames.top()
            var ctor = Int(top.ctor)
            var field = Int(top.field)
            var sub = Int(top.sub)
            var descended = False
            var matched = False
            comptime for i in range(S.count):
                if ctor == i:
                    matched = True
                    var next_child = _detach_owned_node_child[F, S.Case[i]](top.node.get_mut[i](), field, sub)
                    if next_child:
                        top.field = UInt16(field)
                        top.sub = UInt32(sub)
                        current = next_child^
                        descended = True
                    else:
                        var node = frames.pop().into_node()
                        values.push(_freeze_build_case[F, i](node^.take_case[i](), values))
                    break
            if not matched:
                abort("freeze: invalid suspended frame tag")
            if descended:
                break


def _all_non_child_fields_copyable[F: Data]() -> Bool:
    comptime S = F.Layer[Node[F]]
    comptime for i in range(S.count):
        comptime C = S.Case[i]
        comptime Fs = reflect[C].field_types()
        comptime for f in range(reflect[C].field_count()):
            comptime if _shape[F, Fs[f]]() == _FIELD:
                comptime if not conforms_to(Fs[f], Copyable):
                    return False
    return True


struct _ToOwnedFrame[F: Data](Movable):
    var node: Pointer[Node[Self.F], ImmUntrackedOrigin]
    var sub: UInt32
    var ctor: UInt16
    var field: UInt16

    @always_inline
    def __init__(out self, node: Pointer[Node[Self.F], ImmUntrackedOrigin], ctor: Int, field: Int, sub: Int):
        self.node = node
        self.sub = UInt32(sub)
        self.ctor = UInt16(ctor)
        self.field = UInt16(field)


@always_inline
def _to_owned_next_child[F: Data, Stored: AnyType](
    ref payload: Stored, mut field: Int, mut sub: Int, mut out_node: Pointer[Node[F], ImmUntrackedOrigin]
) -> Bool:
    comptime Fs = reflect[Stored].field_types()
    comptime count = reflect[Stored].field_count()
    comptime for f in range(count):
        comptime shape = _shape[F, Fs[f]]()
        comptime if shape == _ONE:
            if field <= f:
                field = f + 1
                sub = 0
                out_node = Pointer(to=rebind[Node[F]](reflect[Stored].field_ref[f](payload))).as_imm().unsafe_origin_cast[
                    ImmUntrackedOrigin
                ]()
                return True
        elif shape == _MANY:
            if field <= f:
                ref items = rebind[List[Node[F]]](reflect[Stored].field_ref[f](payload))
                if field < f:
                    field = f
                    sub = 0
                if sub < len(items):
                    out_node = Pointer(to=items.unsafe_get(sub)).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                    sub += 1
                    return True
                field = f + 1
                sub = 0
        elif shape == _MAYBE:
            if field <= f:
                field = f + 1
                sub = 0
                ref maybe = rebind[Optional[Node[F]]](reflect[Stored].field_ref[f](payload))
                if maybe:
                    out_node = Pointer(to=maybe.unsafe_value()).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                    return True
        elif shape == _FIXED:
            if field <= f:
                comptime N = _array_len[Node[F], Fs[f]]()
                ref fixed = rebind[Array[Node[F], N]](reflect[Stored].field_ref[f](payload))
                if field < f:
                    field = f
                    sub = 0
                if sub < N:
                    out_node = Pointer(to=fixed[sub]).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
                    sub += 1
                    return True
                field = f + 1
                sub = 0
    field = count
    sub = 0
    return False


@always_inline
def _to_owned_build_case[F: Data, i: Int, val_cap: Int](
    ref stored: F.Layer[Node[F]].Case[i], mut values: _SmallStack[OwnedNode[F], val_cap]
) -> OwnedNode[F]:
    comptime SrcCase = F.Layer[Node[F]].Case[i]
    comptime DstCase = F.Layer[OwnedNode[F]].Case[i]
    comptime SrcFs = reflect[SrcCase].field_types()
    comptime DstFs = reflect[DstCase].field_types()
    comptime fields = reflect[SrcCase].field_count()
    var dst_slot = MaybeUninit[DstCase]()
    var dst_mem = dst_slot.unsafe_ptr().unsafe_bitcast[UInt8]()
    comptime for fr in range(fields):
        comptime f = fields - 1 - fr
        comptime shape = _shape[F, SrcFs[f]]()
        comptime DstT = downcast[DstFs[f], Movable]
        var dst_ptr = dst_mem.unsafe_offset(reflect[DstCase].field_offset[index=f]()).unsafe_bitcast[DstT]()
        comptime if shape == _FIELD:
            comptime CopyT = downcast[SrcFs[f], Copyable]
            dst_ptr.unsafe_write(rebind_var[DstT](rebind[CopyT](reflect[SrcCase].field_ref[f](stored)).copy()))
        elif shape == _ONE:
            dst_ptr.unsafe_write(rebind_var[DstT](values.pop()))
        elif shape == _MANY:
            var count = len(rebind[List[Node[F]]](reflect[SrcCase].field_ref[f](stored)))
            var items = List[OwnedNode[F]](capacity=count)
            for _ in range(count):
                items.append(values.pop())
            items.reverse()
            dst_ptr.unsafe_write(rebind_var[DstT](items^))
        elif shape == _MAYBE:
            var present = Bool(rebind[Optional[Node[F]]](reflect[SrcCase].field_ref[f](stored)))
            var item = Optional[OwnedNode[F]]()
            if present:
                item = Optional(values.pop())
            dst_ptr.unsafe_write(rebind_var[DstT](item^))
        else:
            comptime N = _array_len[Node[F], SrcFs[f]]()
            var fixed = Array[OwnedNode[F], N](uninitialized=True)
            var k = N
            while k > 0:
                k -= 1
                fixed.unsafe_ptr().unsafe_offset(k).unsafe_write(values.pop())
            dst_ptr.unsafe_write(rebind_var[DstT](fixed^))
    return OwnedNode[F](dst_slot^.unsafe_assume_init())


def to_owned[F: Data](root: Node[F]) -> OwnedNode[F]:
    """Unfold an immutable `Node[F]` into a uniquely-owned `OwnedNode[F]` tree in constant stack space.

    Requires every non-child field of `F` to conform to `Copyable`. Because
    `OwnedNode[F]` has unique ownership with no sharing, shared sub-DAGs in
    `root` are unfolded into independent owned subtrees.

    Parameters:
        F: The `Data` declaration whose non-child fields are `Copyable`.

    Args:
        root: The shared `Node[F]` to unfold, borrowed.

    Returns:
        A uniquely-owned `OwnedNode[F]` tree with the same structure and copied payloads.
    """
    comptime assert _admit_data[F]()
    comptime copy_ok = _all_non_child_fields_copyable[F]()
    comptime assert copy_ok, "to_owned: every non-child constructor field must conform to Copyable"
    comptime if copy_ok:
        comptime S = F.Layer[Node[F]]
        comptime frame_cap = _small_inline_cap[_ToOwnedFrame[F], _SMALL_STACK_DEFAULT]()
        comptime val_cap = _small_inline_cap[OwnedNode[F], _SMALL_STACK_DEFAULT]()
        var frames = _SmallStack[_ToOwnedFrame[F], frame_cap]()
        var values = _SmallStack[OwnedNode[F], val_cap]()
        var current = Pointer(to=root).as_imm().unsafe_origin_cast[ImmUntrackedOrigin]()
        var next_node = current
        while True:
            while True:
                var ctor = current[].tag()
                var pushed = False
                var matched = False
                comptime for i in range(S.count):
                    if ctor == i:
                        matched = True
                        ref payload = current[].get[i]()
                        var field = 0
                        var sub = 0
                        if _to_owned_next_child[F, S.Case[i]](payload, field, sub, next_node):
                            frames.push(_ToOwnedFrame[F](current, ctor, field, sub))
                            current = next_node
                            pushed = True
                        else:
                            values.push(_to_owned_build_case[F, i](payload, values))
                        break
                if not matched:
                    abort("to_owned: invalid constructor tag")
                if not pushed:
                    break
            while True:
                if not frames:
                    return values.pop()
                ref top = frames.top()
                var ctor = Int(top.ctor)
                var field = Int(top.field)
                var sub = Int(top.sub)
                var descended = False
                var matched = False
                comptime for i in range(S.count):
                    if ctor == i:
                        matched = True
                        ref payload = top.node[].get[i]()
                        if _to_owned_next_child[F, S.Case[i]](payload, field, sub, next_node):
                            top.field = UInt16(field)
                            top.sub = UInt32(sub)
                            current = next_node
                            descended = True
                        else:
                            frames.drop()
                            values.push(_to_owned_build_case[F, i](payload, values))
                        break
                if not matched:
                    abort("to_owned: invalid suspended frame tag")
                if descended:
                    break
    else:
        abort("to_owned: requirements not satisfied")
