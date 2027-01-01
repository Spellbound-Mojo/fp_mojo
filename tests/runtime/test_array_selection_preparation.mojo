"""Prepare selection facts once per invocation, including forced backends."""
from fp.arrays import Above, Backend, Count, Executor, indexed
from fp.callables import Unary
from fp.iteration._properties import _IntFacts, _TransfersIntFacts
from observations import Counter, count
from std.testing import assert_equal, assert_true
from test_arrays import Observed


@fieldwise_init
struct Profile(Unary, Copyable, _TransfersIntFacts):
    """Both fixtures are strictly increasing with gaps inside [0, 2046]."""
    comptime Arg = Int16
    comptime Out = Int16
    var proofs: Counter
    var reads: Counter

    def _transfer(self, source: _IntFacts) -> _IntFacts:
        count(self.proofs)
        return _IntFacts.endpoints(0, 2046, True)

    def call(self, var x: Int16) -> Int16:
        count(self.reads)
        return x


def main() raises:
    var xs = List[Int16]()
    for i in range(1024):
        xs.append(Int16(i * 2))
    var proofs = Counter(0)
    var reads = Counter(0)
    var copies = Counter(0)
    var calls = Counter(0)
    var ex = Executor()
    var profile = Profile(proofs, reads)
    var job = indexed().map(profile.copy()).filter(Above(Int16(0))).map(Observed(calls, copies))
    copies[] = 0
    assert_true(not ex.explain(job, Count(), xs).proven_count())
    assert_equal(proofs[], 1)
    assert_equal(reads[], 0)
    assert_equal(ex.run(job, Count(), xs), 1023)
    assert_equal(proofs[], 2)
    assert_true(0 < reads[] and reads[] < 24)
    assert_equal(copies[], 0)
    assert_equal(calls[], 0)
    xs[0] = 1
    assert_equal(ex.run(job, Count(), xs), 1024)
    assert_equal(proofs[], 3)
    var out = List[Int16](length=1025, fill=-1)
    assert_equal(ex.run_into(job, out, xs), 1024)
    assert_equal(proofs[], 4)
    assert_equal(calls[], 1024)
    assert_equal(copies[], 2)
    assert_equal(out[0], 1)
    assert_equal(out[1024], -1)

    # Forced SIMD validates the layout first, then can skip every read.
    ex.force = Backend.simd
    var empty = indexed().map(profile^).filter(Above(Int16(2046)))
    reads[] = 0
    var report = ex.explain(empty, Count(), xs)
    assert_true(not report.known_count)
    assert_equal(report.proven_count().value(), 0)
    assert_equal(ex.run(empty, Count(), xs), 0)
    assert_equal(ex.run_into(empty, out, xs), 0)
    assert_equal(proofs[], 7)
    assert_equal(reads[], 0)
    assert_equal(out[0], 1)
    var short = List[Int16](length=1023, fill=-2)
    var failed = False
    try:
        _ = ex.run_into(empty, short, xs)
    except error:
        failed = String(error) == "array terminal output is too short"
    assert_true(failed)
    assert_equal(proofs[], 7)
    assert_equal(short[0], -2)
    failed = False
    try:
        _ = ex.run(empty, Count(), Span(xs)[:1])
    except error:
        failed = String(error) == "requested execution is unavailable"
    assert_true(failed)
    assert_equal(proofs[], 8)
    assert_equal(reads[], 0)

    # Each query binds the proof to this map. Neither uniform decision
    # should visit an element, even though the predicate itself is valid.
    var never = indexed().map(Profile(proofs, reads)).any(Above(Int16(2046)))
    var always = indexed().map(Profile(proofs, reads)).all(Above(Int16(-1)))
    assert_true(not never.run(xs))
    assert_true(always.run(xs))
    assert_equal(proofs[], 10)
    assert_equal(reads[], 0)
