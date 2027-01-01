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


def accumulate(var carry: Int32, var item: Int32) -> Tuple[Int32, Int32]:
    return (carry + item, carry)


def axes(ctx: DeviceContext.Unknown) raises:
    from fp.numax._matrix import _matrix
    from fp.numax._targets import _apply
    from fp.numax._ordered import _FoldEach
    from fp.numax._scan import _scan
    from fp.numax import _MatrixOrdered
    from ordered import Add
    from coordinate_jobs import total
    from std.sys.compile import optimization_level
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var seed = Static[.int32, 3]([10, 20, 30], ctx)
    var plan = indexed()
    var shape = _matrix[False](0, x)
    var prefix = _MatrixOrdered[type_of(plan).N, Add, False, False, True](plan._producer().copy(), 0)
    var (sums, incl) = prefix.run(x)
    assert_equal(sums.to_host(), [Int32(5), 7, 9])
    assert_equal(incl.to_host(), [Int32(1), 2, 3, 5, 7, 9])
    assert_equal(incl.dim_at(0), 2)
    assert_equal(incl.dim_at(1), 3)
    var back = _MatrixOrdered[type_of(plan).N, Add, True, True, True](plan._producer().copy(), 0)
    var (_, excl) = back.run(x)
    assert_equal(excl.to_host(), [Int32(4), 5, 6, 0, 0, 0])
    var zero = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var (empty, out) = prefix.run(zero)
    assert_equal(empty.to_host(), [Int32(0), 0, 0])
    assert_equal(out.dim_at(1), 3)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    comptime Job = type_of(indexed().scan[accumulate]())
    var (final, values) = _scan[True, Job.R](plan._producer(), shape, seed, x)
    assert_equal(values.to_host(), [Int32(10), 20, 30, 11, 22, 33])
    assert_equal(final.to_host(), [Int32(15), 27, 39])
    var action = _FoldEach[type_of(total()), total, NoneType](shape)
    assert_equal(_apply[True](plan._producer(), action, x).to_host(), sums.to_host())


def pair(var x: Tuple[Optional[Int32], Optional[Int32]]) -> Int32:
    return x[0].or_else(Int32(0)) + x[1].or_else(Int32(0))


def joining(ctx: DeviceContext.Unknown) raises:
    from fp.arrays._plan import _Join
    from fp.arrays import Plan
    var xs: List[Int32] = [1, 2, 3]
    var ys: List[Int32] = [7, 8]
    var x = asarray(Span(xs), ctx)
    var y = asarray(Span(ys), ctx)
    var left = indexed().drop(1)
    var right = indexed[1]()
    var job = Plan(_Join[type_of(left).N, type_of(right).N, True](left^._take(), right^._take())).slice(1, 4)
    assert_equal(job.run(x, y).to_host(), [Int32(3), 7, 8])
    assert_equal(job.run(xs, ys), job.run(x, y).to_host())
    var first = indexed()
    var other = indexed[1]()
    var align = Plan(_Join[type_of(first).N, type_of(other).N, False](first^._take(), other^._take())).map[pair]()
    assert_equal(align.run(x, y).to_host(), [Int32(8), 10, 3])
    assert_equal(align.run(y, x).to_host(), align.run(ys, xs))
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    assert_equal(align.run(x, empty).to_host(), xs)
    assert_equal(align.run(empty, y).to_host(), ys)
    assert_equal(align.run(empty, empty).size(), 0)


def endpoints(ctx: DeviceContext.Unknown) raises:
    from fp.arrays._jobs import _Endpoint, _Match
    var xs: List[Int32] = [0, -1, 5, 2, 7]
    var x = asarray(Span(xs), ctx)
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var input = indexed()
    var first = _Endpoint[type_of(input).N, False](input^._take())
    assert_equal(first.run(x).value(), 0)
    assert_equal(first.run(xs).value(), 0)
    assert_true(not first.run(empty))
    var slice = indexed().slice(1, 5, 2).map[widen]()
    var last = _Endpoint[type_of(slice).N, True](slice^._take())
    assert_equal(last.run(x).value(), 4)
    assert_equal(last.run(Span(xs)).value(), 4)
    var query = indexed().filter(Above(Int32(0))).map[ratio]().filter(Above(Int32(20)))
    var found = _Match(query^)
    assert_equal(found.run(x).value(), 30)
    assert_equal(found.run(xs).value(), 30)
    assert_true(not found.run(empty))


def segments(ctx: DeviceContext.Unknown) raises:
    from fp.numax._segments import _runs
    var x = Static[.int32, 7]([4, 4, 2, 4, 5, 5, 5], ctx)
    var (keys, lengths) = _runs(x)
    assert_equal(keys.to_host(), [Int32(4), 2, 4, 5])
    assert_equal(lengths.to_host(), [Int64(2), 1, 1, 3])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (a, b) = _runs(empty)
    assert_equal(a.size() + b.size(), 0)
    var equal = empty_dyn[.int32, 1](1031, ctx=ctx)
    var (c, d) = _runs(equal)
    assert_equal(c.to_host(), [Int32(0)])
    assert_equal(d.to_host(), [Int64(1031)])


def groups(ctx: DeviceContext.Unknown) raises:
    from fp.numax._segments import _group
    from coordinate_jobs import total
    from std.sys.compile import optimization_level
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        return
    var x = Static[.int32, 7]([4, 4, 2, 4, 5, 5, 5], ctx)
    var y = Static[.int32, 7]([1, 2, 3, 4, 5, 6, 7], ctx)
    var (keys, sums) = _group[total](x, y)
    assert_equal(keys.to_host(), [Int32(4), 2, 5])
    assert_equal(sums.to_host(), [Int32(7), 3, 18])
    var empty = empty_dyn[.int32, 1](0, ctx=ctx)
    var (a, b) = _group[total](empty, empty)
    assert_equal(a.size() + b.size(), 0)


def check(ctx: DeviceContext.Unknown) raises:
    groups(ctx)
    segments(ctx)
    endpoints(ctx)
    joining(ctx)
    axes(ctx)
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
