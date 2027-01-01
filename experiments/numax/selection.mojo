"""A predicate guards division on both targets, including empty results."""

from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from fp.arrays import Above, AtLeast, add, stage, positive_quotient
from fp.functions import compose, flow
from fp.callables import Unary
from fp.numax import indexed


def ratio(var x: Int32) -> Int64:
    return 120 // Int64(x)


@fieldwise_init
struct HostOnly(Unary, Copyable):
    comptime Arg = Int32
    comptime Out = Int32
    var offsets: List[Int32]

    def call(self, var x: Int32) -> Int32:
        return x + self.offsets[0]


# A user's native scalar descriptor also works inside a composition.
@fieldwise_init
struct Shift(Unary, Copyable, DevicePassable):
    comptime Arg = Int64
    comptime Out = Int64
    comptime device_type = Self
    var offset: Int64

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self](self, target)

    def call(self, var x: Int64) -> Int64:
        return x + self.offset


def double(var x: Int64) -> Int64:
    return x * 2


# Nested map result types resolve after specialization on Mojo 1.3.
def expect_values[
    T: Movable & Deinitable, E: Equatable & Writable & Movable & Deinitable,
](actual: List[T], expected: List[E]) raises:
    comptime assert T == E
    assert_equal(rebind[List[E]](actual), expected)


def check_composition(ctx: DeviceContext.Unknown) raises:
    var values: List[Int32] = [-1, 0, 1, 3, 7]
    var x = asarray(values^, ctx)
    for offset in [Int64(3), Int64(-4)]:
        var expected: List[Int64] = [120 + offset, 40 + offset, 17 + offset]
        var transform = flow(stage[ratio](), add(offset))
        var job = indexed().filter(Above(Int32(0))).map(transform^)
        var result = job.run(x)
        assert_true(result.context() == ctx)
        assert_equal(result.to_host(), expected)
        expect_values(job.run(x).to_host(), expected)
        var steps = indexed().filter(Above(Int32(0))).map[ratio]().map(add(offset))
        expect_values(steps.run(x).to_host(), expected)
        # Reversing the fields or dropping either capture changes the result.
        var reverse = compose(add(Int64(-1)), stage[double](), add(offset), stage[ratio]())
        var other = indexed().filter(Above(Int32(0))).map(reverse^)
        for i in range(len(expected)):
            expected[i] = expected[i] * 2 - 1
        expect_values(other.run(x).to_host(), expected)
        var extended = job^.map[double]().map(add(Int64(-1)))
        expect_values(extended.run(x).to_host(), expected)
        var custom = flow(stage[ratio](), Shift(offset))
        var nested = flow(custom^, stage[double](), add(Int64(-1)))
        var full = indexed().filter(Above(Int32(0))).map(nested^)
        expect_values(full.run(x).to_host(), expected)


def check(ctx: DeviceContext.Unknown) raises:
    check_composition(ctx)
    var items: List[Int32] = [2, 3, 4]
    var known = asarray(Span(items), ctx)
    var kept = indexed().filter(AtLeast(Int32.min)).map[ratio]()
    var none = indexed().filter(Above(Int32.max)).map[ratio]()
    assert_equal(kept.run(known).to_host(), [Int64(60), 40, 30])
    assert_equal(none.run(known).size(), 0)
    assert_equal(indexed().filter(Above(Int32.max)).map[ratio]().sum().run(known), Int64(0))
    var rejected = indexed().filter(Above(Int32.max)).map[ratio]().sum()
    assert_equal(rejected.run(items), Int64(0))
    var sentinel: List[Int64] = [-1, -2, -3, -4]
    var out = asarray(Span(sentinel), ctx)
    assert_equal(none.run_into(out, known), 0)
    assert_equal(out.to_host(), sentinel)
    assert_equal(kept.run_into(out, known), 3)
    assert_equal(out.to_host(), [Int64(60), 40, 30, -4])
    for n in [0, 1, 5, 1027, 65535, 65536]:
        var values = List[Int32](length=n, fill=0)
        var expected = List[Int64]()
        for i in range(n):
            if i % 3:
                values[i] = Int32(i)
                expected.append(Int64(120 // i))
        var x = asarray(values^, ctx)
        var query = indexed().filter(Above(Int32(0))).map[ratio]()
        var matches = query.run(x)
        assert_true(matches.context() == ctx)
        assert_equal(matches.to_host(), expected)
        # Carry a runtime scalar through a second static projection. The
        # guard must still run before division, even on an empty selection.
        var shifted = query^.map(add(Int64(n)))
        var values_out = shifted.run(x).to_host()
        assert_equal(len(values_out), len(expected))
        for i in range(len(expected)):
            assert_equal(Int64(values_out[i]), expected[i] + Int64(n))
        assert_equal(indexed().count().run(x), n)
        # The second predicate needs the projection. The initial guard
        # protects the division when counting as well as when collecting.
        var transform = compose(add(Int64(n)), stage[ratio]())
        var job = indexed().filter(Above(Int32(0))).map(transform^)
        var selected = job^.filter(Above(Int64(n + 40)))
        var kept = List[Int64]()
        for value in expected:
            if value > 40:
                kept.append(value + Int64(n))
        expect_values(selected.run(x).to_host(), kept)
        var minimum = 2 if n >= 65536 else 1
        if n > 0 and ctx.api() == "metal" and Int(optimization_level) < minimum:
            var rejected = False
            try:
                _ = selected^.count().run(x)
            except e:
                rejected = String("-O", minimum) in String(e)
            assert_true(rejected)
            continue
        var bounded = indexed().map(positive_quotient(Int32(120)))
        assert_equal(bounded^.filter(Above(Int32(120))).count().run(x), 0)
        assert_equal(indexed().filter(AtLeast(Int32.min)).count().run(x), n)
        assert_equal(shifted^.count().run(x), len(expected))
        assert_equal(selected^.count().run(x), len(kept))
        # The final projection would trap and cannot be a GPU operand.
        var trap = flow(HostOnly(List[Int32]()), stage[ratio]())
        var unused = indexed().filter(Above(Int32(-1))).map(trap^)
        assert_equal(unused^.count().run(x), n)
