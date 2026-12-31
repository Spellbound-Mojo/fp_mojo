from fp.data import Capture
from std.memory import ArcPointer
from std.testing import assert_equal

def argument(mut log: Int, n: Int) -> Int:
    log = log * 10 + n
    return n

@fieldwise_init
struct Tracked(Movable):
    var id: Int
    var log: ArcPointer[Int]

    def __deinit__(deinit self):
        self.log[] = self.log[] * 10 + self.id


def check_abandoned() raises:
    var log = ArcPointer(0)
    var borrowed = Tracked(2, log)
    var pending = Capture[Never].take(Tracked(1, log)).borrow(borrowed).take(Tracked(3, log)).kwargs(k=Tracked(4, log))
    assert_equal(log[], 0)
    _ = pending^
    assert_equal(log[], 134)
    _ = borrowed^
    assert_equal(log[], 1342)


def main() raises:
    check_abandoned()
    var state = 0
    var log = 0
    def callback(mut first: Int, var second: Int, /, var **options: Int) {mut log} -> Int:
        log = log * 10 + 4
        first += second
        for item in options.items(): first += item.value
        return first
    var pending = Capture[Never].mutable(state).take(argument(log, 1)).kwargs(first=argument(log, 2), function=argument(log, 3))
    assert_equal(log, 123)
    assert_equal(state, 0)
    var result = pending^.run(callback)
    assert_equal(log, 1234)
    assert_equal(result._ok().value, 6)
    assert_equal(state, 6)
