"""Give every row a fresh, ordered, independently stopping consumer."""

from fp.algebra import SIMDSumMonoid
from fp.arrays import ParallelMonoid, Executor, indexed, stage, add, Above
from fp.iteration import Fold, sum, minimum
from std.testing import assert_equal, assert_true


@fieldwise_init
struct Digits(Fold):
    comptime Input = Int32
    comptime Acc = Int64
    var calls: Int

    def start(mut self) -> Int64:
        return 1

    def step(mut self, var acc: Int64, ref item: Int32) -> Int64:
        self.calls += 1
        return acc * 10 + Int64(item)

    def finish(deinit self, var acc: Int64) -> Int64:
        return acc + Int64(self.calls)


def digits() -> Digits:
    return Digits(0)


def even(var x: Int32) -> Optional[Int32]:
    if x % 2 == 0:
        return Optional(x)
    return None


struct Add(ParallelMonoid):
    comptime Algebra = SIMDSumMonoid[.int32, 1]


def twice(x: Int32) -> Int32:
    return x * 2


def adjust(var x: Int32) -> Int64:
    return Int64(x) + 1


def transformed() -> type_of(sum[.int32, 1]().contramap(twice).map(adjust)):
    return sum[.int32, 1]().contramap(twice).map(adjust)


def main() raises:
    var values: List[Int32] = [9, 1, 2, 3, 4, 5, 6]
    var whole = indexed().filter_map[even]().fold[digits]()
    assert_equal(whole.run(values), Int64(1249))
    assert_equal(whole.run(Span(values)[:0]), Int64(1))
    var low = indexed().fold[minimum[Int32]]()
    assert_equal(low.run(Span(values)), Optional(Int32(1)))
    assert_equal(low.run(Span(values)[:0]), Optional[Int32]())
    var grouped = indexed().drop(1).filter_map[even]().fold_rows[transformed, parallel=Add](2)
    assert_equal(grouped.run(values), [Int64(5), 21])
    assert_equal(grouped.run(Span(values)[:0]), [Int64(1), 1])
    var job = indexed().drop(1).fold_rows[digits](2)
    var ex = Executor()
    assert_equal(ex.explain(job, values).length, 6)
    assert_equal(job.run(values), [Int64(1126), 1459])
    assert_equal(ex.run(job, Span(values)), [Int64(1126), 1459])
    assert_equal(job.run(Span(values)[:0]), [Int64(1), 1])
    var direct = indexed().filter_map[even]()
    comptime assert type_of(direct)._Read == type_of(stage[even]())
    assert_equal(direct^.sum().run(values), Int32(12))
    var changed = indexed().filter_map[even]().map(add(Int32(2)))
    var refined = indexed().filter_map[even]().map(add(Int32(2))).filter(Above(Int32(5))).map(add(Int32(1)))
    assert_equal(refined.run(values), [Int32(7), 9])
    assert_equal(refined^.sum().run(values), Int32(16))
    assert_equal(changed^.sum().run(values), Int32(18))
    var sparse = indexed().drop(1).map[even]().fold_rows[digits](2)
    assert_equal(sparse.run(values), [Int64(13), 148])
    assert_equal(sparse.run(Span(values)[:1]), [Int64(1), 1])
    var matches = indexed().drop(1).filter_map[even]().fold_rows[digits](2)
    assert_equal(matches.run(values), sparse.run(values))
    for n in [0, -1, 4]:
        var rejected = False
        try:
            _ = indexed().fold_rows[digits](n).run(values)
        except e:
            rejected = "equal-length" in String(e)
        assert_true(rejected)
