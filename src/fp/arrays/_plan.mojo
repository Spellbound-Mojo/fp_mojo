"""Specialize a reusable computation against the caller's native input types."""

from std.builtin.rebind import rebind_var
from fp.callables._identity import Identity
from fp.iteration._views import _Stride
from fp.callables.protocols import Binary, Unary
from ._expression import ArrayBinding, Expression


trait _Node(Movable, Deinitable):
    comptime Bound[*Bs: ArrayBinding & Copyable]: ArrayBinding
    comptime Root: _Node
    comptime Uses[i: Int]: Bool

    def _index_limit(self) -> Int:
        """Largest original slice operand, including discarded strides."""
        ...

    def _window[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs],
    ) raises -> Tuple[Expression[Self.Root.Bound[*Bs]], _Stride]:
        var root = self._bind[*Bs](args)
        var size = len(root)
        return (rebind_var[Expression[Self.Root.Bound[*Bs]]](root^), _Stride(0, size, 1))

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        ...


@fieldwise_init
struct _Input[index: Int](_Node):
    comptime Uses[i: Int] = i == Self.index
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Bs[Self.index]

    def _index_limit(self) -> Int:
        return 0

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        return Expression(args[Self.index].copy())


@fieldwise_init
struct _Slice[N: _Node](_Node):
    comptime Uses[i: Int] = Self.N.Uses[i]
    comptime Root = Self.N.Root
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.Root.Bound[*Bs].Sliced
    var parent: Self.N
    var start: Int
    var stop: Int
    var step: Int

    def _index_limit(self) -> Int:
        return max(self.parent._index_limit(), max(self.stop, self.step))

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        var (root, domain) = self._window[*Bs](args)
        var stop = domain._read(len(domain) - 1) + 1 if len(domain) else 0
        return root^.slice(domain.start, stop, domain.step)

    def _window[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs],
    ) raises -> Tuple[Expression[Self.Root.Bound[*Bs]], _Stride]:
        var (root, outer) = self.parent._window[*Bs](args)
        var inner = Self.Root.Bound[*Bs]._domain(len(outer), self.start, self.stop, self.step)
        # Even an empty result must validate every original interval. Avoid
        # computing a position past the end or an unused overflowing stride.
        var start = outer._read(inner.start) if len(inner) else 0
        var step = outer.step * inner.step if len(inner) > 1 else 1
        return (root^, _Stride(start, len(inner), step))


@fieldwise_init
struct _Map[N: _Node, F: Unary & Copyable](_Node):
    comptime Uses[i: Int] = Self.N.Uses[i]
    comptime Root = _Map[Self.N.Root, Self.F]
    comptime Skip = Self.F == Identity[Self.F.Arg]
    comptime Applied[B: ArrayBinding] = B if Self.Skip else B.Mapped[Self.F]
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.Applied[Self.N.Bound[*Bs]]
    var parent: Self.N
    var stage: Self.F

    def _index_limit(self) -> Int:
        return self.parent._index_limit()

    def _apply[B: ArrayBinding](self, var operand: Expression[B]) -> Expression[Self.Applied[B]]:
        comptime if Self.Skip:
            comptime assert B.Element == Self.F.Arg, "identity input type mismatch"
            return rebind_var[Expression[Self.Applied[B]]](operand^)
        else:
            return rebind_var[Expression[Self.Applied[B]]](operand^.map(self.stage.copy()))

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        return self._apply(self.parent._bind[*Bs](args))

    def _window[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs],
    ) raises -> Tuple[Expression[Self.Root.Bound[*Bs]], _Stride]:
        # An independent map preserves positions. Compose restrictions
        # across it without evaluating any of the intervening elements.
        var (root, domain) = self.parent._window[*Bs](args)
        return (self._apply(root^), domain^)


@fieldwise_init
struct _Zip[N: _Node, R: _Node, F: Binary & Copyable](_Node):
    comptime Uses[i: Int] = Self.N.Uses[i] or Self.R.Uses[i]
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.N.Bound[*Bs].Zipped[Self.R.Bound[*Bs], Self.F]
    var left: Self.N
    var right: Self.R
    var stage: Self.F

    def _index_limit(self) -> Int:
        return max(self.left._index_limit(), self.right._index_limit())

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        return self.left._bind[*Bs](args).zip_with(self.right._bind[*Bs](args), self.stage.copy())


@fieldwise_init
struct _Query[N: _Node, P: Unary & Copyable, F: Unary & Copyable](Movable):
    var parent: Self.N
    var predicate: Self.P
    var projection: Self.F

    def bind[*Bs: ArrayBinding & Copyable](
        self, *args: *Bs,
    ) raises -> Self.N.Bound[*Bs].Selected[Self.P, Self.F]:
        """Bind a guarded job to native inputs in slot order.

        Parameters:
            Bs: Independently readable, copyable descriptors.

        Args:
            args: Indexed spans or tensor bindings.

        Returns:
            The native selection retaining the original storage origins.

        Raises:
            Error: A slice is invalid for the supplied inputs.
        """
        return self.parent._bind[*Bs](args).select(self.predicate.copy(), self.projection.copy())


@fieldwise_init
struct Plan[N: _Node](Movable):
    """A reusable expression without storage, sizes or an executor.

    Build from input slots. Stages must be pure, repeatable and copyable.
    Binding copies the descriptors for referenced slots and the stored stages.
    Keep borrowed storage live and stable until the last use completes.

    Parameters:
        N: The inferred sequence of operations.
    """
    var _node: Self.N

    def _take(deinit self) -> Self.N:
        return self._node^

    def bind[*Bs: ArrayBinding & Copyable](self, *args: *Bs) raises -> Expression[Self.N.Bound[*Bs]]:
        """Bind this job to native inputs in slot order.

        Parameters:
            Bs: Independently readable, copyable descriptors.

        Args:
            args: Indexed spans or tensor bindings.

        Returns:
            A lazy expression retaining the supplied storage origins.

        Raises:
            Error: A slice is invalid for the supplied inputs.
        """
        return self._node._bind[*Bs](args)

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) -> Plan[_Slice[Self.N]]:
        """Record a half-open restriction checked at binding time.

        Args:
            start: First position.
            stop: Exclusive upper bound.
            step: Positive stride.

        Returns:
            A restricted plan.
        """
        return Plan(_Slice(self._node^, start, stop, step))

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Plan[_Map[Self.N, F]]:
        """Record an independent transformation.

        Parameters:
            F: A non-raising unary operation.

        Args:
            stage: The owned operation.

        Returns:
            A plan with the stage appended.
        """
        return Plan(_Map(self._node^, stage^))

    def zip_with[R: _Node, F: Binary & Copyable](
        deinit self, var other: Plan[R], var stage: F,
    ) -> Plan[_Zip[Self.N, R, F]]:
        """Combine two subplans through the shorter input.

        Parameters:
            R: The right computation.
            F: A non-raising binary operation.

        Args:
            other: A plan using the same input slots.
            stage: The owned operation.

        Returns:
            A plan retaining both operands.
        """
        return Plan(_Zip(self._node^, other^._take(), stage^))

    def select[P: Unary & Copyable, F: Unary & Copyable](
        deinit self, var predicate: P, var projection: F,
    ) -> _Query[Self.N, P, F]:
        """Record a guarded projection for later binding.

        Parameters:
            P: A total Boolean test.
            F: A projection defined on matches.

        Args:
            predicate: The owned test.
            projection: The owned projection.

        Returns:
            A job whose bind method produces a native selection.
        """
        return _Query(self._node^, predicate^, projection^)


def slot[index: Int]() -> Plan[_Input[index]] where index >= 0:
    """Refer to an input supplied when binding a job.

    Parameters:
        index: Zero-based position in the binding arguments.

    Returns:
        A plan reading the input at that position.
    """
    return Plan(_Input[index]())
