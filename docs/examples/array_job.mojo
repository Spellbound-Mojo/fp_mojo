from fp.data import Result, Ok, Err
from fp.arrays import Above, add, indexed, stage
from fp.iteration import sum, count
from array_rows import Sum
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


def coalesce(var x: Optional[Int32], var y: Optional[Int32]) -> Int32:
    return x.or_else(Int32(0)) + y.or_else(Int32(0))


def double(var x: Int32) -> Int32:
    return x * 2


def magnitude(var x: Int32) -> Int32:
    return x if x >= 0 else -x


def route(var x: Int32) -> Result[Int64, Int32]:
    if x > 0:
        return Ok(Int64(x))
    return Err(x)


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

    var located = indexed().find[above_zero]()
    assert_equal(located.run(xs), Optional(Int32(3)))

    var match_stage = indexed().find(Above(Int32(0)))
    assert_equal(match_stage.run(xs), Optional(Int32(3)))

    var mapped = indexed().find_map[positive]()
    assert_equal(mapped.run(xs), Optional(Int32(3)))

    var mapped_stage = indexed().find_map(stage[positive]())
    assert_equal(mapped_stage.run(xs), Optional(Int32(3)))

    var prefix = indexed().drop(1).take_while[above_zero]()
    assert_equal(prefix.run(xs), [Int32(3)])

    var prefix_stage = indexed().drop(1).take_while(Above(Int32(0)))
    assert_equal(prefix_stage.run(xs), [Int32(3)])

    var suffix = indexed().drop(1).drop_while[above_zero]()
    assert_equal(suffix.run(xs), [Int32(0), 7])

    var suffix_stage = indexed().drop(1).drop_while(Above(Int32(0)))
    assert_equal(suffix_stage.run(xs), [Int32(0), 7])

    var rest = indexed().filter[above_zero]().then(indexed().drop(1))
    assert_equal(rest.run(xs), [Int32(7)])
    var winner = indexed().filter_map[positive]().find[above_zero]()
    assert_equal(winner.run(xs), Optional(Int32(3)))

    var joined = indexed().drop(2).chain(indexed().take(2))
    assert_equal(joined.run(xs), [Int32(0), 7, -1, 3])

    var padded = indexed().align_with[coalesce](indexed().take(2))
    assert_equal(padded.run(xs), [Int32(-2), 6, 0, 7])

    var aligned = indexed().take(1).align_with(indexed(), stage[coalesce]())
    assert_equal(aligned.run(xs), [Int32(-2), 3, 0, 7])

    var first_item = indexed().first()
    assert_equal(first_item.run(xs), Optional(Int32(-1)))

    var last_item = indexed().last()
    assert_equal(last_item.run(xs), Optional(Int32(7)))

    var no_values = indexed().take(0).is_empty()
    assert_equal(no_values.run(xs), True)

    var has_zero = indexed().contains(Int32(0))
    assert_equal(has_zero.run(xs), True)

    var count_where_static = indexed().count_where[above_zero]()
    assert_equal(count_where_static.run(xs), 2)

    var count_where_stage = indexed().count_where(Above(Int32(0)))
    assert_equal(count_where_stage.run(xs), 2)

    var sum_by_static = indexed().sum_by[double]()
    assert_equal(sum_by_static.run(xs), Int32(18))

    var sum_by_stage = indexed().sum_by(stage[double]())
    assert_equal(sum_by_stage.run(xs), Int32(18))

    var fold_map_static = indexed().fold_map[Sum, double]()
    assert_equal(fold_map_static.run(xs), Int32(18))

    var fold_map_stage = indexed().fold_map[Sum](stage[double]())
    assert_equal(fold_map_stage.run(xs), Int32(18))

    var min_by_static = indexed().min_by[magnitude]()
    assert_equal(min_by_static.run(xs), Optional(Int32(0)))

    var min_by_stage = indexed().min_by(stage[magnitude]())
    assert_equal(min_by_stage.run(xs), Optional(Int32(0)))

    var max_by_static = indexed().max_by[magnitude]()
    assert_equal(max_by_static.run(xs), Optional(Int32(7)))

    var max_by_stage = indexed().max_by(stage[magnitude]())
    assert_equal(max_by_stage.run(xs), Optional(Int32(7)))

    var split = indexed().partition[above_zero]()
    var (yes, no) = split.run(xs)
    assert_equal(yes, [Int32(3), 7])
    assert_equal(no, [Int32(-1), 0])

    var split_again = indexed().partition(Above(Int32(0)))
    var (yes_again, _) = split_again.run(xs)
    assert_equal(yes_again, yes)

    var routed = indexed().partition_map[route]()
    var (accepted, rejected) = routed.run(xs)
    assert_equal(accepted, [Int64(3), 7])
    assert_equal(rejected, [Int32(-1), 0])
