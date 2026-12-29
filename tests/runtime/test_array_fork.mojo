"""Observe physical reads without making any computed value depend on them."""

from std.testing import assert_equal, assert_true
from std.memory import ArcPointer
from fp.callables import Unary
from fp.arrays import Backend, Executor, Dense, add, convert, slot, source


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
    var job = slot[0]().map(Observe(count.copy())).slice(2, 7, 2).fork[expensive](
        add(Int32(1)), convert[.int32, .int16]()
    )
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
    check[True]()
    check[False]()
