"""Recognizable operations with native scalar semantics and no runtime tags."""

from std.math import sqrt
from fp.functions.pipeline import identity
from fp.callables.protocols import Unary, Binary
from fp.iteration._lanes import _LaneOp, Above
from fp.iteration._selection import _MaskedProjection, _Rule
from fp.iteration._properties import _NativeScalar, _ScalarDType, _IntFacts, _as_int
from ._stages import _Unary, _Binary, _WithScalar, stage


def _add[d: DType](var x: Scalar[d], var y: Scalar[d]) -> Scalar[d]:
    return x + y


def add[d: DType](value: Scalar[d]) -> _WithScalar[Scalar[d], Scalar[d], d, _add[d]]:
    """Add with a constant right operand.

    Parameters:
        d: Native operand and result dtype.

    Args:
        value: The right operand copied into the stage.

    Returns:
        A unary stage computing `x + value`.
    """
    return stage[_add[d]](value)


def add[d: DType]() -> _Binary[Scalar[d], Scalar[d], Scalar[d], _add[d]]:
    """Add two inputs in slot order.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A binary stage computing `x + y`.
    """
    return stage[_add[d]]()


def _subtract[d: DType](var x: Scalar[d], var y: Scalar[d]) -> Scalar[d]:
    return x - y


def subtract[d: DType](value: Scalar[d]) -> _WithScalar[Scalar[d], Scalar[d], d, _subtract[d]]:
    """Subtract with a constant right operand.

    Parameters:
        d: Native operand and result dtype.

    Args:
        value: The right operand copied into the stage.

    Returns:
        A unary stage computing `x - value`.
    """
    return stage[_subtract[d]](value)


def subtract[d: DType]() -> _Binary[Scalar[d], Scalar[d], Scalar[d], _subtract[d]]:
    """Subtract two inputs in slot order.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A binary stage computing `x - y`.
    """
    return stage[_subtract[d]]()


def _multiply[d: DType](var x: Scalar[d], var y: Scalar[d]) -> Scalar[d]:
    return x * y


def multiply[d: DType](value: Scalar[d]) -> _WithScalar[Scalar[d], Scalar[d], d, _multiply[d]]:
    """Multiply with a constant right operand.

    Parameters:
        d: Native operand and result dtype.

    Args:
        value: The right operand copied into the stage.

    Returns:
        A unary stage computing `x * value`.
    """
    return stage[_multiply[d]](value)


def multiply[d: DType]() -> _Binary[Scalar[d], Scalar[d], Scalar[d], _multiply[d]]:
    """Multiply two inputs in slot order.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A binary stage computing `x * y`.
    """
    return stage[_multiply[d]]()


def _square[d: DType](var x: Scalar[d]) -> Scalar[d]:
    return x * x


def square[d: DType]() -> _Unary[Scalar[d], Scalar[d], _square[d]]:
    """Square the input.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A unary stage with the native operation's domain and precision.
    """
    return stage[_square[d]]()


def _square_root[d: DType](var x: Scalar[d]) -> Scalar[d]:
    return sqrt(x)


def square_root[d: DType]() -> _Unary[Scalar[d], Scalar[d], _square_root[d]]:
    """Take the native square root.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A unary stage with the native operation's domain and precision.
    """
    return stage[_square_root[d]]()


def _absolute[d: DType](var x: Scalar[d]) -> Scalar[d]:
    return abs(x)


def absolute[d: DType]() -> _Unary[Scalar[d], Scalar[d], _absolute[d]]:
    """Take the native absolute value.

    Parameters:
        d: Native operand and result dtype.

    Returns:
        A unary stage with the native operation's domain and precision.
    """
    return stage[_absolute[d]]()


def _convert[d: DType, result: DType](var x: Scalar[d]) -> Scalar[result]:
    return x.cast[result]()


def convert[d: DType, result: DType]() -> _Unary[Scalar[d], Scalar[result], _convert[d, result]]:
    """Convert an element with Mojo's native scalar cast.

    Parameters:
        d: Source dtype.
        result: Destination dtype.

    Returns:
        A unary stage with an explicit result type.
    """
    return stage[_convert[d, result]]()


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
    Scalar[d], Scalar[d], d, _quotient[d], _quotient_bounds[d],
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


# Reflection prints thin function arguments as <unprintable>. Distinguish
# their native identities at specialization time. A question mark prevents
# an unknown function from sharing another operation's measurements.
# The ordinary stage adapter also makes identity a valid launch operand.
comptime _Pass[T: Movable & Deinitable] = type_of(stage[identity[T]]())


def _unary_symbol[F: Unary & Copyable]() -> StaticString:
    comptime if _NativeScalar[F.Arg] and _NativeScalar[F.Out]:
        comptime d = _ScalarDType[F.Arg]
        comptime y = _ScalarDType[F.Out]
        comptime T = Scalar[d]
        comptime if F == _Pass[T]:
            return "identity/"
        elif F == type_of(convert[d, y]()):
            return "cast/"
        elif F == type_of(add(T(0))):
            return "add/"
        elif F == type_of(subtract(T(0))):
            return "sub/"
        elif F == type_of(multiply(T(0))):
            return "mul/"
        elif F == _Quotient[d]:
            return "guard/"
        elif F == type_of(square[d]()):
            return "square/"
        elif F == type_of(absolute[d]()):
            return "abs/"
        elif F == type_of(square_root[d]()):
            return "sqrt/"
    return "?/" if "<unprintable>" in reflect[F].name() else "native/"


def _binary_symbol[F: Binary & Copyable]() -> StaticString:
    comptime if _NativeScalar[F.First]:
        comptime d = _ScalarDType[F.First]
        comptime if F == type_of(add[d]()):
            return "add/"
        elif F == type_of(subtract[d]()):
            return "sub/"
        elif F == type_of(multiply[d]()):
            return "mul/"
    return "?/" if "<unprintable>" in reflect[F].name() else "native/"
