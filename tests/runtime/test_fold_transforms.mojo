"""Public fold transformations preserve demand, order and native errors."""

from fp.callables import OnceUnary
from fp.iteration import accumulating, any, count, fold, iterated, sum
from std.memory import ArcPointer
from std.testing import assert_equal


@fieldwise_init
struct Describe(OnceUnary):
    comptime Arg = Tuple[Int, Int]
    comptime Out = String
    var prefix: String

    def call_once(deinit self, var arg: Self.Arg) -> String:
        return String(self.prefix, arg[0], "/", arg[1])


def check_output() raises:
    var calls = 0
    def inc(var x: Int) {ref calls} -> Int:
        calls += 1
        return x + 1

    var plan = (sum().map(inc) & count()).map(Describe("total "))
    assert_equal(calls, 0)
    assert_equal(iterated(range(4)).fold(plan^), "total 7/4")
    assert_equal(calls, 1)
    assert_equal(fold(range(0), sum().map(inc)), 1)
    assert_equal(calls, 2)

    def reject(var x: Int) raises StopIteration -> Int:
        raise StopIteration()

    try:
        _ = fold(range(3), sum().map(reject).map(inc))
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        calls += 10
    assert_equal(calls, 12)


def check_projection() raises:
    var visits = 0
    def length(text: String) raises StopIteration {ref visits} -> Int:
        visits += 1
        if not text:
            raise StopIteration()
        return text.byte_length()

    var data: List[String] = ["a", "bc"]
    var plan = (sum() & count()).contramap(length).map(Describe("sizes "))
    assert_equal(visits, 0)
    assert_equal(fold(data^, plan^), "sizes 3/2")
    assert_equal(visits, 2)
    var invalid: List[String] = ["", "skip"]
    try:
        _ = fold(invalid^, sum().contramap(length))
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        visits += 10
    assert_equal(visits, 13)


def check_filter() raises:
    var events = ArcPointer(String())
    def even(x: Int) {events} -> Bool:
        events[] += String("p", x)
        return x % 2 == 0

    def half(x: Int) {events} -> Int:
        events[] += String("m", x)
        return x // 2

    def one(x: Int) -> Bool:
        return x == 1

    var filtered = (sum() & count()).contramap(half).filter(even)
    var (n, stats) = fold(range(1, 6), count() & filtered^)
    assert_equal(n, 5)
    assert_equal(stats[0], 3)
    assert_equal(stats[1], 2)
    assert_equal(events[], "p1p2m2p3p4m4p5")
    events[] = String()
    var (found, total) = fold(range(1, 6), any(one).contramap(half).filter(even) & sum())
    assert_equal(found, True)
    assert_equal(total, 15)
    assert_equal(events[], "p1p2m2")


def check_accumulating() raises:
    var visits = 0
    def append(var digits: Int, item: String) raises Int {ref visits} -> Int:
        visits += 1
        if not item:
            raise digits
        return 10 * digits + item.byte_length()

    var items: List[String] = ["a", "bc", "", "skip"]
    var code = 0
    try:
        _ = fold(items^, count[String]() & accumulating(3, append))
    except error:
        comptime assert type_of(error) == Int
        code = error
    assert_equal(code, 312)
    assert_equal(visits, 3)


def main() raises:
    check_accumulating()
    check_filter()
    check_projection()
    check_output()
