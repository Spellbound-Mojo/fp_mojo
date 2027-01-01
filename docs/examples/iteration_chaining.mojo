"""Chain lazy transformations and pass their native iterators to standard adapters."""
from fp import iterated
from std.collections.string import Codepoint
from std.iter import enumerate, iter
from std.testing import assert_equal


def codepoints_of(text: String) -> List[Codepoint]:
    return List(text.codepoints())


def twice(var x: Int) -> Int:
    return 2 * x


def add(var total: Int, var value: Int) -> Int:
    return total + value


def sub(var x: Int, var y: Int) -> Int:
    return x - y


def main() raises:
    var doubled = iterated(range(3)).map[twice]().to_list()
    assert_equal(doubled, [0, 2, 4])
    var totals = iterated(range(3)).scan_left[add](0).to_list()
    assert_equal(totals, [0, 0, 1, 3])
    var differences = iterated(range(3)).zip_with[sub](range(1, 3)).to_list()
    assert_equal(differences, [-1, -1])

    var samples: List[Int] = [3, -1, 4]
    var total = (
        iterated(samples^)
        .filter(lambda x: x > 0)
        .map(lambda (x) -> Int: x * x)
        .sum()
    )
    assert_equal(total, 25)
    assert_equal(iterated(List[Int]()).sum(), 0)

    var words: List[String] = ["hello", "world"]
    var chars = (
        iterated(words^)
        .flat_map(codepoints_of)
        .to_list()
    )
    assert_equal(chars, List("helloworld".codepoints()))
    print("codepoints:", len(chars))

    # Standard adapters consume the wrapper through IterableOwned.
    var numbered = enumerate(iterated(range(4, 7)))
    var pairs = iterated(numbered^).to_list()
    assert_equal(pairs, [(0, 4), (1, 5), (2, 6)])
    for pair in pairs:
        print(pair[0], pair[1])

    # Borrow explicitly when the collection should remain available.
    var values: List[Int] = [1, 2, 3]
    var copied = iterated(iter(values)).to_list()
    assert_equal(values, [1, 2, 3])
    assert_equal(copied, values)
