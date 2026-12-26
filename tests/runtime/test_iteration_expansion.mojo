"""Native forwarding, lazy prefix scheduling and consuming terminal contracts."""
from fp.iteration import iterated, zip_with, map_with_index, take_while, drop_while
from fp.iteration import collect_list, filter, sum as total_of
from fp.iteration._advance import _remaining_count, _output_list
from fp.iteration._terminal import _Push, _Resumable, _drive
from fp.iteration.adapters import _InlineNext
from std.collections import Array
from std.testing import assert_equal
from algebra_support.alignment import i4_done

def pair(var a: Int, var b: Int) -> Int: return a + b
def less(x: Int) -> Bool: return x < 3
def odd(value: Int) -> Bool: return value % 2 != 0
def sink(var x: Int) -> NoneType: return None

def main() raises:
    assert_equal(iterated(range(6)).take(3).drop(1).enumerate(start=4).to_list(), [(4,1),(5,2)])
    assert_equal(iterated(range(2)).zip(range(10,12), range(20,22)).to_list(), [(0,10,20),(1,11,21)])
    assert_equal(iterated(range(2)).chain(range(2,4), range(4,6)).to_list(), [0,1,2,3,4,5])
    assert_equal(iterated(range(6)).take_while[less]().to_list(), [0,1,2])
    assert_equal(iterated(range(6)).drop_while[less]().to_list(), [3,4,5])
    assert_equal(iterated(range(6)).take_while(less).to_list(), [0,1,2])
    assert_equal(iterated(range(6)).drop_while(less).to_list(), [3,4,5])
    assert_equal(iterated(range(3)).zip_with(range(10,13), pair).to_list(), [10,12,14])
    assert_equal(iterated(range(3)).map_with_index(pair, start=5).to_list(), [5,7,9])
    assert_equal(iterated(range(3)).first().value(), 0)
    assert_equal(iterated(range(3)).last().value(), 2)
    assert_equal(iterated(range(3)).is_empty(), False)
    assert_equal(iterated(range(3)).count(), 3)
    assert_equal(iterated(range(3)).contains(2), True)
    assert_equal(iterated(range(6)).count_where(less), 3)
    iterated(range(3)).for_each(sink)
    var nonempty = iterated(range(3)).to_non_empty_list()
    assert_equal(len(nonempty.value()), 3)
    traces()
    resume_selection()
    resume_signals()
    resume_zip()
    resume_prefix_scan()
    shared_stages()
    wrapped_traversal()
    captured()
    reductions()
    bounds()
    remaining()
    selection_counts()

# Trace sources make advancement and restart behavior observable.
from std.iter import Iterator, IterableOwned, next, iter, empty
from std.memory import ArcPointer
from std.itertools import count as counting
from fp.algebra import StringMonoid
from fp.iteration import first, last, is_empty, count, count_where, contains, for_each, to_non_empty_list, combine_all_optional, collect_fold


@fieldwise_init
struct I12TraceSource(Iterator, IterableOwned):
    comptime Element = Int
    comptime IteratorOwnedType = Self
    var position: Int
    var end: Int
    var id: Int
    var trace: ArcPointer[List[Int]]
    def __iter__(var self) -> Self:
        self.position = 0
        return self^
    def __next__(mut self) raises StopIteration -> Int:
        self.trace[].append(self.id * 100 + self.position)
        if self.position == self.end: raise StopIteration()
        var result = self.position
        self.position += 1
        return result
    def bounds(self) -> Tuple[Int, Optional[Int]]:
        return (self.end - self.position, Optional(self.end - self.position))


@fieldwise_init
struct I12ResumingSource(Iterator):
    comptime Element = Int
    var position: Int
    def __next__(mut self) raises StopIteration -> Int:
        var result = self.position
        self.position += 1
        if result == 1: raise StopIteration()
        return result


@fieldwise_init
struct InlineOnlyCursor(Iterator, _InlineNext):
    """Request wrapper inlining while preserving a native cursor's pulls."""
    comptime Element = Int
    var source: I12ResumingSource

    def __next__(mut self) raises StopIteration -> Int:
        return self.source.__next__()


def selected_text(var x: Int) -> Optional[String]:
    if x % 2 == 0: return Optional(String(x))
    return None


def resume_selection() raises:
    # An iterator can yield again after exhaustion. Every selection stage
    # must respect the first stop, even with more input behind it.
    var selected = iterated(I12ResumingSource(0)).filter(less).filter_map(selected_text)
    assert_equal(next(selected), "0")
    for _ in range(2):
        var ended = False
        try:
            _ = next(selected)
        except StopIteration:
            ended = True
        assert_equal(ended, True)
    assert_equal(selected^.count(), 0)

    var trace = ArcPointer(List[Int]())
    var calls = 0
    def skip(value: Int) {mut calls} -> Bool:
        calls += 1
        return calls % 3 != 0
    var items = iterated(I12TraceSource(1, 9, 1, trace)).filter_not(skip).filter_map(selected_text)
    assert_equal(next(items), "6")
    assert_equal(trace[], [101, 102, 103, 104, 105, 106])
    assert_equal(items^.count(), 0)
    assert_equal(calls, 8)
    assert_equal(trace[], [101, 102, 103, 104, 105, 106, 107, 108, 109])

    var high = iterated(range(Int.max - 2, Int.max)).filter_not(less)
    assert_equal(next(high), Int.max - 2)
    assert_equal(high^.count(), 1)
    var descending = iterated(range(4, -1, -2)).filter(less)
    assert_equal(next(descending), 2)
    assert_equal(descending^.to_list(), [0])


def resume_signals() raises:
    # A value can have the same type as a traversal signal.
    def marker(var x: Int) -> Optional[StopIteration]:
        if x == 1:
            return None
        return Optional(StopIteration())

    var trace = ArcPointer(List[Int]())
    var items = iterated(I12TraceSource(0, 4, 1, trace)).filter_map(marker)
    _ = next(items)
    assert_equal(trace[], [100])

    # Even a payload-free consumer failure must escape the driver and
    # leave the next item available.
    def reject(var value: StopIteration) raises NoneType {imm} -> Bool:
        raise None
    var failed = False
    try:
        _ = _drive[StopIteration, type_of(items), NoneType, type_of(reject), True](
            items, reject
        )
    except error:
        comptime assert type_of(error) == NoneType
        failed = True
    assert_equal(failed, True)
    assert_equal(trace[], [100, 101, 102])
    _ = next(items)
    i4_done(items)
    assert_equal(trace[], [100, 101, 102, 103, 104])


def resume_zip() raises:
    var trace = ArcPointer(List[Int]())
    def choose(var value: Int) -> Optional[Optional[Int]]:
        if value == 1:
            return None
        if value == 0:
            return Optional(Optional[Int]())
        return Optional(Optional(value))
    def combine(var left: Optional[Int], var right: Int) -> Int:
        return left.or_else(-1) + right
    # A present None is an ordinary left value. Resume both searches
    # after a manual pull, then stop at the first matching pair.
    var left = iterated(I12TraceSource(0, 6, 1, trace)).filter_map(choose)
    var right = iterated(I12TraceSource(2, 9, 2, trace)).filter(odd)
    var pairs = left^.zip_with(right^, combine)
    assert_equal(next(pairs), 2)
    assert_equal(trace[], [100, 202, 203])
    assert_equal(pairs^.find(odd), Optional(7))
    assert_equal(trace[], [100, 202, 203, 101, 102, 204, 205])

    # When the left cursor ends first, leave the right cursor untouched.
    trace[].clear()
    var end = zip_with(I12TraceSource(3, 3, 1, trace), I12TraceSource(1, 4, 2, trace), pair)
    i4_done(end)
    assert_equal(trace[], [103])


def resume_prefix_scan() raises:
    var trace = ArcPointer(List[Int]())
    var checked = ArcPointer(List[Int]())
    def skip(value: Int) {checked} -> Bool:
        checked[].append(value)
        return less(value)
    def below_seven(value: Int) -> Bool:
        return value < 7

    var items = iterated(I12TraceSource(0, 10, 1, trace)).filter(odd)
    var window = items^.drop_while(skip).take_while(below_seven)
    var sums = window^.scan_left(pair, 0)
    assert_equal(next(sums), 0)
    assert_equal(len(trace[]), 0)
    assert_equal(next(sums), 3)
    assert_equal(trace[], [100, 101, 102, 103])
    # Resume after the first accepted item. Drop no longer tests, take
    # consumes seven, and neither the snapshot nor the callback repeats.
    assert_equal(sums^.collect_list(), [8])
    assert_equal(checked[], [1, 3])
    assert_equal(trace[], [100, 101, 102, 103, 104, 105, 106, 107])

    trace[].clear()
    var untouched = iterated(I12TraceSource(1, 5, 1, trace)).scan_left(pair, 9)
    assert_equal(untouched^.take_while(less).count(), 0)
    assert_equal(len(trace[]), 0)

    # The first rejected input ends the prefix even if the source has more.
    var short = iterated(I12TraceSource(2, 7, 1, trace)).take_while(less)
    assert_equal(next(short), 2)
    i4_done(short)
    assert_equal(short^.sum(), 0)
    assert_equal(trace[], [102, 103])


def shared_stages() raises:
    def difference(var left: Int, var right: Int) -> Int:
        return left - right

    # Two cursors of the same type retain their own predicates, combiner
    # and position across interleaved pulls and a switch to a terminal.
    var odds = iterated(range(6)).filter[Int](odd)
    var small = iterated(range(6)).filter[Int](less)
    var sums = odds^.zip_with(iterated(range(6)).filter[Int](less), pair)
    var differences = small^.zip_with(iterated(range(6)).filter[Int](odd), difference)
    comptime assert type_of(sums) == type_of(differences)
    assert_equal(next(sums), 1)
    assert_equal(next(differences), -1)
    assert_equal(next(sums), 4)
    assert_equal(next(differences), -2)
    assert_equal(differences^.sum(), -3)
    assert_equal(sums^.to_list(), [7])

    # Same callback signatures, different right sources and operations.
    resume_stages(iter(range(1, 4)), pair, 12, [27, 45])
    var trace = ArcPointer(List[Int]())
    resume_stages(I12TraceSource(1, 4, 2, trace), difference, 10, [21, 33])
    assert_equal(trace[], [201, 202, 203, 204])


def resume_stages[I: Iterator, F: def(var Int, var Int) -> Int](
    var right: I, var combine: F,
    first_sum: Int, tail: List[Int],
) raises where I.Element == Int:
    var trace = ArcPointer(List[Int]())
    var calls = 0
    def project(var value: Int) {mut calls} -> Int:
        calls += 1
        return value + calls

    var pairs = iterated(I12TraceSource(10, 15, 1, trace)).zip_with(right^, combine^)
    var sums = pairs^.map(project).scan_left(pair, 0)
    assert_equal(next(sums), 0)
    assert_equal(len(trace[]), 0)

    # A failed consumer sees the new carry. Resuming must neither replay
    # that item nor advance past the next one.
    var visits = 0
    def reject(var value: Int) raises Int {ref visits} -> Bool:
        visits += 1
        raise value
    var stop = reject
    var caught = False
    try:
        _ = _drive[Int, type_of(sums), Int, type_of(stop), True](sums, stop)
    except error:
        comptime assert type_of(error) == Int
        caught = True
        assert_equal(error, first_sum)
    assert_equal(caught, True)
    assert_equal(visits, 1)
    assert_equal(trace[], [110])
    assert_equal(collect_list(sums^), tail)
    assert_equal(calls, 3)
    # The final left item is unmatched and never reaches the projection.
    assert_equal(trace[], [110, 111, 112, 113])


def wrapped_traversal() raises:
    # Inlining alone must not advertise push traversal or resumption through
    # _drive. In particular, retain a native source that yields after a stop.
    comptime assert not conforms_to(InlineOnlyCursor, _Push)
    comptime assert not conforms_to(InlineOnlyCursor, _Resumable)
    var hinted = iterated(InlineOnlyCursor(I12ResumingSource(0)))
    comptime assert not conforms_to(type_of(hinted), _Push)
    comptime assert not conforms_to(type_of(hinted), _Resumable)
    assert_equal(next(hinted), 0)
    var stopped = False
    try:
        _ = next(hinted)
    except StopIteration:
        stopped = True
    assert_equal(stopped, True)
    assert_equal(next(hinted), 2)

    var trace = ArcPointer(List[Int]())
    var source = iterated(I12TraceSource(1, 5, 1, trace))
    comptime assert not conforms_to(type_of(source), _Push)
    assert_equal(next(source), 1)
    assert_equal(total_of(source^), 9)
    assert_equal(trace[], [101, 102, 103, 104, 105])

    trace[].clear()
    var scan = iterated(I12TraceSource(1, 5, 1, trace)).scan_left(pair, 10)
    comptime assert conforms_to(type_of(scan), _Resumable)
    # A free adapter keeps the wrapper. Resume after a rejected snapshot,
    # then hand the remaining scan to a free terminal without restarting it.
    var selected = filter(iterated(scan^), odd)
    comptime assert conforms_to(type_of(selected), _Resumable)
    assert_equal(next(selected), 11)
    assert_equal(trace[], [101])
    assert_equal(total_of(selected^), 13)
    assert_equal(trace[], [101, 102, 103, 104, 105])

    var direct = iterated(range(1, 4)).scan_left(pair, 5)
    assert_equal(next(direct), 5)
    assert_equal(total_of(direct^), 6 + 8 + 11)

    # Flatten can stream a terminal but must retain an unfinished inner
    # iterator when a free filter pauses after its first match.
    var groups: List[List[Int]] = [[1, 2, 3, 5], [], [7]]
    var flat = iterated(groups^).flatten()
    comptime assert conforms_to(type_of(flat), _Push)
    comptime assert not conforms_to(type_of(flat), _Resumable)
    var odds = filter(flat^, odd)
    assert_equal(next(odds), 1)
    assert_equal(next(odds), 3)
    assert_equal(total_of(odds^), 12)


def traces() raises:
    var trace = ArcPointer(List[Int]())
    var no_pull = iterated(I12TraceSource(0,4,1,trace)).take(0).drop(-2).enumerate()
    assert_equal(len(trace[]), 0)
    assert_equal(len(no_pull^.to_list()), 0)
    assert_equal(len(trace[]), 0)
    assert_equal(iterated(range(5)).take(-1).count(), 0)
    assert_equal(iterated(range(5)).drop(-2).count(), 5)
    var a = I12TraceSource(0,4,1,trace)
    var b = I12TraceSource(0,4,2,trace)
    assert_equal(next(a),0)
    assert_equal(next(b),0)
    trace[].clear()
    var zipped = iterated(a^).zip(b^)
    assert_equal(len(trace[]),0)
    assert_equal(zipped^.to_list(), [(1,1),(2,2),(3,3)])
    assert_equal(trace[], [101,201,102,202,103,203,104])
    trace[].clear()
    assert_equal(iterated(I12TraceSource(0,3,1,trace)).zip(I12TraceSource(0,1,2,trace)).to_list(), [(0,0)])
    assert_equal(trace[], [100,200,101,201])
    trace[].clear()
    # While the right side skips, retain the pending left element. A short
    # right side still consumes exactly one unmatched left element.
    var left = iterated(I12TraceSource(0, 6, 1, trace)).filter(odd)
    var right = iterated(I12TraceSource(0, 3, 2, trace)).filter(odd)
    assert_equal(left^.zip_with(right^, pair).sum(), 2)
    assert_equal(trace[], [100, 101, 200, 201, 102, 103, 202, 203])
    trace[].clear()
    # A terminal must resume a partially pulled map without restarting the
    # source, copying its callback or looking past the match.
    var calls = 0
    def counted(var value: Int) {mut calls} -> Int:
        calls += 1
        return value
    var mapped = iterated(I12TraceSource(1, 6, 1, trace)).map(counted)
    comptime assert conforms_to(type_of(mapped), _Resumable)
    assert_equal(next(mapped), 1)
    assert_equal(mapped^.find(odd), Optional(3))
    assert_equal(calls, 3)
    assert_equal(trace[], [101, 102, 103])
    trace[].clear()
    # The first inner source is empty. Stop at the first accepted value
    # without pulling a third outer element.
    def expand(var value: Int) -> type_of(range(0)):
        return range(value * 3)
    var nested = iterated(I12TraceSource(0, 5, 1, trace)).flat_map(expand)
    assert_equal(nested^.filter(odd).find(less), Optional(1))
    assert_equal(trace[], [100, 101])
    trace[].clear()
    var c = I12TraceSource(1,3,1,trace)
    var d = I12TraceSource(1,3,2,trace)
    assert_equal(iterated(c^).chain(d^).to_list(), [1,2,1,2])
    assert_equal(trace[], [101,102,103,201,202,203])
    trace[].clear()
    assert_equal(iterated(I12TraceSource(0,3,1,trace)).count(), 3)
    assert_equal(trace[], [100,101,102,103])
    trace[].clear()
    assert_equal(iterated(I12TraceSource(0,3,1,trace)).contains(1), True)
    assert_equal(trace[], [100,101])
    trace[].clear()
    assert_equal(iterated(I12TraceSource(0,3,1,trace)).is_empty(), False)
    assert_equal(trace[], [100])
    trace[].clear()
    assert_equal(iterated(I12TraceSource(0,3,1,trace)).nth(1).value(), 1)
    assert_equal(trace[], [100,101])
    assert_equal(iterated(counting()).drop(2).take(3).to_list(), [2,3,4])
    assert_equal(iterated(range(1)).chain(range(1),range(1),range(1),range(1),range(1),range(1),range(1),range(1),range(1)).count(), 10)
    var wide = iterated(range(1)).zip(range(1),range(1),range(1),range(1),range(1),range(1),range(1),range(1),range(1))
    assert_equal(len(next(wide)),10)
    _ = wide^
    # Native take retains the native non-fused behavior; value-prefix is fused.
    var native = iterated(I12ResumingSource(0)).take(5)
    assert_equal(next(native), 0)
    var stopped = False
    try: _ = next(native)
    except StopIteration: stopped = True
    assert_equal(stopped,True)
    assert_equal(next(native),2)
    var fused = iterated(I12ResumingSource(0)).take_while(less)
    assert_equal(next(fused),0)
    for _ in range(2):
        stopped = False
        try: _ = next(fused)
        except StopIteration: stopped = True
        assert_equal(stopped,True)


def captured() raises:
    var calls = 0
    def prefix(x: Int) {mut calls} -> Bool:
        calls += 1
        return x < 2
    var taking = iterated(range(5)).take_while(prefix)
    assert_equal(calls,0)
    assert_equal(taking^.to_list(), [0,1])
    assert_equal(calls,3)
    calls = 0
    var dropping = iterated(range(5)).drop_while(prefix)
    assert_equal(calls,0)
    assert_equal(dropping^.to_list(), [2,3,4])
    assert_equal(calls,3)
    calls = 0
    def combine(var a: Int,var b: Int) {mut calls} -> Int:
        calls += 1
        return a + b + calls
    var indexed = iterated(range(3)).map_with_index(combine)
    assert_equal(calls,0)
    assert_equal(indexed^.to_list(), [1,4,7])
    assert_equal(calls,3)
    calls = 0
    assert_equal(iterated(range(3)).zip_with(range(3),combine).to_list(), [1,4,7])
    calls = 0
    def observe(var value: Int) {mut calls} -> NoneType:
        calls += value
        return None
    for_each(range(4),observe)
    assert_equal(calls,6)
    assert_equal(count_where(range(5),prefix),2)


def reductions() raises:
    assert_equal(Bool(first(empty[Int]())),False)
    assert_equal(Bool(last(empty[Int]())),False)
    assert_equal(is_empty(empty[Int]()),True)
    assert_equal(count(empty[Int]()),0)
    assert_equal(contains(range(3),9),False)
    assert_equal(Bool(to_non_empty_list(empty[Int]())),False)
    var xs: List[String] = ['a','b','c']
    assert_equal(iterated(xs^).combine_all_optional[S=StringMonoid]().value(), 'abc')
    assert_equal(Bool(combine_all_optional[S=StringMonoid](empty[String]())),False)
    assert_equal(collect_fold[M=StringMonoid](range(6),selected_text), '024')
    assert_equal(iterated(range(6)).collect_fold[M=StringMonoid](selected_text), '024')


def bounds() raises:
    # Reserve only the remaining count, even across an element type change.
    var labels = iterated(range(7, 17)).map(lambda (x) -> String: String(x))
    assert_equal(next(labels), "7")
    var rest = labels^.collect_list()
    assert_equal(rest.capacity(), List[String](capacity=9).capacity())
    assert_equal(len(rest), 9)
    assert_equal(rest[0], "8")
    assert_equal(rest[8], "16")
    assert_equal(len(iterated(range(7, 3)).collect_list()), 0)
    var trace = ArcPointer(List[Int]())
    var native = iterated(I12TraceSource(1,6,1,trace)).drop(1).take(3).enumerate()
    assert_equal(native.bounds()[0],3)
    assert_equal(native.bounds()[1].value(),3)
    assert_equal(len(trace[]),0)
    _ = native^
    var prefix = iterated(I12TraceSource(0,6,1,trace)).drop_while(less)
    assert_equal(prefix.bounds()[0],0)
    assert_equal(prefix.bounds()[1].value(),6)
    assert_equal(next(prefix),3)
    assert_equal(prefix.bounds()[0],2)
    assert_equal(prefix.bounds()[1].value(),2)
    assert_equal(prefix^.to_list(),[4,5])
    var taken = iterated(range(6)).take_while(less)
    assert_equal(taken.bounds()[0],0)
    for _ in range(3): _ = next(taken)
    try: _ = next(taken)
    except StopIteration: pass
    assert_equal(taken.bounds()[0],0)
    assert_equal(taken.bounds()[1].value(),0)
    assert_equal(_remaining_count(taken), Optional(0))


def remaining() raises:
    # No callback, including an initial snapshot, may run to measure the stream.
    for n in range(5):
        var calls = ArcPointer(0)
        def visit(var x: Int) {calls} -> Int:
            calls[] += 1
            return x
        var scan = iterated(range(7, 7 + n)).map(visit).scan_left(pair, 10)
        assert_equal(_remaining_count(scan), Optional(n + 1))
        assert_equal(next(scan), 10)
        for i in range(n):
            assert_equal(_remaining_count(scan), Optional(n - i))
            assert_equal(calls[], i)
            _ = next(scan)
        assert_equal(_remaining_count(scan), Optional(0))
        i4_done(scan)
        assert_equal(_remaining_count(scan), Optional(0))
        assert_equal(calls[], n)

    var array: Array[Int, 3] = [4, 5, 6]
    var items = iterated(array^)
    assert_equal(next(items), 4)
    assert_equal(_remaining_count(items), Optional(2))
    assert_equal(collect_list(items^), [5, 6])

    var pairs = iterated(range(12)).zip_with(range(10, 20), pair)
    assert_equal(_remaining_count(pairs), Optional(10))
    assert_equal(next(pairs), 10)
    var rest = collect_list(iterated(pairs^))
    assert_equal(rest, [12, 14, 16, 18, 20, 22, 24, 26, 28])
    assert_equal(rest.capacity(), List[Int](capacity=9).capacity())

    # Never reserve from an unrepresentable count, a byte size that would
    # overflow, or a potentially failing operation.
    var wide = iterated(range(-1, Int.max))
    assert_equal(_remaining_count(wide), Optional[Int]())
    assert_equal(next(wide), -1)
    assert_equal(_remaining_count(wide), Optional(Int.max))
    assert_equal(_output_list[Int, Int, Never](wide).capacity(), List[Int]().capacity())
    var large = wide^.scan_left(pair, 7)
    assert_equal(_remaining_count(large), Optional[Int]())
    assert_equal(next(large), 7)
    assert_equal(_remaining_count(large), Optional(Int.max))
    assert_equal(_output_list[Int, Int, Error](iterated(range(19))).capacity(), List[Int]().capacity())


def selection_counts() raises:
    var kept = iterated(range(4)).filter(odd).filter_map(selected_text)
    assert_equal(_remaining_count(kept), Optional[Int]())
    i4_done(kept)
    assert_equal(_remaining_count(kept), Optional(0))
    assert_equal(_remaining_count(iterated(range(0)).filter(less)), Optional(0))
    var prefix = iterated(range(7)).drop_while(less)
    assert_equal(_remaining_count(prefix), Optional[Int]())
    assert_equal(next(prefix), 3)
    assert_equal(_remaining_count(prefix), Optional(3))
    var groups: List[List[Int]] = [[], [1, 2, 3]]
    var flat = iterated(groups^).flatten()
    assert_equal(_remaining_count(flat), Optional[Int]())
    assert_equal(next(flat), 1)
    assert_equal(_remaining_count(flat), Optional(2))
    assert_equal(collect_list(flat^), [2, 3])

    var trace = ArcPointer(List[Int]())
    var none = zip_with(I12TraceSource(1, 3, 1, trace), range(0), pair)
    assert_equal(_remaining_count(none), Optional(0))
    assert_equal(len(trace[]), 0)
    assert_equal(len(collect_list(none^)), 0)
    assert_equal(trace[], [101])
    assert_equal(iterated(range(2)).zip().to_list(),[(0,),(1,)])
    assert_equal(iterated(range(2)).chain().to_list(),[0,1])
