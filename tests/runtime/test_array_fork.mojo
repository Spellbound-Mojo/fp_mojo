"""Observe physical reads without making any computed value depend on them."""

from std.testing import assert_equal, assert_true
from std.memory import ArcPointer
from fp.callables import Unary
from fp.arrays import Above, Compact, Count, positive_quotient, Backend, Executor, Dense, add, convert, slot, source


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
    var skipped = slot[0]().map(Observe(count.copy())).map(positive_quotient(Int32(60))).select(
        Above(Int32(60)), add(Int32(0))
    )
    assert_equal(ex.run(skipped, Count(), source(xs)), 0)
    assert_equal(len(ex.run(skipped, Compact(), source(xs))), 0)
    assert_equal(count[], 0)
    var job = slot[0]().map(Observe(count.copy())).slice(2, 7, 2).fork[expensive](
        add(Int32(1)), convert[.int32, .int16]()
    )
    comptime if not expensive:
        var direct = slot[0]().map(Observe(count.copy())).slice(2, 7, 2).fork(
            add(Int32(1)), convert[.int32, .int16]()
        )
        comptime assert type_of(direct) == type_of(job)
        assert_equal(ex.explain(direct, Dense(), xs).scratch_bytes, 0)
    var plan = ex.explain(job, Dense(), source(xs))
    assert_equal(plan.upload_bytes, 10)
    assert_equal(plan.scratch_bytes, 12 if expensive else 0)
    assert_equal(count[], 0)
    var (a, b) = ex.run(job, Dense(), source(xs))
    assert_equal(count[], 3 if expensive else 6)
    a[0] = -1
    assert_equal(b[0], 6)
    assert_equal(a[2], 15)
    xs.resize(4, 0)
    var failed = False
    try:
        _ = ex.run(job, Dense(), source(xs))
    except:
        failed = True
    assert_true(failed)
    assert_equal(count[], 3 if expensive else 6)


def main() raises:
    check_selection_consumers()
    check[True]()
    check[False]()


def check_selection_consumers() raises:
    var ex = Executor(force=Backend.scalar)
    for hits in [0, 2, 4]:
        var xs = List[Int16](length=4, fill=0)
        for i in range(hits):
            xs[i] = Int16(i+1)
        var reads = ArcPointer(Int(0))
        var projections = ArcPointer(Int(0))
        var query = slot[0]().map(Observe(reads.copy())).map(convert[.int32, .int16]()).select(
            Above(Int16(0)), Observe(projections.copy())
        )
        var values = ex.run(query, Compact(), source(xs))
        # The completed compact result already owns its cardinality.
        assert_equal(len(values), hits)
        for i in range(len(values)):
            assert_equal(values[i], Int32(4*(i+1)))
        assert_equal(reads[], len(xs))
        assert_equal(projections[], hits)
        reads[] = 0
        projections[] = 0
        assert_equal(ex.run(query, Count(), source(xs)), hits)
        assert_equal(reads[], len(xs))
        assert_equal(projections[], 0)

        var chained = slot().filter(Above(Int16(0))).map(Observe(reads.copy())).filter(
            Above(Int32(2))
        ).map(convert[.int32, .int16]()).map(Observe(projections.copy()))
        reads[] = 0
        assert_equal(ex.run(chained, Count(), xs), max(0, hits - 1))
        assert_equal(reads[], hits)
        assert_equal(projections[], 0)
