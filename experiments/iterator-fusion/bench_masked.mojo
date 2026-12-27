"""Time preallocated selection, exact reduction and inclusive scan on signed storage."""

from std.sys import argv, simd_width_of
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.iteration._sources import _SpanView
from fp.iteration._cpu_selection import _cpu
from fp.iteration._masked import _packed
from fp.iteration._queries import _Query, _SelectionStrategy
from fp.iteration._selection_views import _select
from fp.iteration._selection_plan import _SelectionOutput as Operation
from indexed_pairs import Limit
from masked_inputs import Automatic, Guard, Sample, Sentinel, below, shapes
from fp._internal.levels import LevelLayout


@no_inline
def execute[op: Operation, width: Int](
    input: Span[Int32, _], upper: Int32, mut packed: List[Int32], mut prefix: List[Int64]
) raises -> Int64:
    comptime if width == 0:
        var result = Int64(0)
        for i in range(len(input)):
            var x = input[i]
            if x < upper:
                comptime if op == .compact:
                    packed[Int(result)] = x
                    result += 1
                else:
                    result += Int64(x)
            comptime if op == .scan:
                prefix[i] = result
        return result
    else:
        var positions = _select(_SpanView(input), below(upper))
        comptime if width == Automatic:
            return answer[op](_cpu(positions^), packed, prefix)
        else:
            return answer[op](_packed[width](positions^), packed, prefix)


@inline(.always)
def answer[op: Operation, S: _SelectionStrategy](
    blocks: _Query[S], mut packed: List[Scalar[S.Rule.Output]], mut prefix: List[Int64]
) raises -> Int64:
    comptime if op == .compact:
        return Int64(blocks.compact(packed))
    elif op == .scan:
        return blocks.scan(prefix)
    else:
        return blocks.total()


def measure[op: Operation, width: Int](
    data: Sample, mut packed: List[Int32], mut prefix: List[Int64]
) raises -> Int:
    var begin = perf_counter_ns()
    var result = execute[op, width](Span(data.values), data.upper, packed, prefix)
    var duration = Int(perf_counter_ns() - begin)
    comptime if op == .compact:
        assert_equal(result, Int64(data.count))
        assert_equal(packed, data.packed)
    else:
        assert_equal(result, data.total)
        comptime if op == .scan:
            assert_equal(prefix, data.prefix)
    return duration


def compare[op: Operation](name: String, data: Sample, repeats: Int) raises:
    var n = len(data.values)
    comptime routes = (0, 1, 4, 8, Automatic)
    for round in range(repeats):
        for code in range(len(routes)):
            # Cycle the first method. The native control has width zero.
            var slot = (code + round) % len(routes)
            var packed = List[Int32](length=n + Guard, fill=Sentinel)
            var prefix = List[Int64](length=n + Guard, fill=Sentinel)
            comptime for i in range(len(routes)):
                if slot == i:
                    comptime width = routes[i]
                    var ns = measure[op, width](data, packed, prefix)
                    if n == Limit:
                        print(name, data.upper, data.count, width, ns)


def check_levels[prefixes: Bool](n: Int) raises:
    # Check the device-independent launch layout with integer division
    # at each boundary, including an empty input and a single warp.
    var plan = LevelLayout[32, Limit, prefixes](n)
    var previous = 0
    var source = -1
    var count = n
    var used = 0
    var i = 0
    while count:
        assert_true(i < len(plan))
        ref level = plan.levels[i]
        var groups = 1 + (count - 1) // 32
        assert_equal(level.count, count)
        assert_equal(level.groups, groups)
        assert_equal(level.previous, previous)
        assert_equal(level.source, source)
        assert_equal(level.target, used)
        previous = count
        source = used
        if prefixes:
            used += count
        elif groups > 1:
            used += groups
        count = groups if groups > 1 else 0
        i += 1
    assert_equal(len(plan), i)
    assert_equal(plan.rows, used)


def main() raises:
    for n in [0, 1, 2, 31, 32, 33, 1023, 1024, 1025, 32767, 32768, 32769, Limit - 1, Limit]:
        check_levels[False](n)
        check_levels[True](n)
    assert_equal(LevelLayout[32, Limit, False](Limit).rows, 33824)
    assert_equal(LevelLayout[32, Limit, True](Limit).rows, 1082400)
    var repeats = Int(String(argv()[1])) if len(argv()) > 1 else 1
    assert_true(1 <= repeats <= 9)
    print("Int64 lanes", simd_width_of[DType.int64]())
    for spec in shapes():
        var data = Sample(spec[0], spec[1])
        var rounds = repeats if spec[0] == Limit else 1
        compare[.compact]("compact", data, rounds)
        compare[.total]("total", data, rounds)
        compare[.scan]("scan", data, rounds)
    print("masked host: ok")
