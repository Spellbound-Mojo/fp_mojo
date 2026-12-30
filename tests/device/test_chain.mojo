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
    destinations(ctx)
    var ex = Executor(ctx)
    var xs: List[Int16] = [-1, 1, 2, -1]
    var x = ex.upload(xs)
    xs[1] = -1
    var first = slot[0]().map(stage[shift]())
    var y = ex.submit(first, resident(x))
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
        var compact = ex.submit(combined, resident(snapshot))
        var output = ex.submit(next, resident(compact))
        var counter = slot().filter(Above(Int16(0))).count()
        var count = ex.submit(counter, resident(snapshot))
        var doubled = ex.submit(twice, resident(count))
        var again = ex.submit(twice, resident(compact.count()))
        assert_equal(ex._store.traffic.waits, before.waits)
        assert_equal(ex._store.traffic.downloaded, before.downloaded)
        var result = ex.read(output)
        assert_equal(ex._store.traffic.uploaded - before.uploaded, 2*len(input))
        assert_equal(ex._store.traffic.downloaded - before.downloaded, 4*len(input))
        assert_equal(ex._store.traffic.waits, before.waits + 1)
        assert_equal(ex.read(doubled)[0], Int64(2 * matches))
        assert_equal(ex.read(again)[0], Int64(2 * matches))
        for i in range(4):
            assert_equal(result[i], Int32(60 // (i+1) + 1 if i < matches else -7))

        var start = ex._store.traffic.copy()
        var n = ex.read(count)
        comptime assert type_of(n) == Int
        assert_equal(n, matches)
        assert_equal(ex._store.traffic.downloaded - start.downloaded, 8)
        assert_equal(ex._store.traffic.waits - start.waits, 1)
        var kept = ex.read(compact)
        comptime assert type_of(kept) == List[Int32]
        assert_equal(len(kept), matches)
        for i in range(matches):
            assert_equal(kept[i], result[i])
        assert_equal(ex._store.traffic.downloaded - start.downloaded, 16 + 4 * matches)
        assert_equal(ex._store.traffic.waits - start.waits, 2 + Int(matches > 0))
        assert_true(not ex._store.pending)
        if matches:
            kept[0] = -1
            assert_equal(ex.read(compact)[0], 61)

    # A direct read must also finish a pending submission.
    var none = slot().take(0).filter(Above(Int16(0)))
    var blank = ex.submit(none, resident(x))
    var last = ex._store.traffic.copy()
    assert_equal(len(ex.read(blank)), 0)
    assert_equal(ex._store.traffic.waits - last.waits, 1)
    assert_equal(ex._store.traffic.downloaded - last.downloaded, 8)


def destinations(ctx: DeviceContext[]) raises:
    from fp_gpu import Backend

    var ex = Executor(ctx, force=Backend.device)
    var xs: List[Int16] = [1, 3, 7]
    var job = slot().map[shift]()
    var dst: List[Int16] = [-8, -8, -8, -8]
    var rejected = False
    try:
        ex.run_into(job, Span(dst)[:2], xs)
    except:
        rejected = True
    assert_true(rejected)
    assert_equal(ex._store.traffic.uploaded, 0)
    ex.run_into(job, dst, xs)
    assert_equal(dst, [Int16(2), 4, 8, -8])
    var x = ex.upload(xs)
    var output = ex.upload(dst)
    var before = ex._store.traffic.copy()
    ex.submit_into(job, output, resident(x))
    var next = ex.submit(job, resident(output))
    assert_equal(ex._store.traffic.waits, before.waits)
    assert_equal(ex._store.traffic.uploaded, before.uploaded)
    assert_equal(ex._store.traffic.downloaded, before.downloaded)
    assert_equal(ex.read(next), [Int16(3), 5, 9, -7])
    var short = ctx.enqueue_create_buffer[DType.int16](1)
    rejected = False
    try:
        ex.submit_into(job, short, resident(x))
    except:
        rejected = True
    assert_true(rejected)
    ex.finish()
