"""Store known functions in type parameters and pass only their data to a device."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from .protocols import Binary, Unary


trait _ScalarFields(DevicePassable, Copyable):
    """Encode only native scalar fields. The operation itself is static."""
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
