"""Keep static functions out of the device argument list."""

from std.builtin.rebind import rebind_var
from fp.callables._receiver import _SharedUnaryRef, _unary_shared_as
from fp.functions.composition import flow
from fp.functions.pipeline import identity
from fp.callables._identity import Identity
from fp.callables.protocols import Unary, Binary
from fp.iteration._lanes import _ScalarFields
from fp.iteration._properties import _TransfersIntFacts, _IntFacts, _forget, _ScalarDType


@fieldwise_init
struct _Unary[
    A: Movable & Deinitable, R: Movable & Deinitable,
    function: def(var A) thin -> R,
](Unary, _ScalarFields):
    comptime Arg = Self.A
    comptime Out = Self.R

    @inline(.always)
    def call(self, var arg: Self.A) -> Self.R:
        return Self.function(arg^)


@fieldwise_init
struct _Binary[
    A: Movable & Deinitable, B: Movable & Deinitable, R: Movable & Deinitable,
    function: def(var A, var B) thin -> R,
](Binary, _ScalarFields):
    comptime First = Self.A
    comptime Second = Self.B
    comptime Out = Self.R

    @inline(.always)
    def call(self, var first: Self.A, var second: Self.B) -> Self.R:
        return Self.function(first^, second^)


@fieldwise_init
struct _WithScalar[
    A: Movable & Deinitable, R: Movable & Deinitable, dtype: DType,
    function: def(var A, var Scalar[dtype]) thin -> R,
    derive: def(_IntFacts, Scalar[dtype]) thin -> _IntFacts = _forget[_IntFacts, Scalar[dtype]],
](Unary, _ScalarFields, _TransfersIntFacts):
    comptime Arg = Self.A
    comptime Out = Self.R
    var value: Scalar[Self.dtype]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return Self.derive(source, self.value)

    @inline(.always)
    def call(self, var arg: Self.A) -> Self.R:
        return Self.function(arg^, self.value)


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
    return _Unary[A, R, function]()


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
    return _Binary[A, B, R, function]()


def stage[
    A: Movable & Deinitable, R: Movable & Deinitable, dtype: DType,
    //, function: def(var A, var Scalar[dtype]) thin -> R,
](value: Scalar[dtype]) -> _WithScalar[A, R, dtype, function]:
    """Bind a native scalar as the second argument of a static function.

    Parameters:
        A: The input type.
        R: The result type.
        dtype: The parameter dtype.
        function: A pure non-raising function known at compile time.

    Args:
        value: A scalar copied into the operation.

    Returns:
        A shared unary operation with a single scalar capture.
    """
    return _WithScalar[A, R, dtype, function](value)


# Both identities keep the original argument check at binding.
comptime _Pass[T: Movable & Deinitable] = type_of(stage[identity[T]]())
comptime _IsIdentity[F: Unary] = F == Identity[F.Arg] or (F.Arg == F.Out and F == _Pass[F.Arg])


# A reusable job stores copyable stages. A bound view can also consume
# move-only callables. Thin functions and scalar captures are copyable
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
        A: Movable & Deinitable, R: Movable & Deinitable, d: DType,
        //, f: def(var A, var Scalar[d]) thin -> R,
    ](deinit self, value: Scalar[d]) -> Self._Mapped[type_of(stage[f](value))]:
        """Bind a scalar as the second argument of a static function."""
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
        A: Movable & Deinitable, d: DType, //, f: def(var A, var Scalar[d]) thin -> Bool,
    ](deinit self, value: Scalar[d]) -> Self._Filtered[type_of(stage[f](value))]:
        """Bind a scalar as the second argument of a static predicate."""
        return self^.filter(stage[f](value))


trait _Fluent(_StaticMaps, _StaticFilters):
    def _static_map[G: Unary & Copyable](deinit self, var op: G) -> Self._Mapped[G]:
        return self^.map(op^)

    def map[F: Unary & Copyable](deinit self, var stage: F) -> Self._Mapped[F]: ...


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

    comptime _Unchanged = _IsIdentity[Self._Project] and Self._Project.Arg == Self._Test.Arg
    comptime _Skip[G: Unary] = _IsIdentity[G] and Self._Project.Out == G.Arg
    comptime _Then[G: Unary & Copyable]: Unary & Copyable = (
        G if Self._Unchanged else (Self._Project if Self._Skip[G] else _After[Self._Project, G])
    )

    comptime _Mapped[F: Unary & Copyable]: Movable & Deinitable = Self._With[
        Self._Test, Self._Then[F]
    ]
    comptime _Filtered[P: Unary & Copyable]: Movable & Deinitable = Self._With[
        _And[Self._Test, Self._Then[P]], Self._Project
    ]

    @staticmethod
    def _then[G: Unary & Copyable](var first: Self._Project, var next: G) -> Self._Then[G]:
        # Drop the identity before binding or encoding the job.
        comptime if Self._Unchanged:
            return rebind_var[Self._Then[G]](next^)
        elif Self._Skip[G]:
            return rebind_var[Self._Then[G]](first^)
        else:
            return rebind_var[Self._Then[G]](_After(first^, next^))

    def map[G: Unary & Copyable](deinit self, var stage: G) -> Self._Mapped[G]:
        """Append a projection that a final count can skip."""
        var (base, test, projection) = self^._parts()
        return rebind_var[Self._Mapped[G]](Self._build(base^, test^, Self._then(projection^, stage^)))

    def filter[Q: Unary & Copyable](deinit self, var predicate: Q) -> Self._Filtered[Q]:
        """Test the current projected value only after all preceding guards."""
        # Membership and output are separate native consumers. Both can
        # need the same pure stage. Copy its descriptor, never its results.
        var (base, first, projection) = self^._parts()
        var test = Self._then(projection.copy(), predicate^)
        return rebind_var[Self._Filtered[Q]](Self._build(base^, _And(first^, test^), projection^))
