"""One bounded input and independent oracle for ordered, indexed and device clients."""

from std.testing import assert_equal, assert_true
from fp.iteration import collect_list, run_lengths
from fp.iteration.runs import _reduce_runs
from fp.iteration._sources import _IndexedView
from fp.iteration._segments import _AdjacentView, _RunHeads, _adjacent
from fp.iteration._views import _Stride, _ZipView
from indexed_consumers import Totals, contribution
from indexed_pairs import Limit


@fieldwise_init
struct Keys(_IndexedView, Copyable):
    comptime Element = Int
    var start: Int
    var count: Int
    var width: Int

    def __len__(self) -> Int:
        return self.count

    def _read(self, i: Int) -> Int:
        # A key recurs after eight distinct runs. Only consecutive keys group.
        return ((self.start + i) // self.width) & 7


def edge(left: Int, right: Int) -> Int:
    return (left + 1) * (right + 3)


def amount(i: Int) -> Int:
    return (i & 31) - 17


comptime Record = Tuple[Int, Totals.Value]
comptime Edges = _AdjacentView[Keys, Int, edge]


def entry(var key: Int, var position: Int) -> Record:
    return (key, contribution(amount(position)))


comptime Records = _ZipView[Keys, _Stride, Record, entry]
comptime Heads = _RunHeads[Int, Totals, Records]


def records(keys: Keys) -> Records:
    return Records(keys.copy(), _Stride(keys.start, len(keys), 1))


def inputs() -> List[Keys]:
    return [
        Keys(0, 0, 1), Keys(4, 1, 2), Keys(7, 2, 8), Keys(0, 31, 1),
        Keys(3, 32, 7), Keys(4, 33, 32), Keys(7, 127, 8), Keys(0, 128, 128),
        Keys(5, 129, 128), Keys(11, 4097, 257), Keys(0, 4097, 4097),
        Keys(17, Limit, 1), Keys(17, Limit, 7), Keys(17, Limit, 257),
    ]


def expected(keys: Keys, i: Int) -> Optional[Record]:
    # The schedule gives the head and length directly, without comparing keys.
    var pos = keys.start + i
    if i > 0 and pos % keys.width:
        return None
    var n = min(len(keys) - i, keys.width - pos % keys.width)
    var total = 0
    for j in range(pos, pos + n):
        total += amount(j)
    return Optional((keys[i], (total, n)))


def check(keys: Keys) raises:
    assert_true(0 <= keys.start <= Limit and 0 <= len(keys) <= Limit)
    assert_true(1 <= keys.width <= Limit)
    var pairs = collect_list(_adjacent[Int, Int, edge](keys.copy()._cursor()))
    var counts = collect_list(run_lengths(keys.copy()._cursor()))
    var runs = collect_list(_reduce_runs[Int, Totals](records(keys)._cursor()))
    var edges = Edges(keys.copy())
    var heads = Heads(records(keys))
    assert_equal(len(edges), max(0, len(keys) - 1))
    assert_equal(len(pairs), len(edges))
    var group = 0
    for i in range(len(keys)):
        if i + 1 < len(keys):
            var value = edge(keys[i], keys[i + 1])
            assert_equal(pairs[i], value)
            assert_equal(edges[i], value)
        var want = expected(keys, i)
        assert_equal(heads[i], want)
        if want:
            var hit = want.unsafe_take()
            assert_true(group < len(counts) and group < len(runs))
            assert_equal(counts[group], (hit[0], hit[1][1]))
            assert_equal(runs[group], hit)
            group += 1
    assert_equal(len(counts), group)
    assert_equal(len(runs), group)
