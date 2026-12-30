"""Intermediate dense values and selection counts stay on the MAX stream."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Above, Compact, Dense, slot, stage
from fp_gpu import Executor, resident
from test_expression_host import divide_into


def shift(var n: Int16) -> Int16:
    return n + 1


def double(var n: Int64) -> Int64:
    return n + n


def or_missing(var item: Optional[Int32]) -> Int32:
    if item:
        return item.unsafe_take()
    return -7


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx)
    var xs: List[Int16] = [-1, 1, 2, -1]
    var x = ex.upload(xs)
    xs[1] = -1
    var first = slot[0]().map(stage[shift]())
    var y = ex.submit(first, Dense(), resident(x))
    var guarded = slot[0]().select(Above[.int16](0), stage[divide_into](Int32(60)))
    var work = ex.submit(guarded, Compact(), resident(y))
    var twice = slot[0]().map(stage[double]())
    var z = ex.submit(twice, Dense(), resident(work.count()))
    assert_true(ex._store.pending)
    assert_equal(len(ex._store.slots), 0)
    var answer = ex.read(z)
    assert_equal(len(answer), 1)
    assert_equal(answer[0], 4)
    assert_true(not ex._store.pending)
    var prefix = work.output().create_sub_buffer[.int32](0, 2)
    var selected = ex.read(prefix)
    assert_equal(selected[0], 30)
    assert_equal(selected[1], 20)
    assert_equal(ex.read(x)[1], 1)

    # Once a submission has failed, even another queue entry is blocked.
    ex._store.pending = True
    var failed = False
    try:
        _ = ex.submit(first, Dense(), resident(x))
    except:
        failed = True
    assert_true(failed)
    ex.finish()
    var another = ex.submit(first, Dense(), resident(x))
    ex.finish()
    assert_equal(ex.read(another)[1], 2)

    from fp.arrays import add
    var combined = slot[0]().select(Above[.int16](0), stage[divide_into](Int32(60))).map(add(Int32(1)))
    var next = slot[0]().map(stage[or_missing]())
    for matches in [0, 2, 4]:
        var input = List[Int16](length=4, fill=0)
        for i in range(matches):
            input[i] = Int16(i+1)
        var before = ex._store.traffic.copy()
        var snapshot = ex.upload(input)
        var compact = ex.submit(combined, Compact(), resident(snapshot))
        var output = ex.submit(next, Dense(), resident(compact))
        assert_equal(ex._store.traffic.waits, before.waits)
        assert_equal(ex._store.traffic.downloaded, before.downloaded)
        var result = ex.read(output)
        assert_equal(ex._store.traffic.uploaded - before.uploaded, 2*len(input))
        assert_equal(ex._store.traffic.downloaded - before.downloaded, 4*len(input))
        assert_equal(ex._store.traffic.waits, before.waits + 1)
        for i in range(4):
            assert_equal(result[i], Int32(60 // (i+1) + 1 if i < matches else -7))
