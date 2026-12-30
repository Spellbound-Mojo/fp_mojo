"""Keep static functions out of the device argument list."""

from std.builtin.rebind import downcast
from fp.functions.pipeline import identity
from fp.callables._identity import Identity
from fp.callables.protocols import Unary, Binary
from fp.iteration._lanes import _ScalarFields
from fp.iteration._properties import _TransfersIntFacts, _IntFacts, _forget


trait _Operation:
    # Reflection hides thin functions. Keep evidence local to the operation
    # and propagate an opaque component through every composite.
    comptime _Symbol: String


def _symbol[F: Movable & Deinitable]() -> String:
    comptime if conforms_to(F, Unary) and _IsIdentity[downcast[F, Unary]]:
        return "identity/"
    elif conforms_to(F, _Operation):
        return downcast[F, _Operation]._Symbol
    else:
        return String("?/" if "<unprintable>" in reflect[F].name() else "native/")


def _label[name: StaticString]() -> String:
    comptime if String(name) == "":
        return "?/"
    # Length framing keeps a name distinct from a sequence of names.
    return String(String(name).byte_length()) + ":" + String(name) + "/"


@fieldwise_init
struct _Unary[
    A: Movable & Deinitable, R: Movable & Deinitable,
    function: def(var A) thin -> R, name: StaticString = "",
](Unary, _ScalarFields, _Operation):
    comptime _Symbol = _label[Self.name]()
    comptime Arg = Self.A
    comptime Out = Self.R

    @inline(.always)
    def call(self, var arg: Self.A) -> Self.R:
        return Self.function(arg^)


@fieldwise_init
struct _Binary[
    A: Movable & Deinitable, B: Movable & Deinitable, R: Movable & Deinitable,
    function: def(var A, var B) thin -> R, name: StaticString = "",
](Binary, _ScalarFields, _Operation):
    comptime _Symbol = _label[Self.name]()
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
    name: StaticString = "",
](Unary, _ScalarFields, _TransfersIntFacts, _Operation):
    comptime _Symbol = _label[Self.name]()
    comptime Arg = Self.A
    comptime Out = Self.R
    var value: Scalar[Self.dtype]

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        return Self.derive(source, self.value)

    @inline(.always)
    def call(self, var arg: Self.A) -> Self.R:
        return Self.function(arg^, self.value)


def _check_name[name: StaticString]():
    comptime assert not String(name).startswith("fp."), "stage: fp. is reserved for library stages"
    comptime assert "?" not in String(name), "stage: ? is reserved for opaque operations"


def stage[
    A: Movable & Deinitable, R: Movable & Deinitable,
    //, function: def(var A) thin -> R, name: StaticString = "",
]() -> _Unary[A, R, function, name=name]:
    """Adapt a static unary function for a map, predicate or projection.

    Parameters:
        A: The input type.
        R: The result type.
        function: A pure non-raising function known at compile time.
        name: Optional calibration key. Use a distinct name per operation.
            Empty keeps the function opaque. Reserve fp. for library stages
            and omit question marks.

    Returns:
        A shared operation with no runtime function pointer.
    """
    _check_name[name]()
    return _Unary[A, R, function, name=name]()


def stage[
    A: Movable & Deinitable, B: Movable & Deinitable, R: Movable & Deinitable,
    //, function: def(var A, var B) thin -> R, name: StaticString = "",
]() -> _Binary[A, B, R, function, name=name]:
    """Adapt a static function for a binary combination.

    Parameters:
        A: The left input type.
        B: The right input type.
        R: The result type.
        function: A pure non-raising function known at compile time.
        name: Optional calibration key. Use a distinct name per operation.
            Empty keeps the function opaque. Reserve fp. for library stages
            and omit question marks.

    Returns:
        A shared binary operation.
    """
    _check_name[name]()
    return _Binary[A, B, R, function, name=name]()


def stage[
    A: Movable & Deinitable, R: Movable & Deinitable, dtype: DType,
    //, function: def(var A, var Scalar[dtype]) thin -> R, name: StaticString = "",
](value: Scalar[dtype]) -> _WithScalar[A, R, dtype, function, name=name]:
    """Bind a native scalar as the second argument of a static function.

    Parameters:
        A: The input type.
        R: The result type.
        dtype: The parameter dtype.
        function: A pure non-raising function known at compile time.
        name: Optional calibration key. Use a distinct name per operation.
            Empty keeps the function opaque. Reserve fp. for library stages
            and omit question marks.

    Args:
        value: A scalar copied into the operation.

    Returns:
        A shared unary operation with a single scalar capture.
    """
    _check_name[name]()
    return _WithScalar[A, R, dtype, function, name=name](value)


# Both identities keep the original argument check at binding.
comptime _Pass[T: Movable & Deinitable] = type_of(stage[identity[T]]())
comptime _IsIdentity[F: Unary] = F == Identity[F.Arg] or (F.Arg == F.Out and F == _Pass[F.Arg])
