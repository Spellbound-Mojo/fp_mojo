"""Keyed consumers classify every item but only step live groups."""
from fp.functions import pipeline
from fp.iteration import Fold, count, fold, group_by, partition, sum
from std.memory import ArcPointer
from std.testing import assert_equal


def bucket(x: Int) -> Int:
    return x % 3


def stats() -> type_of((sum() & count()).take(2)):
    return (sum() & count()).take(2)


def check_groups() raises:
    var calls = 0
    def make() {ref calls} -> type_of(stats()):
        calls += 1
        return stats()

    var plan = group_by(bucket, make)
    comptime assert type_of(plan).Error == Never
    var (groups, size) = fold(range(1, 12), plan^ & count())
    assert_equal(calls, 3)
    assert_equal(size, 11)
    assert_equal(len(groups), 3)
    for k in range(3):
        assert_equal(groups[k][0], 2 * (3 if k == 0 else k) + 3)
        assert_equal(groups[k][1], 2)

    var values: List[Int] = [3, 1, 6, 1]
    var counts = group_by(bucket, lambda () -> type_of(count()): count())
    var result = pipeline(values^).fold(counts^.take(3)).get()
    assert_equal(result[0], 2)
    assert_equal(result[1], 1)


def even(x: Int) -> Bool:
    return x % 2 == 0


def bounded_pair() -> type_of(partition(even, count(), sum()).take(2)):
    return partition(even, count(), sum()).take(2)


def check_nested() raises:
    # Exercise a factory returning a consumer which itself stores a callback.
    var visits = 0
    def key(x: Int) {ref visits} -> Int:
        visits += 1
        return x % 257

    var groups = fold(range(25000), group_by(key, bounded_pair))
    assert_equal(visits, 25000)
    assert_equal(len(groups), 257)
    var k = 0
    for entry in groups.take_items():
        assert_equal(entry.key, k)
        var pair = entry^.reap_value()
        assert_equal(pair[0], 1)
        assert_equal(pair[1], k + (257 if even(k) else 0))
        k += 1


@fieldwise_init
struct TracedGroup(Fold):
    comptime Input = Int
    comptime Acc = Int
    comptime Error = Int
    var label: Int
    var events: ArcPointer[String]
    var failure: String

    def record(self, phase: String) raises Int:
        var event = String(phase, self.label)
        self.events[] += event
        if self.failure == event:
            raise self.label

    def start(mut self) raises Int -> Int:
        self.record("s")
        return 0

    def step(mut self, var state: Int, ref item: Int) raises Int -> Int:
        self.record("a")
        return state + item

    def finish(deinit self, var state: Int) raises Int -> Int:
        self.record("f")
        return state


def verify(failure: String, expected: String, code: Int, *, n: Int = 4) raises:
    var events = ArcPointer(String())
    var calls = 0
    def key(x: Int) raises Int {events, failure} -> Int:
        events[] += String("k", x)
        if failure == "key" and x == 2:
            raise 8
        return bucket(x)

    def build() raises Int {events, failure, ref calls} -> TracedGroup:
        calls += 1
        events[] += "m"
        if failure == "make" and calls == 2:
            raise 9
        return TracedGroup(calls, events, failure)

    var seen = 0
    try:
        _ = fold(range(1, n + 1), group_by(key, build))
    except error:
        comptime assert type_of(error) == Int
        seen = error
    assert_equal(seen, code)
    assert_equal(events[], expected)


def main() raises:
    check_groups()
    check_nested()
    verify("", "", 0, n=0)
    verify("key", "k1ms1a1k2", 8)
    verify("make", "k1ms1a1k2m", 9)
    verify("s2", "k1ms1a1k2ms2", 2)
    verify("a2", "k1ms1a1k2ms2a2", 2)
    verify("f2", "k1ms1a1k2ms2a2k3ms3a3k4a1f1f2", 2)
    verify("", "k1ms1a1k2ms2a2k3ms3a3k4a1f1f2f3", 0)
