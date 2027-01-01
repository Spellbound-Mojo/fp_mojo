"""Consumers can keep their own move-only state and borrow the same input."""

from fp.algebra import Monoid
from fp.iteration import Fold, combine_all, accumulating, count, fold, group_by, partition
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


def evaluate[projection: Int](drops: ArcPointer[String]) raises:
    var left = Collect(Optional(Token(10, drops)), False)
    var right = Collect(Optional(Token(20, drops)), True)
    var pair = left^ & right^
    var answer: Tuple[Token, Token]
    comptime if projection == 2:
        def maybe(x: Int) {drops} -> Optional[Token]:
            if x == 0:
                return None
            return Token(x, drops)
        answer = fold(range(3), pair^.filter_map(maybe))
    elif projection == 1:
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


def route_tokens(drops: ArcPointer[String]) raises:
    def choose(x: Token) -> Bool:
        return x.value == 1

    var items = List[Token]()
    items.append(Token(1, drops))
    items.append(Token(2, drops))
    var yes = Collect(Optional(Token(10, drops)), False)
    var no = Collect(Optional(Token(20, drops)), True)
    var (a, b) = fold(items^, partition(choose, yes^, no^))
    assert_equal(a.value, 11)
    assert_equal(b.value, 24)


def group_tokens(drops: ArcPointer[String]) raises:
    var counter = Token(10, drops)
    def make() {var counter^} -> Collect:
        counter.value += 1
        return Collect(Optional(Token(counter.value, counter.drops)), False)

    def parity(item: Token) -> Int:
        return item.value % 2

    var items = List[Token]()
    for i in range(1, 5):
        items.append(Token(i, drops))
    var result = fold(items^, group_by(parity, make^))
    assert_equal(drops[], "1 2 3 4 12 ")
    assert_equal(result[1].value, 15)
    assert_equal(result[0].value, 18)


def fail_group(drops: ArcPointer[String]) raises:
    def key(item: Int) -> Int:
        return item

    def seed(var state: Token, x: Int) -> Token:
        state.value = x
        return state^

    def finish(var result: Token) raises Token -> Token:
        if result.value == 2:
            raise result^
        return result^

    def make() {drops} -> type_of(accumulating(Token(0, drops), seed).map(finish)):
        return accumulating(Token(0, drops), seed).map(finish)

    var seen = 0
    try:
        _ = fold(range(1, 4), group_by(key, make))
    except error:
        comptime assert type_of(error) == Token
        seen = error.value
    assert_equal(seen, 2)


@fieldwise_init
struct Operand(Copyable):
    var n: Int
    var copies: ArcPointer[Int]

    def __init__(out self, *, copy: Self):
        self.n = copy.n
        self.copies = copy.copies
        self.copies[] += 1


struct CheckedTotal(Monoid):
    comptime Value = Operand
    comptime Error = Int

    @staticmethod
    def empty() -> Operand:
        return Operand(0, ArcPointer(0))

    @staticmethod
    def combine(var left: Operand, var right: Operand) raises Int -> Operand:
        if right.n < 0:
            raise right.n
        left.n += right.n
        return left^


def check_operands() raises:
    var copies = ArcPointer(0)
    var values: List[Operand] = [Operand(1, copies), Operand(2, copies), Operand(-3, copies)]
    var (n, total) = fold(values^, count[Operand]() & combine_all[CheckedTotal]().take(2))
    assert_equal(n, 3)
    assert_equal(total.n, 3)
    assert_equal(copies[], 2)

    var invalid: List[Operand] = [Operand(-1, copies), Operand(2, copies)]
    var code = 0
    try:
        _ = fold(invalid^, combine_all[CheckedTotal]())
    except error:
        comptime assert type_of(error) == Int
        code = error
    assert_equal(code, -1)
    assert_equal(copies[], 3)


def flat(drops: ArcPointer[String]) raises:
    var items = List[Token]()
    items.append(Token(1, drops))
    items.append(Token(2, drops))
    var answer = fold(items^, Collect(Optional(Token(10, drops)), False),
                      count[Token](), Collect(Optional(Token(20, drops)), True))
    assert_equal(drops[], "1 2 ")
    assert_equal(answer[0].value, 13)
    assert_equal(answer[1], 2)
    assert_equal(answer[2].value, 26)


def main() raises:
    var flat_drops = ArcPointer(String())
    flat(flat_drops)
    assert_equal(flat_drops[], "1 2 13 26 ")
    check_operands()
    var failed = ArcPointer(String())
    fail_group(failed)
    # The dictionary map releases partial results, then unread entries, then the caught error.
    assert_equal(failed[], "1 3 2 ")
    var grouped = ArcPointer(String())
    group_tokens(grouped)
    assert_equal(grouped[], "1 2 3 4 12 15 18 ")
    var routed = ArcPointer(String())
    route_tokens(routed)
    assert_equal(routed[], "1 2 11 24 ")
    comptime for i in range(3):
        var drops = ArcPointer(String())
        evaluate[i](drops)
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
