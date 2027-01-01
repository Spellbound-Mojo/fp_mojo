from fp.arrays import Above, add, indexed
from fp.iteration import sum
from std.testing import assert_equal


def total() -> type_of(sum[.int32, 1]()):
    return sum[.int32, 1]()


def main() raises:
    var job = indexed().filter(Above(Int32(0))).map(add(Int32(5)))
    var xs: List[Int32] = [-1, 3, 0, 7]
    var values = job.run(xs)
    print(len(xs), len(values))
    for value in values:
        print(value)

    var rows = indexed().fold_rows[total](2)
    var totals = rows.run(xs)
    assert_equal(totals, [Int32(2), 7])
