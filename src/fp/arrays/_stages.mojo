"""Keep static functions out of the device argument list."""

from fp.functions.pipeline import identity
from fp.callables._identity import Identity
from fp.callables.protocols import Unary, Binary
from fp.iteration._lanes import _ScalarFields
from fp.iteration._properties import _TransfersIntFacts, _IntFacts, _forget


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
