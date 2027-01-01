"""Check changes of logical sequence on host lists, spans and tensor views."""

from max.gpu.host import DeviceContext
from numax.core.tensor import Static, asarray, empty_dyn
from fp.arrays import Above, stage, add
from fp.arrays._jobs import _Following
from fp.numax import indexed
from std.testing import assert_equal, assert_true
from composed_jobs import label, subtract, widen
from coordinate_jobs import ratio


def selected(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [0, 3, -1, 5, 6]
    var x = asarray(Span(xs), ctx)
    var query = indexed().filter(Above(Int32(0))).map[ratio]()
    var job = _Following(query^, indexed().drop(1).take(2).map_with_index[label]())
    assert_equal(job.run(xs), [Int32(12), 20])
    assert_equal(job.run(Span(xs)), job.run(xs))
    assert_equal(job.run(x).to_host(), job.run(xs))
    var ys: List[Int32] = [1, 5]
    var y = asarray(Span(ys), ctx)
    var zip = _Following(indexed().filter(Above(Int32(0))), indexed().zip_with[subtract](indexed[1]()))
    assert_equal(zip.run(x, y).to_host(), [Int32(2), 0])
    assert_equal(zip.run(x, y).to_host(), zip.run(xs, ys))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(job.run(empty).size(), 0)
    var none = _Following(indexed().filter(Above(Int32.max)).map[ratio](), indexed().take(5))
    assert_equal(none.run(x).size(), 0)
    var invalid = _Following(indexed().filter(Above(Int32.max)), indexed().slice(0, 1))
    var refused = False
    try:
        _ = invalid.run(x)
    except:
        refused = True
    assert_true(refused)
    var sliced = _Following(indexed().filter(Above(Int32(0))), indexed().slice(0, 3, 2))
    assert_equal(sliced.run(x).to_host(), [Int32(3), 6])
    var one = Static[.int32, 1]([1], ctx)
    assert_equal(zip.run(x, one).to_host(), [Int32(2)])


def branched[store: Bool](ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [4, -1, 8, 2]
    var x = asarray(Span(xs), ctx)
    var pair = indexed().fork[store](stage[widen](), add(Int32(3)))
    var job = _Following(indexed().filter(Above(Int32(2))), pair^)
    var (a, b) = job.run(x)
    var (left, right) = job.run(xs)
    assert_equal(a.to_host(), left)
    assert_equal(b.to_host(), right)
    assert_equal(left, [Int64(8), 16])
    assert_equal(right, [Int32(7), 11])


def check(ctx: DeviceContext.Unknown) raises:
    selected(ctx)
    branched[False](ctx)
    branched[True](ctx)


def main() raises:
    from std.sys import has_accelerator
    comptime if has_accelerator():
        var gpu = DeviceContext()
        check(Static[.int32, 1](gpu).context())
    else:
        check(Static[.int32, 1]().context())
