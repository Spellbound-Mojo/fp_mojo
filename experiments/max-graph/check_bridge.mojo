"""Compare typed FP plans on the host and in MAX Graph."""

from std.sys import argv
from std.python import Python
from std.testing import assert_equal, assert_true
from fp.arrays import Dense, Reduction, indexed, run, slot, stage
from fp.arrays import convert, add, subtract, multiply, square, absolute, positive_quotient
from bridge import BoundedSum, lower


def opaque(var x: Int32, var numerator: Int32) -> Int32:
    return x + numerator


def main() raises:
    Python.add_to_path("experiments/max-graph")
    var cpu = len(argv()) == 1
    var sum = Reduction[BoundedSum]()
    var unknown = slot[0]().slice(1, 9, 2).map(convert[.int16, .int32]()).map(add(Int32(1))).zip_with(
        slot[1]().map(convert[.int16, .int32]()), subtract[.int32]()
    ).map(stage[opaque](Int32(60)))
    assert_true(not lower(unknown, sum, 9, 3, cpu=cpu))

    var xs: List[Int16] = [5, -32768, 4, 0, 3, 32767, 1, 4, -3]
    for n in [3, 5]:
        var ys: List[Int16] = [-32768, 0, 32767, -2, 5]
        ys.resize(n, 0)
        for bias in [0, 1, -2]:
            var job = slot[0]().slice(1, 9, 2).map(convert[.int16, .int32]()).map(add(Int32(bias))).zip_with(
                slot[1]().map(convert[.int16, .int32]()), subtract[.int32]()
            ).map(positive_quotient(Int32(60)))
            var native = job.bind(indexed(Span(xs)), indexed(Span(ys)))
            var expected = List[Int32](length=len(native), fill=0)
            run(native, Dense(), expected)
            var compiled = lower(job, sum, len(xs), len(ys), cpu=cpu)
            assert_true(Bool(compiled))
            var model = compiled.take()
            var left = Python.list()
            var right = Python.list()
            for x in xs:
                left.append(Int(x))
            for y in ys:
                right.append(Int(y))
            var result = model(left, right)
            assert_equal(Int(py=result[1]), Int(run(native, sum)))
            assert_equal(len(result[0]), len(expected))
            for i in range(len(expected)):
                assert_equal(Int(py=result[0][i]), Int(expected[i]))
    # A different tree with a reused slot, reversed input order and
    # truncation before a slice. Compare all outputs against native Mojo.
    var job = slot[1]().map(subtract(Int16(2))).zip_with(
        slot[0]().map(multiply(Int16(3))), add[.int16]()
    ).slice(0, 3, 2).zip_with(slot[1](), multiply[.int16]()).map(absolute[.int16]()).map(square[.int16]())
    var a: List[Int16] = [1, 3, -4]
    var b: List[Int16] = [-2, 3, 1, 5]
    var native = job.bind(indexed(Span(a)), indexed(Span(b)))
    var expected = List[Int16](length=len(native), fill=0)
    run(native, Dense(), expected)
    var prepared = lower(job, Dense(), 3, 4, cpu=cpu)
    assert_true(Bool(prepared))
    var model = prepared.take()
    var output = model(Python.list(1, 3, -4), Python.list(-2, 3, 1, 5))
    assert_equal(len(output), 2)
    for i in range(len(output)):
        assert_equal(Int(py=output[i]), Int(expected[i]))
    assert_true(not lower(job, sum, 3, 4, cpu=cpu))
    var large = slot[0]().map(convert[.int16, .int32]()).map(positive_quotient(Int32.max))
    assert_true(not lower(large, sum, 2, 1, cpu=cpu))
    assert_true(not lower(unknown, Dense(), 9, 3, cpu=cpu))
    print("typed dense plans and bounded sum passed")
