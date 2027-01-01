"""Choose the evaluation order while reusing the same operation."""
from fp import pipeline, iterated, indexed
from std.testing import assert_equal


def square(var x: Int32) -> Int32:
    return x * x


def main() raises:
    var xs: List[Int32] = [2, 3, 4]

    # Borrow an input for a reusable job. All partial sums here fit Int32.
    var total = indexed().map[square]().sum()
    assert_equal(total.run(xs), 29)

    # Move the list into a pipeline and keep the complete result.
    var squares = pipeline(xs^).map(square).get()
    assert_equal(squares, [Int32(4), 9, 16])

    # Stop at the first match.
    var first = iterated(squares^).find(lambda (x: Int32) -> Bool: x > 5)
    assert_equal(first.value(), 9)
    print(first.value())
