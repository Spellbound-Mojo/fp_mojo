"""Eager folds preserve callback and cleanup order across native moves."""
from fp.algebra import IdentityFamily, ListFamily
from fp.callables import Binary, Unary
from fp.iteration import any_effect, fold_effect
from fp.iteration._terminal import _AllLive
from std.iter import Iterator
from std.memory import ArcPointer
from std.testing import assert_equal


@fieldwise_init
struct FoldMove(Copyable):
    var value: Int
    var events: ArcPointer[String]

    def __init__(out self, *, deinit move: Self):
        self.value = move.value
        self.events = move.events^

    def __init__(out self, *, copy: Self):
        self.value = copy.value
        self.events = copy.events
        self.events[] += String("c", self.value)

    def __deinit__(deinit self):
        self.events[] += String("d", self.value)


def add(var acc: FoldMove, var item: FoldMove) -> FoldMove:
    acc.events[] += String("s", item.value)
    acc.value += item.value
    return acc^


def branch(var acc: FoldMove, var item: FoldMove) -> List[FoldMove]:
    return [add(acc^, item^)]


@fieldwise_init
struct Cursor(Iterator):
    comptime Element = Int
    var events: ArcPointer[String]

    def __next__(mut self) raises StopIteration -> Int:
        self.events[] += "pull "
        return 1

    def __deinit__(deinit self):
        self.events[] += " cursor"


@fieldwise_init
struct Prepare(Unary):
    comptime Arg = Int
    comptime Out = Int
    comptime Error = StopIteration
    var events: ArcPointer[String]

    def call(self, var item: Int) raises StopIteration -> Int:
        self.events[] += "raise "
        raise StopIteration()

    def __deinit__(deinit self):
        self.events[] += "prepare "


@fieldwise_init
struct Step(Binary):
    comptime First = FoldMove
    comptime Second = Int
    comptime Out = FoldMove
    var events: ArcPointer[String]

    def call(self, var acc: FoldMove, var item: Int) -> FoldMove:
        self.events[] += "unexpected step "
        return acc^

    def __deinit__(deinit self):
        self.events[] += "step "


def test_prepare_error() raises:
    var events = ArcPointer(String())
    try:
        _ = IdentityFamily._fold[Cursor, Prepare, Step, _AllLive[FoldMove]](
            Prepare(events), Step(events), FoldMove(1, events), Cursor(events))
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        events[] += " caught"
    assert_equal(events[], "pull raise step prepare d1 cursor caught")


def decide(item: FoldMove) raises StopIteration -> List[Bool]:
    item.events[] += String("p", item.value)
    if item.value == 1:
        return [True, False, True]
    if item.value < 0:
        raise StopIteration()
    return [True]


def test_settled(failure: Bool) raises:
    var events = ArcPointer(String())
    var items = List[FoldMove]()
    items.append(FoldMove(1, events))
    items.append(FoldMove(-2 if failure else 2, events))
    items.append(FoldMove(3, events))
    var answers = List[Bool]()
    try:
        answers = any_effect[ListFamily](items^, decide)
    except error:
        comptime assert type_of(error) == StopIteration
        _ = error
        events[] += "!"
    if not failure:
        assert_equal(answers, [True, True, True])
        assert_equal(answers.capacity(), 3)
    # The copy for a settled branch drops immediately. A failure in the
    # middle branch skips the last copy and releases the unread suffix.
    assert_equal(events[], "c1p1d1d1c-2d-2c-2p-2d-2d-2d3!" if failure else
                           "c1p1d1d1c2d2c2p2d2c2d2d2d3")


def main() raises:
    test_prepare_error()
    test_settled(False)
    test_settled(True)
    for branching in [False, True]:
        var events = ArcPointer(String())
        var values = List[FoldMove]()
        for i in range(1, 4):
            values.append(FoldMove(i, events))
        var initial = FoldMove(1, events)
        if branching:
            var results = fold_effect[ListFamily](values^, initial^, branch)
            assert_equal(results[0].value, 7)
            _ = results^
        else:
            var result = fold_effect[IdentityFamily](values^, initial^, add)
            assert_equal(result.value, 7)
            _ = result^
        # List binds one prepared copy per branch and drops both items.
        assert_equal(events[], "c1s1d1d1c2s2d2d2c3s3d3d3d7" if branching else "s1d1s2d2s3d3d7")
