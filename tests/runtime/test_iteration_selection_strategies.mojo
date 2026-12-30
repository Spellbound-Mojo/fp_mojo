"""Observe the actual scalar and packed reads made after logical planning."""

from fp.arrays import Dense, Expression, Indexed, run
from fp.callables import Unary
from std.memory import ArcPointer
from std.sys import simd_width_of
from std.testing import assert_equal, assert_true
from fp.iteration._cpu_selection import _cpu
from fp.iteration._count_equal import _count_equal
from fp.iteration._masked import _Batches
from fp.iteration._properties import _HasIntFacts, _IntFacts
from fp.iteration._queries import _Query, _SelectionStrategy
from fp.iteration._lanes import _Equal, _Less
from fp.iteration._selection import _SelectionRule, _matching
from fp.iteration._selection_views import _Selection, _select
from fp.iteration._selection_plan import _Membership
from fp.iteration._sources import _ContiguousView, _SpanView
from fp.iteration._profile import _IntegerProfile
from fp.iteration._view_facts import _facts
from fp.iteration._views import _reverse, _slice, _map_independent


@fieldwise_init
struct Observed[V: _ContiguousView](_ContiguousView, _HasIntFacts):
    comptime Element = Self.V.Element
    var source: Self.V
    var widths: ArcPointer[List[Int]]

    def __len__(self) -> Int:
        return len(self.source)

    def _int_facts(self) -> _IntFacts:
        return _facts(self.source)

    def _read(self, i: Int) -> Self.Element:
        self.widths[].append(1)
        return self.source._read(i)

    def _read_pack[w: SIMDLength, dtype: DType](self, i: Int) -> SIMD[dtype, w]:
        self.widths[].append(w)
        return self.source._read_pack[w, dtype](i)


struct Linear[V: _ContiguousView, R: _SelectionRule](_SelectionStrategy):
    # A client may choose a linear count even when ordered searching is valid.
    # Other consumers retain the ordinary scalar implementation.
    comptime Source = Observed[Self.V]
    comptime Rule = Self.R
    comptime Positions = _Selection[Self.Source, Self.R]
    comptime Batch = _Batches[1, Self.Source, Self.R]

    @staticmethod
    def count(positions: Self.Positions, plan: _Membership) -> Int:
        positions.source.widths[].append(0)
        return Int(Self.Batch.reduce[True](positions))

    @staticmethod
    def first[accepted: Bool](positions: Self.Positions) -> Optional[Scalar[Self.R.Input]]:
        return Self.Batch.first[accepted](positions)

    @staticmethod
    def reduce[rank: Bool](positions: Self.Positions) -> Int64:
        return Self.Batch.reduce[rank](positions)

    @staticmethod
    def scan(positions: Self.Positions, mut output: List[Int64]) -> Int64:
        return Self.Batch.scan(positions, output)

    @staticmethod
    def compact[o: MutOrigin](positions: Self.Positions, output: Span[Scalar[Self.R.Output], o]) -> Int:
        return Self.Batch.compact(positions, output)


def count_boundary() raises:
    var values = List[Int32]()
    for i in range(513):
        values.append(Int32(i // 3))
    var log = ArcPointer(List[Int]())
    var source = Observed(_IntegerProfile[.int32](values^), log.copy())
    var rule = _matching(_Equal(Int32(42)))
    var query = _Query[Linear[_IntegerProfile[.int32], type_of(rule)]](_select(source^, rule^))
    assert_equal(query.count(), 3)
    assert_equal(len(log[]), 514)
    assert_equal(log[][0], 0)
    for i in range(1, len(log[])):
        assert_equal(log[][i], 1)
    log[].clear()
    var positions = query^._into_positions()
    var automatic = _cpu(positions^)
    assert_equal(automatic.count(), 3)
    assert_true(0 < len(log[]) < 23)
    for width in log[]:
        assert_equal(width, 1)
    log[].clear()
    # A proven answer, including an empty source, bypasses strategy dispatch.
    for n in [0, 513]:
        var constant = _IntegerProfile[.int32](List[Int32](length=n, fill=42))
        var measured = Observed(constant^, log.copy())
        var equal = _matching(_Equal(Int32(42)))
        var known = _Query[Linear[_IntegerProfile[.int32], type_of(equal)]](
            _select(measured^, equal^)
        )
        assert_equal(known.count(), n)
        assert_equal(len(log[]), 0)


def expect(log: ArcPointer[List[Int]], n: Int, width: Int) raises:
    var full = n // width
    assert_equal(len(log[]), full + n % width)
    for i in range(len(log[])):
        assert_equal(log[][i], width if i < full else 1)
    log[].clear()


def dispatch(n: Int, var width: Int) raises:
    var data = List[Int32](length=n + 2, fill=1)
    data[n] = -1
    var log = ArcPointer(List[Int]())
    var source = Observed(_SpanView(Span(data)[1:n + 1]), log.copy())
    var query = _cpu(_select(source^, _matching(_Less(Int32(0)))))
    comptime assert not conforms_to(type_of(query), Copyable)
    comptime if simd_width_of[DType.int32]() != 8 or simd_width_of[DType.int64]() != 4:
        width = 1
    assert_equal(query.find(), Optional(Int32(-1)))
    expect(log, n, width)
    assert_true(query.any())
    expect(log, n, width)
    assert_true(not query.all())
    expect(log, width, width)
    assert_equal(query.count(), 1)
    expect(log, n, width)
    assert_equal(query.total(), Int64(-1))
    expect(log, n, width)
    var output = List[Int32](length=n + 1, fill=91)
    assert_equal(query.compact(output), 1)
    expect(log, n, width)
    assert_equal(output[0], Int32(-1))
    assert_equal(output[1], Int32(91))
    var prefix = List[Int64](length=n + 1, fill=92)
    assert_equal(query.scan(prefix), Int64(-1))
    expect(log, n, 1)
    assert_equal(prefix[n - 2], Int64(0))
    assert_equal(prefix[n - 1], Int64(-1))
    assert_equal(prefix[n], Int64(92))
    _ = query^
    var reverse = _reverse(Observed(_SpanView(Span(data)[1:n + 1]), log.copy()))
    var other = _cpu(_select(reverse^, _matching(_Less(Int32(0)))))
    assert_equal(other.find(), Optional(Int32(-1)))
    expect(log, 1, 1)
    assert_equal(other.count(), 1)
    expect(log, n, 1)


def profiles() raises:
    var values = List[Int32]()
    for i in range(513):
        values.append(Int32(i // 3))
    var sorted = _IntegerProfile[.int32](values^)
    var query = _cpu(_select(sorted^, _matching(_Equal(Int32(42)))))
    assert_equal(query.count(), 3)
    assert_equal(query.total(), Int64(126))
    var bytes = List[UInt8](length=512, fill=4)
    var log = ArcPointer(List[Int]())
    var source = Observed(_SpanView(Span(bytes)), log.copy())
    var other = _cpu(_select(source^, _matching(_Less(UInt8(0)))))
    assert_equal(other.count(), 0)
    expect(log, 0, 1)
    var observed = Observed(_SpanView(Span(bytes)), log.copy())
    var narrow = _cpu(_select(observed^, _matching(_Equal(UInt8(4)))))
    assert_equal(narrow.total(), Int64(2048))
    expect(log, 512, 1)


def typed_reads[dtype: DType]() raises:
    comptime Item = Scalar[dtype]
    comptime width = min(16, simd_width_of[dtype]())
    comptime n = 1027
    var items = List[Item](length=n + 2, fill=1)
    items[n] = 0
    var log = ArcPointer(List[Int]())
    var source = Observed(_SpanView(Span(items)[1:n + 1]), log.copy())
    var query = _cpu(_select(source^, _matching(_Equal(Item(0)))))
    # A zero predicate would count tail padding without a valid-lane mask.
    assert_equal(query.count(), 1)
    expect(log, n, width)
    assert_equal(query.find(), Optional(Item(0)))
    expect(log, n, width)
    var result = List[Item](length=n + 1, fill=3)
    assert_equal(query.compact(result), 1)
    expect(log, n, width)
    assert_equal(result[0], Item(0))
    assert_equal(result[1], Item(3))


def frequency_reads() raises:
    comptime n = 1027
    var log = ArcPointer(List[Int]())
    var items = List[Int](length=n, fill=1)
    items[n - 1] = Int.min
    var source = Observed(_SpanView(Span(items)), log.copy())
    assert_equal(_count_equal(source, Int.min), 1)
    expect(log, n, min(16, simd_width_of[DType.int]()))
    var bytes = List[UInt8](length=n, fill=0)
    var narrow = Observed(_SpanView(Span(bytes)), log.copy())
    # Narrowing the key first could alias a real zero.
    assert_equal(_count_equal(narrow, 256), 0)
    assert_equal(_count_equal(narrow, Int.min), 0)
    expect(log, 0, 1)
    assert_equal(_count_equal(narrow, 0), n)
    expect(log, n, min(16, simd_width_of[DType.uint8]()))


def widened_totals[dtype: DType]() raises:
    comptime n = 1027
    var data = List[Scalar[dtype]](length=n, fill=3)
    var log = ArcPointer(List[Int]())
    var observed = Observed(_SpanView(Span(data)), log.copy())
    var query = _cpu(_select(observed^, _matching(_Equal(Scalar[dtype](3)))))
    assert_equal(query.total(), Int64(n * 3))
    expect(log, n, min(16, simd_width_of[dtype]()))


@fieldwise_init
struct Widen(Unary):
    comptime Arg = Int16
    comptime Out = Int32

    def call(self, var arg: Int16) -> Int32:
        return Int32(arg) + 17


def slices() raises:
    comptime width = min(16, simd_width_of[DType.int32]())
    for n in [1024, 1025, 1024 + width - 1]:
        var data = List[Int16]()
        for i in range(n * 4 + 10):
            data.append(Int16(i % 19))
        for step in [1, 2]:
            var log = ArcPointer(List[Int]())
            var input = Observed(_SpanView(Span(data)), log.copy())
            var sub = _slice(_slice(input^, 1, len(data), step), 1, n+1, 1)
            var mapped = _map_independent(sub^, Widen())
            var expr = Expression(Indexed(mapped^))
            var output = List[Int32](length=n+1, fill=-91)
            run(expr, Dense(), output)
            expect(log, n, width if step == 1 else 1)
            var matches = 0
            for i in range(n):
                var x = Int32(data[1 + (i+1)*step]) + 17
                assert_equal(output[i], x)
                matches += Int(x < 24)
            assert_equal(output[n], Int32(-91))
            var query = _cpu(_select(expr^.into_binding()._into_view(), _matching(_Less(Int32(24)))))
            assert_equal(query.count(), matches)
            expect(log, n, width if step == 1 else 1)


def main() raises:
    slices()
    widened_totals[.uint8]()
    widened_totals[.int16]()
    widened_totals[.uint32]()
    frequency_reads()
    typed_reads[.int]()
    typed_reads[.uint8]()
    typed_reads[.int16]()
    typed_reads[.uint32]()
    typed_reads[.float32]()
    typed_reads[.float64]()
    for n in [64, 127, 129, 132, 255]:
        dispatch(n, 1)
    for n in [128, 256, 257, 511, 512, 513]:
        dispatch(n, 8)
    profiles()
    count_boundary()
