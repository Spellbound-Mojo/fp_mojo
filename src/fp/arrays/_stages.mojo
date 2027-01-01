"""Keep static functions out of the device argument list."""

from std.builtin.rebind import downcast, rebind_var
from fp.iteration._views import _apply_independent
from fp.functions.pipeline import identity
from fp.callables._identity import Identity
from fp.callables.protocols import Unary
from fp.callables._static import _StageSource, _Binary, _DeviceValue, _ScalarFields, _Unary, _stage
from fp.iteration._properties import _TransfersIntFacts, _IntFacts, _forget, _ScalarDType


@fieldwise_init
struct _WithValue[
    A: Movable & Deinitable, R: Movable & Deinitable, P: Copyable & Deinitable,
    function: def(var A, var P) thin -> R,
    derive: def(_IntFacts, P) thin -> _IntFacts = _forget[_IntFacts, P],
](Unary, Copyable, _ScalarFields where _DeviceValue[P], _TransfersIntFacts):
    comptime Arg = Self.A
    comptime Out = Self.R
    var value: Self.P

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return Self.derive(source, self.value)

    @inline(.always)
    def call(self, var arg: Self.A) -> Self.R:
        return Self.function(arg^, self.value.copy())


def stage[
    A: Movable & Deinitable, R: Movable & Deinitable,
    //, function: def(var A) thin -> R,
]() -> _Unary[A, R, function]:
    """Adapt a static unary function for a map, predicate or projection.

    Parameters:
        A: The input type.
        R: The result type.
        function: A pure non-raising function known at compile time.

    Returns:
        A shared operation with no runtime function pointer.
    """
    return _stage[function]()


def stage[
    A: Movable & Deinitable, B: Movable & Deinitable, R: Movable & Deinitable,
    //, function: def(var A, var B) thin -> R,
]() -> _Binary[A, B, R, function]:
    """Adapt a static function for a binary combination.

    Parameters:
        A: The left input type.
        B: The right input type.
        R: The result type.
        function: A pure non-raising function known at compile time.

    Returns:
        A shared binary operation.
    """
    return _stage[function]()


def stage[
    A: Movable & Deinitable, R: Movable & Deinitable, P: Copyable & Deinitable,
    //, function: def(var A, var P) thin -> R,
](value: P) -> _WithValue[A, R, P, function]:
    """Bind a copyable value as the second argument of a static function.

    Each call gets a fresh copy of the stored value. Use a pure,
    non-raising function.

    Examples:
        ```mojo
        var shifted = indexed().map(stage[shift](Int32(2)))
        assert_equal(shifted.run(xs), [Int32(1), 5, 2, 9])
        ```

    See also:
        `docs/examples/array_job.mojo`

    Parameters:
        A: The input type.
        R: The result type.
        P: The parameter type. Device execution requires a trivial value
            with a matching native device representation.
        function: A pure non-raising function known at compile time.

    Args:
        value: A value copied into the operation.

    Returns:
        A shared unary operation with one bound parameter.
    """
    return _WithValue[A, R, P, function](value.copy())


# Both identities keep the original argument check at binding.
comptime _Pass[T: Movable & Deinitable] = type_of(stage[identity[T]]())
comptime _IsIdentity[F: Unary] = F == Identity[F.Arg] or (F.Arg == F.Out and F == _Pass[F.Arg])


# A reusable job stores copyable stages. A bound view can also consume
# move-only callables. Thin functions and the bound values are copyable
# in both cases, so share their adaptation without narrowing either API.
trait _StaticMaps(Movable, Deinitable):
    comptime _Mapped[F: Unary & Copyable]: Movable & Deinitable

    def _static_map[F: Unary & Copyable](deinit self, var op: F) -> Self._Mapped[F]: ...

    def map[A: Movable & Deinitable, R: Movable & Deinitable, //, f: def(var A) thin -> R](
        deinit self,
    ) -> Self._Mapped[type_of(stage[f]())]:
        """Map a static function without storing a function pointer."""
        return self^._static_map(stage[f]())

    def map[
        A: Movable & Deinitable, R: Movable & Deinitable, Parameter: Copyable & Deinitable,
        //, f: def(var A, var Parameter) thin -> R,
    ](deinit self, value: Parameter) -> Self._Mapped[type_of(stage[f](value))]:
        """Bind a copyable value as the second argument of a static function."""
        return self^._static_map(stage[f](value))


trait _StaticFilters(Movable, Deinitable):
    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable

    def filter[P: Unary & Copyable](deinit self, var predicate: P) -> Self._Filtered[P]: ...

    def filter[A: Movable & Deinitable, //, f: def(var A) thin -> Bool](
        deinit self,
    ) -> Self._Filtered[type_of(stage[f]())]:
        """Keep positions accepted by a static predicate."""
        return self^.filter(stage[f]())

    def filter[
        A: Movable & Deinitable, Parameter: Copyable & Deinitable, //, f: def(var A, var Parameter) thin -> Bool,
    ](deinit self, value: Parameter) -> Self._Filtered[type_of(stage[f](value))]:
        """Bind a copyable value as the second argument of a static predicate."""
        return self^.filter(stage[f](value))


trait _Fluent(_StaticMaps, _StaticFilters):
    def _static_map[G: Unary & Copyable](deinit self, var op: G) -> Self._Mapped[G]:
        return self^.map(op^)

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Self._Mapped[F]: ...


comptime _DeviceStage[F: Unary & Copyable] = _DeviceValue[F]


@fieldwise_init
struct _After[F: Unary & Copyable, G: Unary & Copyable](
    Unary, _StageSource, Copyable, _ScalarFields where _DeviceStage[F] and _DeviceStage[G],
):
    comptime Arg = Self.F.Arg
    comptime Out = Self.G.Out
    var first: Self.F
    var second: Self.G
    comptime _Stage = Self.F

    def _stage_value(ref self) -> ref[self] Self.F:
        return self.first

    @inline(.always)
    def call(self, var x: Self.Arg) -> Self.Out:
        # Borrow the fields directly. On Metal at -O0, building a flow of
        # pointer views here lost scalar captures. Indexed invocation keeps
        # the same shared receivers without copying either stage.
        return _apply_independent(self.second, _apply_independent(self.first, x^))


@fieldwise_init
struct _And[P: Unary & Copyable, Q: Unary & Copyable](
    Unary, Copyable, _ScalarFields where _DeviceStage[P] and _DeviceStage[Q],
):
    # Membership runs on native scalars. The second test may contain a
    # partial projection, so even a SIMD lane must pass the first test.
    comptime Arg = Scalar[_ScalarDType[Self.P.Arg]]
    comptime Out = Bool
    var first: Self.P
    var second: Self.Q

    @inline(.always)
    def call(self, var x: Self.Arg) -> Bool:
        comptime assert Self.P.Out == Bool and Self.Q.Out == Bool
        if not rebind_var[Bool](_apply_independent(self.first, x)):
            return False
        return rebind_var[Bool](_apply_independent(self.second, x))


# Guarded plans and composed tensor arguments concatenate the same pair
# of projections. Preserve the input check when dropping an identity.
struct _Append[A: Movable & Deinitable, F: Unary & Copyable, G: Unary & Copyable]:
    comptime _Unchanged = _IsIdentity[Self.F] and Self.F.Arg == Self.A
    comptime _Skip = _IsIdentity[Self.G] and Self.F.Out == Self.G.Arg
    comptime Result: Unary & Copyable = (
        Self.G if Self._Unchanged else (Self.F if Self._Skip else _After[Self.F, Self.G])
    )

    @staticmethod
    def join(var first: Self.F, var next: Self.G) -> Self.Result:
        comptime if Self._Unchanged:
            return rebind_var[Self.Result](next^)
        elif Self._Skip:
            return rebind_var[Self.Result](first^)
        else:
            return rebind_var[Self.Result](_After(first^, next^))


def _present[T: Movable & Deinitable](var x: Optional[T]) -> Bool:
    return Bool(x)


def _payload[T: Movable & Deinitable](var x: Optional[T]) -> T:
    # The guard validated this same position with the same pure stage.
    return x.take()


# Only filter_map constructs this private payload extraction. Keep its
# source available across subsequent projections, independent of the
# shorter predicate used for counting.
struct _OptionalRead[F: Unary & Copyable]:
    comptime Source = downcast[Self.F, _StageSource]._Stage if conforms_to(Self.F, _StageSource) else Self.F
    comptime Present = Self.F == _After[Self.Source, type_of(_stage[_payload[Self.F.Out]]())]

    @staticmethod
    def read(f: Self.F) -> Self.Source:
        return rebind_var[Self.Source](rebind[downcast[Self.F, _StageSource]](f)._stage_value().copy())


@fieldwise_init
struct _OnPresent[G: Unary & Copyable, filtering: Bool](
    Unary, Copyable, _ScalarFields where _DeviceStage[G],
):
    comptime Arg = Optional[Self.G.Arg]
    comptime Out = Optional[Self.G.Arg if Self.filtering else Self.G.Out]
    var stage: Self.G

    @inline(.always)
    def call(self, var item: Self.Arg) -> Self.Out:
        if not item:
            return None
        comptime if Self.filtering:
            comptime assert Self.G.Out == Bool
            comptime T = downcast[Self.G.Arg, Copyable & Deinitable]
            var value = rebind[T](item.value()).copy()
            if rebind_var[Bool](_apply_independent(self.stage, rebind_var[Self.G.Arg](value^))):
                return rebind_var[Self.Out](item^)
            return None
        else:
            return rebind_var[Self.Out](Optional(_apply_independent(self.stage, item.take())))


struct _NextRead[F: Unary & Copyable, G: Unary & Copyable, filtering: Bool]:
    comptime Read = _After[_OptionalRead[Self.F].Source, _OnPresent[Self.G, Self.filtering]]
    comptime T = Self.F.Out if Self.filtering else Self.G.Out
    comptime Project = _After[Self.Read, type_of(_stage[_payload[Self.T]]())]
    comptime Test = _After[Self.Read, type_of(_stage[_present[Self.T]]())]

    @staticmethod
    def append(f: Self.F, var g: Self.G) -> Self.Read:
        comptime assert Self.F.Out == Self.G.Arg and Self.G.Error == Never
        return _After(_OptionalRead[Self.F].read(f), _OnPresent[Self.G, Self.filtering](g^))


# Composition depends only on the predicate and projection. A reusable
# plan retains its node, while an indexed selection owns a borrowed view.
trait _GuardChain(_Fluent):
    comptime _Test: Unary & Copyable
    comptime _Project: Unary & Copyable
    comptime _Base: Movable & Deinitable
    comptime _With[Q: Unary & Copyable, G: Unary & Copyable]: Movable & Deinitable

    def _parts(deinit self) -> Tuple[Self._Base, Self._Test, Self._Project]: ...

    @staticmethod
    def _build[Q: Unary & Copyable, G: Unary & Copyable](
        var parent: Self._Base, var predicate: Q, var projection: G,
    ) -> Self._With[Q, G]: ...

    comptime _Join[G: Unary & Copyable] = _Append[Self._Test.Arg, Self._Project, G]
    comptime _Optional = _OptionalRead[Self._Project].Present
    comptime _Next[G: Unary & Copyable, filtering: Bool] = _NextRead[Self._Project, G, filtering]
    comptime _Mapped[F: Unary & Copyable]: Movable & Deinitable = Self._With[
        Self._Test, Self._Next[F, False].Project if Self._Optional else Self._Join[F].Result
    ]
    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable = Self._With[
        Self._Next[P, True].Test if Self._Optional else _And[Self._Test, Self._Join[P].Result],
        Self._Next[P, True].Project if Self._Optional else Self._Project,
    ]

    def map[G: Unary & Copyable](deinit self, var stage: G) -> Self._Mapped[G]:
        """Append a projection that a final count can skip."""
        var (base, test, projection) = self^._parts()
        comptime if Self._Optional:
            var read = _NextRead[Self._Project, G, False].append(projection, stage^)
            var next = _After(read^, _stage[_payload[G.Out]]())
            return rebind_var[Self._Mapped[G]](Self._build(base^, test^, next^))
        else:
            var next = _Append[Self._Test.Arg, Self._Project, G].join(projection^, stage^)
            return rebind_var[Self._Mapped[G]](Self._build(base^, test^, next^))

    def filter[Q: Unary & Copyable](deinit self, var predicate: Q) -> Self._Filtered[Q]:
        """Test the current projected value only after all preceding guards."""
        var (base, first, projection) = self^._parts()
        comptime if Self._Optional:
            var read = _NextRead[Self._Project, Q, True].append(projection, predicate^)
            var test = _After(read.copy(), _stage[_present[Self._Project.Out]]())
            var next = _After(read^, _stage[_payload[Self._Project.Out]]())
            return rebind_var[Self._Filtered[Q]](Self._build(base^, test^, next^))
        else:
            var test = _Append[Self._Test.Arg, Self._Project, Q].join(projection.copy(), predicate^)
            return rebind_var[Self._Filtered[Q]](Self._build(base^, _And(first^, test^), projection^))
