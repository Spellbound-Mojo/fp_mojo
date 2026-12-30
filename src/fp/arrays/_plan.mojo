"""Specialize a reusable computation against the caller's native input types."""

from std.builtin.rebind import rebind_var
from fp.callables._receiver import _SharedUnaryRef, _unary_shared_as
from fp.functions.composition import flow
from fp.iteration._lanes import _ScalarFields
from fp.iteration._selection import _Guarded, _SelectionRule
from fp._internal.errors import _propagate_error
from fp.iteration._properties import _ScalarDType
from fp.iteration._views import _Stride
from fp.callables._identity import Identity
from fp.callables.protocols import Binary, Unary
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from ._terminals import _GuardRequest, _Result, _RowTargets
from ._expression import ArrayBinding, Expression


def _inside(start: Int, step: Int, inner: _Stride) -> _Stride:
    # Composition is only used after validation. Every demanded position
    # fits the source. Never form an unused, potentially overflowing step.
    return _Stride(start + inner.start * step if len(inner) else 0,
                   len(inner), step * inner.step if len(inner) > 1 else 1)


def _end(domain: _Stride) -> Int:
    return domain._read(len(domain) - 1) + 1 if len(domain) else 0


trait _Node(Movable, Deinitable):
    comptime Bound[*Bs: ArrayBinding & Copyable]: ArrayBinding
    comptime Root: _Node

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
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Bs[Self.index]

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        return Expression(args[Self.index].copy())


@fieldwise_init
struct _Slice[N: _Node](_Node):
    comptime Root = Self.N.Root
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.Root.Bound[*Bs].Sliced
    var parent: Self.N
    var start: Int
    var stop: Int
    var step: Int
    var bounded: Bool

    def _bounds(self, n: Int) -> Tuple[Int, Int]:
        if self.bounded:
            return (min(self.start, n), min(self.stop, n))
        else:
            return (self.start, self.stop)

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        var (root, domain) = self._window[*Bs](args)
        var stop = _end(domain)
        return root^.slice(domain.start, stop, domain.step)

    def _window[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs],
    ) raises -> Tuple[Expression[Self.Root.Bound[*Bs]], _Stride]:
        var (root, outer) = self.parent._window[*Bs](args)
        var (start, stop) = self._bounds(len(outer))
        var inner = Self.Root.Bound[*Bs]._domain(len(outer), start, stop, self.step)
        return (root^, _inside(outer.start, outer.step, inner))


@fieldwise_init
struct _Map[N: _Node, F: Unary & Copyable](_Node):
    comptime Root = _Map[Self.N.Root, Self.F]
    # Mojo defers equality of thin functions in public binding types.
    # Keep their native view concrete. A static identity inlines to a
    # pass-through.
    comptime _Bare = Self.F == Identity[Self.F.Arg]
    comptime Applied[B: ArrayBinding] = B if Self._Bare else B.Mapped[Self.F]
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.Applied[Self.N.Bound[*Bs]]
    var parent: Self.N
    var stage: Self.F

    def _apply[B: ArrayBinding](self, var operand: Expression[B]) -> Expression[Self.Applied[B]]:
        comptime if Self._Bare:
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
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.N.Bound[*Bs].Zipped[Self.R.Bound[*Bs], Self.F]
    var left: Self.N
    var right: Self.R
    var stage: Self.F

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        return self.left._bind[*Bs](args).zip_with(self.right._bind[*Bs](args), self.stage.copy())


@fieldwise_init
struct _After[F: Unary & Copyable, G: Unary & Copyable](
    Unary, Copyable, _ScalarFields where conforms_to(F, _ScalarFields) and conforms_to(G, _ScalarFields),
):
    # MAX encodes the two original fields. Construct the ordinary flow
    # from shared receivers at the point of use, never encode pointers.
    comptime Arg = Self.F.Arg
    comptime Out = Self.G.Out
    var first: Self.F
    var second: Self.G

    @inline(.always)
    def call(self, var x: Self.Arg) -> Self.Out:
        comptime assert Self.F.Out == Self.G.Arg and Self.F.Error == Never and Self.G.Error == Never
        var chain = flow(_SharedUnaryRef(Pointer(to=self.first)), _SharedUnaryRef(Pointer(to=self.second)))
        comptime assert type_of(chain).Error == Never and type_of(chain).Out == Self.Out
        return _unary_shared_as[Never](chain, x^)


@fieldwise_init
struct _And[P: Unary & Copyable, Q: Unary & Copyable](
    Unary, Copyable, _ScalarFields where conforms_to(P, _ScalarFields) and conforms_to(Q, _ScalarFields),
):
    # Membership runs on native scalars. The second test may contain a
    # partial projection, so even a SIMD lane must pass the first test.
    comptime Arg = Scalar[_ScalarDType[Self.P.Arg]]
    comptime Out = Bool
    var first: Self.P
    var second: Self.Q

    @inline(.always)
    def call(self, var x: Self.Arg) -> Bool:
        comptime assert Self.P.Arg == Self.Arg and Self.Q.Arg == Self.Arg
        comptime assert Self.P.Out == Bool and Self.Q.Out == Bool
        comptime assert Self.P.Error == Never and Self.Q.Error == Never
        if not rebind_var[Bool](_unary_shared_as[Never](self.first, rebind_var[Self.P.Arg](x))):
            return False
        return rebind_var[Bool](_unary_shared_as[Never](self.second, rebind_var[Self.Q.Arg](x)))


@fieldwise_init
struct _Contribution[Test: Unary & Copyable, Projection: Unary & Copyable, P: ParallelMonoid,
                     R: _SelectionRule = _Guarded[Test, Projection]](
    Unary, Copyable, _ScalarFields where conforms_to(R, _ScalarFields),
):
    # Use the selection's guarded read. Rejected positions contribute the
    # algebra's own identity, so the normal ordered reduction can consume
    # this dense view without collecting or counting matches.
    comptime Arg = Scalar[Self.R.Input]
    comptime Out = Scalar[Self.R.Output]
    var rule: Self.R

    @inline(.always)
    def call(self, var x: Self.Arg) -> Self.Out:
        _check_parallel[Self.P]()
        comptime assert Self.Out == Self.P.Algebra.Value
        var selected = self.rule.selected(x)
        if selected:
            return selected.value()
        try:
            return rebind_var[Self.Out](Self.P.Algebra.empty())
        except error:
            comptime assert type_of(error) == Never
            _propagate_error[Never](error^)


# A job describes its natural consumer without depending on the actions
# that implement it. The executor supplies the input types at the call.
trait _Natural(_RowTargets):
    comptime Length: _Result & Defaultable
    comptime Write[N: _Node]: _Result & Defaultable
    comptime Keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest]: _Result
    comptime Pair[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool]: _Result

    @staticmethod
    def keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        predicate: P, projection: F, request: T,
    ) -> Self.Keep[P, F, T]: ...

    @staticmethod
    def pair[expensive: Bool, L: Unary & Copyable, R: Unary & Copyable](
        left: L, right: R,
    ) -> Self.Pair[L, R, expensive]: ...


trait ArrayJob(Movable, Deinitable):
    """A reusable computation with a statically selected natural result.

    Use this bound to accept plain, guarded and forked plans in the same
    function. Use executor.run(job, inputs...) for a generic job. The concrete
    job and input types determine the return type of run. No backend or
    input storage is captured by the interface.
    """
    comptime _Parent: _Node
    comptime _Default[C: _Natural]: _Result

    def _producer(ref self) -> ref[self] Self._Parent: ...
    def _natural[C: _Natural](self) -> Self._Default[C]: ...


def _fits_axis(limit: Int) -> Bool:
    return limit <= Int(Int32.max)
