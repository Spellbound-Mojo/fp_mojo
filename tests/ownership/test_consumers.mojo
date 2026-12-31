"""Consumers can keep their own move-only state and borrow the same input."""

from fp.iteration import Fold, fold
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


def evaluate(drops: ArcPointer[String]) raises:
    var items = List[Token]()
    items.append(Token(1, drops))
    items.append(Token(2, drops))
    var left = Collect(Optional(Token(10, drops)), False)
    var right = Collect(Optional(Token(20, drops)), True)
    var (a, b) = fold(items^, left^ & right^)
    assert_equal(drops[], "1 2 ")
    assert_equal(a.value, 13)
    assert_equal(b.value, 26)


def main() raises:
    var drops = ArcPointer(String())
    evaluate(drops)
    assert_equal(drops[], "1 2 13 26 ")
    var x = 5
    var result = fold(range(3), Observed[Int, Never, origin_of(x)](Pointer(to=x)))
    assert_equal(result, 5)
