"""Compare one typed FP plan on the host and in MAX Graph."""

from std.sys import argv
from std.python import Python
from std.testing import assert_equal, assert_true
from fp.arrays import Dense, Reduction, indexed, run, slot, stage
from bridge import BoundedSum, lower, quotient, subtract, widen


def opaque(var x: Int32, var numerator: Int32) -> Int32:
    return x + numerator


def main() raises:
    Python.add_to_path("experiments/max-graph")
    var cpu = len(argv()) == 1
    var sum = Reduction[BoundedSum]()
    var unknown = slot[0]().slice(1, 9, 2).map(stage[widen](Int16(1))).zip_with(
        slot[1](), stage[subtract]()
    ).map(stage[opaque](Int32(60)))
    assert_true(not lower(unknown, sum, 9, 3, cpu=cpu))

    var xs: List[Int16] = [5, -32768, 4, 0, 3, 32767, 1, 4, -3]
    for n in [3, 5]:
        var ys: List[Int16] = [-32768, 0, 32767, -2, 5]
        ys.resize(n, 0)
        for bias in [0, 1, -2]:
            var job = slot[0]().slice(1, 9, 2).map(stage[widen](Int16(bias))).zip_with(
                slot[1](), stage[subtract]()
            ).map(stage[quotient](Int32(60)))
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
    print("typed difference and ordered sum passed")
