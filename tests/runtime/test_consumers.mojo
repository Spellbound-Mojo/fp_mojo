"""An external ordered fold owns its state while borrowing each input."""

from fp.iteration import Fold, fold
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
    check_failure("+", "a+!")
    check_failure("1", "a+b+pa1!")
    check_failure("-", "a+b+pa1b1pb2a-!")
    check_failure("+", "a+b+!", right=True)
    check_failure("1", "a+b+pa1b1!", right=True)
    check_failure("-", "a+b+pa1b1pb2a-b-!", right=True)


def main() raises:
    check_product()
    assert_equal(fold(range(0), Total(7)), 7)
    var cursor = iter(range(4))
    _ = cursor.__next__()
    _ = cursor.__next__()
    assert_equal(fold(cursor, Total(7)), 12)
    var (a, b) = fold(range(5), Total(1) & Total(2))
    assert_equal(a, 11)
    assert_equal(b, 12)
