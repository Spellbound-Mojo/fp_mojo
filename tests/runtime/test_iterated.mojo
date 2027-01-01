"""Chained adapters and terminals preserve order, laziness and empty behavior."""
from fp.arrays import stage
from fp.iteration import iterated, EmptyReductionError
from fp.data import ControlFlow, Break, Continue
from fp.callables import as_unary, Binary, BorrowCallable
from std.collections.string import Codepoint
from std.iter import enumerate, next
from std.testing import assert_equal


def twice(var value: Int) -> Int:
    return value * 2

def positive(value: Int) -> Bool:
    return value > 0

def even(var value: Int) -> Optional[Int]:
    return Optional(value) if value % 2 == 0 else None

def add(var total: Int, var value: Int) -> Int:
    return total + value

def subtract(var total: Int, var value: Int) -> Int:
    return total - value

def stop(var total: Int, var value: Int) -> ControlFlow[Int, Int]:
    if value == 3:
        return Break(total)
    return Continue(total + value)

@fieldwise_init
struct IteratedAdd(Binary):
    comptime First = Int
    comptime Second = Int
    comptime Out = Int
    comptime Error = Never
    def call(self, var first: Int, var second: Int) -> Int:
        return first + second

@fieldwise_init
struct IteratedStop(Binary):
    comptime First = Int
    comptime Second = Int
    comptime Out = ControlFlow[Int, Int]
    comptime Error = Never
    def call(self, var first: Int, var second: Int) -> Self.Out:
        return stop(first, second)

@fieldwise_init
struct IteratedPositive(BorrowCallable):
    comptime Payload = Int
    comptime Result = Bool
    comptime Failure = Never
    def invoke(self, ref payload: Self.Payload) raises Self.Failure -> Self.Result:
        return payload > 0

def codepoints_of(s: String) -> List[Codepoint]:
    return List(s.codepoints())


def label_item[T: Writable & Deinitable](var item: T) -> String:
    return String(item)


def check_static_iteration() raises:
    comptime assert type_of(iterated(range(4)).map[twice]()) == type_of(
        iterated(range(4)).map(stage[twice]())
    )
    comptime assert type_of(iterated(range(4)).scan_left[add](0)) == type_of(
        iterated(range(4)).scan_left(0, stage[add]())
    )
    comptime assert type_of(iterated(range(4)).zip_with[subtract](range(2))) == type_of(
        iterated(range(4)).zip_with(range(2), stage[subtract]())
    )
    assert_equal(iterated(range(2)).map[label_item[Int]]().to_list(), [String("0"), String("1")])
    assert_equal(iterated(range(0)).scan_left[add](7).to_list(), [7])
    var pulls = 0
    def observe(var x: Int) {mut pulls} -> Int:
        pulls += 1
        return x

    var running = iterated(range(5)).map(observe).map[twice]().scan_left[add](3)
    assert_equal(pulls, 0)
    assert_equal(next(running).value(), 3)
    assert_equal(pulls, 0)
    assert_equal(running^.take(2).to_list(), [3, 5])
    assert_equal(pulls, 2)
    var pairs = iterated(range(5)).map(observe).zip_with[subtract](range(2, 4))
    assert_equal(pairs^.to_list(), [-2, -2])
    assert_equal(pulls, 5)


def main() raises:
    check_static_iteration()
    var xs: List[Int] = [3, -1, 4]
    var squares = (
        iterated(xs^)
        .filter(lambda x: x > 0)
        .map(lambda (x) -> Int: x * x)
        .fold_left(0, lambda a, b: a + b)
    )
    assert_equal(squares, 25)
    assert_equal(iterated(range(0)).fold_left(7, lambda a, b: a + b), 7)

    var threshold = 1
    var digits = (
        iterated(range(4))
        .filter(lambda (x) {imm threshold}: x > threshold)
        .map(lambda (x) {imm threshold} -> String: String(x + threshold))
        .fold_left(String("start"), lambda a, b: a + b)
    )
    assert_equal(digits, "start34")

    # The generic path still accepts explicit type arguments and a different
    # accumulator type from the iterator element.
    var label = (
        iterated(range(4))
        .filter[Int](positive)
        .map[Int, Int](twice)
        .fold_left[A=String, T=Int](
            String(""), lambda (s: String, x: Int) -> String: s + String(x)
        )
    )
    assert_equal(label, "246")

    var words: List[String] = ["hello", "world"]
    var chars = iterated(words^).flat_map(codepoints_of).to_list()
    assert_equal(chars, List("helloworld".codepoints()))
    var numbered = enumerate(iterated(range(3)), start=4)
    var pairs = iterated(numbered^).to_list()
    assert_equal(pairs, [(4, 0), (5, 1), (6, 2)])
    var source = iterated(range(3))
    assert_equal(next(source), 0)
    assert_equal(source^.to_list(), [1, 2])
    var offset = 10
    def expand(var value: Int) {var offset} -> List[Int]:
        return [value, value + offset]
    assert_equal(iterated(range(2)).flat_map(expand).to_list(), [0, 10, 1, 11])
    assert_equal(iterated(range(-2, 4)).filter(positive).map(twice).filter_map(even).scan_left(0, add).to_list(), [0, 2, 6, 12])
    var nested: List[List[Int]] = [[], [1, 2], [], [3], []]
    assert_equal(iterated(nested^).flatten().to_list(), [1, 2, 3])
    assert_equal(iterated(range(1, 4)).fold_left(10, subtract), 4)
    assert_equal(iterated(range(1, 4)).reduce(add), 6)
    assert_equal(iterated(range(1, 4)).reduce_optional(add).value(), 6)
    assert_equal(Bool(iterated(range(0)).reduce_optional(add)), False)
    assert_equal(iterated(range(0)).fold_left(10, add), 10)
    assert_equal(iterated(range(0)).to_list(), List[Int]())
    assert_equal(iterated(range(0)).to_list(), List[Int]())
    var empty_failed = False
    try:
        _ = iterated(range(0)).reduce(add)
    except error:
        comptime assert type_of(error) == EmptyReductionError
        empty_failed = True
    assert_equal(empty_failed, True)
    assert_equal(Bool(iterated(range(0)).find(positive)), False)
    assert_equal(iterated(range(-2, 4)).find(positive).value(), 1)
    assert_equal(iterated(range(0)).any(positive), False)
    assert_equal(iterated(range(0)).all(positive), True)
    assert_equal(iterated(range(-2, 4)).any(positive), True)
    assert_equal(iterated(range(-2, 4)).all(positive), False)
    var broken = iterated(range(1, 8)).fold_until(0, stop)
    assert_equal(broken.isa[Break[Int]](), True)
    assert_equal(broken[Break[Int]].value, 3)
    var continued = iterated(range(0)).fold_until(7, stop)
    assert_equal(continued[Continue[Int]].value, 7)

    # Stored captures are evaluated only as the terminal pulls the chain.
    var calls = 0
    def counted(var value: Int) {mut calls} -> Int:
        calls += 1
        return value * 2
    def selected(value: Int) {var offset} -> Bool:
        return value < offset
    def present(var value: Int) {var offset} -> Optional[Int]:
        return Optional(value + offset)
    def sum_step(var total: Int, var value: Int) {var offset} -> Int:
        return total + value + offset
    var lazy = iterated(range(3)).map(counted).filter(selected).filter_map(present).scan_left(0, sum_step)
    assert_equal(calls, 0)
    assert_equal(next(lazy), 0)
    assert_equal(calls, 0)
    assert_equal(next(lazy), 20)
    assert_equal(calls, 1)
    _ = lazy^
    assert_equal(calls, 1)

    # Library callables retain the same admission rules as the free functions.
    assert_equal(iterated(range(3)).map(as_unary(twice)).to_list(), [0, 2, 4])
    assert_equal(iterated(range(4)).filter_map[U=Int](as_unary(even)).to_list(), [0, 2])
    var texts: List[String] = ["é", "", "水"]
    assert_equal(iterated(texts^).flat_map(as_unary(codepoints_of)).to_list(), List("é水".codepoints()))
    assert_equal(iterated(range(3)).filter(IteratedPositive()).to_list(), [1, 2])
    assert_equal(iterated(range(3)).scan_left(0, IteratedAdd()).to_list(), [0, 0, 1, 3])
    assert_equal(iterated(range(3)).fold_left(1, IteratedAdd()), 4)
    assert_equal(iterated(range(3)).reduce(IteratedAdd()), 3)
    assert_equal(iterated(range(3)).reduce_optional(IteratedAdd()).value(), 3)
    assert_equal(iterated(range(1, 5)).fold_until(0, IteratedStop())[Break[Int]].value, 3)
    assert_equal(iterated(range(3)).find(IteratedPositive()).value(), 1)
    assert_equal(iterated(range(3)).any(IteratedPositive()), True)
    assert_equal(iterated(range(3)).all(IteratedPositive()), False)
