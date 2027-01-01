"""Bind user parameters at runtime, leaving the operation static."""

from fp.arrays import stage
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.testing import assert_equal


@fieldwise_init
struct Affine(Copyable, DevicePassable):
    comptime device_type = Self
    var scale: Int32
    var offset: Int32

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self](self, target)


def apply(var x: Int32, var parameters: Affine) -> Int32:
    return parameters.scale * x + parameters.offset


def positive(var x: Int32, var parameters: Affine) -> Bool:
    return apply(x, parameters^) > 0


def check(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [1, 2, 3, 4]
    var x = asarray(Span(xs), ctx)
    var p = Affine(2, -4)
    var job = indexed().map[apply](p)
    p.offset = -6
    var expected: List[Int32] = [-2, 0, 2, 4]
    assert_equal(job.run(xs), expected)
    assert_equal(job.run(x).to_host(), expected)
    var query = indexed().filter[positive](p).map(stage[apply](p))
    assert_equal(query.run(x).to_host(), [Int32(2)])
