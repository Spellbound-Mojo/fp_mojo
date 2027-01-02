"""Specialize a reusable computation against the caller's native input types."""

from std.builtin.rebind import rebind_var, downcast
from fp.iteration._sources import _IndexedView
from fp.iteration._selection_views import _membership
from fp.callables._static import _ScalarFields, _DeviceValue
from fp.iteration._selection import _SelectionRule
from fp.iteration._views import _Joined, _Stride, _Reindexed, _apply_independent
from .indexed import Indexed
from fp.callables._identity import Identity
from fp.callables.protocols import Binary, Unary
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from ._terminals import _GuardRequest, _Result, _RowTargets, _GuardTerms, _OrderedTerms
from ._expression import ArrayBinding, Expression


trait _Node(Copyable, Deinitable):
    comptime Bound[*Bs: ArrayBinding & Copyable]: ArrayBinding
    comptime Root: _Node
    # Does every input position keep its original coordinates? Equal
    # lengths alone cannot prove this after a positional restriction.
    comptime _pointwise: Bool = False
    # A producer can retain a rectangular domain while changing the
    # logical extents. Shape consumers must then ask the bound view.
    comptime _changed: Bool = False
    comptime _flat: Bool = False
    # A chain of unary maps retains its single input slot. A consumer
    # changing coordinates on just one operand needs that stronger fact.
    comptime _slot: Int = -1
    # Track positional and transformed uses separately. A single slot
    # cannot simultaneously supply a whole matrix and an axis vector.
    comptime _positional[i: Int]: Bool = False
    comptime _across[i: Int]: Bool = False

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
    comptime _pointwise = True
    comptime _slot = Self.index
    comptime _positional[i: Int] = i == Self.index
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
        var stop = domain.stop()
        return root^.slice(domain.start, stop, domain.step)

    def _window[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs],
    ) raises -> Tuple[Expression[Self.Root.Bound[*Bs]], _Stride]:
        var (root, outer) = self.parent._window[*Bs](args)
        var (start, stop) = self._bounds(len(outer))
        var inner = Self.Root.Bound[*Bs]._domain(len(outer), start, stop, self.step)
        return (root^, inner.inside(outer))


@fieldwise_init
struct _Map[N: _Node, F: Unary & Copyable](_Node):
    comptime _pointwise = Self.N._pointwise
    comptime _changed = Self.N._changed
    comptime _flat = Self.N._flat
    comptime _slot = Self.N._slot
    comptime _positional[i: Int] = Self.N._positional[i]
    comptime _across[i: Int] = Self.N._across[i]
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


comptime _At[B: ArrayBinding, I: _IndexedView] = Indexed[
    _Reindexed[downcast[B._Source, _IndexedView], I]
]


def _source[B: ArrayBinding](var operand: Expression[B]) -> downcast[B._Source, _IndexedView]:
    comptime V = downcast[B._Source, _IndexedView]
    comptime assert B == Indexed[V]
    return rebind_var[Indexed[V]](operand^.into_binding())._into_view()


@fieldwise_init
struct _Join[N: _Node, R: _Node, chain: Bool](_Node):
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Indexed[_Joined[
        downcast[Self.N.Bound[*Bs]._Source, _IndexedView],
        downcast[Self.R.Bound[*Bs]._Source, _IndexedView], Self.chain,
    ]]
    var left: Self.N
    var right: Self.R

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        var a = _source(self.left._bind[*Bs](args))
        var b = _source(self.right._bind[*Bs](args))
        comptime if Self.chain:
            if len(a) > Int.max - len(b):
                raise Error("chained length exceeds the index range")
        return Expression(Indexed(_Joined[type_of(a), type_of(b), Self.chain](a^, b^)))


def _at_positions[B: ArrayBinding, I: _IndexedView](
    var operand: Expression[B], var positions: I,
) -> Expression[_At[B, I]]:
    # The caller proves every selected position is valid, including the
    # case where a single source position occurs many times.
    return Expression(Indexed(_Reindexed(_source(operand^), positions^)))


def _repeat[B: ArrayBinding](var right: Expression[B], n: Int) raises -> Expression[B.Sliced]:
    if len(right) != 1:
        raise Error("broadcast requires exactly one right-hand element")
    # Both host and tensor plans bind to Indexed. Its slice representation
    # already admits validated repetitions. Public slices still require a
    # positive step. The original source stays borrowed, even for n == 0.
    var repeated = _at_positions(right^, _Stride(0, n, 0))
    comptime assert type_of(repeated) == Expression[B.Sliced]
    return rebind_var[Expression[B.Sliced]](repeated^)


@fieldwise_init
struct _Zip[N: _Node, R: _Node, F: Binary & Copyable, repeat: Bool = False](_Node):
    comptime _changed = Self.N._changed or Self.R._changed
    comptime _pointwise = not Self.repeat and not Self.N._flat and not Self.R._flat and Self.N._pointwise and Self.R._pointwise
    comptime Root = Self
    comptime _positional[i: Int] = Self.N._positional[i] or Self.R._positional[i]
    comptime _across[i: Int] = Self.N._across[i] or Self.R._across[i]
    comptime Right[B: ArrayBinding] = B.Sliced if Self.repeat else B
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.N.Bound[*Bs].Zipped[
        Self.Right[Self.R.Bound[*Bs]], Self.F
    ]
    var left: Self.N
    var right: Self.R
    var stage: Self.F

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        var lhs = self.left._bind[*Bs](args)
        var rhs = self.right._bind[*Bs](args)
        comptime Out = Expression[Self.Bound[*Bs]]
        comptime if Self.repeat:
            var repeated = _repeat(rhs^, len(lhs))
            return rebind_var[Out](lhs^.zip_with(repeated^, self.stage.copy()))
        else:
            return rebind_var[Out](lhs^.zip_with(rhs^, self.stage.copy()))


@fieldwise_init
struct _WithIndex[N: _Node, F: Binary & Copyable](_Node):
    # A slice outside this zip selects existing coordinates. A slice
    # inside it determines the domain before numbering starts.
    comptime Root = Self
    comptime _pointwise = Self.N._pointwise
    comptime _changed = Self.N._changed
    comptime _flat = Self.N._flat
    comptime _slot = Self.N._slot
    comptime _positional[i: Int] = Self.N._positional[i]
    comptime _across[i: Int] = Self.N._across[i]
    comptime Bound[*Bs: ArrayBinding & Copyable] = Indexed[_Stride].Zipped[Self.N.Bound[*Bs], Self.F]
    var parent: Self.N
    var stage: Self.F

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        var values = self.parent._bind[*Bs](args)
        var indices = Expression(Indexed(_Stride(0, len(values), 1)))
        return indices^.zip_with(values^, self.stage.copy())


@fieldwise_init
struct _Contribution[R: Unary & Copyable, P: ParallelMonoid](
    _GuardTerms, Copyable, _ScalarFields where _DeviceValue[R],
):
    # Use the selection's guarded read. Rejected positions contribute the
    # algebra's own identity, so the normal ordered reduction can consume
    # this dense view without collecting or counting matches.
    comptime Arg = Self.R.Arg
    comptime Out = Self.P.Algebra.Value
    comptime Terms = _OrderedTerms[Self.P, Self.Out]
    var rule: Self.R

    def _known[M: ParallelMonoid, V: _IndexedView](self, source: V, rows: Int) -> Optional[M.Algebra.Value]:
        comptime if M == Self.P and conforms_to(Self.R, _SelectionRule):
            ref rule = rebind[downcast[Self.R, _SelectionRule]](self.rule)
            if _membership(source, rule).rejects_all():
                return Optional(rebind_var[M.Algebra.Value](Self.Terms.empty()))
        return None

    @inline(.always)
    def call(self, var x: Self.Arg) -> Self.Out:
        _check_parallel[Self.P]()
        comptime assert Self.R.Out == Optional[Self.Out]
        var selected = rebind_var[Optional[Self.Out]](_apply_independent(self.rule, x^))
        if selected:
            return selected.take()
        return Self.Terms.empty()


# A job describes its natural consumer without depending on the actions
# that implement it. The executor supplies the input types at the call.
trait _Natural(_RowTargets):
    # Rebinding slot zero also changes the natural result of the
    # continuation. Keep the input types and all later slots intact.
    comptime Matches[N: _Node, source: _Node]: _Natural
    comptime Item[N: _Node]: Movable & Deinitable
    comptime Result[N: _Node]: DType
    comptime Length: _Result & Defaultable
    comptime Write[N: _Node]: _Result & Defaultable
    comptime Keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest]: _Result

    @staticmethod
    def keep[P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        predicate: P, projection: F, request: T,
    ) -> Self.Keep[P, F, T]: ...


# A fork needs two independent destinations. Only a job that requests
# them should require its target to supply this capability.
trait _PairTargets:
    comptime Pair[L: Unary & Copyable, R: Unary & Copyable, expensive: Bool]: _Result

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
