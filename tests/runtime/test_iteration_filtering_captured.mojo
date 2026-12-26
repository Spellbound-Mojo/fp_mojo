"""Captured filtering matches direct loops at every output prefix, including tail rejection."""
from fp.iteration import collect_list, filter, filter_map, iterated
from fp.iteration._advance import _remaining_count
from std.iter import Iterator, next
from std.memory import ArcPointer
from std.testing import assert_equal

@fieldwise_init
struct Source(Iterator):
    comptime Element = Int
    var index: Int
    var length: Int
    var trace: ArcPointer[List[Int]]
    def bounds(self) -> Tuple[Int, Optional[Int]]:
        self.trace[].append(900)
        return (0, Optional(self.length - self.index))

    def __next__(mut self) raises StopIteration -> Int:
        self.trace[].append(100 + self.index)
        if self.index == self.length: raise StopIteration()
        self.index += 1
        return self.index

def exercise(library: Bool, optional: Bool, length: Int, bias: Int, count: Int,
             complete: Bool, trace: ArcPointer[List[Int]]) raises -> List[String]:
    var calls = 0
    def predicate(value: Int) {mut calls, bias, trace} -> Bool:
        calls += 1
        trace[].append(200 + calls)
        return (value + bias) % 3 == 0
    def transform(var value: Int) {mut calls, bias, trace} -> Optional[String]:
        calls += 1
        trace[].append(200 + calls)
        if (value + bias) % 3: return None
        return Optional(String(value) + ":" + String(calls))
    var source = Source(0, length, trace)
    var output = List[String]()
    if library:
        if optional:
            var selected = filter_map(source^, transform)
            assert_equal(calls, 0)
            assert_equal(len(trace[]), 0)
            for _ in range(count): output.append(next(selected))
            if complete:
                for _ in range(2):
                    var exhausted = False
                    try: _ = next(selected)
                    except: exhausted = True
                    assert_equal(exhausted, True)
        else:
            var selected = filter(source^, predicate)
            assert_equal(calls, 0)
            assert_equal(len(trace[]), 0)
            for _ in range(count): output.append(String(next(selected)))
            if complete:
                for _ in range(2):
                    var exhausted = False
                    try: _ = next(selected)
                    except: exhausted = True
                    assert_equal(exhausted, True)
    else:
        while len(output) < count or complete:
            var value: Int
            try: value = next(source)
            except: break
            if optional:
                var mapped = transform(value)
                if mapped: output.append(mapped.take())
            elif predicate(value): output.append(String(value))
    return output^

def consume_after_pull() raises:
    var trace = ArcPointer(List[Int]())
    def positive(value: Int) -> Bool:
        return value > 0
    def twice(var value: Int) -> Int:
        return value * 2
    var mapped = iterated(Source(0, 3, trace)).map(twice)
    assert_equal(next(mapped), 2)
    assert_equal(mapped^.collect_list(), List[Int]([4, 6]))
    # A size hint must not invoke a user-defined bounds method.
    assert_equal(trace[], List[Int]([100, 101, 102, 103]))
    trace[].clear()
    var exhausted = iterated(Source(0, 1, trace)).filter(positive)
    assert_equal(next(exhausted), 1)
    try:
        _ = next(exhausted)
    except:
        pass
    assert_equal(exhausted^.map(twice).sum(), 0)
    assert_equal(trace[], List[Int]([100, 101]))

def composed_selection() raises:
    var trace = ArcPointer(List[Int]())

    def skip(value: Int) -> Bool:
        return value == 2

    def outer(var value: Int) {trace} -> Optional[Optional[Int]]:
        trace[].append(200 + value)
        if value == 1:
            return None
        if value == 3:
            return Optional(Optional[Int]())
        return Optional(Optional(value))

    def inner(var item: Optional[Int]) {trace} -> Optional[Int]:
        var value = item.or_else(0)
        trace[].append(300 + value)
        return None if value == 4 else Optional(value)

    var source = iterated(Source(0, 8, trace)).filter_not(skip)
    var pipeline = source^.filter_map(outer).filter_map(inner)
    # Outer absence skips the second callback. A present None reaches it.
    assert_equal(next(pipeline), 0)
    assert_equal(trace[], [100, 201, 101, 102, 203, 300])
    trace[].clear()
    assert_equal(pipeline^.find(lambda (x: Int) -> Bool: x == 5), Optional(5))
    assert_equal(trace[], [103, 204, 304, 104, 205, 305])


def cursor_advancement() raises:
    def combine(var left: Int, var right: Int) -> Int:
        return 10 * left + right

    # A stream's lower bound can be zero while it still has items.
    # Neither side may query its bounds, even at a known range limit.
    var trace = ArcPointer(List[Int]())
    var pairs = iterated(range(2)).zip_with(Source(0, 4, trace), combine)
    assert_equal(next(pairs), 1)
    assert_equal(trace[], [100])
    assert_equal(collect_list(pairs^), [12])
    assert_equal(trace[], [100, 101])

    trace[].clear()
    var swapped = iterated(Source(0, 4, trace)).zip_with(range(2), combine)
    assert_equal(collect_list(swapped^), [10, 21])
    assert_equal(trace[], [100, 101, 102])  # One unmatched left pull.

    # A saturated lower bound still proves that a unit range is nonempty.
    var wide = iterated(range(-2, Int.max)).filter(lambda x: x >= -1)
    assert_equal(wide^.zip_with(range(3), combine).collect_list(), [-10, 1, 12])
    var high = iterated(range(Int.max - 3, Int.max))
    var suffix = high^.drop_while(lambda (x: Int) -> Bool: x < Int.max - 1)
    assert_equal(suffix^.collect_list(), [Int.max - 1])


def main() raises:
    consume_after_pull()
    composed_selection()
    cursor_advancement()
    # This source records every bounds query as 900. A collection must never
    # invoke it, even under a transparent wrapper or after an earlier pull.
    var events = ArcPointer(List[Int]())
    var mapped = iterated(Source(0, 3, events)).map(lambda (x) -> Int: x * 2)
    assert_equal(next(mapped), 2)
    assert_equal(_remaining_count(mapped), Optional[Int]())
    assert_equal(collect_list(mapped^), [4, 6])
    assert_equal(events[], [100, 101, 102, 103])
    for length in range(7):
        for bias in range(3):
            var matches = List[Int]()
            for i in range(1, length + 1):
                if (i + bias) % 3 == 0: matches.append(i)
            for count in range(len(matches) + 1):
                for optional in range(2):
                    var complete = count == len(matches)
                    var needed = length if complete else (matches[count - 1] if count else 0)
                    var expected_trace = List[Int]()
                    for i in range(needed):
                        expected_trace.append(100 + i)
                        expected_trace.append(201 + i)
                    if complete: expected_trace.append(100 + length)
                    var expected = List[String]()
                    for i in range(count):
                        var value = String(matches[i])
                        if optional: value += ":" + String(matches[i])
                        expected.append(value^)
                    for library in range(2):
                        var trace = ArcPointer(List[Int]())
                        assert_equal(exercise(Bool(library), Bool(optional), length, bias, count, complete, trace), expected)
                        assert_equal(trace[], expected_trace)
