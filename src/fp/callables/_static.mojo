"""Store known functions in type parameters and pass only their data to a device."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.builtin.rebind import downcast
from fp._internal.native_collections import _TrivialArrayElement
from std.memory import MutOpaquePointer
from .protocols import Binary, Unary


# A nested argument can keep its native storage only when the device
# representation matches and the copy and destruction are unobservable.
comptime _DeviceValue[F: Movable & Deinitable] = (
    conforms_to(F, DevicePassable) and _TrivialArrayElement[F]
    and downcast[F, DevicePassable].device_type == F
)


trait _StageSource:
    """Expose a nested unary stage without erasing its native argument type."""
    comptime _Stage: Unary & Copyable

    def _stage_value(ref self) -> ref[self] Self._Stage: ...


trait _ScalarFields(DevicePassable, Copyable):
    """Encode native fields recursively. The operation itself is static."""
    comptime device_type = Self

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self](self, target)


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


# Mojo resolves function parameters at the native signature. Keep the
# construction here so iteration can adapt functions without importing arrays.
def _stage[
    A: Movable & Deinitable, R: Movable & Deinitable,
    //, function: def(var A) thin -> R,
]() -> _Unary[A, R, function]:
    return _Unary[A, R, function]()


def _stage[
    A: Movable & Deinitable, B: Movable & Deinitable, R: Movable & Deinitable,
    //, function: def(var A, var B) thin -> R,
]() -> _Binary[A, B, R, function]:
    return _Binary[A, B, R, function]()
