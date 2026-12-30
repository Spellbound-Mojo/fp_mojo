"""Isolate scalar predicate, selection and managed dispatch on the same data."""

from std.testing import assert_equal
from std.time import perf_counter_ns
from fp.arrays import Above, Backend, Count, Executor, indexed, positive_quotient, slot, source
from fp.arrays.terminals import _selection


@no_inline
def count[d: DType, //, layer: Int](
    mut ex: Executor, xs: List[Scalar[d]], threshold: Scalar[d],
) raises -> Int:
    var pred = Above(threshold)
    var projection = positive_quotient(Scalar[d](120))
    comptime if layer == 0:
        var hits = 0
        for x in xs:
            hits += Int(pred(x))
        return hits
    elif layer == 1:
        var positions = indexed(Span(xs)).select(pred^, projection^)
        var unused = List[Scalar[d]]()
        return _selection[.scalar, False](positions, unused)
    else:
        var job = slot[0]().select(pred^, projection^)
        return ex.run(job, Count(), source(xs))


def check[d: DType]() raises:
    var ex = Executor(force=Backend.scalar)
    for n in [257, 8193, 65537]:
        var xs = List[Scalar[d]](length=n, fill=0)
        var hits = 0
        for i in range(n):
            xs[i] = Scalar[d](i % 15)
            hits += Int(i % 15 > 7)
        var calls = max(8, 262144 // n)
        comptime for layer in range(3):
            assert_equal(count[layer](ex, xs, 7), hits)
            for _ in range(5):
                var total = 0
                var start = perf_counter_ns()
                for _ in range(calls):
                    total += count[layer](ex, xs, 7)
                var elapsed = perf_counter_ns() - start
                assert_equal(total, hits * calls)
                print("count", d, n, layer, elapsed // calls)


def main() raises:
    comptime types = (DType.int8, DType.uint8, DType.int16, DType.uint16, DType.int32, DType.uint32)
    comptime for i in range(len(types)):
        check[types[i]]()
