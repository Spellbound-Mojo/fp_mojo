"""An input's layout constrains host traversal, independent of earlier jobs."""

from std.testing import assert_equal, assert_true
from fp.arrays import Above, Backend, Executor, indexed, stage
from fp.functions import identity, flow


def triple(var x: Int32) -> Int32:
    return 3 * x


def difference(var x: Int32, var y: Int32) -> Int32:
    return x - y


def main() raises:
    var xs = List[Int32](length=2048, fill=2)
    var ex = Executor()
    var scale = stage[triple]()
    var offset = stage[difference](Int32(1))
    var job = indexed().map(scale.copy()).map(offset.copy()).zip_with[difference](indexed())
    var equivalent = indexed().map[identity[Int32]]().map(scale.copy()).map(offset.copy()).zip_with(
        indexed().map(flow[Int32]()), stage[difference]()
    )
    assert_equal(job.run(xs), equivalent.run(xs))
    assert_equal(job.run(Span(xs)[:1])[0], 3)
    var selected = indexed().filter(Above(Int32(0))).map[triple]().filter(Above(Int32(5)))
    assert_equal(selected^.count().run(xs), len(xs))

    var dense = indexed()
    var stride = indexed().slice(0, len(xs), 2)
    assert_true(ex.explain(dense, xs).decision.backend == .simd)
    assert_true(ex.explain(dense, Span(xs)[:1]).decision.backend == .scalar)
    assert_true(ex.explain(stride, xs).decision.backend == .scalar)
    ex.force = Backend.simd
    assert_true(ex.explain(stride, xs).decision.backend == .unavailable)
    var rejected = False
    try:
        _ = ex.run(stride, xs)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(stride.run(xs)[1], 2)
    ex.force = Backend.scalar
    assert_true(ex.explain(dense, xs).decision.backend == .scalar)
    assert_equal(ex.run(dense, xs), dense.run(xs))
