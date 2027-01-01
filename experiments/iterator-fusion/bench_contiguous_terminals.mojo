"""Compare direct loops, ordered callbacks and explicit packs on the same borrow."""

from std.builtin.rebind import rebind_var
from std.sys import argv, simd_width_of
from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns
from fp.iteration import all as all_of, any as any_of, count_where, find, sum_by
from fp.iteration._sources import _SpanCursor
from support.selection import _cpu, _packed, _Query, _SelectionStrategy
from support.views import _remaining_view
from fp.iteration._selection_views import _select
from indexed_pairs import Limit
from masked_inputs import Automatic, Sample, below as threshold


enum Query:
    case first
    case some
    case every
    case count
    case total


# A missing result must be distinct from every possible signed input.
comptime Missing = Int64(-2147483649)


def encode(var first: Optional[Int32]) -> Int64:
    return Int64(first.value()) if first else Missing


@no_inline
def query[op: Query, width: Int](items: Span[Int32, _], upper: Int32) raises -> Int64:
    comptime if width == -1:
        var result = Int64(0)
        for i in range(len(items)):
            var x = items[i]
            comptime if op == .every:
                if x >= upper:
                    return 0
            else:
                if x < upper:
                    comptime if op == .first:
                        return Int64(x)
                    elif op == .some:
                        return 1
                    elif op == .count:
                        result += 1
                    else:
                        result += Int64(x)
        comptime if op == .first:
            return Missing
        elif op == .every:
            return 1
        else:
            return result
    elif width == 0:
        def below(x: Int32) {imm upper} -> Bool:
            return x < upper

        def weight(var x: Int32) {imm upper} -> Int64:
            return Int64(x) if x < upper else Int64(0)

        var cursor = _SpanCursor(items)
        comptime if op == .first:
            return encode(find(cursor^, below))
        elif op == .some:
            return Int64(any_of(cursor^, below))
        elif op == .every:
            return Int64(all_of(cursor^, below))
        elif op == .count:
            return Int64(count_where(cursor^, below))
        else:
            return sum_by(cursor^, weight)
    else:
        var window = _remaining_view(_SpanCursor(items))
        var positions = _select(window^, threshold(upper))
        comptime if width == Automatic:
            return answer[op](_cpu(positions^))
        else:
            return answer[op](_packed[width](positions^))


@inline(.always)
def answer[op: Query, S: _SelectionStrategy](selected: _Query[S]) raises -> Int64:
    comptime assert S.Rule.Input == DType.int32
    comptime if op == .first:
        return encode(rebind_var[Optional[Int32]](selected.find()))
    elif op == .some:
        return Int64(selected.any())
    elif op == .every:
        return Int64(selected.all())
    elif op == .count:
        return Int64(selected.count())
    else:
        return selected.total()


def compare[op: Query](
    name: String, shape: String, items: Span[Int32, _], upper: Int32, rounds: Int
) raises:
    var expected = query[op, -1](items, upper)
    # Only counts and totals have independent width choices.
    comptime routes = (-1, 0, Automatic, 1, 4, 8, 16)
    comptime choices = len(routes) if op == .count or op == .total else 3
    for trial in range(rounds):
        for code in range(choices):
            comptime for route in range(choices):
                if (code + trial) % choices == route:
                    comptime width = routes[route]
                    var begin = perf_counter_ns()
                    var result = query[op, width](items, upper)
                    var elapsed = Int(perf_counter_ns() - begin)
                    assert_equal(result, expected)
                    print(name, shape, width, trial, elapsed, result)


def measure(shape: String, items: Span[Int32, _], upper: Int32, rounds: Int) raises:
    compare[.first]("find", shape, items, upper, rounds)
    compare[.some]("any", shape, items, upper, rounds)
    compare[.every]("all", shape, items, upper, rounds)
    compare[.count]("count", shape, items, upper, rounds)
    compare[.total]("total", shape, items, upper, rounds)


def main() raises:
    var n = Int(String(argv()[1])) if len(argv()) > 1 else Limit
    var rounds = Int(String(argv()[2])) if len(argv()) > 2 else 1
    assert_true(0 <= n <= Limit and rounds > 0)
    print("Int32 lanes", simd_width_of[DType.int32]())
    # Sample values are in [-128, 127]. Change one slot for late decisions.
    var data = Sample(n, 0)
    measure("mixed", Span(data.values), data.upper, rounds)
    measure("none", Span(data.values), -128, rounds)
    measure("full", Span(data.values), 128, rounds)
    if n:
        data.values[n - 1] = -129
        measure("last-hit", Span(data.values), -128, rounds)
        data.values[n - 1] = 128
        measure("last-miss", Span(data.values), 128, rounds)
