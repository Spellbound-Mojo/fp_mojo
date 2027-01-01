"""Observe physical reads without making any computed value depend on them."""

from std.testing import assert_equal, assert_true
from std.memory import ArcPointer
from fp.callables import Unary
from fp.arrays import Above, Count, positive_quotient, Backend, Executor, add, convert, indexed


@fieldwise_init
struct Observe(Unary, Copyable):
    comptime Arg = Int16
    comptime Out = Int32
    var calls: ArcPointer[Int]

    def call(self, var x: Int16) -> Int32:
        self.calls[] += 1
        return Int32(x) * 2


def check[expensive: Bool]() raises:
    var count = ArcPointer(Int(0))
    var xs: List[Int16] = [1, 2, 3, 4, 5, 6, 7]
    var ex = Executor(force=Backend.scalar)
    var skipped = indexed[0]().map(Observe(count.copy())).map(positive_quotient(Int32(60))).filter(Above(Int32(60))).map(add(Int32(0)))
    assert_equal(ex.run(skipped, Count(), xs), 0)
    assert_equal(len(ex.run(skipped, xs)), 0)
    assert_equal(count[], 0)
    var job = indexed[0]().map(Observe(count.copy())).slice(2, 7, 2).fork[expensive](
        add(Int32(1)), convert[.int32, .int16]()
    )
    comptime if not expensive:
        var direct = indexed[0]().map(Observe(count.copy())).slice(2, 7, 2).fork(
            add(Int32(1)), convert[.int32, .int16]()
        )
        comptime assert type_of(direct) == type_of(job)
        assert_equal(ex.explain(direct, xs).scratch_bytes, 0)
    var plan = ex.explain(job, xs)
    assert_equal(plan.length, 3)
    assert_equal(plan.scratch_bytes, 12 if expensive else 0)
    assert_equal(count[], 0)
    var (a, b) = job.run(xs)
    assert_equal(count[], 3)
    a[0] = -1
    assert_equal(b[0], 6)
    assert_equal(a[2], 15)
    xs.resize(4, 0)
    var failed = False
    try:
        _ = ex.run(job, xs)
    except:
        failed = True
    assert_true(failed)
    assert_equal(count[], 3)


def main() raises:
    check_selection_consumers()
    check[True]()
    check[False]()
    packed[False]()
    packed[True]()


def check_selection_consumers() raises:
    var ex = Executor(force=Backend.scalar)
    for hits in [0, 2, 4]:
        var xs = List[Int16](length=4, fill=0)
        for i in range(hits):
            xs[i] = Int16(i+1)
        var reads = ArcPointer(Int(0))
        var projections = ArcPointer(Int(0))
        var query = indexed[0]().map(Observe(reads.copy())).map(convert[.int32, .int16]()).filter(Above(Int16(0))).map(Observe(projections.copy()))
        var values = ex.run(query, xs)
        # The completed compact result already owns its cardinality.
        assert_equal(len(values), hits)
        for i in range(len(values)):
            assert_equal(values[i], Int32(4*(i+1)))
        assert_equal(reads[], len(xs))
        assert_equal(projections[], hits)
        reads[] = 0
        projections[] = 0
        assert_equal(ex.run(query, Count(), xs), hits)
        assert_equal(reads[], len(xs))
        assert_equal(projections[], 0)

        var chained = indexed().filter(Above(Int16(0))).map(Observe(reads.copy())).filter(
            Above(Int32(2))
        ).map(convert[.int32, .int16]()).map(Observe(projections.copy()))
        reads[] = 0
        assert_equal(ex.run(chained, Count(), xs), max(0, hits - 1))
        assert_equal(reads[], hits)
        assert_equal(projections[], 0)

def packed[expensive: Bool]() raises:
    for n in [32, 33, 1027]:
        var xs = List[Int16](length=n, fill=0)
        for i in range(n):
            xs[i] = Int16(i)
        var reads = ArcPointer(Int(0))
        var job = indexed().map(Observe(reads.copy())).fork[expensive](
            add(Int32(1)), convert[.int32, .int16]()
        )
        var ex = Executor(force=Backend.simd)
        var report = ex.explain(job, xs)
        assert_equal(report.scratch_bytes, n * 4 if expensive else 0)
        assert_equal(reads[], 0)
        var (a, b) = ex.run(job, xs)
        assert_equal(reads[], n)
        for i in range(n):
            assert_equal(a[i], Int32(i * 2 + 1))
            assert_equal(b[i], Int16(i * 2))
