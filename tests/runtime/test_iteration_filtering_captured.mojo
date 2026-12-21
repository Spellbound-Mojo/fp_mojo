"""Captured filtering matches direct loops at every output prefix, including tail rejection."""
from fp.iteration import filter, filter_map, iterated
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

def main() raises:
    consume_after_pull()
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
