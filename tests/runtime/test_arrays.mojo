"""Only public imports are needed for independent positions and guarded queries."""

from std.testing import assert_equal, assert_true
from fp.arrays import Expression, indexed
from fp.callables import Unary
from observations import Counter, count
from fp.functions import as_unary, flow


def twice(var x: Int16) -> Int16:
    return x * 2


def positive(var x: Int16) -> Bool:
    return x > 0


def divide(var x: Int16) -> Int32:
    return 60 // Int32(x)


@fieldwise_init
struct Observed(Unary, Copyable):
    comptime Arg = Int16
    comptime Out = Int16
    var calls: Counter
    var copies: Counter

    def __init__(out self, *, copy: Self):
        count(copy.copies)
        self.calls = copy.calls
        self.copies = copy.copies

    def call(self, var arg: Int16) -> Int16:
        count(self.calls)
        return arg


def check_borrows() raises:
    var xs: List[Int16] = [0, 2, 3]
    var maps = Counter(0)
    var projections = Counter(0)
    var copies = Counter(0)
    var job = Expression(indexed(Span(xs))).map(Observed(maps, copies)).select(
        as_unary(positive), Observed(projections, copies)
    )
    assert_equal(maps[], 0)
    assert_equal(projections[], 0)
    assert_equal(copies[], 0)
    assert_equal(job.count(), 2)
    assert_equal(projections[], 0)
    var result = List[Int16](length=3, fill=-1)
    assert_equal(job.compact(result), 2)
    assert_equal(job.count(), 2)
    assert_equal(projections[], 2)
    assert_equal(copies[], 0)
    var expected: List[Int16] = [2, 3, -1]
    assert_equal(result, expected)
    var dense = Expression(indexed(Span(xs))).map(Observed(maps, copies)).into_binding()
    assert_equal(dense.at(1).value(), Int16(2))
    assert_equal(copies[], 0)


def main() raises:
    check_borrows()
    var values: List[Int16] = [0, 9, 2, 9, -1, 9, 3]
    var shift = Int16(1)
    def subtract(var x: Int16) {shift} -> Int16:
        return x - shift

    var stage = flow(as_unary(subtract), as_unary(twice))
    var view = indexed(Span(values)).slice(0, 7, 2).map(stage^)
    assert_equal(len(view), 4)
    assert_equal(view.at(3).value(), Int16(4))
    assert_true(not view.at(-1))
    assert_true(not view.at(4))
    var query = view^.select(as_unary(positive), as_unary(divide))
    assert_equal(query.count(), 2)
    var short = List[Int32](length=3, fill=-1)
    var failed = False
    try:
        _ = query.compact(short)
    except:
        failed = True
    assert_true(failed)
    assert_equal(short, List[Int32](length=3, fill=-1))
    var output = List[Int32](length=4, fill=-1)
    assert_equal(query.compact(output), 2)
    var expected: List[Int32] = [30, 15, -1, -1]
    assert_equal(output, expected)
    assert_equal(query.count(), 2)
    var empty = indexed(Span(values)).slice(7, 7).select(as_unary(positive), as_unary(divide))
    assert_equal(empty.count(), 0)
    assert_equal(empty.compact(output), 0)
    assert_equal(output, expected)
    for stop in [-1, 8]:
        var rejected = False
        try:
            _ = indexed(Span(values)).slice(0, stop)
        except:
            rejected = True
        assert_true(rejected)
