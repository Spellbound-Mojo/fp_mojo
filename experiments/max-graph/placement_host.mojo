"""Time the completed host result for the same inputs as placement.mojo."""

from std.testing import assert_equal
from std.time import perf_counter_ns
from fp.arrays import Dense, Expression, Indexed, indexed, run
from fp.iteration._sources import _IndexedView
from cases import expected, sample
from guarded import chain


@no_inline
def evaluate[V: _IndexedView](
    job: Expression[Indexed[V]], mut output: List[V.Element],
) raises where V.Element == Int64:
    run(job, Dense(), output)


def main() raises:
    comptime n = 65537
    comptime repeats = 32
    var xs = List[Int32]()
    for i in range(n):
        xs.append(Int32(sample(i)))
    var output = List[Int64](length=n, fill=0)
    var job = Expression(indexed(Span(xs))).map(chain[.int32, .int64](SIMD[.int32, 2](24, -7)))
    evaluate(job, output)
    for _ in range(3):
        var start = perf_counter_ns()
        for _ in range(repeats):
            evaluate(job, output)
        print("host ns", (perf_counter_ns() - start) / repeats)
        for i in range(n):
            assert_equal(output[i], Int64(expected(24, i) - 7))
