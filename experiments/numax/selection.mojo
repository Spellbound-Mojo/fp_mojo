"""A predicate guards division on both targets, including empty results."""

from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from fp.arrays import Above, add, stage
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


def double(var x: Int64) -> Int64:
    return x * 2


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
        assert_equal(job.run(x).to_host(), expected)
        var steps = indexed().filter(Above(Int32(0))).map[ratio]().map(add(offset))
        assert_equal(steps.run(x).to_host(), expected)
        # Reversing the fields or dropping either capture changes the result.
        var reverse = compose(add(Int64(-1)), stage[double](), add(offset), stage[ratio]())
        var other = indexed().filter(Above(Int32(0))).map(reverse^)
        for i in range(len(expected)):
            expected[i] = expected[i] * 2 - 1
        assert_equal(other.run(x).to_host(), expected)


def check(ctx: DeviceContext.Unknown) raises:
    check_composition(ctx)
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
        var minimum = 2 if n >= 65536 else 1
        if n > 0 and ctx.api() == "metal" and Int(optimization_level) < minimum:
            var rejected = False
            try:
                _ = shifted^.count().run(x)
            except e:
                rejected = String("-O", minimum) in String(e)
            assert_true(rejected)
            continue
        assert_equal(shifted^.count().run(x), len(expected))
        # The final projection would trap and cannot be a GPU operand.
        var unused = indexed().filter(Above(Int32(-1))).map(HostOnly(List[Int32]()))
        assert_equal(unused^.count().run(x), n)
