"""List bind retains its producer and the native cleanup order on failure."""
from fp.algebra import ListFamily
from fp.callables import MutableUnary
from fp.functions import pipeline
from std.memory import ArcPointer
from std.testing import assert_equal
from test_iteration_branching import I3Token as Token


@fieldwise_init
struct BindChunks(MutableUnary):
    comptime Arg = Token
    comptime Out = List[Token]
    comptime Error = Token
    var owner: Token
    var calls: Int
    var fail: Bool

    def call_mut(mut self, var value: Token) raises Token -> List[Token]:
        self.calls += 1
        self.owner.drops[].append(100 + value.id)
        if self.fail and value.id == 1:
            raise value^
        var chunk = List[Token]()
        if value.id != 0:
            chunk.append(value^)
            chunk.append(Token(10 + self.calls, self.owner.drops))
        return chunk^


def check_owned(fail: Bool) raises:
    # Each call records 100 + input, each drop records the token id.
    var events = ArcPointer(List[Int]())
    var source = List[Token]()
    for i in [2, 0, 1, 3]:
        source.append(Token(i, events))
    var ids = List[Int]()
    var caught = -1
    try:
        var output = ListFamily.flat_map(BindChunks(Token(9, events), 0, fail), source^)
        for i in range(len(output)):
            ids.append(output[i].id)
    except error:
        comptime assert type_of(error) == Token
        caught = error.id
    if fail:
        assert_equal(caught, 1)
        # After the last call drop producer, prefix, unread input, then error.
        assert_equal(events[], [102, 100, 0, 101, 9, 2, 11, 3, 1])
    else:
        assert_equal(caught, -1)
        assert_equal(ids, [2, 11, 1, 13, 3, 14])
        assert_equal(events[], [102, 100, 0, 101, 103, 9, 2, 11, 1, 13, 3, 14])


def check_borrowed(owner: List[Int]) raises:
    var view = Span(owner)
    comptime View = type_of(view)
    var calls = List[Int]()
    def select(var index: Int) raises StopIteration {mut calls, view} -> List[View]:
        calls.append(index)
        if index < 0:
            raise StopIteration()
        var chunk = List[View]()
        if index != 0:
            chunk.append(view)
        return chunk^
    var count = -1
    var values = List[View]()
    var stopped = False
    try:
        count = len(pipeline(List[Int]()).raising[StopIteration]().flat_map(select).get())
        values = pipeline(List[Int]([0, 1])).raising[StopIteration]().flat_map(select).get()
        _ = pipeline(List[Int]([2, -1, 3])).raising[StopIteration]().flat_map(select).get()
    except StopIteration:
        stopped = True
    assert_equal(count, 0)
    assert_equal(len(values), 1)
    assert_equal(Pointer(to=values[0][0]) == Pointer(to=owner[0]), True)
    assert_equal(stopped, True)
    assert_equal(calls, [0, 1, 2, -1])


def main() raises:
    check_owned(False)
    check_owned(True)
    check_borrowed(List[Int]([17]))
