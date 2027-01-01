"""Compare completed tensor writes against independent expected results."""

from fp.numax import indexed
from fp.arrays import Above, ParallelMonoid
from fp.iteration import sum
from fp.algebra import SIMDSumMonoid
from numax.core import FloatLike, TensorView
from numax.core.tensor import asarray, Static
from max.gpu.host import DeviceContext
from std.sys.compile import optimization_level
from std.testing import assert_equal, assert_true


def squared[T: FloatLike](x: T) -> T:
    return x * x


def difference[T: FloatLike](x: T, y: T) -> T:
    return x - y


def check(ctx: DeviceContext.Unknown) raises:
    var values: List[Float32] = [2, 3, 4]
    var x = asarray(Span(values), ctx)
    var y = asarray(Span(values), ctx)
    var empty = asarray(Span(values)[:0], ctx)
    var total = Static[.float32, 1](ctx)
    var job = indexed().map[squared]().sum()
    var paired = indexed().map[squared]().zip_with[difference](indexed[1]()).sum()
    var scaled = indexed().map[difference](Float32(2)).sum()
    if ctx.api() == "metal" and Int(optimization_level) < 2:
        var rejected = False
        try:
            job.run_into(total, x)
        except e:
            rejected = "-O2" in String(e)
        assert_true(rejected)
    else:
        job.run_into(total, x)
        assert_equal(total.to_host(), [Float32(29)])
        assert_equal(paired.run(left=x, right=y), Float32(20))
        paired.run_into(total, left=x, right=y)
        assert_equal(total.to_host(), [Float32(20)])
        scaled.run_into(total, x)
        assert_equal(total.to_host(), [Float32(3)])
    job.run_into(total, empty)
    assert_equal(total.to_host(), [Float32(0)])
    var rejected = False
    try:
        scaled.run_into(y, x)
    except e:
        rejected = "one output" in String(e)
    assert_true(rejected)
    assert_equal(y.to_host(), values)
    var alias = TensorView(y.tile(), ctx)
    rejected = False
    try:
        paired.run_into(alias, x, y)
    except e:
        rejected = "disjoint" in String(e)
    assert_true(rejected)
    assert_equal(y.to_host(), values)
    typed(ctx)


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def total_row() -> type_of(sum[.int32, 1]()):
    return sum[.int32, 1]()


def quotient(var x: Int32) -> Int64:
    return 120 // Int64(x)


def typed(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [3, 0, 4, 5]
    var x = asarray(Span(xs), ctx)
    var empty = asarray(Span(xs)[:0], ctx)
    var out = Static[.int32, 1](ctx)
    indexed().sum().run_into(out, x)
    assert_equal(out.to_host(), [Int32(12)])
    indexed().combine_all[Add]().run_into(out, empty)
    assert_equal(out.to_host(), [Int32(0)])
    indexed().reduce[Add]().run_into(out, x)
    var rejected = False
    try:
        indexed().reduce[Add]().run_into(out, empty)
    except e:
        rejected = True
    assert_true(rejected)
    assert_equal(out.to_host(), [Int32(12)])
    var query = indexed().filter(Above(Int32(0))).map[quotient]()
    var data: List[Int64] = [-1, -2, -3, -4]
    var dst = asarray(Span(data), ctx)
    assert_equal(query.run_into(dst, x), 3)
    assert_equal(dst.to_host(), [Int64(40), 30, 24, -4])
    var short = asarray(Span(data)[:3], ctx)
    rejected = False
    try:
        _ = query.run_into(short, x)
    except e:
        rejected = "short" in String(e)
    assert_true(rejected)
    assert_equal(short.to_host(), [Int64(-1), -2, -3])
    var rows = asarray(Span(xs), ctx)
    var fold = indexed().fold_rows[total_row](2)
    if ctx.api() == "metal" and Int(optimization_level) < 3:
        rejected = False
        try:
            fold.run_into(rows, x)
        except e:
            rejected = "-O3" in String(e)
        assert_true(rejected)
        assert_equal(rows.to_host(), xs)
    else:
        fold.run_into(rows, x)
        assert_equal(rows.to_host(), [Int32(3), 9, 4, 5])
