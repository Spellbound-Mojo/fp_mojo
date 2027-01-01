"""Compare composed array jobs on lists and contiguous tensor inputs."""

from fp.algebra import Monoid
from fp.arrays import Above, ParallelMonoid, add, stage
from fp.functions import flow
from fp.numax import indexed
from layout import TileTensor
from layout.layout import Layout, row_major
from std.utils.coord import Coord
from max.gpu.host import DeviceContext
from numax.core import TensorView
from numax.core.tensor import asarray
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true
from selection import HostOnly, ratio, Shift, expect_values
from ordered import Add, Ordered, advance


struct Greatest(Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return Int32.min

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return max(left, right)


struct OrderedMax(ParallelMonoid):
    comptime Algebra = Greatest


def widen(var x: Int32) -> Int64:
    return Int64(x) * 2


def check(ctx: DeviceContext.Unknown) raises:
    for n in [0, 1, 33, 1027]:
        var values = List[Int32](length=n, fill=0)
        for i in range(n):
            values[i] = Int32(i - 7)
        var x = asarray(Span(values), ctx)
        var offset = Int64(3 - n)
        var transform = flow(stage[widen](), Shift(offset))
        var job = indexed().map(transform^)
        var actual = job.run(x)
        assert_true(actual.context() == ctx)
        expect_values(actual.to_host(), rebind[List[Int64]](job.run(values)))
        var chain = indexed().map[widen]().map(add(offset))
        expect_values(chain.run(x).to_host(), actual.to_host())
        var total = chain^.sum()
        assert_equal(total.run(x), total.run(values))
        var shifted = indexed().map(add(Int32(7)))
        var first = shifted^.combine_all[Ordered]()
        assert_equal(first.run(x), Int32(1 if n > 1 else 0))

    for n in [0, 2, 5]:
        var raw: List[Int32] = [-1, 0, 3, 5, 10]
        var values = Span(raw)[:n]
        var x = asarray(values, ctx)
        var selected = indexed().filter(Above(Int32(0))).map[ratio]().sum()
        assert_equal(selected.run(x), Int64(76 if n == 5 else 0))
        var transform = flow(stage[ratio](), Shift(Int64(n)))
        var guarded = indexed().filter(Above(Int32(0))).map(transform^).sum()
        assert_equal(guarded.run(x), guarded.run(values))
        var first = indexed().filter(Above(Int32(0))).combine_all[Ordered]()
        assert_equal(first.run(x), Int32(3 if n == 5 else 0))

        var largest = indexed().filter(Above(Int32(0))).combine_all[OrderedMax]()
        assert_equal(largest.run(x), Int32(10) if n == 5 else Int32.min)

    positions(ctx)
    destinations(ctx)
    strides(ctx)
    rows(ctx)


def difference(var x: Int64, var y: Int16) -> Int64:
    return x - Int64(y)


def positions(ctx: DeviceContext.Unknown) raises:
    var values: List[Int32] = [7, 1, 2, 3, 4, 5, 6, 7, 8]
    var offsets: List[Int16] = [4, 1]
    var x = asarray(Span(values), ctx)
    var y = asarray(Span(offsets), ctx)
    var left = indexed().drop(1).take(7).map[widen]().slice(0, 7, 2)
    var zip = left^.zip_with[difference](indexed[1]())
    var expected: List[Int64] = [-2, 5]
    expect_values(zip.run(x, y).to_host(), expected)
    var filtered = indexed().map[widen]().slice(2, 8, 2).filter(Above(Int64(4)))
    var kept: List[Int64] = [8, 12]
    expect_values(filtered.run(x).to_host(), kept)
    assert_equal(indexed().drop(2).map[ratio]().count().run(x), 7)
    var skipped = indexed().map(HostOnly(List[Int32]())).take(3).count()
    assert_equal(skipped.run(x), 3)
    var q = indexed().drop(1).map[widen]().filter(Above(Int64(8)))
    if ctx.api() != "metal" or Int(optimization_level) >= 1:
        assert_equal(q^.count().run(x), 4)
    var invalid = False
    try:
        _ = indexed().slice(0, 10).count().run(x)
    except e:
        invalid = "slice" in String(e)
    assert_true(invalid)
    var total = zip^.sum()
    assert_equal(total.run(x, y), Int64(3))
    assert_equal(total.run(x, y), total.run(values, offsets))


def narrow(var x: Int32) -> Int16:
    return Int16(x)


def rows(ctx: DeviceContext.Unknown) raises:
    var seeds: List[Int32] = [100, -3]
    var initial = asarray(Span(seeds), ctx)
    for n in [0, 66]:
        var xs = List[Int32](length=n, fill=1)
        var x = asarray(Span(xs), ctx)
        var prefix = indexed().map(add(Int32(2))).prefix[Add, True, True](2)
        var (totals, parts) = prefix.run(x)
        var (expected, values) = prefix.run(xs)
        expect_values(totals.to_host(), rebind[List[Int32]](expected))
        expect_values(parts.to_host(), rebind[List[Int32]](values))
        var scan = indexed().map(add(Int32(2))).map[narrow]().scan[advance, True](2)
        if n and ctx.api() == "metal" and Int(optimization_level) < 3:
            var rejected = False
            try:
                _ = scan.run(initial, x)
            except e:
                rejected = "-O3" in String(e)
            assert_true(rejected)
        else:
            var (final, emissions) = scan.run(initial, x)
            var (states, reference) = scan.run(seeds, xs)
            expect_values(final.to_host(), rebind[List[Int32]](states))
            expect_values(emissions.to_host(), rebind[List[Float32]](reference))


def destinations(ctx: DeviceContext.Unknown) raises:
    var values: List[Int32] = [3, 5, -1, 7]
    var x = asarray(Span(values), ctx)
    var data: List[Int64] = [-1, -2, -3, -4]
    var out = asarray(Span(data), ctx)
    var job = indexed().drop(1).map[widen]()
    job.run_into(out, x)
    assert_equal(out.to_host(), [Int64(10), -2, 14, -4])
    var small = asarray(Span(data)[:2], ctx)
    var short = False
    try:
        job.run_into(small, x)
    except e:
        short = "too short" in String(e)
    assert_true(short)
    assert_equal(small.to_host(), [Int64(-1), -2])
    job.run_into(small, asarray(Span(values)[:0], ctx))
    assert_equal(small.to_host(), [Int64(-1), -2])

    # Distinct descriptors can still share the same storage.
    var a = TensorView(x.tile(), x.context())
    var b = TensorView(x.tile(), x.context())
    var aliased = False
    try:
        indexed().map(add(Int32(2))).run_into(a, b)
    except e:
        aliased = "disjoint" in String(e)
    assert_true(aliased)
    assert_equal(x.to_host(), values)


def strides(ctx: DeviceContext.Unknown) raises:
    var data: List[Int32] = [3, 99, 7, 99, 5, 99]
    var x = asarray(Span(data), ctx)
    var tile = x.tile()
    # Both views stay inside this six-element owner. The last read
    # overlaps the destination even though the first three slots do not.
    var t = TileTensor(tile.unsafe_ptr(), Layout(Coord(3), Coord(2)))
    var v = TensorView(t, ctx)
    assert_equal(indexed().map[widen]().run(v).to_host(), [Int64(6), 14, 10])
    assert_equal(indexed().slice(0, 3, 2).sum().run(v), Int32(8))
    var tail = TileTensor(tile.unsafe_ptr().unsafe_offset(4), row_major[2]())
    var target = TensorView(tail, ctx)
    var rejected = False
    try:
        indexed().drop(1).run_into(target, v)
    except e:
        rejected = "disjoint" in String(e)
    assert_true(rejected)
    assert_equal(x.to_host(), data)
