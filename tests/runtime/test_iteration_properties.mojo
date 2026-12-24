"""Dropping any proven fact can change cost but must preserve the result."""

from std.iter import next
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from fp.algebra.monoids import IntSumMonoid
from fp.iteration._advance import _remaining_count
from fp.iteration._properties import _HasIntFacts, _IntFacts, _Order
from fp.iteration._segments import _run_lengths
from fp.iteration._view_terminals import _count_equal, _indexed_combine
from fp.iteration._views import (
    _IndexedView, _facts, _int_at,
    _IntSpan, _MapView, _ProfiledInts, _Stride, _ZipView, _gather, _gather_view,
    _remaining_view, _repeat, _reverse, _slice,
)


@fieldwise_init
struct Measured[V: _IndexedView](_IndexedView, _HasIntFacts):
    # Only test instrumentation can erase facts independently. No new promises.
    comptime Element = Int
    var source: Self.V
    var reads: ArcPointer[Int]
    var keep_order: Bool
    var keep_unique: Bool
    var keep_bounds: Bool

    def __len__(self) -> Int:
        return len(self.source)

    def _int_facts(self) -> _IntFacts:
        var proof = _facts(self.source)
        if not self.keep_order:
            proof.order = _Order.unknown
        if not self.keep_unique:
            proof.unique = False
        if not self.keep_bounds:
            proof.lower = Int.min
            proof.upper = Int.max
        return proof^

    def _read(self, i: Int) -> Int:
        self.reads[] += 1
        return _int_at(self.source, i)


def verify(items: List[Int]) raises:
    var plain = _IntSpan(Span(items))
    var reads = ArcPointer(0)
    var observed = Measured(_ProfiledInts(items.copy()), reads.copy(), True, True, True)
    var proof = _facts(observed)
    assert_equal(reads[], 0)
    for i in range(len(items)):
        assert_true(proof.lower <= items[i] <= proof.upper)
        if i:
            if proof.order == .ascending:
                assert_true(items[i - 1] <= items[i])
            if proof.order == .descending:
                assert_true(items[i - 1] >= items[i])
        if proof.unique:
            for j in range(i):
                assert_true(items[j] != items[i])
    for key in range(-2, 3):
        var expected = 0
        for x in items:
            expected += Int(x == key)
        assert_equal(_count_equal(plain, key), expected)
        for mask in range(8):
            observed.keep_order = Bool(mask & 1)
            observed.keep_unique = Bool(mask & 2)
            observed.keep_bounds = Bool(mask & 4)
            assert_equal(_count_equal(observed, key), expected)


def counters() raises:
    var reads = ArcPointer(0)
    var v = Measured(_Stride(0, 1024, 1), reads.copy(), True, True, True)
    assert_equal(_count_equal(v, -1), 0)
    assert_equal(reads[], 0)
    v.keep_bounds = False
    assert_equal(_count_equal(v, -1), 0)
    assert_true(0 < reads[] < 20)
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    var first = reads[]
    v.keep_unique = False
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    assert_true(first < reads[] < 30)
    v.keep_order = False
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    assert_equal(reads[], 1024)
    v.keep_unique = True
    reads[] = 0
    assert_equal(_count_equal(v, 500), 1)
    assert_equal(reads[], 501)

    var constant = Measured(_Stride(8, 10, 0), reads.copy(), True, True, True)
    reads[] = 0
    assert_equal(_count_equal(constant, 8), 10)
    assert_equal(reads[], 0)


def parity(var x: Int) -> Int:
    return x & 1


def difference(var x: Int, var y: Int) -> Int:
    return x - y


def transforms() raises:
    var v = _reverse(_slice(_Stride(-10, 41, 1), 2, 41, 3))
    assert_true(_facts(v).order == .descending and _facts(v).unique)
    var cursor = v^._cursor()
    assert_equal(next(cursor), 28)
    var tail = _remaining_view(cursor^)
    assert_true(_facts(tail).order == .descending and _facts(tail).unique)
    assert_equal(_count_equal(tail, 28), 0)
    var repeated = _repeat[True](tail^, 3)
    assert_true(_facts(repeated).order == .descending and not _facts(repeated).unique)
    assert_equal(_count_equal(repeated, 16), 3)
    var cycle = _repeat[False](_reverse(repeated^), 2)
    assert_true(_facts(cycle).order == .unknown and not _facts(cycle).unique)
    assert_equal(_count_equal(cycle, 16), 6)
    assert_equal(_count_equal(_repeat[True](_Stride(0, 5, 1), 0), 0), 0)
    assert_equal(_count_equal(_repeat[False](_Stride(0, 0, 1), 5), 0), 0)
    var mapped = _MapView[_Stride, Int, parity](_Stride(10, 8, 1))
    var zipped = _ZipView[_Stride, _Stride, Int, difference](_Stride(4, 8, 1), _Stride(4, 6, 1))
    assert_equal(_count_equal(mapped, 1), 4)
    assert_equal(_count_equal(zipped, 0), 6)
    assert_true(_facts(mapped).order == .unknown and not _facts(zipped).unique)


def gathers() raises:
    var ids: List[Int] = [4, 3, 3, 0]
    var reads = ArcPointer(0)
    for keep in range(2):
        reads[] = 0
        var positions = Measured(_ProfiledInts(ids.copy()), reads.copy(), True, True, Bool(keep))
        var v = _gather_view(_Stride(10, 5, -2), positions^)
        assert_equal(reads[], 0 if keep else len(ids))
        assert_true(_facts(v).order == .ascending and not _facts(v).unique)
        assert_equal(_count_equal(v, 4), 2)
        assert_equal(_count_equal(v, 10), 1)
    var raw = _gather(_Stride(10, 5, -2), Span(ids))
    assert_true(_facts(raw).order == .unknown and not _facts(raw).unique)
    assert_equal(_count_equal(raw, 4), 2)
    # A valid subview may retain wider bounds than its actual positions.
    var loose = _slice(_Stride(-1, 7, 1), 1, 6)
    var ok = _gather_view(_Stride(8, 5, 1), loose^)
    assert_equal(_count_equal(ok, 12), 1)
    for bad in range(2):
        var rejected = False
        try:
            _ = _gather_view(_Stride(0, 5, 1), _Stride(bad - 1, 6, 1))
        except:
            rejected = True
        assert_true(rejected)


def extremes() raises:
    var edges: List[Int] = [Int.min, Int.min, -2, 0, Int.max, Int.max]
    var down = _reverse(_ProfiledInts(edges^))
    assert_equal(_count_equal(down, Int.min), 2)
    assert_equal(_count_equal(down, Int.max), 2)
    assert_equal(_count_equal(down, 1), 0)
    assert_equal(_count_equal(_Stride(0, 2, Int.min), Int.min), 1)
    assert_equal(_count_equal(_Stride(0, Int.max, 1), Int.max - 1), 1)
    assert_equal(_count_equal(_Stride(1, Int.max, 0), 1), Int.max)
    assert_true(_facts(_Stride(Int.max, 2, 1)).order == .unknown)
    assert_true(_facts(_Stride(Int.min, 2, -1)).order == .unknown)
    assert_true(_facts(_Stride(0, 3, Int.max)).order == .unknown)


def storage() raises:
    var items: List[Int] = [1, 2, 3]
    var profile = _ProfiledInts(items.copy())
    items[1] = 0
    assert_equal(_count_equal(profile, 0), 0)
    assert_equal(_count_equal(profile, 2), 1)
    assert_equal(_count_equal(_IntSpan(Span(items)), 0), 1)


def composed_suffix() raises:
    var values = _ProfiledInts([10, 20, 20, 30])
    var positions = _repeat[True](_Stride(0, 4, 1), 2)
    var cursor = _reverse(_gather_view(values^, positions^))._cursor()
    assert_equal(next(cursor), 30)
    assert_equal(_remaining_count(cursor), Optional(7))
    var tail = _remaining_view(cursor^)
    assert_equal(_count_equal(tail, 20), 4)
    assert_equal(_indexed_combine[IntSumMonoid](tail), 130)
    var runs = _run_lengths[Int](tail^._cursor())
    assert_equal(next(runs), (30, 1))
    assert_equal(next(runs), (20, 4))
    assert_equal(next(runs), (10, 2))
    assert_equal(_remaining_count(runs), Optional(0))


def main() raises:
    composed_suffix()
    var cases = 1
    for n in range(7):
        for encoding in range(cases):
            var bits = encoding
            var items = List[Int]()
            for _ in range(n):
                items.append(bits % 3 - 1)
                bits //= 3
            verify(items)
        cases *= 3
    counters()
    transforms()
    gathers()
    extremes()
    storage()
