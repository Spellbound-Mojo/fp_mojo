"""Overlapping reads and segment lookahead preserve non-copyable owners."""

from std.iter import next
from std.testing import assert_equal
from algebra_support.result_ownership import Token, trace
from fp.algebra._accumulation import _KeyedExtremum
from fp.iteration import collect_list, iterated, run_lengths
from fp.iteration.runs import _reduce_runs
from fp.iteration._segments import _adjacent


def observe(a: Token, b: Token) -> Token:
    a.trace[].calls += 1
    return Token(a.id + b.id + 3, a.trace.copy())


def overlap() raises:
    var state = trace()
    var items = List[Token]()
    for i in range(3):
        items.append(Token(i, state.copy()))
    var cursor = _adjacent[Token, Token, observe](items^)
    var first = next(cursor)
    assert_equal(first.id, 4)
    assert_equal(state[].drops[0], 1)
    assert_equal(state[].drops[1], 0)
    var tail = collect_list(cursor^)
    assert_equal(len(tail), 1)
    assert_equal(tail[0].id, 6)
    assert_equal(state[].calls, 2)
    _ = first^
    _ = tail^
    assert_equal(state[].drops, [1, 1, 1, 0, 1, 0, 1, 0])


@fieldwise_init
struct Key(Equatable, Movable):
    var tag: Token
    def __eq__(self, other: Self) -> Bool:
        return self.tag.id // 2 == other.tag.id // 2


def groups(stop: Bool) raises:
    comptime Winner = _KeyedExtremum[Token, Int, False]
    var state = trace()
    var items = List[Tuple[Key, Winner.Value]]()
    for i in range(4):
        items.append((Key(Token(i, state.copy())), (Token(i + 4, state.copy()), i)))
    var cursor = _reduce_runs[Key, Winner](items^)
    var first = next(cursor)
    assert_equal(first[0].tag.id, 0)
    assert_equal(first[1][0].id, 5)
    assert_equal(state[].drops[2], 0)
    _ = first^
    if not stop:
        var second = next(cursor)
        assert_equal(second[0].tag.id, 2)
        assert_equal(second[1][0].id, 7)
        _ = second^
    _ = cursor^
    assert_equal(state[].drops, [1, 1, 1, 1, 1, 1, 1, 1])


def lengths[chain: Bool]() raises:
    var state = trace()
    var items = List[Key]()
    for i in range(4):
        items.append(Key(Token(i, state.copy())))
    var runs = iterated(items^).run_lengths() if chain else iterated(run_lengths(items^))
    var first = next(runs)
    assert_equal(first[0].tag.id, 0)
    assert_equal(first[1], 2)
    # The duplicate is gone, and the cursor still owns the next run's key.
    assert_equal(state[].drops, [0, 1, 0, 0, 0, 0, 0, 0])
    _ = runs^
    assert_equal(state[].drops, [0, 1, 1, 1, 0, 0, 0, 0])
    _ = first^
    assert_equal(state[].drops, [1, 1, 1, 1, 0, 0, 0, 0])


def main() raises:
    lengths[False]()
    lengths[True]()
    overlap()
    groups(True)
    groups(False)
