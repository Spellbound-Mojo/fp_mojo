"""Recognizable operations with native scalar semantics and no runtime tags."""

from std.math import sqrt
from fp.iteration._lanes import _LaneOp, Above
from fp.iteration._selection import _MaskedProjection, _Rule
from fp.iteration._properties import _IntFacts, _as_int
from ._stages import _Unary, _Binary, _WithScalar


def _add[d: DType](var x: Scalar[d], var y: Scalar[d]) -> Scalar[d]:
    return x + y


comptime _AddBy[d: DType] = _WithScalar[Scalar[d], Scalar[d], d, _add[d], name="fp.add"]


def add[d: DType](value: Scalar[d]) -> _AddBy[d]:
    """Add with a constant right operand.

    Parameters:
        d: Native operand and result dtype.

    Args:
        value: The right operand copied into the stage.

    Returns:
        A unary stage computing `x + value`.
    """
    return _AddBy[d](value)


comptime _Add[d: DType] = _Binary[Scalar[d], Scalar[d], Scalar[d], _add[d], name="fp.add"]


def add[d: DType]() -> _Add[d]:
    """Add two inputs in slot order.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A binary stage computing `x + y`.
    """
    return _Add[d]()


def _subtract[d: DType](var x: Scalar[d], var y: Scalar[d]) -> Scalar[d]:
    return x - y


comptime _SubtractBy[d: DType] = _WithScalar[Scalar[d], Scalar[d], d, _subtract[d], name="fp.subtract"]


def subtract[d: DType](value: Scalar[d]) -> _SubtractBy[d]:
    """Subtract with a constant right operand.

    Parameters:
        d: Native operand and result dtype.

    Args:
        value: The right operand copied into the stage.

    Returns:
        A unary stage computing `x - value`.
    """
    return _SubtractBy[d](value)


comptime _Subtract[d: DType] = _Binary[Scalar[d], Scalar[d], Scalar[d], _subtract[d], name="fp.subtract"]


def subtract[d: DType]() -> _Subtract[d]:
    """Subtract two inputs in slot order.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A binary stage computing `x - y`.
    """
    return _Subtract[d]()


def _multiply[d: DType](var x: Scalar[d], var y: Scalar[d]) -> Scalar[d]:
    return x * y


comptime _MultiplyBy[d: DType] = _WithScalar[Scalar[d], Scalar[d], d, _multiply[d], name="fp.multiply"]


def multiply[d: DType](value: Scalar[d]) -> _MultiplyBy[d]:
    """Multiply with a constant right operand.

    Parameters:
        d: Native operand and result dtype.

    Args:
        value: The right operand copied into the stage.

    Returns:
        A unary stage computing `x * value`.
    """
    return _MultiplyBy[d](value)


comptime _Multiply[d: DType] = _Binary[Scalar[d], Scalar[d], Scalar[d], _multiply[d], name="fp.multiply"]


def multiply[d: DType]() -> _Multiply[d]:
    """Multiply two inputs in slot order.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A binary stage computing `x * y`.
    """
    return _Multiply[d]()


def _square[d: DType](var x: Scalar[d]) -> Scalar[d]:
    return x * x


comptime _Square[d: DType] = _Unary[Scalar[d], Scalar[d], _square[d], name="fp.square"]


def square[d: DType]() -> _Square[d]:
    """Square the input.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A unary stage with the native operation's domain and precision.
    """
    return _Square[d]()


def _square_root[d: DType](var x: Scalar[d]) -> Scalar[d]:
    return sqrt(x)


comptime _SquareRoot[d: DType] = _Unary[Scalar[d], Scalar[d], _square_root[d], name="fp.square_root"]


def square_root[d: DType]() -> _SquareRoot[d]:
    """Take the native square root.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A unary stage with the native operation's domain and precision.
    """
    return _SquareRoot[d]()


def _absolute[d: DType](var x: Scalar[d]) -> Scalar[d]:
    return abs(x)


comptime _Absolute[d: DType] = _Unary[Scalar[d], Scalar[d], _absolute[d], name="fp.absolute"]


def absolute[d: DType]() -> _Absolute[d]:
    """Take the native absolute value.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A unary stage with the native operation's domain and precision.
    """
    return _Absolute[d]()


def _convert[d: DType, result: DType](var x: Scalar[d]) -> Scalar[result]:
    return x.cast[result]()


comptime _Convert[d: DType, result: DType] = _Unary[Scalar[d], Scalar[result], _convert[d, result], name="fp.convert"]


def convert[d: DType, result: DType]() -> _Convert[d, result]:
    """Convert an element with Mojo's native scalar cast.

    Parameters:
        d: Source dtype.
        result: Destination dtype.

    Returns:
        A unary stage with an explicit result type.
    """
    return _Convert[d, result]()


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


def _quotient_bounds[d: DType](source: _IntFacts, numerator: Scalar[d]) -> _IntFacts:
    # Positive divisors move the dividend toward zero or leave it unchanged.
    # Include rejected positions without negating the signed minimum.
    var n = _as_int(numerator)
    return _IntFacts(.unknown, False, min(0, n), max(0, n))


comptime _Quotient[d: DType] = _WithScalar[
    Scalar[d], Scalar[d], d, _quotient[d], _quotient_bounds[d], name="fp.positive_quotient",
]


def positive_quotient[d: DType](numerator: Scalar[d]) -> _Quotient[d]:
    """Divide by positive inputs only, emitting zero elsewhere.

    Parameters:
        d: Native integer dtype.

    Args:
        numerator: The dividend for a floor division.

    Returns:
        A total dense stage preserving every position.
    """
    return _Quotient[d](numerator)
