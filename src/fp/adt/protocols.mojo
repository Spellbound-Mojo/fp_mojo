"""Core algebraic and inductive sum-type protocols.

These traits define pure structural contracts without prescribing storage
representation, reference counting, or copyability:

- `CaseList` and `Cases`: closed constructor lists backed by native `Variant`.
- `SumView`: active-constructor tag and immutable origin-preserving borrow.
- `ChildHandle`: recognizable recursive child pointer with immutable `deref`.
- `Identifiable`: optional stable allocation identity and sharing check.
- `InductiveUnion`: Tier 1 structural recursion contract (`SumView` + `Child: ChildHandle`),
  with no `Copyable` or `Data.Layer[R]` requirement.
- `Data` and `LayeredInductive`: Tier 2 one-layer constructor family `Layer[R]`
  for typed folded clauses and bottom-up rewriting.
"""
from std.os import abort
from std.sys.info import size_of
from std.utils import Variant

comptime Value = Movable & Deinitable
"""The bound for constructor fields and results: values that can be moved and destroyed."""


def _subject_field_of[Owner: AnyType, Subject: AnyType]() -> Int:
    """Index of the unique inline `Subject` field inside `Owner`: `-1` if absent, `-2` if ambiguous."""
    comptime if not reflect[Owner].is_struct():
        return -1
    var found = -1
    comptime Fs = reflect[Owner].field_types()
    comptime for f in range(reflect[Owner].field_count()):
        comptime if Fs[f] == Subject:
            if found >= 0:
                return -2
            found = f
    return found


trait CaseList:
    """The constructors of a data type in declaration order; implemented by `Cases`."""

    comptime Subject: Value
    """The stored value: one constructor at a time."""
    comptime count: Int
    """The number of constructors."""
    comptime Case[i: Int]: Value
    """The constructor at position `i`."""

    @staticmethod
    def is_case[i: Int](subject: Self.Subject) -> Bool:
        """Whether `subject` holds constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            subject: The stored value.

        Returns:
            True when `subject` holds constructor `i`.
        """
        ...

    @staticmethod
    def tag(subject: Self.Subject) -> Int:
        """Return the declaration-order index of the active constructor in `subject`.

        Args:
            subject: The stored value.

        Returns:
            The zero-based index of the active constructor.
        """
        ...

    @staticmethod
    def get[i: Int](ref subject: Self.Subject) -> ref[origin_of(subject)._get_owned_interior["value"]] Self.Case[i]:
        """The constructor `subject` holds; it must be constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            subject: The stored value.

        Returns:
            A reference to the stored constructor.
        """
        ...

    @staticmethod
    def borrow[o: ImmOrigin, //, i: Int](ref[o] subject: Self.Subject) -> ref[o] Self.Case[i]:
        """Borrow constructor `i` immutably with the subject's borrow origin.

        Parameters:
            o: The immutable origin of the borrow.
            i: The constructor's position.

        Args:
            subject: The stored value, borrowed immutably.

        Returns:
            An immutable reference to the stored constructor.
        """
        ...

    @staticmethod
    def project[T: AnyType, o: ImmOrigin, //, i: Int](ref[o] owner: T) -> ref[o] Self.Case[i]:
        """Borrow constructor `i` immutably from a struct `owner` that stores `Subject` inline.

        Parameters:
            T: The owning struct type storing a `Subject` field inline.
            o: The immutable origin of the `owner` borrow.
            i: The constructor's position.

        Args:
            owner: The owning struct, borrowed immutably.

        Returns:
            An immutable reference to constructor `i` bound to `o`.
        """
        ...

    @staticmethod
    def project_mut[T: AnyType, o: MutOrigin, //, i: Int](ref[o] owner: T) -> ref[o] Self.Case[i]:
        """Borrow constructor `i` mutably from a struct `owner` that stores `Subject` inline.

        Parameters:
            T: The owning struct type storing a `Subject` field inline.
            o: The mutable origin of the `owner` borrow.
            i: The constructor's position.

        Args:
            owner: The owning struct, borrowed mutably.

        Returns:
            A mutable reference to constructor `i` bound to `o`.
        """
        ...

    @staticmethod
    def project_payload[Owner: AnyType, C: AnyType, o: ImmOrigin, //, i: Int](
        ref[o] owner: Owner, ref[_] payload: C
    ) -> ref[o] Self.Case[i]:
        """Bind an immutable interior payload reference (such as a native `union` `case` arm) to `owner`'s origin.

        Parameters:
            Owner: The owning sum or native `union` type.
            C: The matched payload type (must equal `Case[i]`).
            o: The immutable origin of the `owner` borrow.
            i: The constructor's position.

        Args:
            owner: The owning value, borrowed immutably.
            payload: A reference to the matched payload residing inside `owner`.

        Returns:
            An immutable reference to constructor `i` bound to `o`.
        """
        ...

    @staticmethod
    def project_payload_mut[C: AnyType, p: MutOrigin, //, o: MutOrigin, i: Int](
        ref[p] payload: C
    ) -> ref[o] Self.Case[i]:
        """Bind a mutable interior payload reference (such as a native `union` `case` arm) to origin `o`.

        Parameters:
            C: The matched payload type (must equal `Case[i]`).
            p: The mutable origin of the interior `payload` borrow.
            o: The target mutable origin (e.g. `get_mut`'s `o`).
            i: The constructor's position.

        Args:
            payload: A mutable reference to the matched payload residing inside `owner`.

        Returns:
            A mutable reference to constructor `i` bound to `o`.
        """
        ...

    @staticmethod
    def make[i: Int](var value: Self.Case[i]) -> Self.Subject:
        """Store constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            value: The constructor, moved in.

        Returns:
            The stored value.
        """
        ...

    @staticmethod
    def take[i: Int](var subject: Self.Subject) -> Self.Case[i]:
        """Move out the constructor `subject` holds; it must be constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            subject: The stored value, consumed.

        Returns:
            The constructor, moved out.
        """
        ...


struct Cases[*Ts: Value](CaseList):
    """The constructors of a data type, in declaration order.

    Examples:
        ```mojo
        struct Expr(Data):
            comptime Layer[R: Value] = Cases[Num, Add[R], Mul[R], If[R, R]]
        ```

    See also:
        `docs/examples/expression.mojo`

    Parameters:
        Ts: The constructor structs; recursive fields use the layer's `R` or a `ChildHandle`.
    """

    comptime Subject = Variant[*Self.Ts]
    comptime count = Variant[*Self.Ts].Ts.length
    comptime Case[i: Int]: Value = Self.Ts[i]

    @staticmethod
    @always_inline
    def is_case[i: Int](subject: Self.Subject) -> Bool:
        """Whether `subject` holds constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            subject: The stored value.

        Returns:
            True when `subject` holds constructor `i`.
        """
        return subject.isa[Self.Case[i]]()

    @staticmethod
    @always_inline
    def tag(subject: Self.Subject) -> Int:
        """Return the declaration-order index of the active constructor in `subject`.

        Args:
            subject: The stored value.

        Returns:
            The zero-based index of the active constructor.
        """
        comptime if Self.count > 0:
            comptime for i in range(Self.count - 1):
                if subject.isa[Self.Case[i]]():
                    return i
            return Self.count - 1
        abort("Cases.tag: no active constructor")

    @staticmethod
    @always_inline
    def get[i: Int](ref subject: Self.Subject) -> ref[origin_of(subject)._get_owned_interior["value"]] Self.Case[i]:
        """The constructor `subject` holds; it must be constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            subject: The stored value.

        Returns:
            A reference to the stored constructor.
        """
        return subject.unsafe_get[Self.Case[i]]()

    @staticmethod
    @always_inline
    def borrow[o: ImmOrigin, //, i: Int](ref[o] subject: Self.Subject) -> ref[o] Self.Case[i]:
        """Borrow constructor `i` immutably with the subject's borrow origin.

        Parameters:
            o: The immutable origin of the borrow.
            i: The constructor's position.

        Args:
            subject: The stored value, borrowed immutably.

        Returns:
            An immutable reference to the stored constructor.
        """
        debug_assert[assert_mode="safe"](subject.isa[Self.Case[i]](), "Cases.borrow: wrong constructor")
        return Pointer(to=subject.unsafe_get[Self.Case[i]]()).as_imm().unsafe_origin_cast[o]()[]

    @staticmethod
    @always_inline
    def project[T: AnyType, o: ImmOrigin, //, i: Int](ref[o] owner: T) -> ref[o] Self.Case[i]:
        """Borrow constructor `i` immutably from a struct `owner` that stores `Subject` inline.

        Parameters:
            T: The owning struct type storing a `Subject` field inline.
            o: The immutable origin of the `owner` borrow.
            i: The constructor's position.

        Args:
            owner: The owning struct, borrowed immutably.

        Returns:
            An immutable reference to constructor `i` bound to `o`.
        """
        comptime f = _subject_field_of[T, Self.Subject]()
        comptime assert f != -1, "Cases.project: owner stores no inline Cases.Subject field"
        comptime assert f != -2, "Cases.project: owner stores more than one inline Cases.Subject field"
        comptime if f >= 0:
            ref subject = rebind[Self.Subject](reflect[T].field_ref[f](owner))
            debug_assert[assert_mode="safe"](subject.isa[Self.Case[i]](), "Cases.project: wrong constructor")
            return Pointer(to=subject.unsafe_get[Self.Case[i]]()).as_imm().unsafe_origin_cast[o]()[]
        else:
            abort("Cases.project: invalid inline Cases.Subject field")

    @staticmethod
    @always_inline
    def project_mut[T: AnyType, o: MutOrigin, //, i: Int](ref[o] owner: T) -> ref[o] Self.Case[i]:
        """Borrow constructor `i` mutably from a struct `owner` that stores `Subject` inline.

        Parameters:
            T: The owning struct type storing a `Subject` field inline.
            o: The mutable origin of the `owner` borrow.
            i: The constructor's position.

        Args:
            owner: The owning struct, borrowed mutably.

        Returns:
            A mutable reference to constructor `i` bound to `o`.
        """
        comptime f = _subject_field_of[T, Self.Subject]()
        comptime assert f != -1, "Cases.project_mut: owner stores no inline Cases.Subject field"
        comptime assert f != -2, "Cases.project_mut: owner stores more than one inline Cases.Subject field"
        comptime if f >= 0:
            ref subject = rebind[Self.Subject](reflect[T].field_ref[f](owner))
            debug_assert[assert_mode="safe"](subject.isa[Self.Case[i]](), "Cases.project_mut: wrong constructor")
            return Pointer(to=subject.unsafe_get[Self.Case[i]]()).unsafe_origin_cast[o]()[]
        else:
            abort("Cases.project_mut: invalid inline Cases.Subject field")

    @staticmethod
    @always_inline
    def project_payload[Owner: AnyType, C: AnyType, o: ImmOrigin, //, i: Int](
        ref[o] owner: Owner, ref[_] payload: C
    ) -> ref[o] Self.Case[i]:
        """Bind an immutable interior payload reference (such as a native `union` `case` arm) to `owner`'s origin.

        Eliminates manual pointer/origin casts when conforming a native Mojo
        `union` to `SumView` or `InductiveUnion`. Verifies `C == Case[i]` at
        compile time and asserts in debug mode that `payload` resides inside
        `owner`'s storage.

        Parameters:
            Owner: The owning sum or native `union` type.
            C: The matched payload type (must equal `Case[i]`).
            o: The immutable origin of the `owner` borrow.
            i: The constructor's position.

        Args:
            owner: The owning value, borrowed immutably.
            payload: A reference to the matched payload residing inside `owner`.

        Returns:
            An immutable reference to constructor `i` bound to `o`.
        """
        comptime assert C == Self.Case[i], "Cases.project_payload: payload type does not match constructor at index i"
        var base = Int(Pointer(to=owner))
        var addr = Int(Pointer(to=payload))
        debug_assert[assert_mode="safe"](
            addr >= base and addr + size_of[C]() <= base + size_of[Owner](),
            "Cases.project_payload: payload reference must reside inside owner",
        )
        return Pointer(to=rebind[Self.Case[i]](payload)).as_imm().unsafe_origin_cast[o]()[]

    @staticmethod
    @always_inline
    def project_payload_mut[C: AnyType, p: MutOrigin, //, o: MutOrigin, i: Int](
        ref[p] payload: C
    ) -> ref[o] Self.Case[i]:
        """Bind a mutable interior payload reference (such as a native `union` `case` arm) to origin `o`.

        Avoids aliasing `owner` mutably alongside its already-borrowed `case`
        payload arm while preserving compile-time `C == Case[i]` and mutable
        borrow (`p: MutOrigin`) checks.

        Parameters:
            C: The matched payload type (must equal `Case[i]`).
            p: The mutable origin of the interior `payload` borrow.
            o: The target mutable origin (e.g. `get_mut`'s `o`).
            i: The constructor's position.

        Args:
            payload: A mutable reference to the matched payload residing inside `owner`.

        Returns:
            A mutable reference to constructor `i` bound to `o`.
        """
        comptime assert C == Self.Case[i], "Cases.project_payload_mut: payload type does not match constructor at index i"
        return Pointer(to=rebind[Self.Case[i]](payload)).unsafe_origin_cast[o]()[]

    @staticmethod
    @always_inline
    def make[i: Int](var value: Self.Case[i]) -> Self.Subject:
        """Store constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            value: The constructor, moved in.

        Returns:
            The stored value.
        """
        return Self.Subject(value^)

    @staticmethod
    @always_inline
    def take[i: Int](var subject: Self.Subject) -> Self.Case[i]:
        """Move out the constructor `subject` holds; it must be constructor `i`.

        Parameters:
            i: The constructor's position.

        Args:
            subject: The stored value, consumed.

        Returns:
            The constructor, moved out.
        """
        return subject^.unwrap[Self.Case[i]]()


trait Data:
    """An algebraic data type: its constructors, with recursive positions typed by `R`.

    A recursive position is a field of type `R`, `List[R]`, `Optional[R]`, or
    `Array[R, N]`. A constructor may take several type parameters, so that a
    clause can treat its fields differently; the layer passes `R` to each.

    Examples:
        ```mojo
        struct Tree(Data):
            comptime Layer[R: Value] = Cases[Leaf, Branch[R]]
        ```

    See also:
        `docs/examples/graph_traversal.mojo`
    """

    comptime Layer[R: Value]: CaseList
    """The constructors with every recursive position filled by `R`."""


trait ChildHandle(Movable, Deinitable):
    """A recognizable handle to a structural recursive child, borrowed immutably.

    Conforming types mark structural child positions inside recursive
    constructors and expose immutable target access tied to the handle's borrow
    origin, even when the handle binding itself is mutable. Both shared
    (`Node`, `Indirect`) and uniquely-owned move-only handles can conform.
    """

    comptime Target: Value
    """The recursive value stored behind this handle."""

    def deref[o: ImmOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow the target value immutably with the handle's borrow origin.

        Parameters:
            o: The immutable origin of the handle borrow.

        Returns:
            An immutable reference to the target value.
        """
        ...


trait SumView:
    """A sum value whose active constructor can be identified and borrowed immutably.

    `SumView` requires no copying, heap allocation, or `Data.Layer[R]` family.
    Both `Node` and `Choice` conform directly, and user-defined sums that
    conform participate in `fp.match` and generic inspection.
    """

    comptime Cases: CaseList
    """The constructors in declaration order."""

    def tag(self) -> Int:
        """Return the declaration-order index of the active constructor.

        Returns:
            The zero-based index of the active constructor in `Cases`.
        """
        ...

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        """Borrow constructor `i` immutably; the value must hold constructor `i`.

        Parameters:
            o: The immutable origin of the borrow.
            i: The constructor's declaration-order index in `Cases`.

        Returns:
            An immutable reference to the stored constructor.
        """
        ...


trait Identifiable:
    """A shared handle with a stable allocation identity while live."""

    def identity(self) -> Int:
        """Return a stable allocation identity while this handle remains alive.

        Returns:
            An integer identifying the underlying allocation.
        """
        ...

    def shared(self) -> Bool:
        """Report whether another handle currently refers to the same allocation.

        Returns:
            True when the allocation has more than one live owner.
        """
        ...


trait _StrictTreeHint:
    """Internal strict-tree hint allowing memoized walks to elide tables when no sharing exists."""

    def _may_share(self) -> Bool:
        ...


trait MutChildHandle(ChildHandle):
    """A uniquely-owned `ChildHandle` that also permits mutable target access.

    Shared handles (`Node`, `Indirect`) must not conform; `Owned` and
    `OwnedNode` conform while keeping `ChildHandle.deref` strictly immutable.
    """

    def deref_mut[o: MutOrigin, //](ref[o] self) -> ref[o] Self.Target:
        """Borrow the stored target mutably with the handle's mutable borrow origin.

        Parameters:
            o: The mutable origin of the handle borrow.

        Returns:
            A mutable reference to the uniquely-owned target value.
        """
        ...


trait OwnedChildHandle(MutChildHandle):
    """A uniquely-owned `ChildHandle` whose target value can be moved out by consumption.

    `Owned[T]` and `OwnedNode[F]` are the built-in implementations. Custom
    implementors must provide `take_target(deinit self) -> Target` and the
    internal `_detach_target(mut self) -> Target` hook used by iterative
    consuming engines (`consume_fold`, consuming `fp.rewrite`), leaving the
    detached handle in an inert state whose destructor is a safe no-op.
    """

    def take_target(deinit self) -> Self.Target:
        """Consume this handle and move out its target value.

        Returns:
            The target value, moved out.
        """
        ...

    def _detach_target(mut self) -> Self.Target:
        """Detach and move out the target value, leaving this handle inert for safe destruction."""
        ...


trait InductiveUnion(SumView):
    """A finite recursive sum value whose structural children are recognizable `ChildHandle`s.

    This is the base (Tier 1) inductive protocol: it requires neither
    `Copyable` nor `Data.Layer[R]`, so ordinary move-only recursive sums using
    `Indirect[Self]`, uniquely-owned `Owned[Self]` handles, native Mojo
    `union`s, `OwnedNode[F]`, and `Node[F]` can all conform directly.
    Compile-time reflection discovers structural children in fields of type
    `Child`, `List[Child]`, `Optional[Child]`, and `Array[Child, N]`, and
    borrows each child via `ChildHandle.deref` (requiring `Child.Target == Self`).
    """

    comptime Child: ChildHandle
    """The `ChildHandle` type stored in recursive child positions."""


trait MutInductiveUnion(InductiveUnion, Movable, Deinitable):
    """A uniquely-owned `InductiveUnion` supporting mutable active-constructor projection."""

    def get_mut[o: MutOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        """Borrow constructor `i` mutably; the value must hold constructor `i`.

        Parameters:
            o: The mutable origin of the borrow.
            i: The constructor's declaration-order index in `Cases`.

        Returns:
            A mutable reference to the stored constructor.
        """
        ...


trait ConsumableInductive(InductiveUnion, Movable, Deinitable):
    """A uniquely-owned `InductiveUnion` whose active constructor can be moved out by value."""

    def take_case[i: Int](deinit self) -> Self.Cases.Case[i]:
        """Consume this value and move out constructor `i`; it must hold constructor `i`.

        Parameters:
            i: The constructor's declaration-order index in `Cases`.

        Returns:
            The stored constructor, moved out.
        """
        ...


trait LayeredInductive(InductiveUnion):
    """An inductive value that also exposes a `Data` one-layer family `Of.Layer[R]`.

    This Tier 2 refinement connects `InductiveUnion` to `Data.Layer[R]` for
    operations that replace recursive fields with folded results, such as
    typed folded clauses in `fp.match` and `fp.rewrite`.
    """

    comptime Of: Data
    """The `Data` declaration supplying `Layer[R]`."""
