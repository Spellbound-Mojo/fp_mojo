"""Compact shared `Node[F]` and inline `Choice[F]` algebraic data representations."""
from std.atomic import Atomic, Ordering
from std.builtin.rebind import rebind_var
from std.memory.alloc import unsafe_alloc
from std.os import abort
from std.sys.info import align_of
from fp.adt.protocols import (
    CaseList,
    Cases,
    ChildHandle,
    Data,
    Identifiable,
    InductiveUnion,
    LayeredInductive,
    SumView,
    Value,
)
from fp.adt._reclaim import (
    _FIELD,
    _MANY,
    _MAYBE,
    _ONE,
    _ReclaimableHandle,
    _drain_worklist,
    _release_count,
    _retain_count,
    _shape_of,
    _steal_fields,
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
                    + " uses R; a recursive field has type R, List[R] or Optional[R]")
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


def _free_cell[F: Data](bits: Int):
    """Destroy the constructor in `bits`' cell and free the last-reference cell."""
    comptime S = F.Layer[Node[F]]
    var tag = _tag_of[F](bits)
    var address = _address_of(bits)
    comptime for i in range(S.count):
        if tag == i:
            comptime if _tags_in_handle[F]():
                var cell = Pointer[_CellOf[S.Case[i]], MutUntrackedOrigin](unsafe_from_address=address)
                cell.unsafe_deinit_pointee()
                cell.unsafe_free()
            else:
                var cell = Pointer[_TaggedCellOf[S.Case[i]], MutUntrackedOrigin](unsafe_from_address=address)
                cell.unsafe_deinit_pointee()
                cell.unsafe_free()
            return


trait _NodeType:
    """Implemented by `Node` alone, so generic code can recognize a value of a data type."""

    comptime Of: Data


struct Node[F: Data](
    LayeredInductive,
    ChildHandle,
    Identifiable,
    _ReclaimableHandle,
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
            var cell = unsafe_alloc[_CellOf[Stored]](1, alignment=max(_CELL_ALIGN, align_of[_CellOf[Stored]]()))
            cell.unsafe_write(_CellOf[Stored](hw, rebind_var[Stored](value^)))
            self._bits = Int(cell) | i
        else:
            var cell = unsafe_alloc[_TaggedCellOf[Stored]](1, alignment=max(_CELL_ALIGN, align_of[_TaggedCellOf[Stored]]()))
            cell.unsafe_write(_TaggedCellOf[Stored](hw, i, rebind_var[Stored](value^)))
            self._bits = Int(cell)

    def __init__(out self, *, copy: Self):
        """Share `copy`."""
        _retain_count(Pointer(to=copy._header()[].count).unsafe_origin_cast[MutUntrackedOrigin]())
        self._bits = copy._bits

    def __deinit__(deinit self):
        """Release the value; stolen child references are released in a loop."""
        if self._bits == 0:
            return
        if not _drop_reference(self._header()):
            return
        comptime if _recursive_field[Self.F]() == "":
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
    def _steal_cell(raw: Int, mut pending: List[Int]):
        comptime S = Self.F.Layer[Node[Self.F]]
        var tag = _tag_of[Self.F](raw)
        var address = _address_of(raw)
        comptime for i in range(S.count):
            if tag == i:
                comptime if _tags_in_handle[Self.F]():
                    var cell = Pointer[_CellOf[S.Case[i]], MutUntrackedOrigin](unsafe_from_address=address)
                    _steal_fields[Self](cell[].value, pending)
                    cell.unsafe_deinit_pointee()
                    cell.unsafe_free()
                else:
                    var cell = Pointer[_TaggedCellOf[S.Case[i]], MutUntrackedOrigin](unsafe_from_address=address)
                    _steal_fields[Self](cell[].value, pending)
                    cell.unsafe_deinit_pointee()
                    cell.unsafe_free()
                return

    @always_inline
    def _header(self) -> Pointer[_Header, MutUntrackedOrigin]:
        return _header_at(self._bits)

    @always_inline
    def _tag(self) -> Int:
        """The index of the constructor the value holds."""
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
