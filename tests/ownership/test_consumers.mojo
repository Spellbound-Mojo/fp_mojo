"""Consumers can keep their own move-only state and borrow the same input."""

from fp.iteration import Fold, accumulating, count, fold
from std.memory import ArcPointer
from std.testing import assert_equal
from support.consumers import Observed


@fieldwise_init
struct Token(Movable):
    var value: Int
    var drops: ArcPointer[String]

    def __deinit__(deinit self):
        self.drops[] += String(self.value, " ")


@fieldwise_init
struct Collect(Fold):
    comptime Input = Token
    comptime Acc = List[Token]
    comptime Out = Token
    var seed: Optional[Token]
    var weighted: Bool

    def start(mut self) -> Self.Acc:
        var items = List[Token]()
        items.append(self.seed.take())
        return items^

    def step(mut self, var acc: Self.Acc, ref item: Token) -> Self.Acc:
        acc[0].value += item.value * (2 if self.weighted else 1)
        return acc^

    def finish(deinit self, var acc: Self.Acc) -> Token:
        return acc.pop()


def evaluate[projected: Bool](drops: ArcPointer[String]) raises:
    var left = Collect(Optional(Token(10, drops)), False)
    var right = Collect(Optional(Token(20, drops)), True)
    var pair = left^ & right^
    var answer: Tuple[Token, Token]
    comptime if projected:
        def token(x: Int) {drops} -> Token:
            return Token(x, drops)
        answer = fold(range(1, 3), pair^.contramap(token))
    else:
        var items = List[Token]()
        items.append(Token(1, drops))
        items.append(Token(2, drops))
        answer = fold(items^, pair^)
    assert_equal(drops[], "1 2 ")
    assert_equal(answer[0].value, 13)
    assert_equal(answer[1].value, 26)


def accumulate_tokens(drops: ArcPointer[String], empty: Bool) raises:
    def add(var state: Token, item: Token) -> Token:
        state.value += item.value
        return state^

    var seed = Token(10, drops)
    var plan = accumulating(seed^, add)
    comptime assert type_of(plan).Error == Never
    var items = List[Token]()
    if not empty:
        items.append(Token(1, drops))
        items.append(Token(2, drops))
    var (answer, size) = fold(items^, plan^ & count[Token]())
    assert_equal(size, 0 if empty else 2)
    assert_equal(drops[], "" if empty else "1 2 ")
    assert_equal(answer.value, 10 if empty else 13)


def main() raises:
    comptime for i in range(2):
        var drops = ArcPointer(String())
        evaluate[i == 1](drops)
        assert_equal(drops[], "1 2 13 26 ")
    var releases = ArcPointer(String())
    accumulate_tokens(releases, True)
    assert_equal(releases[], "10 ")
    releases[] = String()
    accumulate_tokens(releases, False)
    assert_equal(releases[], "1 2 13 ")
    var x = 5
    var result = fold(range(3), Observed[Int, Never, origin_of(x)](Pointer(to=x)))
    assert_equal(result, 5)
