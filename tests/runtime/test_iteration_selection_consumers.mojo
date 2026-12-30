"""Check which reads and projections each selection consumer requests."""

from std.memory import ArcPointer
from std.os import abort
from std.testing import assert_equal, assert_true
from fp.iteration._sources import _IndexedView, _SpanView
from fp.iteration._cpu_selection import _cpu
from fp.iteration._masked import _packed, _scalar
from fp.iteration._queries import _Query, _SelectionStrategy
from fp.iteration._lanes import _Equal, Above, _Keep, _LaneOp, _Less, _Minimum, _Then
from fp.iteration._selection import _Rule
from fp.iteration._selection_views import _select
from fp.iteration._profile import _IntegerProfile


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


comptime Rule = _Rule[Above[.int32], _Then[Divide, _Minimum[.int32]]]


def check[S: _SelectionStrategy](query: _Query[S], calls: Trace, reads: Trace) raises:
    comptime assert S.Rule == Rule and S.Rule.Input == DType.int32
    comptime Item = Scalar[S.Rule.Output]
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
    var rule = _Rule(Above(Int32(0)), project^)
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


def rejects_addition[S: _SelectionStrategy](query: _Query[S], reads: Trace) raises:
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


def limits(reads: Trace) raises:
    var rule = _Rule(Above(UInt32(0)), _Keep[.uint32]())
    var query = _scalar(_select(Wide(reads.copy()), rule^))
    assert_true(query.any() and not query.all())
    assert_equal(query.find(), Optional(UInt32(1)))
    expect(reads, [0, 1, 0, 0, 1])
    rejects_addition(query, reads)

    # No UInt32 can be below zero. The proof must not bypass exact addition
    # checks, even when the scan output is also too short.
    var impossible = _Rule(_Less(UInt32(0)), _Keep[.uint32]())
    var none = _scalar(_select(Wide(reads.copy()), impossible^))
    assert_equal(none.count(), 0)
    assert_true(not none.any() and not none.all() and not none.find())
    rejects_addition(none, reads)


def verify_plan[S: _SelectionStrategy](query: _Query[S], needs_input: Bool) raises:
    # Equal answers can require different work. Both host traversals must
    # make the same decision before touching any input or output.
    var total = query._plan[.total]()
    var scan = query._plan[.scan]()
    var compact = query._plan[.compact]()
    assert_equal(total.needs_input, needs_input)
    assert_equal(scan.needs_input, needs_input)
    assert_equal(compact.needs_input, needs_input)
    assert_equal(total.required_space(), 0)
    assert_equal(scan.required_space(), 5)
    assert_equal(compact.required_space(), 5)
    assert_equal(scan.zero_prefix(), 0 if needs_input else 5)
    assert_equal(compact.zero_prefix(), 0)
    assert_equal(total.zero_prefix(), 0)


def planned(reads: Trace) raises:
    # The cap proves there can be no match, even on unprofiled storage.
    # With the cap raised, the same data still has no matches, but the
    # evidence no longer suffices and every reduction must inspect it.
    var calls = Trace(List[Int]())
    for cap in [7, 8]:
        var values: List[Int32] = [0, 7, -1, 3, 4]
        var predicate = _Then(_Minimum(Int32(cap)), Above(Int32(7)))
        var rule = _Rule(predicate^, Divide(calls.copy()))
        var packed = _packed[4](_select(_SpanView(Span(values)), rule.copy()))
        verify_plan(packed, cap == 8)
        var query = _scalar(_select(Readings(values^, reads.copy()), rule^))
        verify_plan(query, cap == 8)
        var expected = List[Int]()
        if cap == 8:
            expected = [0, 1, 2, 3, 4]
        assert_equal(query.count(), 0)
        expect(reads, expected)
        assert_equal(query.total(), Int64(0))
        expect(reads, expected)
        var prefix = List[Int64](length=6, fill=91)
        assert_equal(query.scan(prefix), Int64(0))
        assert_equal(prefix, [0, 0, 0, 0, 0, 91])
        expect(reads, expected)
        var output = List[Int32](length=6, fill=92)
        assert_equal(query.compact(output), 0)
        assert_equal(output, [92, 92, 92, 92, 92, 92])
        expect(reads, expected)
        expect(calls, [])
        _ = query^
        expect(reads, [-1])


def original_positions() raises:
    # min(x, 7) == 7 accepts the whole suffix. Only the comparison sees
    # the capped value. Divide requires the original positive input.
    var calls = Trace(List[Int]())
    var items = List[Int32]()
    for i in range(-5, 11):
        items.append(Int32(i))
    var predicate = _Then(_Minimum(Int32(7)), _Equal(Int32(7)))
    var rule = _Rule(predicate^, Divide(calls.copy()))
    var query = _scalar(_select(_IntegerProfile[.int32](items^), rule^))
    assert_equal(query.count(), 4)
    assert_true(query.any() and not query.all())
    expect(calls, [])
    assert_equal(query.find(), Optional(Int32(8)))
    expect(calls, [7])
    var prefix = List[Int64](length=17, fill=91)
    assert_equal(query.scan(prefix), Int64(27))
    assert_equal(prefix, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 15, 21, 27, 91])
    expect(calls, [7, 8, 9, 10])
    var output = List[Int32](length=16, fill=92)
    assert_equal(query.compact(output), 4)
    assert_equal(output, [8, 7, 6, 6, 92, 92, 92, 92, 92, 92, 92, 92, 92, 92, 92, 92])
    expect(calls, [7, 8, 9, 10])
    var positions = query^._into_positions()
    assert_true(not positions[0] and not positions[11])
    assert_equal(positions[13], Optional(Int32(7)))
    expect(calls, [8])


def partial_dispatch() raises:
    # Only membership is independent of this projection's precondition.
    var calls = Trace(List[Int]())
    var items = List[Int32](length=513, fill=0)
    items[7] = 4
    items[8] = 5
    items[512] = 10
    var rule = _Rule(Above(Int32(0)), Divide(calls.copy()))
    var query = _cpu(_select(_SpanView(Span(items)), rule^))
    comptime assert type_of(query).S.Project == 1
    assert_equal(query.count(), 3)
    assert_true(query.any() and not query.all())
    expect(calls, [])
    assert_equal(query.find(), Optional(Int32(15)))
    expect(calls, [4])
    assert_equal(query.total(), Int64(33))
    expect(calls, [4, 5, 10])
    var output = List[Int32](length=len(items), fill=91)
    assert_equal(query.compact(output), 3)
    expect(calls, [4, 5, 10])
    assert_equal(output[0], Int32(15))
    assert_equal(output[1], Int32(12))
    assert_equal(output[2], Int32(6))
    assert_equal(output[3], Int32(91))


def main() raises:
    var reads = Trace(List[Int]())
    queries(reads)
    expect(reads, [1, -1])
    limits(reads)
    planned(reads)
    original_positions()
    partial_dispatch()
