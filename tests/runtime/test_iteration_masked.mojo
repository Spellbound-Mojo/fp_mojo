"""Widths, signed contributions, exact tails and output ownership."""

from std.testing import assert_equal, assert_true
from fp.iteration._sources import _SpanCursor
from fp.iteration._masked import _below, _masked


def check[w: SIMDLength](items: Span[Int32, _], upper: Int32) raises:
    var selected = _masked[w](items, upper)
    var values = List[Int32](length=len(items) + 3, fill=91)
    var prefix = List[Int64](length=len(items) + 3, fill=92)
    var k = selected.compact(values)
    var last = selected.scan(prefix)
    var n = 0
    var first = Optional[Int32]()
    var total = Int64(0)
    ref rule = selected.positions.operands
    for i in range(len(items)):
        var x = items[i]
        if x < upper:
            if n == 0:
                first = Optional(x)
            assert_equal(values[n], x)
            n += 1
            total += Int64(x)
        assert_equal(prefix[i], total)
        assert_equal(rule.contribution[True](x, rule.matches(x)), Int64(x < upper))
    assert_equal(k, n)
    assert_equal(last, total)
    assert_equal(selected.total(), total)
    var window = _below[w](_SpanCursor(items), upper)
    assert_equal(window.find(), first)
    assert_equal(window.any(), n != 0)
    assert_equal(window.all(), n == len(items))
    assert_equal(window.count(), n)
    assert_equal(window.total(), total)
    for i in range(n, len(values)):
        assert_equal(values[i], Int32(91))
    for i in range(len(items), len(prefix)):
        assert_equal(prefix[i], Int64(92))
    var weights = selected._weights[False]()
    assert_true(not weights.at(-1) and not weights.at(len(selected)))
    if len(items) % w:
        var tail = weights[len(selected) - 1]
        for lane in range(len(items) % w, w):
            assert_equal(tail[lane], Int64(0))


def short_output() raises:
    var items: List[Int32] = [-4, 2, 3, 4]
    var selected = _masked[4](Span(items), 9)
    var prefix: List[Int64] = [8, 7, 6]
    var packed: List[Int32] = [5, 4, 3]
    var original_prefix = prefix.copy()
    var original_packed = packed.copy()
    var failures = 0
    try:
        _ = selected.scan(prefix)
    except:
        failures += 1
    try:
        _ = selected.compact(packed)
    except:
        failures += 1
    assert_equal(failures, 2)
    assert_equal(prefix, original_prefix)
    assert_equal(packed, original_packed)


def main() raises:
    short_output()
    var source: List[Int32] = [101]
    var cutoffs: List[Int32] = [-2147483648, -5, 0, 4, 2147483647]
    var pattern: List[Int32] = [-2147483648, -2147483648, 0, -5, 4, 2147483647,
                                2147483646, 2147483646, -6, 3, 42]
    for n in range(70):
        # Exercise unaligned, non-owning suffixes at every tail length.
        var items = Span(source)[1:]
        for cutoff in cutoffs:
            comptime for power in range(5):
                check[1 << power](items, cutoff)
        source.append(pattern[n % len(pattern)])
