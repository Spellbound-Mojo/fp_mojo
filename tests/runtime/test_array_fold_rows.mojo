"""Give every row a fresh, ordered, independently stopping consumer."""

from fp.arrays import Executor, indexed
from fp.iteration import Fold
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


def main() raises:
    var values: List[Int32] = [9, 1, 2, 3, 4, 5, 6]
    var job = indexed().drop(1).fold_rows[digits](2)
    var ex = Executor()
    assert_equal(ex.explain(job, values).length, 6)
    assert_equal(job.run(values), [Int64(1126), 1459])
    assert_equal(ex.run(job, Span(values)), [Int64(1126), 1459])
    assert_equal(job.run(Span(values)[:0]), [Int64(1), 1])
    for n in [0, -1, 4]:
        var rejected = False
        try:
            _ = indexed().fold_rows[digits](n).run(values)
        except e:
            rejected = "equal-length" in String(e)
        assert_true(rejected)
