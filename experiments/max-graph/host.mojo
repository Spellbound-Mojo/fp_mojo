"""Check both host traversals against scalar integer arithmetic."""

from std.testing import assert_equal, assert_true
from cases import expected, sample
from fp.iteration._sources import _SpanView
from fp.iteration._lane_views import _map_lanes
from fp.iteration._cpu_lanes import _write_lanes
from fp.iteration._evaluation import _Evaluation
from fp.iteration._views import _map_independent
from guarded import chain, operation


def check[dtype: DType, width: SIMDLength]() raises:
    comptime T = Scalar[dtype]
    var values = List[T]()
    for i in range(129):
        values.append(T(sample(i)))
    for numerator in [12, 24]:
        for n in [0, 1, 3, 4, 5, 31, 32, 33, 127, 128, 129]:
            var source = _SpanView(Span(values)[:n])
            var op = operation(T(numerator))
            var composed = _map_independent(
                source.copy(), chain[dtype, .int64](SIMD[dtype, 2](T(numerator), T(-7)))
            )
            var view = _map_lanes(source^, op^)
            # Two independent consumers reuse the division. Plan storage
            # before choosing the native pack width or allocating the list.
            var plan = _Evaluation[2, True](len(view))
            var shared = List[T](length=plan.required_space(), fill=-1)
            plan.validate(len(shared))
            _write_lanes[width, type_of(source), type_of(op)](view, shared)
            var cached = _SpanView(Span(shared))
            var total = Int64(0)
            var nonzero = 0
            for i in range(len(cached)):
                total += Int64(cached[i])
            for i in range(len(cached)):
                nonzero += Int(cached[i] != 0)
            var output = List[T](length=n + 1, fill=-1)
            _write_lanes[width, type_of(source), type_of(op)](view, output)
            for i in range(n):
                assert_equal(output[i], T(expected(numerator, i)))
                assert_equal(composed[i], Int64(expected(numerator, i) - 7))
                total -= Int64(expected(numerator, i))
                nonzero -= Int(expected(numerator, i) != 0)
            assert_equal(total, Int64(0))
            assert_equal(nonzero, 0)
            assert_true(not composed.at(n))
            assert_equal(output[n], T(-1))
            if n:
                var short = List[T](length=n - 1, fill=-1)
                var failed = False
                try:
                    _write_lanes[width, type_of(source), type_of(op)](view, short)
                except:
                    failed = True
                assert_true(failed)
                for item in short:
                    assert_equal(item, T(-1))


def main() raises:
    check[.int16, 1]()
    check[.int16, 4]()
    check[.int32, 1]()
    check[.int32, 4]()
