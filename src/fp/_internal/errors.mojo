"""Exact native error identity and propagation shared by higher-order APIs."""
from std.builtin.rebind import rebind_var, downcast
from std.os import abort


comptime _NativeError[E: AnyType]: Movable & Deinitable = Never if E == Never else downcast[E, Movable & Deinitable]
"""An error type inferred under an `AnyType` bound, as a value-bounded parameter.

Inferring a pure function's error under a `Movable & Deinitable` bound yields an
uninhabited type that is not equal to `Never`, and the pinned compiler crashes on
a `try` around a call that raises it. A signature that catches a callback's
error infers it as `AnyType` and passes it on through this alias.
"""


struct _Errors[*Es: Movable & Deinitable]:
    """Select the first inhabited error. Each call still checks compatibility."""
    comptime Inhabited[T: Movable & Deinitable, index: Int] = T != Never
    comptime Raised = Self.Es.FilterIdx[Self.Inhabited[_, _]]()
    comptime First: Movable & Deinitable = Never if Self.Raised.length == 0 else Self.Raised[0]


comptime _CommonError[A: Movable & Deinitable, B: Movable & Deinitable] = B if A == Never else A


comptime _ErrorCompatible[E: AnyType, Actual: AnyType]: Bool = Actual == Never or Actual == E


# All operands are total type equalities. Eager Boolean evaluation preserves
# symbolic equality evidence during Mojo 1.2 native overload admission.
comptime _CommonErrorCompatible[A: AnyType, B: AnyType]: Bool = (A == B) | (A == Never) | (B == Never)


comptime _DefaultErrorAdmits[Selected: AnyType, Actual: AnyType]: Bool = (Selected == Error) | (Actual == Never) | (Actual == Selected)
"""Capture's default `Error` context admits a thin function's own error.

A thin pointer infers its exact error and rejects other signatures normally, so
it keeps that error in its Result. Native closures still raise the selected
error: inferring a closure's error crashes Mojo 1.2 on invalid conventions.
Any other selected error must match, as `_ErrorCompatible` requires.
"""


def _compatible[E: Movable & Deinitable, Actual: Movable & Deinitable]() -> Bool:
    comptime assert _ErrorCompatible[E, Actual], "callback errors: incompatible native error type; got " + reflect[Actual].name() + "; expected " + reflect[E].name() + "; use an explicit common error mapping"
    return True


def _absurd[T: Movable & Deinitable](value: Never) -> T:
    """Eliminate the native uninhabited type without inventing a value."""
    abort("native Never value is unreachable")


def _propagate_error[E: Movable & Deinitable, Actual: Movable & Deinitable](
    var error: Actual
) raises E -> Never where _ErrorCompatible[E, Actual]:
    """Move an admitted error unchanged; Never has no reachable error value."""
    comptime if Actual == Never:
        _absurd[Never](rebind[Never](error))
    else:
        raise rebind_var[E](error^)


# Call a plain function and raise its error as `E`. The function's error is
# inferred as `AnyType` and normalized (see `_NativeError`) before the `try`.
# Keep static loop and clause targets visible through normalization. A
# separate helper leaves an indirect function call in O0 Metal kernels.

@inline(.always)
def _forward[E: Movable & Deinitable, A: AnyType, O: Movable & Deinitable, X: AnyType](
    function: def(A) raises X thin -> O, a: A
) raises E -> O:
    comptime assert _ErrorCompatible[E, _NativeError[X]]
    var f = rebind[def(A) raises _NativeError[X] thin -> O](function)
    try:
        return f(a)
    except error:
        comptime assert _ErrorCompatible[E, type_of(error)]
        _propagate_error[E](error^)


@inline(.always)
def _forward_owned[E: Movable & Deinitable, A: Movable & Deinitable, O: Movable & Deinitable, X: AnyType](
    function: def(var A) raises X thin -> O, var a: A
) raises E -> O:
    comptime assert _ErrorCompatible[E, _NativeError[X]]
    var f = rebind[def(var A) raises _NativeError[X] thin -> O](function)
    try:
        return f(a^)
    except error:
        comptime assert _ErrorCompatible[E, type_of(error)]
        _propagate_error[E](error^)


@inline(.always)
def _forward[E: Movable & Deinitable, A: AnyType, B: AnyType, O: Movable & Deinitable, X: AnyType](
    function: def(A, B) raises X thin -> O, a: A, b: B
) raises E -> O:
    comptime assert _ErrorCompatible[E, _NativeError[X]]
    var f = rebind[def(A, B) raises _NativeError[X] thin -> O](function)
    try:
        return f(a, b)
    except error:
        comptime assert _ErrorCompatible[E, type_of(error)]
        _propagate_error[E](error^)


@inline(.always)
def _forward[E: Movable & Deinitable, A: AnyType, B: AnyType, C: AnyType, O: Movable & Deinitable, X: AnyType](
    function: def(A, B, C) raises X thin -> O, a: A, b: B, c: C
) raises E -> O:
    comptime assert _ErrorCompatible[E, _NativeError[X]]
    var f = rebind[def(A, B, C) raises _NativeError[X] thin -> O](function)
    try:
        return f(a, b, c)
    except error:
        comptime assert _ErrorCompatible[E, type_of(error)]
        _propagate_error[E](error^)
