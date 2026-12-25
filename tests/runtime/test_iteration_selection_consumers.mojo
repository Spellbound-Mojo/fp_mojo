"""Check which reads and projections each selection consumer requests."""

from std.memory import ArcPointer
from std.os import abort
from std.testing import assert_equal, assert_true
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._masked import _packed, _scalar
from fp.iteration._queries import _Query, _SelectionStrategy
from fp.iteration._selection import _Greater, _Keep, _LaneOp, _Minimum, _Rule, _Then
from fp.iteration._views import _select


comptime Trace = ArcPointer[List[Int]]


@fieldwise_init
struct Readings(_IndexedView):
    # Observe requests without changing the values supplied to the consumer.
    comptime Element = Int32
    var items: List[Int32]
    var reads: Trace

    def __len__(self) -> Int:
        return len(self.items)

    def _read(self, i: Int) -> Int32:
        self.reads[].append(i)
        return self.items[i]

    def __deinit__(deinit self):
        self.reads[].append(-1)


@fieldwise_init
struct Divide(_LaneOp):
    comptime Input = DType.int32
    comptime Output = Self.Input
    var calls: Trace

    def __call__[w: SIMDLength](self, x: SIMD[Self.Input, w]) -> SIMD[Self.Output, w]:
        var result = SIMD[Self.Output, w]()
        comptime for i in range(w):
            if x[i] <= 0:
                abort("projected a rejection or a missing lane")
            self.calls[].append(Int(x[i]))
            result[i] = Int32(60 // Int(x[i]))
        return result


def expect(trace: Trace, expected: List[Int]) raises:
    assert_equal(trace[], expected)
    trace[].clear()


comptime Rule = _Rule[_Greater[.int32], _Then[Divide, _Minimum[.int32]]]


def check[S: _SelectionStrategy](query: _Query[S], calls: Trace, reads: Trace) raises:
    comptime assert S.Rule == Rule and S.Rule.dtype == DType.int32
    comptime Item = Scalar[S.Rule.dtype]
    # Only the scalar source records individual reads. The packed source
    # reads a span, but both must obey the same projection contract.
    comptime observed = S.Source == Readings
    var full: List[Int] = [0, 1, 2, 3, 4, 5, 6, 7, 8]
    assert_equal(query.count(), 7)
    comptime if observed:
        expect(reads, full)
    assert_true(query.any())
    comptime if observed:
        expect(reads, [0, 1, 2])
    assert_true(not query.all())
    comptime if observed:
        expect(reads, [0])
    expect(calls, [])
    assert_equal(query.find(), Optional(Item(30)))
    comptime if observed:
        expect(reads, [0, 1, 2])
    expect(calls, [2])
    var accepted: List[Int] = [2, 3, 1, 2, 3, 4, 5]
    assert_equal(query.total(), Int64(187))
    expect(calls, accepted)
    comptime if observed:
        expect(reads, full)
    var prefix = List[Int64](length=10, fill=91)
    assert_equal(query.scan(prefix), Int64(187))
    assert_equal(prefix, [0, 0, 30, 50, 110, 140, 160, 175, 187, 91])
    expect(calls, accepted)
    comptime if observed:
        expect(reads, full)
    var output = List[Item](length=10, fill=92)
    assert_equal(query.compact(output), 7)
    assert_equal(output, [30, 20, 60, 30, 20, 15, 12, 92, 92, 92])
    expect(calls, accepted)
    comptime if observed:
        expect(reads, full)


def queries(reads: Trace) raises:
    # A mixed pack, a complete pack of matches and a one-element tail.
    var values: List[Int32] = [0, -1, 2, 3, 1, 2, 3, 4, 5]
    var calls = Trace(List[Int]())
    var project = _Then(Divide(calls.copy()), _Minimum(Int32(99)))
    var rule = _Rule(_Greater(Int32(0)), project^)
    comptime assert not type_of(rule).TotalProjection
    check(_packed[4](_select(_SpanView(values), rule.copy())), calls, reads)
    var miss = _packed[4](_select(_SpanView(Span(values)[:2]), rule.copy()))
    assert_true(not miss.find() and not miss.any() and not miss.all())
    assert_equal(miss.count(), 0)
    assert_equal(miss.total(), Int64(0))
    expect(calls, [])

    var query = _scalar(_select(Readings(values^, reads.copy()), rule^))
    comptime assert not conforms_to(type_of(query), Copyable)
    var prefix: List[Int64] = [91]
    var output: List[Int32] = [92]
    var errors = 0
    try:
        _ = query.scan(prefix)
    except:
        errors += 1
    try:
        _ = query.compact(output)
    except:
        errors += 1
    assert_equal(errors, 2)
    assert_equal(prefix, [91])
    assert_equal(output, [92])
    expect(reads, [])
    expect(calls, [])
    check(query, calls, reads)
    var positions = query^._into_positions()
    assert_equal(positions[1], Optional[Int32]())
    expect(calls, [])


@fieldwise_init
struct Wide(_IndexedView):
    """Exceed the exact addition limit without allocating a large buffer."""
    comptime Element = UInt32
    var reads: Trace

    def __len__(self) -> Int:
        return (1 << 31) + 1

    def _read(self, i: Int) -> UInt32:
        self.reads[].append(i)
        return UInt32(i != 0)


def limits(reads: Trace) raises:
    var rule = _Rule(_Greater(UInt32(0)), _Keep[.uint32]())
    var query = _scalar(_select(Wide(reads.copy()), rule^))
    assert_true(query.any() and not query.all())
    assert_equal(query.find(), Optional(UInt32(1)))
    expect(reads, [0, 1, 0, 0, 1])
    var prefix: List[Int64] = [91]
    var errors = 0
    try:
        _ = query.total()
    except e:
        assert_equal(String(e), "too many inputs for exact masked addition")
        errors += 1
    try:
        _ = query.scan(prefix)
    except e:
        assert_equal(String(e), "too many inputs for exact masked addition")
        errors += 1
    assert_equal(errors, 2)
    assert_equal(prefix, [91])
    expect(reads, [])


def main() raises:
    var reads = Trace(List[Int]())
    queries(reads)
    expect(reads, [1, -1])
    limits(reads)
