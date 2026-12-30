"""Keep static functions out of the device argument list."""

from fp.callables.protocols import Unary, Binary
from fp.iteration._lanes import _ScalarFields, _LaneOp, Above
from fp.iteration._properties import _TransfersIntFacts, _IntFacts, _as_int
from fp.iteration._selection import _MaskedProjection, _Rule


@fieldwise_init
struct _Unary[A: Movable & Deinitable, R: Movable & Deinitable, function: def(var A) thin -> R](
    Unary, _ScalarFields,
):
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
struct _Divide[dtype: DType](_LaneOp):
    comptime Input = Self.dtype
    comptime Output = Self.dtype
    var numerator: Scalar[Self.dtype]

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        return SIMD[Self.Output, w](self.numerator) // x


comptime _Guarded[d: DType] = _MaskedProjection[_Rule[Above[d], _Divide[d]]]


def _guarded_divide[d: DType](numerator: Scalar[d]) -> _Guarded[d]:
    return _MaskedProjection(_Rule(Above(Scalar[d](0)), _Divide(numerator)))


def _quotient[d: DType](var x: Scalar[d], var numerator: Scalar[d]) -> Scalar[d]:
    return _guarded_divide(numerator)(x)


@fieldwise_init
struct _WithScalar[
    A: Movable & Deinitable, R: Movable & Deinitable, dtype: DType,
    function: def(var A, var Scalar[dtype]) thin -> R,
](Unary, _ScalarFields, _TransfersIntFacts):
    comptime Arg = Self.A
    comptime Out = Self.R
    var value: Scalar[Self.dtype]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        comptime if Self == _Quotient[Self.dtype]:
            # A positive divisor moves the dividend toward zero or
            # leaves it unchanged. Rejected positions contribute zero.
            # Taking min/max avoids negating the signed minimum.
            var n = _as_int(self.value)
            return _IntFacts(.unknown, False, min(0, n), max(0, n))
        return _IntFacts.unknown()

    @inline(.always)
    def call(self, var arg: Self.A) -> Self.R:
        return Self.function(arg^, self.value)


comptime _Quotient[d: DType] = _WithScalar[Scalar[d], Scalar[d], d, _quotient[d]]


def stage[A: Movable & Deinitable, R: Movable & Deinitable, //, function: def(var A) thin -> R](
) -> _Unary[A, R, function]:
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
