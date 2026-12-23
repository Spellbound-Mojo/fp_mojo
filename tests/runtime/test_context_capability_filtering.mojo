from fp.functions import pipeline
from fp.algebra import NonEmptyListFamily, ListFamily
from fp.data import NonEmptyList
from std.testing import assert_equal

def keep(x: Int) -> Bool: return x > 2

def add(var x: Int) -> Int: return x+1

def choose(var x: Int) -> Optional[Int]: return Optional(x) if x > 2 else Optional[Int]()

def check_lambda_inference() raises:
    var xs: List[Int] = [3, -1, 4]
    assert_equal(pipeline(xs^).filter(lambda x: x > 0).get(), List[Int]([3, 4]))
    assert_equal(pipeline(Optional(2)).filter_not(lambda x: x > 0).get(), Optional[Int]())

    var words: List[String] = ["a", "two", "three"]
    var selected = (
        pipeline(words^)
        .filter(lambda word: word.byte_length() > 1)
        .filter_not(lambda word: word.byte_length() > 3)
        .get()
    )
    assert_equal(selected, List[String](["two"]))

    var k = 2
    var captured = pipeline(List[Int]([1, 2, 3])).filter(lambda (x: Int) {imm k} -> Bool: x > k).get()
    assert_equal(captured, List[Int]([3]))
    var explicit = pipeline(List[Int]([1, 2, 3])).filter_not[P=Int, R=Bool](keep).get()
    assert_equal(explicit, List[Int]([1, 2]))

def main() raises:
    check_lambda_inference()
    var a = pipeline[NonEmptyListFamily](NonEmptyList(1, List[Int]([2,3]))).filter(keep).map(add).get()
    assert_equal(a, List[Int]([4]))
    var b = pipeline[NonEmptyListFamily](NonEmptyList(1, List[Int]([2,3]))).filter_not(keep).map(add).get()
    assert_equal(b, List[Int]([2,3]))
    var c = pipeline[NonEmptyListFamily](NonEmptyList(1, List[Int]([2,3]))).filter_map(choose).map(add).get()
    assert_equal(c, List[Int]([4]))
    var d = pipeline[NonEmptyListFamily](NonEmptyList(Optional(1), List[Optional[Int]]())).compact().map(add).get()
    assert_equal(d, List[Int]([2]))
