"""Product folds read once, preserve first ties and release each owner on error."""

from std.memory import ArcPointer
from std.testing import assert_equal
from algebra_support.result_ownership import Token, Trace, trace
from fp.algebra import Monoid, ProductMonoid, OptionalMonoid
from fp.algebra._accumulation import _KeyedExtremum
from fp.iteration import fold_map
from fp.iteration._sources import _IndexedView
from fp.iteration._view_terminals import _indexed_combine
from fp.iteration._views import _MapView


@fieldwise_init
struct Tokens(_IndexedView):
    comptime Element = Token
    var state: ArcPointer[Trace]
    var count: Int

    def __len__(self) -> Int:
        return self.count

    def _read(self, i: Int) -> Token:
        self.state[].pulls += 1
        return Token(i, self.state.copy())


struct CheckedSum[fail: Int](Monoid):
    comptime Value = Int
    comptime Error = Int

    @staticmethod
    def empty() raises Int -> Int:
        comptime if Self.fail == -1:
            raise -1
        else:
            return 0

    @staticmethod
    def combine(var left: Int, var right: Int) raises Int -> Int:
        if right == Self.fail:
            raise right
        return left + right


comptime Winner = OptionalMonoid[_KeyedExtremum[Token, Int, False]]
comptime Item = Tuple[Winner.Value, Int]


def record(var token: Token) -> Item:
    var i = token.id
    return (Optional((token^, i % 2)), i)


def check[indexed: Bool, fail: Int](n: Int) raises:
    comptime Report = ProductMonoid[Winner, CheckedSum[fail]]
    var state = trace()
    var source = Tokens(state.copy(), n)
    var caught = False
    var total = 0
    var winner = -1
    try:
        var result: Report.Value
        comptime if indexed:
            var mapped = _MapView[Tokens, Item, record](source^)
            result = _indexed_combine[Report](mapped)
        else:
            result = fold_map[Report](source^._cursor(), record)
        total = result[1]
        if result[0]:
            winner = result[0].value()[0].id
    except error:
        comptime assert type_of(error) == Int
        assert_equal(error, fail)
        caught = True
    assert_equal(caught, fail < n)
    if not caught:
        assert_equal(total, n * (n - 1) // 2)
        # Equal maxima at 1, 3 and 5 retain the first owner.
        assert_equal(winner, min(n - 1, 1))
    var reads = min(n, fail + 1)
    assert_equal(state[].pulls, reads)
    for i in range(len(state[].drops)):
        assert_equal(state[].drops[i], 1 if i < reads else 0)


def main() raises:
    comptime for mode in range(2):
        comptime indexed = mode == 1
        for n in range(7):
            check[indexed, 7](n)
            check[indexed, -1](n)
            check[indexed, 2](n)
