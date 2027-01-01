"""A predicate guards division on both targets, including empty results."""

from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.testing import assert_equal, assert_true
from fp.arrays import Above
from fp.callables import Unary
from fp_numax import indexed


def ratio(var x: Int32) -> Int64:
    return 120 // Int64(x)


@fieldwise_init
struct HostOnly(Unary, Copyable):
    comptime Arg = Int32
    comptime Out = Int32
    var offsets: List[Int32]

    def call(self, var x: Int32) -> Int32:
        return x + self.offsets[0]


def check(ctx: DeviceContext.Unknown) raises:
    for n in [0, 1, 5, 1027]:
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
        assert_equal(indexed().count().run(x), n)
        assert_equal(query^.count().run(x), len(expected))
        # The final projection would trap and cannot be a GPU operand.
        var unused = indexed().filter(Above(Int32(-1))).map(HostOnly(List[Int32]()))
        assert_equal(unused^.count().run(x), n)
