"""Only public imports are needed for independent positions and guarded queries."""

from std.testing import assert_equal, assert_true
from fp.arrays import Expression, indexed, stage, Count, Dense, run, prepare
from fp.callables import Unary
from observations import Counter, count
from fp.functions import as_unary, flow


def twice(var x: Int16) -> Int16:
    return x * 2


def plus(var x: Int16, var y: Int16) -> Int16:
    return x + y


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


@fieldwise_init
struct Shift(Unary):
    comptime Arg = Int16
    comptime Out = Int16
    var amount: Int16

    def call(self, var arg: Int16) -> Int16:
        return arg - self.amount


def check_borrows() raises:
    var xs: List[Int16] = [0, 2, 3]
    var maps = Counter(0)
    var copies = Counter(0)
    var scratch = List[Int16](length=4, fill=-10)
    var mapped = Expression(indexed(xs)).map(Observed(maps, copies))
    assert_equal(run(mapped, Count()), 3)
    assert_equal(maps[], 0)
    var none = List[Int16]()
    var direct = prepare[1, True](Expression(indexed(xs)), Span(none))
    assert_equal(run(direct, Count()), 3)
    var cheap = prepare[3, False](Expression(indexed(xs)), Span(none))
    assert_equal(run(cheap, Count()), 3)
    var failed = False
    try:
        _ = prepare[2, True](Expression(indexed(xs)), Span(none))
    except:
        failed = True
    assert_true(failed)
    var ready = prepare[2, True](mapped^, Span(scratch))
    assert_equal(run(ready, Count()), 3)
    assert_equal(ready^.into_binding().at(1).value(), 2)
    assert_equal(maps[], 3)
    assert_equal(scratch[3], -10)
    maps[] = 0
    var projections = Counter(0)
    var job = indexed(xs).map(Observed(maps, copies)).filter[positive]().map(Observed(projections, copies))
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
    var dense = Expression(indexed(xs)).map(Observed(maps, copies)).into_binding()
    assert_equal(dense.at(1).value(), Int16(2))
    assert_equal(copies[], 0)


def size_of_text(s: String) -> Int32:
    return Int32(s.byte_length())


def longer(x: Int32, threshold: Int32) -> Bool:
    return x > threshold


def delta(x: Int32, y: Int32) -> Int32:
    return x - y


def positive_delta(x: Int32) -> Bool:
    return x > 0


def check_borrowing_functions() raises:
    from fp.arrays import Executor

    # Mojo can borrow the stage's owned argument, even for a nontrivial type.
    assert_equal(stage[size_of_text]().call("word"), Int32(4))
    var xs: List[Int32] = [1, 4, 7, 8]
    var ys: List[Int32] = [2, 1, 6]
    var job = indexed().zip_with[delta](indexed[1]()).filter[positive_delta]().filter[longer](Int32(1))
    var ex = Executor()
    var expected: List[Int32] = [3]
    assert_equal(ex.run(job, xs, ys), expected)


def main() raises:
    # A zero after the move-only map must never reach divide. The second
    # predicate needs the quotient, while a final count can skip delta.
    var inputs: List[Int16] = [1, 3, 4, 0, 2]
    var moved = indexed(inputs).map(Shift(1))
    comptime assert not conforms_to(type_of(moved), Copyable)
    var filtered = moved^.filter[positive]().map[divide]().filter[longer](Int32(20)).map[delta](Int32(2))
    assert_equal(filtered.count(), 2)
    var buffer = List[Int32](length=5, fill=-1)
    assert_equal(filtered.compact(buffer), 2)
    assert_equal(buffer, [Int32(28), 58, -1, -1, -1])
    assert_equal(indexed(inputs).filter[positive]().count(), 4)
    var empty_list = List[Int32]()
    assert_equal(len(indexed(empty_list)), 0)
    assert_true(not indexed(empty_list).at(0))
    check_borrowing_functions()
    check_plan()
    check_borrows()
    var values: List[Int16] = [0, 9, 2, 9, -1, 9, 3]
    var bound = indexed(values).slice(1, 6).map[twice]().zip_with[plus](indexed(Span(values)[:3]))
    var reusable = indexed().slice(1, 6).map[twice]().zip_with[plus](indexed[1]())
    var rhs: List[Int16] = [0, 9, 2]
    var expected_values = reusable.run(values, rhs)
    var wrapped = indexed().bind(indexed(values)).slice(1, 6).map[twice]().zip_with[plus](
        indexed().bind(indexed(rhs))
    )
    var materialized = List[Int16](length=3, fill=0)
    run(wrapped, Dense(), materialized)
    assert_equal(materialized, expected_values)
    assert_equal(len(bound), len(expected_values))
    for i in range(len(bound)):
        assert_equal(bound.at(i).value(), expected_values[i])
    assert_equal(indexed(values).map[plus](Int16(3)).at(2).value(), Int16(5))
    var shift = Int16(1)
    def subtract(var x: Int16) {shift} -> Int16:
        return x - shift

    var stage = flow(as_unary(subtract), as_unary(twice))
    var view = indexed(values).slice(0, 7, 2).map(stage^)
    assert_equal(len(view), 4)
    assert_equal(view.at(3).value(), Int16(4))
    assert_true(not view.at(-1))
    assert_true(not view.at(4))
    var query = view^.filter[positive]().map[divide]()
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
    var empty = indexed(values).slice(7, 7).filter[positive]().map[divide]()
    assert_equal(empty.count(), 0)
    assert_equal(empty.compact(output), 0)
    assert_equal(output, expected)
    for stop in [-1, 8]:
        var rejected = False
        try:
            _ = indexed(values).slice(0, stop)
        except:
            rejected = True
        assert_true(rejected)


def check_plan() raises:
    var xs: List[Int16] = [0, 1, 2, 3, 4, 5, 6, 7]
    var plan = indexed[0]().slice(1, 8, 2).slice(1, 4, 2).map(flow[Int16]())
    var job = plan.bind(indexed(xs))
    var expected = Expression(indexed(xs)).slice(3, 8, 4)
    comptime assert type_of(job) == type_of(expected)
    assert_equal(len(job), len(expected))
    var view = job^.into_binding()
    assert_equal(view.at(0).value(), 3)
    assert_equal(view.at(1).value(), 7)
    var odds = indexed().slice(1, 8, 2).map(flow[Int16]()).drop(1).take(2)
    var span = odds.bind(indexed(xs)).into_binding()
    assert_equal(len(span), 2)
    assert_equal(span.at(1).value(), 5)
    var invalid = False
    try:
        _ = indexed().take(2).slice(0, 3).take(0).bind(indexed(xs))
    except:
        invalid = True
    assert_true(invalid)
    var singleton = indexed[0]().slice(0, 1, Int.max).slice(0, 1, Int.max)
    assert_equal(len(singleton.bind(indexed(xs))), 1)
    var empty = indexed[0]().slice(0, 1, Int.max).slice(1, 1, Int.max)
    assert_equal(len(empty.bind(indexed(xs))), 0)
    var failed = False
    try:
        _ = indexed[0]().slice(1, 9).slice(0, 0).bind(indexed(xs))
    except:
        failed = True
    assert_true(failed)
    var calls = Counter(0)
    var copies = Counter(0)
    var through = indexed[0]().slice(1, 8, 2).map(Observed(calls, copies)).slice(1, 4, 2)
    var normalized = through.bind(indexed(xs))
    var single = indexed[0]().map(Observed(calls, copies)).slice(3, 8, 4).bind(indexed(xs))
    comptime assert type_of(normalized) == type_of(single)
    assert_equal(len(normalized), len(single))
    assert_equal(run(normalized, Count()), 2)
    assert_equal(calls[], 0)
    var scratch = List[Int16](length=2, fill=-1)
    var reused = prepare[2, True](normalized^, Span(scratch))
    var output = List[Int16](length=2, fill=-1)
    for _ in range(2):
        run(reused, Dense(), output)
    assert_equal(calls[], 2)
    assert_equal(output[0], 3)
    assert_equal(output[1], 7)
    failed = False
    try:
        _ = indexed[0]().slice(0, 9).map(flow[Int16]()).slice(0, 0).bind(indexed(xs))
    except:
        failed = True
    assert_true(failed)

    # The shorter branch bounds demand but cannot hide invalid windows.
    var left = indexed[0]().slice(1, 8, 2).map(Observed(calls, copies)).slice(1, 4, 2)
    var zipped = left^.zip_with(indexed[1](), stage[plus]())
    var bound = zipped.bind(indexed(xs), indexed(Span(xs)[:1]))
    run(bound, Dense(), output)
    assert_equal(output[0], 3)
    assert_equal(output[1], 7)
    assert_equal(calls[], 3)
    failed = False
    try:
        _ = zipped.bind(indexed(Span(xs)[:7]), indexed(Span(xs)[:0]))
    except:
        failed = True
    assert_true(failed)
    assert_equal(calls[], 3)
