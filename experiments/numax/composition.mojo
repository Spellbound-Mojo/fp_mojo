"""Check composed jobs against answers independent of the execution plan."""

from fp.arrays import add, multiply, stage
from fp.functions import compose, flip, flow, merge, split, tupled, untupled
from fp.numax import indexed
from max.gpu.host import DeviceContext
from numax.core.tensor import asarray
from std.testing import assert_equal


def difference(var x: Int32, var y: Int32) -> Int32:
    return x - y


def check(ctx: DeviceContext.Unknown) raises:
    var xs: List[Int32] = [0, 3, -2, 5]
    var ys: List[Int32] = [7, 1, -3]
    var x = asarray(Span(xs), ctx)
    var y = asarray(Span(ys), ctx)
    var forward = indexed().map(flow(multiply(Int32(2)), add(Int32(1))))
    var backward = indexed().map(compose(add(Int32(1)), multiply(Int32(2))))
    var expected: List[Int32] = [1, 7, -3, 11]
    assert_equal(forward.run(xs), expected)
    assert_equal(backward.run(xs), expected)
    assert_equal(forward.run(x).to_host(), expected)
    assert_equal(backward.run(x).to_host(), expected)
    var empty = asarray(Span(xs)[:0], ctx)
    assert_equal(forward.run(empty).size(), 0)

    # Unequal lengths and asymmetric inputs expose swaps and extra reads.
    var after = indexed().zip_with[difference](indexed[1]()).map(add(Int32(4)))
    var deltas: List[Int32] = [-3, 6, 5]
    assert_equal(after.run(xs, ys), deltas)
    assert_equal(after.run(x, y).to_host(), deltas)
    var inside = flow(stage[difference](), add(Int32(4)))
    var paired = indexed().zip_with(indexed[1](), inside^)
    assert_equal(paired.run(xs, ys), deltas)
    assert_equal(paired.run(x, y).to_host(), deltas)
    var reverse = compose(add(Int32(4)), stage[difference]())
    var mirrored = indexed().zip_with(indexed[1](), reverse^)
    assert_equal(mirrored.run(x, y).to_host(), deltas)

    # A local pair needs no tensor of pairs.
    var both = merge(add(Int32(3)), multiply(Int32(2)))
    var derived = indexed().map(both^).map(tupled(stage[difference]()))
    var features: List[Int32] = [3, 0, 5, -2]
    assert_equal(derived.run(xs), features)
    assert_equal(derived.run(x).to_host(), features)

    var swapped = flip(flow(stage[difference](), add(Int32(4))))
    var reversed = indexed().zip_with(indexed[1](), swapped^)
    assert_equal(reversed.run(x, y).to_host(), [Int32(11), 2, 3])

    var left = flow(add(Int32(1)), multiply(Int32(2)))
    var right = compose(add(Int32(1)), multiply(Int32(3)))
    var branches = split(left^, right^)
    var operation = untupled(flow(branches^, tupled(stage[difference]())))
    var nested = indexed().zip_with(indexed[1](), operation^)
    var answer: List[Int32] = [-20, 4, 6]
    assert_equal(nested.run(xs, ys), answer)
    assert_equal(nested.run(x, y).to_host(), answer)
