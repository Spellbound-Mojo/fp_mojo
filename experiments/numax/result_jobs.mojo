"""Compare bound consumers with explicit selection on the original context."""

from fp.arrays import Above, stage
from fp.numax import indexed
from fp.iteration import sum
from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from std.testing import assert_equal, assert_true
from std.sys.compile import optimization_level
from segment_jobs import digit, length, emit
from coordinate_jobs import advance


def summary() -> type_of(sum[.int32, 1]() & sum[.int32, 1]().take(1)):
    return sum[.int32, 1]() & sum[.int32, 1]().take(1)


def selected(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [0, 3, -1, 3, 2]
    var x = asarray(Span(xs), ctx)
    var p = Above(Int32(0))
    var last = indexed().filter(p.copy()).then(indexed().last())
    assert_equal(last.run(x).value(), Int32(2))
    assert_equal(last.run(xs).value(), Int32(2))
    from ordered import Add
    from composed_jobs import subtract
    from sequence_jobs import square
    var no = indexed().filter(Above(Int32.max)).then(indexed().first())
    assert_true(not no.run(x))
    assert_true(not no.run(Span(xs)))
    var yes = indexed().filter(p.copy()).then(indexed().contains(Int32(3)))
    assert_true(yes.run(x) and yes.run(xs))
    var extreme = indexed().filter(p.copy()).then(indexed().max_by[square]())
    assert_equal(extreme.run(x).value(), Int32(3))
    var dropped = indexed().filter(p.copy()).then(indexed().drop_while(Above(Int32(2))))
    assert_equal(dropped.run(x).to_host(), [Int32(2)])
    assert_equal(dropped.run(xs), [Int32(2)])
    var split = indexed().filter(p.copy()).then(indexed().partition(Above(Int32(2))))
    var (above, rest) = split.run(x)
    assert_equal(above.to_host(), [Int32(3), 3])
    assert_equal(rest.to_host(), [Int32(2)])
    var diff = indexed().zip_with[subtract](indexed[1]()).reduce_optional[Add]()
    var both = indexed().filter(p.copy()).then(diff^)
    var ys: List[Int32] = [1, 1]
    assert_equal(both.run(x, asarray(Span(ys), ctx)).value(), Int32(4))
    assert_equal(both.run(xs, ys).value(), Int32(4))
    var (keys, lengths) = indexed().filter(p.copy()).then(indexed().run_lengths()).run(x)
    assert_equal(keys.to_host(), [Int32(3), 2])
    assert_equal(lengths.to_host(), [Int64(2), 1])
    var expanded = indexed().filter(p.copy()).then(indexed().flat_map[length, emit]()).run(x)
    assert_equal(expanded.to_host(), [Int64(30), 31, 32, 30, 31, 32, 20, 21])
    if ctx.api() != "metal" or Int(optimization_level) >= 3:
        var g = indexed().filter(p.copy()).then(indexed().group_by[summary](stage[digit]()))
        var (ids, (sums, first)) = g.run(x)
        assert_equal(ids.to_host(), [Int32(0)])
        assert_equal(sums.to_host(), [Int32(8)])
        assert_equal(first.to_host(), [Int32(3)])
        var job = indexed().filter(p.copy()).then(indexed().scan[advance](1))
        var seeds: List[Int32] = [10]
        var (_, expected) = job.run(seeds, xs)
        assert_equal(expected, [Int32(10), 13, 16])
        var (state, values) = job.run(asarray(Span(seeds), ctx), x)
        assert_equal(values.to_host(), [Int32(10), 13, 16])
        assert_equal(state.to_host(), [Int32(18)])


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        selected(Static[.int32, 1](gpu).context())
    else:
        selected(Static[.int32, 1]().context())
