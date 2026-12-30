"""Specialize a reusable computation against the caller's native input types."""

from std.collections import Array
from std.builtin.rebind import rebind_var
from fp.callables._receiver import _SharedUnaryRef, _unary_shared_as
from fp.functions.composition import flow
from fp.iteration._lanes import _ScalarFields
from fp.iteration._selection import _Guarded, _guarded, _SelectionRule, _ValidGuard
from fp._internal.errors import _propagate_error
from fp.iteration._properties import _ScalarDType
from fp.iteration._views import _Stride
from fp.callables._identity import Identity
from fp.callables.protocols import Binary, Unary
from fp.algebra._parallel import ParallelMonoid, _check_parallel
from ._terminals import _Recurrence, scan as _scan, Count, Compact, _GuardRequest, Reduction, _CombineAll, Prefix, _Result, _RowRequest, _RowTargets
from ._stages import stage as _stage, _Operation, _symbol, _Pass, _IsIdentity
from ._expression import ArrayBinding, Expression


trait _Visitor:
    """Fold a typed plan into an optional backend's own representation."""
    comptime Value: Movable & Deinitable

    def input[i: Int](self) raises -> Self.Value: ...
    def extent(self, parent: Self.Value) -> Int: ...
    def window(self, var parent: Self.Value, start: Int, stop: Int, step: Int) raises -> Self.Value: ...
    def unary[F: Unary & Copyable](self, var parent: Self.Value, op: F) raises -> Self.Value: ...
    def binary[F: Binary & Copyable](
        self, var left: Self.Value, var right: Self.Value, op: F,
    ) raises -> Self.Value: ...


@fieldwise_init
struct _Interval(Copyable, Sized):
    """The covering interval of a validated slot, in original positions."""
    var start: Int
    var stop: Int

    def __len__(self) -> Int:
        return self.stop - self.start

    def merge(self, other: Self) -> Self:
        if not len(other):
            return self.copy()
        if not len(self):
            return other.copy()
        return Self(min(self.start, other.start), max(self.stop, other.stop))


def _inside(start: Int, step: Int, inner: _Stride) -> _Stride:
    # Composition is only used after validation. Every demanded position
    # fits the source. Never form an unused, potentially overflowing step.
    return _Stride(start + inner.start * step if len(inner) else 0,
                   len(inner), step * inner.step if len(inner) > 1 else 1)


def _end(domain: _Stride) -> Int:
    return domain._read(len(domain) - 1) + 1 if len(domain) else 0


trait _DemandObserver:
    """Observe each affine use before repeated inputs merge into one transfer."""
    def observe[slot: Int](mut self, domain: _Stride): ...


trait _Captures:
    """Check a stored stage before forming any physical binding."""
    comptime Accepts[F: Movable & Deinitable]: Bool


trait _Node(Movable, Deinitable):
    comptime Accepts[C: _Captures]: Bool
    def _visit[V: _Visitor](self, visitor: V) raises -> V.Value: ...

    # Project demand down to leaves only after binding the complete job.
    # Rebase each use relative to the one interval staged for its slot.
    # Normalize the workload type separately so binding still checks every stage.
    comptime Key: _Node
    comptime Symbols: String
    comptime Windowed: Bool
    comptime Projected[*Bs: ArrayBinding & Copyable]: ArrayBinding
    def _demand[O: _DemandObserver](self, domain: _Stride, mut observer: O): ...
    def _project[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs], areas: Array[_Interval, Bs.length], domain: _Stride,
    ) raises -> Expression[Self.Projected[*Bs]]: ...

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
    comptime Accepts[C: _Captures] = True
    comptime Uses[i: Int] = i == Self.index
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Bs[Self.index]

    comptime Key = Self
    comptime Symbols = String("")
    comptime Windowed = False
    comptime Projected[*Bs: ArrayBinding & Copyable] = Bs[Self.index].Sliced

    def _demand[O: _DemandObserver](self, domain: _Stride, mut observer: O):
        observer.observe[Self.index](domain)

    def _project[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs], areas: Array[_Interval, Bs.length], domain: _Stride,
    ) raises -> Expression[Self.Projected[*Bs]]:
        var base = areas[Self.index].start
        return Expression(args[Self.index].copy()).slice(domain.start - base, _end(domain) - base, domain.step)

    def _visit[V: _Visitor](self, visitor: V) raises -> V.Value:
        return visitor.input[Self.index]()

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
    var bounded: Bool

    comptime Accepts[C: _Captures] = Self.N.Accepts[C]
    comptime Key = _Slice[Self.N.Key]
    comptime Symbols = Self.N.Symbols
    comptime Windowed = True
    comptime Projected[*Bs: ArrayBinding & Copyable] = Self.N.Projected[*Bs]

    def _demand[O: _DemandObserver](self, domain: _Stride, mut observer: O):
        self.parent._demand(_inside(self.start, self.step, domain), observer)

    def _project[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs], areas: Array[_Interval, Bs.length], domain: _Stride,
    ) raises -> Expression[Self.Projected[*Bs]]:
        return self.parent._project[*Bs](args, areas, _inside(self.start, self.step, domain))

    def _visit[V: _Visitor](self, visitor: V) raises -> V.Value:
        var parent = self.parent._visit(visitor)
        if self.bounded:
            var (start, stop) = self._bounds(visitor.extent(parent))
            return visitor.window(parent^, start, stop, self.step)
        else:
            return visitor.window(parent^, self.start, self.stop, self.step)

    def _bounds(self, n: Int) -> Tuple[Int, Int]:
        if self.bounded:
            return (min(self.start, n), min(self.stop, n))
        else:
            return (self.start, self.stop)

    def _index_limit(self) -> Int:
        # Take and drop never exceed the input extent already checked by
        # the executor. Only strict slices can supply a larger operand.
        if self.bounded:
            return self.parent._index_limit()
        else:
            return max(self.parent._index_limit(), max(self.stop, self.step))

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
    comptime Uses[i: Int] = Self.N.Uses[i]
    comptime Root = _Map[Self.N.Root, Self.F]
    comptime Skip = _IsIdentity[Self.F]
    comptime Accepts[C: _Captures] = Self.N.Accepts[C] and (Self.Skip or C.Accepts[Self.F])
    # Mojo defers equality of thin functions in public binding types.
    # Keep their native view concrete. A static identity inlines to a
    # pass-through and still disappears from visits and workload keys.
    comptime _Bare = Self.F == Identity[Self.F.Arg]
    comptime Applied[B: ArrayBinding] = B if Self._Bare else B.Mapped[Self.F]
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.Applied[Self.N.Bound[*Bs]]
    var parent: Self.N
    var stage: Self.F

    comptime Key = Self.N.Key if Self.Skip else _Map[Self.N.Key, Self.F]
    comptime Symbols = Self.N.Symbols if Self.Skip else Self.N.Symbols + _symbol[Self.F]()
    comptime Windowed = Self.N.Windowed
    comptime Projected[*Bs: ArrayBinding & Copyable] = Self.Applied[Self.N.Projected[*Bs]]

    def _demand[O: _DemandObserver](self, domain: _Stride, mut observer: O):
        self.parent._demand(domain, observer)

    def _project[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs], areas: Array[_Interval, Bs.length], domain: _Stride,
    ) raises -> Expression[Self.Projected[*Bs]]:
        return self._apply(self.parent._project[*Bs](args, areas, domain))

    def _visit[V: _Visitor](self, visitor: V) raises -> V.Value:
        comptime if Self.Skip:
            return self.parent._visit(visitor)
        return visitor.unary(self.parent._visit(visitor), self.stage)

    def _index_limit(self) -> Int:
        return self.parent._index_limit()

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
    comptime Uses[i: Int] = Self.N.Uses[i] or Self.R.Uses[i]
    comptime Root = Self
    comptime Bound[*Bs: ArrayBinding & Copyable] = Self.N.Bound[*Bs].Zipped[Self.R.Bound[*Bs], Self.F]
    var left: Self.N
    var right: Self.R
    var stage: Self.F

    comptime Accepts[C: _Captures] = Self.N.Accepts[C] and Self.R.Accepts[C] and C.Accepts[Self.F]
    comptime Key = _Zip[Self.N.Key, Self.R.Key, Self.F]
    comptime Symbols = Self.N.Symbols + Self.R.Symbols + _symbol[Self.F]()
    comptime Windowed = Self.N.Windowed or Self.R.Windowed
    comptime Projected[*Bs: ArrayBinding & Copyable] = Self.N.Projected[*Bs].Zipped[Self.R.Projected[*Bs], Self.F]

    def _demand[O: _DemandObserver](self, domain: _Stride, mut observer: O):
        self.left._demand(domain, observer)
        self.right._demand(domain, observer)

    def _project[*Bs: ArrayBinding & Copyable](
        self, args: VariadicPack[False, *Bs], areas: Array[_Interval, Bs.length], domain: _Stride,
    ) raises -> Expression[Self.Projected[*Bs]]:
        return self.left._project[*Bs](args, areas, domain).zip_with(
            self.right._project[*Bs](args, areas, domain), self.stage.copy(),
        )

    def _visit[V: _Visitor](self, visitor: V) raises -> V.Value:
        return visitor.binary(self.left._visit(visitor), self.right._visit(visitor), self.stage)

    def _index_limit(self) -> Int:
        return max(self.left._index_limit(), self.right._index_limit())

    def _bind[*Bs: ArrayBinding & Copyable](self, args: VariadicPack[False, *Bs]) raises -> Expression[Self.Bound[*Bs]]:
        return self.left._bind[*Bs](args).zip_with(self.right._bind[*Bs](args), self.stage.copy())


@fieldwise_init
struct _After[F: Unary & Copyable, G: Unary & Copyable](
    Unary, Copyable, _Operation, _ScalarFields where conforms_to(F, _ScalarFields) and conforms_to(G, _ScalarFields),
):
    comptime _Symbol = _symbol[Self.F]() + _symbol[Self.G]()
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
    Unary, Copyable, _Operation, _ScalarFields where conforms_to(P, _ScalarFields) and conforms_to(Q, _ScalarFields),
):
    comptime _Symbol = _symbol[Self.P]() + _symbol[Self.Q]()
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
    Unary, Copyable, _Operation, _ScalarFields where conforms_to(R, _ScalarFields),
):
    comptime _Symbol = _symbol[Self.Test]() + _symbol[Self.Projection]()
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
    def keep[N: _Node, P: Unary & Copyable, F: Unary & Copyable, T: _GuardRequest](
        job: _Query[N, P, F], request: T,
    ) -> Self.Keep[P, F, T]: ...

    @staticmethod
    def pair[N: _Node, L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](
        job: _Forked[N, L, R, expensive],
    ) -> Self.Pair[L, R, expensive]: ...


trait ArrayJob(Movable, Deinitable):
    """A reusable computation with a statically selected natural result.

    Use this bound to accept plain, guarded and forked plans in the same
    function. Pass a job and its inputs to an Execution. The concrete
    job and input types determine the return type of run. No backend or
    input storage is captured by the interface.
    """
    comptime _Parent: _Node
    comptime _Default[C: _Natural]: _Result

    def _producer(ref self) -> ref[self] Self._Parent: ...
    def _natural[C: _Natural](self) -> Self._Default[C]: ...


# A runtime function argument cannot supply a thin compile-time
# parameter. Keep that adaptation common to plain and guarded plans.
trait _Steps(ArrayJob):
    comptime _Count[C: _Natural]: _Result

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]: ...

    def count(deinit self) -> _Counting[Self]:
        """Describe a reusable length or match count without collecting values."""
        return _Counting(self^)

    comptime _Mapped[F: Unary & Copyable]: Movable & Deinitable

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Self._Mapped[F]: ...

    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> Self._Filtered[P]: ...

    def filter[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> Self._Filtered[type_of(_stage[f]())]:
        """Keep positions accepted by a static predicate."""
        return self^.filter(_stage[f]())

    def filter[
        A: Movable & Deinitable, d: DType, //, f: def(var A, var Scalar[d]) thin -> Bool,
    ](deinit self, value: Scalar[d]) -> Self._Filtered[type_of(_stage[f](value))]:
        """Bind a scalar as the second argument of a static predicate."""
        return self^.filter(_stage[f](value))

    def map[A: Movable & Deinitable, R: Movable & Deinitable, //, f: def(var A) thin -> R](
        deinit self,
    ) -> Self._Mapped[type_of(_stage[f]())]:
        """Map a static function without storing a function pointer."""
        return self^.map(_stage[f]())

    def map[
        A: Movable & Deinitable, R: Movable & Deinitable, d: DType,
        //, f: def(var A, var Scalar[d]) thin -> R,
    ](deinit self, value: Scalar[d]) -> Self._Mapped[type_of(_stage[f](value))]:
        """Bind a scalar as the second argument of a static function."""
        return self^.map(_stage[f](value))


@fieldwise_init
struct _Rows[N: _Node, R: _RowRequest](ArrayJob):
    var parent: Self.N
    var request: Self.R
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = Self.R._Consumer[C]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return self.request._resolve[C]()


@fieldwise_init
struct _Counting[J: _Steps](ArrayJob):
    var job: Self.J
    comptime _Parent = Self.J._Parent
    comptime _Default[C: _Natural] = Self.J._Count[C]

    def _producer(ref self) -> ref[self] Self._Parent:
        return self.job._producer()

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return self.job._count[C](Count())


@fieldwise_init
struct _Query[N: _Node, P: Unary & Copyable, F: Unary & Copyable](_Steps):
    var parent: Self.N
    var predicate: Self.P
    var projection: Self.F
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Keep[Self.P, Self.F, Compact]
    comptime _Count[C: _Natural] = C.Keep[Self.P, Self.F, Count]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return C.keep(self, Compact())

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]:
        return C.keep(self, request)

    def combine_all[M: ParallelMonoid](deinit self) -> _Rows[
        _Map[Self.N, _Contribution[Self.P, Self.F, M]], _CombineAll[M],
    ]:
        """Combine matches in order, returning the identity when none match."""
        comptime assert _ValidGuard[Self.P, Self.F]
        var rule = _guarded(self.predicate^, self.projection^)
        var stage = _Contribution[Self.P, Self.F, M](rule^)
        return Plan(self.parent^).map(stage^).combine_all[M]()

    comptime _Unchanged = _IsIdentity[Self.F] and Self.F.Arg == Self.P.Arg
    comptime _Skip[G: Unary] = _IsIdentity[G] and Self.F.Out == G.Arg
    comptime _Then[G: Unary & Copyable]: Unary & Copyable = (
        G if Self._Unchanged else (Self.F if Self._Skip[G] else _After[Self.F, G])
    )

    comptime _Mapped[G: Unary & Copyable] = _Query[Self.N, Self.P, Self._Then[G]]

    comptime _Filtered[Q: Unary & Copyable] = _Query[Self.N, _And[Self.P, Self._Then[Q]], Self.F]

    @staticmethod
    def _then[G: Unary & Copyable](var first: Self.F, var next: G) -> Self._Then[G]:
        # Drop the identity before binding, costing or encoding the job.
        comptime if Self._Unchanged:
            return rebind_var[Self._Then[G]](next^)
        elif Self._Skip[G]:
            return rebind_var[Self._Then[G]](first^)
        else:
            return rebind_var[Self._Then[G]](_After(first^, next^))

    def map[G: Unary & Copyable](deinit self, var stage: G) -> Self._Mapped[G]:
        """Append a projection that a final count can skip."""
        return _Query(self.parent^, self.predicate^, Self._then(self.projection^, stage^))

    def filter[Q: Unary & Copyable](deinit self, var predicate: Q) -> Self._Filtered[Q]:
        """Test the current projected value only after all preceding guards."""
        # Membership and output are separate native consumers. Both can
        # need the same pure stage. Copy its descriptor, never its results.
        var test = Self._then(self.projection.copy(), predicate^)
        return _Query(self.parent^, _And(self.predicate^, test^), self.projection^)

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
struct _Forked[N: _Node, L: Unary & Copyable, R: Unary & Copyable, expensive: Bool](ArrayJob):
    var parent: Self.N
    var left: Self.L
    var right: Self.R
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Pair[Self.L, Self.R, Self.expensive]

    def _producer(ref self) -> ref[self] Self.N:
        return self.parent

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return C.pair(self)


@fieldwise_init
struct Plan[N: _Node](_Steps):
    """A reusable expression without storage, sizes or an executor.

    Build from input slots. Stages must be pure, repeatable and copyable.
    Binding copies the descriptors for referenced slots and the stored stages.
    Keep borrowed storage live and stable until the last use completes.

    Parameters:
        N: The inferred sequence of operations.
    """
    var _node: Self.N
    comptime _Parent = Self.N
    comptime _Default[C: _Natural] = C.Write[Self.N]
    comptime _Count[C: _Natural] = C.Length

    def _count[C: _Natural](self, request: Count) -> Self._Count[C]:
        return C.Length()

    def _producer(ref self) -> ref[self] Self.N:
        return self._node

    def _natural[C: _Natural](self) -> Self._Default[C]:
        return C.Write[Self.N]()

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

    def combine_all[P: ParallelMonoid](deinit self) -> _Rows[Self.N, _CombineAll[P]]:
        """Combine values in order, returning the monoid identity on empty input.

        Parameters:
            P: Explicit permission to regroup adjacent segments.

        Returns:
            A job producing one value of the algebra.
        """
        return _Rows(self._node^, _CombineAll[P]())

    def reduce[P: ParallelMonoid](deinit self) -> _Rows[Self.N, Reduction[P]]:
        """Describe an ordered reduction over a nonempty input.

        Parameters:
            P: Explicit permission to regroup adjacent segments.

        Returns:
            A job producing one value of the algebra.
        """
        return _Rows(self._node^, Reduction[P]())

    def prefix[P: ParallelMonoid, reverse: Bool = False, exclusive: Bool = False](
        deinit self, rows: Int,
    ) -> _Rows[Self.N, Prefix[P, reverse, exclusive]]:
        """Describe an ordered prefix and total for each row.

        Parameters:
            P: Explicit permission to regroup adjacent segments.
            reverse: Traverse each row from the end.
            exclusive: Exclude the element at the current position.

        Args:
            rows: Positive number of equal-length rows.

        Returns:
            A job producing row totals and prefixes in input positions.
        """
        return _Rows(self._node^, Prefix[P, reverse, exclusive](rows))

    def scan[
        C: Copyable & Deinitable, X: Copyable & Deinitable, Y: Copyable & Deinitable,
        //, step: def(var C, var X) thin -> Tuple[C, Y], reverse: Bool = False,
    ](deinit self, rows: Int) -> _Rows[Self.N, _Recurrence[C, X, Y, step, reverse]]:
        """Describe an ordered scan with one seed per row supplied at execution.

        Parameters:
            C: Inferred carry type.
            X: Inferred input type.
            Y: Inferred emission type.
            step: Static non-raising transition returning a carry and emission.
            reverse: Traverse each row from the end.

        Args:
            rows: Positive number of equal-length rows.

        Returns:
            A job producing final carries and emissions in input positions.
        """
        return _Rows(self._node^, _Recurrence(_scan[step, reverse](rows)))

    def take(deinit self, n: Int) -> Plan[_Slice[Self.N]]:
        """Keep at most n positions. A nonpositive count keeps none.

        Args:
            n: Number of positions, clipped to the current length at binding.

        Returns:
            A plan over up to the first n positions.
        """
        return Plan(_Slice(self._node^, 0, max(n, 0), 1, True))

    def drop(deinit self, n: Int) -> Plan[_Slice[Self.N]]:
        """Skip up to n positions. A nonpositive count skips none.

        Args:
            n: Number of positions, clipped to the current length at binding.

        Returns:
            A plan over the remaining positions.
        """
        return Plan(_Slice(self._node^, max(n, 0), Int.max, 1, True))

    def slice(deinit self, start: Int, stop: Int, step: Int = 1) -> Plan[_Slice[Self.N]]:
        """Record a half-open restriction checked at binding time.

        Args:
            start: First position.
            stop: Exclusive upper bound.
            step: Positive stride.

        Returns:
            A restricted plan.
        """
        return Plan(_Slice(self._node^, start, stop, step, False))

    comptime _Mapped[F: Unary & Copyable] = Plan[_Map[Self.N, F]]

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

    def zip_with[
        A: Movable & Deinitable, B: Movable & Deinitable, Y: Movable & Deinitable,
        R: _Node, //, f: def(var A, var B) thin -> Y,
    ](deinit self, var other: Plan[R]) -> Plan[_Zip[Self.N, R, type_of(_stage[f]())]]:
        """Combine corresponding positions with a static binary function."""
        return self^.zip_with(other^, _stage[f]())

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

    # Mojo requires defaulted parameters after L and R. Delegate so the
    # existing fork[expensive, L, R] parameter order remains available.
    def fork[L: Unary & Copyable, R: Unary & Copyable](
        deinit self, var left: L, var right: R,
    ) -> _Forked[Self.N, L, R, False]:
        """Read the shared producer directly for two independent dense maps."""
        return self^.fork[False](left^, right^)

    def fork[expensive: Bool, L: Unary & Copyable, R: Unary & Copyable](
        deinit self, var left: L, var right: R,
    ) -> _Forked[Self.N, L, R, expensive]:
        """Request two independent dense maps of the same scalar producer.

        Parameters:
            expensive: Store the shared producer once when true.
            L: First projection type.
            R: Second projection type.

        Args:
            left: Total stage for the first output.
            right: Total stage for the second output.

        Returns:
            A job for a Dense request returning two separately owned lists.
        """
        return _Forked[Self.N, L, R, expensive](self._node^, left^, right^)

    comptime _Filtered[P: Unary & Copyable] = _Query[Self.N, P, _Pass[P.Arg]]

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> _Query[Self.N, P, _Pass[P.Arg]]:
        """Keep matching values in input order, optionally mapping them later.

        Parameters:
            P: A total Boolean test.

        Args:
            predicate: The owned test.

        Returns:
            A guarded job for Count or Compact. Mapping it records a
            projection evaluated only for matches during compaction.
        """
        return self^.select(predicate^, _Pass[P.Arg]())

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


def slot[index: Int = 0]() -> Plan[_Input[index]] where index >= 0:
    """Refer to an input supplied when binding a job.

    Parameters:
        index: Zero-based input position. Omit it for the first input.

    Returns:
        A plan reading the input at that position.
    """
    return Plan(_Input[index]())


def _fits_axis(limit: Int) -> Bool:
    return limit <= Int(Int32.max)
