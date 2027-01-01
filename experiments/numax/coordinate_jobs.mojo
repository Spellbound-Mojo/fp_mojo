"""Exercise compositions as native jobs on the input context."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, empty_dyn
from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid, Above, add, stage
from fp.iteration import sum
from fp.numax import indexed
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true


def subtract(var x: Float32, var y: Float32) -> Float32:
    return x - y


def square(var x: Float32) -> Float32:
    return x * x


def shift(var x: Int32, var y: Int32) -> Int32:
    return x - y


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def total() -> type_of(sum[.int32, 1]()):
    return sum[.int32, 1]()


def advance(var carry: Int32, var x: Int32) -> Tuple[Int32, Int32]:
    return (carry + x, carry)


def centered() -> type_of(indexed().zip_with[shift](indexed[1]().map(add(Int32(1))).broadcast(axis=1))):
    return indexed().zip_with[shift](indexed[1]().map(add(Int32(1))).broadcast(axis=1))


def coordinates(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 6, 8], ctx)
    var offsets = Static[.int32, 2]([1, 5], ctx)
    var (sums, values) = centered().prefix[Add]().run(x, offsets)
    assert_equal(sums.to_host(), [Int32(0), 0])
    assert_equal(values.to_host(), [Int32(-1), -1, 0, -2, -2, 0])
    var extra = centered().zip_with[shift](indexed[2]())
    assert_equal(extra.run(x, offsets, x).to_host(), [Int32(-2), -2, -2, -6, -6, -6])
    var level = Int(optimization_level) if ctx.api() == "metal" else 3
    if level >= 2:
        var w = Static[.float32, 2, 3]([1, 2, 3, 4, 6, 8], ctx)
        var means = indexed().mean(axis=1).run(w)
        var deltas = indexed().zip_with[subtract](indexed[1]().broadcast(axis=1))
        var squares = deltas^.map[square]().sum(axis=1).run(w, means)
        assert_equal(squares.to_host(), [Float32(2), 8])
    if level >= 3:
        var selected = centered().filter(Above(Int32(0))).fold_rows[total]()
        assert_equal(selected.run(x, offsets).to_host(), [Int32(1), 2])
        var (last, before) = centered().scan[advance]().run(offsets, x, offsets)
        assert_equal(last.to_host(), offsets.to_host())
        assert_equal(before.to_host(), [Int32(1), 0, 0, 5, 3, 3])


def check(ctx: DeviceContext.Unknown) raises:
    coordinates(ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
