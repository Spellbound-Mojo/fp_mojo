"""Check coordinate preservation through typed tensor jobs."""

from fp.numax import indexed
from numax.core.tensor import Static, empty_dyn
from numax.core import TensorView
from layout import TileTensor
from layout.layout import Layout
from std.utils.coord import Coord
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true


def widen(var x: Int32) -> Int64:
    return Int64(x) + 1


def subtract(var x: Int64, var y: Int32) -> Int64:
    return x - Int64(y)


def check(ctx: DeviceContext.Unknown) raises:
    var x = Static[.int32, 2, 3]([1, 2, 3, 4, 5, 6], ctx)
    var job = indexed().map[widen]()
    var result = job.run(x)
    assert_equal(result.dim_at(0), 2)
    assert_equal(result.dim_at(1), 3)
    assert_equal(result.to_host(), [Int64(2), 3, 4, 5, 6, 7])
    var y = Static[.int32, 2, 3]([0, 1, 2, 0, 1, 2], ctx).as_dynamic()
    var pair = indexed().map[widen]().zip_with[subtract](indexed[1]())
    pair.run_into(result, x, y)
    assert_equal(result.to_host(), [Int64(2), 2, 2, 5, 5, 5])
    var other = empty_dyn[.int32, 2](3, 2, ctx=ctx)
    var rejected = False
    try:
        _ = pair.run(x, other)
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    var empty = empty_dyn[.int32, 3](2, 0, 3, ctx=ctx)
    var z = job.run(empty)
    assert_equal(z.dim_at(0), 2)
    assert_equal(z.dim_at(1), 0)
    assert_equal(z.dim_at(2), 3)
    var no_rows = empty_dyn[.int32, 2](0, 3, ctx=ctx)
    var no_columns = empty_dyn[.int64, 2](3, 0, ctx=ctx)
    rejected = False
    try:
        job.run_into(no_columns, no_rows)
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    var dynamic_result = job.run(y)
    assert_equal(dynamic_result.to_host(), [Int64(1), 2, 3, 1, 2, 3])
    var short = empty_dyn[.int64, 2](3, 2, ctx=ctx)
    rejected = False
    try:
        job.run_into(short, x)
    except e:
        rejected = "equal tensor shapes" in String(e)
    assert_true(rejected)
    assert_equal(short.to_host(), [Int64(0), 0, 0, 0, 0, 0])
    # A 2 by 2 view with one padding element per row.
    var view = TensorView(TileTensor(x.tile().unsafe_ptr(), Layout(Coord(2, 2), Coord(3, 1))), ctx)
    assert_equal(job.run(view).to_host(), [Int64(2), 3, 5, 6])
    assert_equal(pair.run(view, view).to_host(), [Int64(1), 1, 1, 1])
    rejected = False
    try:
        indexed().run_into(view, Static[.int32, 2, 2](ctx))
    except e:
        rejected = "contiguous row-major" in String(e)
    assert_true(rejected)
