"""Terminals borrow move-only callbacks and retain their state between calls."""
from fp.iteration import accumulating, find, any, all, count, iterated
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true


@fieldwise_init
struct State(Movable):
    var calls: Int
    var destroyed: ArcPointer[Int]
    def __deinit__(deinit self):
        self.destroyed[] += 1


def exercise(destroyed: ArcPointer[Int]) raises:
    var state = State(0, destroyed)
    def next_number(value: Int) {var state^} -> Bool:
        state.calls += 1
        return value == state.calls

    var first = find(iter(range(1, 2)), next_number)
    assert_equal(first.take(), 1)
    assert_true(any(iter(range(2, 3)), next_number))
    assert_true(all(iter(range(3, 5)), next_number))
    var fifth = find(iter(range(5, 6)), next_number)
    assert_equal(fifth.take(), 5)
    assert_equal(destroyed[], 0)
    # A direct native call observes updates made by every preceding terminal.
    assert_true(next_number(6))
    def at_least_seven(value: Int) -> Bool:
        return value >= 7
    var seventh = iterated(range(4, 10)).filter(at_least_seven).find(next_number)
    assert_equal(seventh.take(), 7)
    assert_true(next_number(8))


def folds(destroyed: ArcPointer[Int]) raises:
    var state = State(0, destroyed)
    def advance(var acc: Int, var item: Int) {var state^} -> Int:
        state.calls += 1
        return acc + item * state.calls

    assert_equal(iterated(range(1, 3)).fold_left(advance, 0), 5)
    assert_equal(iterated(range(1, 3)).fold_left(advance, 0), 11)
    assert_equal(advance(0, 1), 5)


def projections(destroyed: ArcPointer[Int]) raises:
    var state = State(0, destroyed)
    def advance(var item: Int) {var state^} -> Int:
        state.calls += 1
        return item * state.calls

    assert_equal(iterated(range(1, 3)).sum_by(advance), 5)
    assert_equal(iterated(range(1, 3)).sum_by(advance), 11)
    assert_equal(advance(1), 5)


def paired(destroyed: ArcPointer[Int]) raises:
    var state = State(0, destroyed)
    def next_number(value: Int) {var state^} -> Bool:
        state.calls += 1
        return value == state.calls

    var (ok, n) = iterated(range(1, 6)).fold(all(next_number^) & count())
    assert_true(ok)
    assert_equal(n, 5)


def failed_pair(destroyed: ArcPointer[Int]) raises:
    var state = State(0, destroyed)
    def reject(value: Int) raises StopIteration {var state^} -> Bool:
        state.calls += 1
        if state.calls == 3:
            raise StopIteration()
        return False

    var caught = False
    try:
        _ = iterated(range(8)).fold(count() & any(reject^))
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        caught = True
    assert_true(caught)


def transformed(destroyed: ArcPointer[Int], fail: Bool) raises:
    var state = State(0, destroyed)
    def project(x: Int) {var state^} -> Int:
        state.calls += 1
        return state.calls

    var gate = State(0, destroyed)
    def accept(x: Int) raises Int {var gate^, fail} -> Bool:
        gate.calls += 1
        if fail and gate.calls == 3:
            raise x
        return x > 0

    def third(x: Int) -> Bool:
        return x == 3

    var result = False
    var code = 0
    try:
        result = iterated(range(5)).fold(any(third).contramap(project^).filter(accept^))
    except error:
        comptime assert type_of(error) == Int
        code = error
    assert_equal(result, not fail)
    assert_equal(code, 2 if fail else 0)


def seeded(destroyed: ArcPointer[Int], fail: Bool) raises:
    var state = State(0, destroyed)
    def tally(var acc: Int, item: Int) raises Int {var state^, fail} -> Int:
        state.calls += 1
        if fail and state.calls == 3:
            raise acc
        return acc + state.calls * item

    var answer: Int
    try:
        answer = iterated(range(1, 4)).fold(accumulating(1, tally^))
    except error:
        comptime assert type_of(error) == Int
        answer = error
    assert_equal(answer, 6 if fail else 15)


def main() raises:
    var destroyed = ArcPointer(0)
    exercise(destroyed)
    assert_equal(destroyed[], 1)
    folds(destroyed)
    assert_equal(destroyed[], 2)
    projections(destroyed)
    assert_equal(destroyed[], 3)
    paired(destroyed)
    assert_equal(destroyed[], 4)
    failed_pair(destroyed)
    assert_equal(destroyed[], 5)
    transformed(destroyed, False)
    assert_equal(destroyed[], 7)
    transformed(destroyed, True)
    assert_equal(destroyed[], 9)
    seeded(destroyed, False)
    assert_equal(destroyed[], 10)
    seeded(destroyed, True)
    assert_equal(destroyed[], 11)
