"""Ordinary FP jobs using numerical functions supplied by NuMax."""

from std.testing import assert_equal, assert_true
from numax.special import log_expit, ndtr, xlogy
from fp.arrays import Above, AtLeast, Count, Execution, slot


def statistics[E: Execution](mut ex: E) raises:
    var xs = List[Float32](length=67, fill=-1)
    xs[0] = 0
    xs[1] = 1
    xs[66] = 2
    var normal = slot().map[ndtr[Float32]]()
    var cdf = ex.run(normal, xs)
    assert_equal(cdf[0], Float32(0.5))
    assert_true(abs(cdf[1] - 0.84134475) < 1e-6)
    var high = normal^.filter(AtLeast(Float32(0.95)))
    assert_equal(ex.run(high, Count(), xs), 1)

    var scores = slot().filter(Above(Float32(0))).map[log_expit[Float32]]()
    var logs = ex.run(scores, xs)
    assert_equal(len(logs), 2)
    assert_true(abs(logs[0] + 0.31326169) < 1e-6)
    assert_true(abs(logs[1] + 0.12692801) < 1e-6)

    var weighted = slot().zip_with[xlogy[Float32]](slot[1]())
    var values = ex.run(weighted, xs, cdf)
    assert_equal(values[0], Float32(0))
    assert_true(abs(values[1] + 0.17275378) < 1e-6)
    assert_true(abs(values[66] + 0.04602582) < 1e-6)
