"""An external ordered fold owns its state while borrowing each input."""

from fp import pipeline, iterated
from fp.iteration import Fold, fold, count, sum, partition
from std.iter import Iterator
from std.memory import ArcPointer
from std.testing import assert_equal


@fieldwise_init
struct Total(Fold):
    comptime Input = Int
    comptime Acc = Int
    var seed: Int

    def start(mut self) -> Int:
        return self.seed

    def step(mut self, var acc: Int, ref item: Int) -> Int:
        return acc + item


@fieldwise_init
struct Trace(Fold):
    comptime Input = Int
    comptime Acc = Int
    comptime Out = Bool
    comptime Error = StopIteration
    var label: String
    var limit: Int
    var events: ArcPointer[String]
    var failure: String

    def record(self, phase: String) raises StopIteration:
        self.events[] += self.label + phase
        if phase == self.failure:
            raise StopIteration()

    def start(mut self) raises StopIteration -> Int:
        self.record("+")
        return self.limit

    @staticmethod
    def live(ref acc: Int) -> Bool:
        return acc > 0

    def step(mut self, var acc: Int, ref item: Int) raises StopIteration -> Int:
        self.record(String(item))
        return acc - 1

    def finish(deinit self, var acc: Int) raises StopIteration -> Bool:
        self.record("-")
        return acc == 0


@fieldwise_init
struct Pulls(Iterator):
    comptime Element = Int
    var events: ArcPointer[String]
    var index: Int

    def __next__(mut self) raises StopIteration -> Int:
        self.events[] += "p"
        if self.index >= 4:
            raise StopIteration()
        self.index += 1
        return self.index


def check_failure(phase: String, expected: String, *, right: Bool = False) raises:
    var events = ArcPointer(String())
    try:
        var first = Trace("a", 1, events, "" if right else phase)
        var second = Trace("b", 2, events, phase if right else "")
        _ = fold(Pulls(events, 0), first^ & second^)
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        events[] += "!"
    assert_equal(events[], expected)


def check_product() raises:
    var events = ArcPointer(String())
    var (a, b) = fold(Pulls(events, 0), Trace("a", 1, events, "") & Trace("b", 2, events, ""))
    assert_equal(a and b, True)
    assert_equal(events[], "a+b+pa1b1pb2a-b-")
    events[] = String()
    _ = fold(Pulls(events, 0), Trace("a", 0, events, "") & Trace("b", 0, events, ""))
    assert_equal(events[], "a+b+a-b-")
    events[] = String()
    var result = fold(range(3), Total(1) & (Trace("a", 1, events, "") & Total(2)))
    assert_equal(result[0], 4)
    assert_equal(result[1][0], True)
    assert_equal(result[1][1], 5)
    assert_equal(events[], "a+a0a-")
    events[] = String()
    _ = fold(Pulls(events, 0), Trace("a", 0, events, "") & Trace("b", 2, events, ""))
    assert_equal(events[], "a+b+pb1pb2a-b-")
    events[] = String()
    _ = fold(Pulls(events, 0), Trace("a", 2, events, "") & Trace("b", 0, events, ""))
    assert_equal(events[], "a+b+pa1pa2a-b-")
    check_failure("+", "a+!")
    check_failure("1", "a+b+pa1!")
    check_failure("-", "a+b+pa1b1pb2a-!")
    check_failure("+", "a+b+!", right=True)
    check_failure("1", "a+b+pa1b1!", right=True)
    check_failure("-", "a+b+pa1b1pb2a-b-!", right=True)


def check_limits() raises:
    var events = ArcPointer(String())
    for limit in range(-1, 1):
        events[] = String()
        _ = fold(Pulls(events, 0), Trace("a", 2, events, "").take(limit))
        assert_equal(events[], "a+a-")
    events[] = String()
    _ = fold(Pulls(events, 0), Trace("a", 1, events, "").take(3) & Trace("b", 4, events, "").take(2))
    assert_equal(events[], "a+b+pa1b1pb2a-b-")

    def even(x: Int) -> Bool:
        return x % 2 == 0

    var first_even = sum().take(2).filter(even)
    var even_first = sum().filter(even).take(2)
    var (a, b) = fold(Pulls(events, 0), first_even^ & even_first^)
    assert_equal(a, 6)
    assert_equal(b, 2)
    assert_equal(fold(range(3), count().take(12)), 3)
    assert_equal(fold(range(10), sum().take(4).take(2)), 1)


def check_routes() raises:
    var events = ArcPointer(String())
    def odd(x: Int) {events} -> Bool:
        events[] += "?"
        return x % 2 == 1

    var split = partition(odd, Trace("a", 1, events, ""), Trace("b", 2, events, ""))
    var (a, b) = fold(Pulls(events, 0), split^)
    assert_equal(a and b, True)
    assert_equal(events[], "a+b+p?a1p?b2p?p?b4a-b-")


def check_routing_failures() raises:
    var events = ArcPointer(String())
    def check(left: String, right: String, expected: String) raises {events}:
        def choose(x: Int) raises StopIteration {events} -> Bool:
            events[] += "?"
            if x == 3:
                raise StopIteration()
            return x == 1

        events[] = String()
        try:
            var yes = Trace("a", 2, events, left)
            var no = Trace("b", 2, events, right)
            _ = fold(Pulls(events, 0), partition(choose, yes^, no^).take(3 if not left and not right else 2))
        except error:
            comptime assert type_of(error) == StopIteration
            _ = error
            events[] += "!"
        assert_equal(events[], expected)

    check("+", "", "a+!")
    check("", "+", "a+b+!")
    check("1", "", "a+b+p?a1!")
    check("", "2", "a+b+p?a1p?b2!")
    check("", "", "a+b+p?a1p?b2p?!")
    check("-", "", "a+b+p?a1p?b2a-!")
    check("", "-", "a+b+p?a1p?b2a-b-!")


def check_many() raises:
    var events = ArcPointer(String())
    var result = iterated(Pulls(events, 0)).fold(
        Trace("a", 1, events, ""), Trace("b", 2, events, ""), Trace("c", 0, events, "")
    )
    assert_equal(result, (True, True, True))
    assert_equal(events[], "a+b+c+pa1b1pb2a-b-c-")
    var nested = pipeline(List[Int]()).fold(sum(), count() & Total(7), Total(2)).get()
    assert_equal(nested, (0, (0, 7), 2))
    assert_equal(fold(range(3), sum(), count()), (3, 3))
    var many = fold(range(3), sum(), count(), sum(), count(), sum(), count(), sum(), count(), Total(6))
    assert_equal(many[8], 9)

    def fail(phase: String, expected: String) raises {events}:
        events[] = String()
        try:
            _ = fold(Pulls(events, 0), sum(), Trace("b", 1, events, phase), Trace("c", 1, events, ""))
        except error:
            comptime assert type_of(error) == StopIteration
            _ = error
            events[] += "!"
        assert_equal(events[], expected)

    fail("+", "b+!")
    fail("1", "b+c+pb1!")
    fail("-", "b+c+pb1c1ppppb-!")


def main() raises:
    check_many()
    check_routes()
    check_routing_failures()
    check_limits()
    check_product()
    assert_equal(fold(range(0), Total(7)), 7)
    var cursor = iter(range(4))
    _ = cursor.__next__()
    _ = cursor.__next__()
    assert_equal(fold(cursor, Total(7)), 12)
    var (a, b) = fold(range(5), Total(1) & Total(2))
    assert_equal(a, 11)
    assert_equal(b, 12)
