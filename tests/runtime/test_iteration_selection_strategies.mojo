"""Observe the actual scalar and packed reads made after logical planning."""

from std.memory import ArcPointer
from std.sys import simd_width_of
from std.testing import assert_equal, assert_true
from fp.iteration._cpu_selection import _cpu
from fp.iteration._selection import _Equal, _Less, _matching
from fp.iteration._sources import _ContiguousView, _SpanView
from fp.iteration._views import _IntegerProfile, _reverse, _select


@fieldwise_init
struct Observed[V: _ContiguousView](_ContiguousView):
    comptime Element = Self.V.Element
    var source: Self.V
    var widths: ArcPointer[List[Int]]

    def __len__(self) -> Int:
        return len(self.source)

    def _read(self, i: Int) -> Self.Element:
        self.widths[].append(1)
        return self.source._read(i)

    def _read_pack[w: SIMDLength, dtype: DType](self, i: Int) -> SIMD[dtype, w]:
        self.widths[].append(w)
        return self.source._read_pack[w, dtype](i)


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


def main() raises:
    for n in [64, 127, 129, 132, 255]:
        dispatch(n, 1)
    for n in [128, 256, 257, 511, 512, 513]:
        dispatch(n, 8)
    profiles()
