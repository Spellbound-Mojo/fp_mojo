"""Selection uses native comparison semantics independently of exact sums."""

from std.testing import assert_equal, assert_false
from std.utils.numerics import nan, inf
from fp.algebra import Monoid
from fp.arrays import ParallelMonoid, Executor, Backend, indexed, Above, AtLeast, Count, square_root


def check(mut ex: Executor) raises:
    var xs = List[Float32](length=67, fill=-1)
    xs[0] = nan[DType.float32]()
    xs[1] = -0.0
    xs[2] = 4
    xs[65] = 9
    xs[66] = inf[DType.float32]()
    var job = indexed().filter(Above(Float32(0))).map(square_root[.float32]())
    assert_false(Bool(ex.explain(job, Count(), xs).known_count))
    assert_equal(ex.run(job, Count(), xs), 3)
    var expected: List[Float32] = [2, 3, xs[66]]
    assert_equal(ex.run(job, xs), expected)
    var dst = List[Float32](length=len(xs)+2, fill=-9)
    assert_equal(ex.run_into(job, Span(dst)[1:], xs), 3)
    for i in range(len(dst)):
        assert_equal(dst[i], expected[i-1] if 1 <= i and i <= 3 else Float32(-9))
    var ys = List[UInt64](length=67, fill=0)
    ys[1] = UInt64.max
    ys[66] = UInt64.max - 1
    var keep = indexed().filter(AtLeast(UInt64.max - 1))
    var wide: List[UInt64] = [ys[1], ys[66]]
    assert_equal(ex.run(keep, ys), wide)
    assert_equal(ex.run(keep, Count(), ys), 2)


def spans(xs: List[Int32]) raises:
    from fp.arrays import subtract

    var ex = Executor()
    var lhs = Span(xs)[1:4]
    var rhs: List[Int32] = [3, 1]
    var job = indexed().zip_with(indexed[1](), subtract[.int32]())
    var expected: List[Int32] = [1, 6]
    assert_equal(ex.run(job, lhs, rhs), expected)
    var dst: List[Int32] = [-9, -9, -9]
    job.run_into(dst, lhs, rhs)
    assert_equal(dst, [Int32(1), 6, -9])
    job.run_into(Span(dst)[1:], lhs, rhs)
    assert_equal(dst, [Int32(1), 1, 6])
    ex.run_into(job, dst, lhs[:0], rhs)
    var failed = False
    try:
        job.run_into(Span(dst)[:1], lhs, rhs)
    except:
        failed = True
    assert_equal(failed, True)
    assert_equal(dst, [Int32(1), 1, 6])
    assert_equal(ex.run(job, lhs, Span(rhs)), expected)
    assert_equal(ex.explain(job, lhs, Span(rhs)).length, 2)
    assert_equal(ex.run(indexed().count(), lhs[:0]), 0)


struct Product(Monoid):
    comptime Value = Int32

    @staticmethod
    def empty() -> Int32:
        return 1

    @staticmethod
    def combine(var left: Int32, var right: Int32) -> Int32:
        return left * right


struct SmallProduct(ParallelMonoid):
    comptime Algebra = Product


def ratio(x: Int32) -> Int32:
    return 12 // x


def products() raises:
    var ex = Executor()
    var xs = List[Int32](length=67, fill=0)
    xs[1] = 3
    xs[66] = 6
    var grouped: List[Int32] = [0, 3, 0, 6, 0, 0, 0, 0]
    var prefix = indexed().filter(Above(Int32(0))).map[ratio]().prefix[SmallProduct, True, True](2)
    var (totals, values) = prefix.run(grouped)
    assert_equal(totals, [Int32(8), 1])
    assert_equal(values, [Int32(8), 2, 2, 1, 1, 1, 1, 1])
    var job = indexed().filter(Above(Int32(0))).map[ratio]().combine_all[SmallProduct]()
    var guarded = indexed().filter(Above(Int32(0))).map[ratio]()
    # The rejected terms contribute one for this monoid, even over zeros.
    var never = indexed().filter(Above(Int32.max)).map[ratio]().combine_all[SmallProduct]()
    var dst = List[Int32](length=len(xs), fill=-1)
    assert_equal(guarded.run_into(dst, Span(xs)[:0]), 0)
    assert_equal(ex.run_into(guarded, dst, Span(xs)[2:50]), 0)
    var failed = False
    try:
        _ = ex.run_into(guarded, Span(dst)[:2], xs)
    except:
        failed = True
    assert_equal(failed, True)
    assert_equal(dst[0], -1)
    assert_equal(guarded.run_into(Span(dst)[1:], Span(xs)[1:]), 2)
    assert_equal(dst[0], -1)
    assert_equal(dst[1], 4)
    assert_equal(dst[2], 2)
    assert_equal(dst[3], -1)
    dst[2] = -1
    var dense = indexed().combine_all[SmallProduct]()
    assert_equal(ex.run(dense, xs), 0)
    assert_equal(ex.run(dense, Span(xs)[:0]), 1)
    assert_equal(ex.run(job, Span(xs)[:0]), 1)
    assert_equal(ex.run(job, Span(xs)[2:50]), 1)
    for backend in [Backend.scalar, Backend.simd]:
        ex.force = backend
        assert_equal(ex.run(job, xs), 8)
        assert_equal(ex.run(never, xs), 1)
        assert_equal(ex.run_into(guarded, dst, xs), 2)
        assert_equal(dst[0], 4)
        assert_equal(dst[1], 2)
        assert_equal(dst[2], -1)


def main() raises:
    products()
    spans([9, 4, 7, 0])
    var ex = Executor()
    ex.force = Backend.scalar
    check(ex)
    ex.force = Backend.simd
    check(ex)
