from fp.arrays import Above, add, indexed, stage
from fp.iteration import sum, count
from std.testing import assert_equal


def label(var i: Int, var x: Int32) -> Int32:
    return Int32(i) * 10 + x


def shift(var x: Int32, var offset: Int32) -> Int32:
    return x + offset


def above_zero(var x: Int32) -> Bool:
    return x > 0


def positive(var x: Int32) -> Optional[Int32]:
    return Optional(x) if x > 0 else None


def total() -> type_of(sum[.int32, 1]()):
    return sum[.int32, 1]()


def summary() -> type_of(total() & count[Int32]()):
    return total() & count[Int32]()


def main() raises:
    var job = indexed().filter(Above(Int32(0))).map(add(Int32(5)))
    var xs: List[Int32] = [-1, 3, 0, 7]
    var values = job.run(xs)
    print(len(xs), len(values))
    for value in values:
        print(value)

    var found = indexed().any[above_zero]().run(xs)
    assert_equal(found, True)
    var valid = indexed().all[above_zero]().run(xs)
    assert_equal(valid, False)

    var has_positive = indexed().any(Above(Int32(0)))
    assert_equal(has_positive.run(xs), True)
    var all_positive = indexed().all(Above(Int32(0)))
    assert_equal(all_positive.run(xs), False)
    var rows = indexed().fold_rows[total](2)
    var totals = rows.run(xs)
    assert_equal(totals, [Int32(2), 7])

    var sparse = indexed().filter_map[positive]().fold_rows[summary](2)
    assert_equal(sparse.run(xs), [(Int32(3), 1), (Int32(7), 1)])

    var shifted = indexed().map(stage[shift](Int32(2)))
    assert_equal(shifted.run(xs), [Int32(1), 5, 2, 9])

    var offsets = indexed().zip_with[shift](indexed[1]().broadcast())
    var base: List[Int32] = [2]
    var changed = offsets.run(xs, base)
    assert_equal(changed, [Int32(1), 5, 2, 9])

    var kept = indexed().filter_map[positive]()
    assert_equal(kept.run(xs), [Int32(3), 7])

    var numbered = indexed().drop(1).map_with_index[label]()
    assert_equal(numbered.run(xs), [Int32(3), 10, 27])

    var tagged = indexed().map_with_index(stage[label]())
    assert_equal(tagged.run(xs), [Int32(-1), 13, 20, 37])
