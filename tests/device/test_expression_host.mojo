"""One generic job. Its host client needs neither MAX nor a GPU."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.testing import assert_equal, assert_true
from fp.arrays import Above as Greater, ArrayBinding, Expression, indexed, slot, stage
from fp.callables import Binary, Unary


trait Fields(DevicePassable, Copyable):
    """These test stages have only native scalar fields."""
    comptime device_type = Self

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self](self, target)


def offset_by(var x: Int16, var n: Int32) -> Int32:
    return n + Int32(x)


def divide_into(var x: Int16, var n: Int32) -> Int32:
    return n // Int32(x)


def difference(var a: Int32, var b: Int16) -> Int16:
    return Int16(a - Int32(b))


@fieldwise_init
struct Difference(Binary, Fields):
    comptime First = Int32
    comptime Second = Int16
    comptime Out = Int16

    def call(self, var a: Int32, var b: Int16) -> Int16:
        return difference(a, b)


comptime Above = Greater[.int16]


@fieldwise_init
struct Transform[divide: Bool](Unary, Fields):
    comptime Arg = Int16
    comptime Out = Int32
    var value: Int32

    def call(self, var arg: Int16) -> Int32:
        comptime if Self.divide:
            return divide_into(arg, self.value)
        else:
            return offset_by(arg, self.value)


def shift(x: Int32) -> Transform[False]:
    return Transform[False](x)


def job[L: ArrayBinding, R: ArrayBinding](
    var left: Expression[L], var right: Expression[R], offset: Int32, numerator: Int32,
) raises -> L.Sliced.Mapped[Transform[False]].Zipped[R, Difference].Selected[Above, Transform[True]]:
    var stop = len(left)
    return left^.slice(1, stop, 2).map(shift(offset)).zip_with(
        right^, Difference()
    ).select(Above(0), Transform[True](numerator))


def main() raises:
    var xs: List[Int16] = [99, 4, 99, 2, 99, 1, 99, 6, 99, 7]
    var ys: List[Int16] = [3, 4, 5, 3]
    var numerator = Int32(60)
    var query = job(Expression(indexed(Span(xs))), Expression(indexed(Span(ys))), 2, numerator)
    var plan = slot[0]().slice(1, 10, 2).map(stage[offset_by](Int32(2))).zip_with(
        slot[1](), stage[difference]()
    ).select(Above(0), stage[divide_into](numerator))
    assert_equal(plan.bind(indexed(Span(xs)), indexed(Span(ys))).count(), 2)
    var short: List[Int16] = [3]
    assert_equal(plan.bind(indexed(Span(xs)), indexed(Span(short))).count(), 1)
    var failed = False
    try:
        _ = plan.bind(indexed(Span(short)), indexed(Span(xs)))
    except:
        failed = True
    assert_true(failed)
    var dense = slot[1]().zip_with(slot[0](), Difference())
    var offsets: List[Int32] = [5, 2]
    var bound = dense.bind(indexed(Span(short)), indexed(Span(offsets)))
    assert_equal(len(bound), 1)
    assert_equal(bound^.into_binding().at(0).value(), 2)
    numerator = 1
    # Only [3, 0, -2, 5] survive the shorter zip. Guard the zero and
    # negative denominators and keep the captured numerator across uses.
    assert_equal(query.count(), 2)
    var output = List[Int32](length=4, fill=-1)
    var expected: List[Int32] = [20, 12, -1, -1]
    assert_equal(query.compact(output), 2)
    assert_equal(output, expected)
    assert_equal(query.count(), 2)
    var empty = job(Expression(indexed(Span(xs))), Expression(indexed(Span(ys)).slice(0, 0)), 2, numerator)
    assert_equal(empty.count(), 0)
    assert_equal(empty.compact(output), 0)
    assert_equal(output, expected)
    var rejected = False
    try:
        _ = Expression(indexed(Span(xs))).slice(0, len(xs), 0)
    except:
        rejected = True
    assert_true(rejected)
