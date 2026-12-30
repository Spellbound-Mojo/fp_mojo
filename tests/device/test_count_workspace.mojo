"""Count on a reusable rank-only workspace, including changing projections."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Above, Count, indexed
from fp_gpu import CountWorkspace, CompactWorkspace, resident, enqueue
from test_expression_host import divide_into


def forbidden(var x: Int16) -> Int16:
    return 10 // x


def main() raises:
    var ctx = DeviceContext()
    comptime Work = CountWorkspace[.int16]
    comptime capacity = 1031
    var size = Work.requirements(capacity)
    var large = CompactWorkspace[.int16, .int32].requirements(capacity)
    assert_equal(size.output, 0)
    assert_equal(size.answer, 1)
    assert_equal(large.output, capacity)
    assert_true(size.scratch < large.scratch)
    assert_equal(Work.requirements(1).scratch, 1)
    for bad in [0, -1, (1 << 30) + 1]:
        var rejected = False
        try:
            _ = Work.requirements(bad)
        except:
            rejected = True
        assert_true(rejected)
    var work = Work.allocate(ctx, capacity)
    comptime assert type_of(work._storage.output) == type_of(None)
    assert_equal(len(work._storage.scratch), size.scratch)
    assert_equal(len(work.count()), size.answer)
    var data = ctx.enqueue_create_buffer[.int16](capacity + 1)
    var src = TileTensor(data, row_major(capacity + 1)).as_imm()
    for n in [0, 1, 32, 33, capacity, 5, 0]:
        var job = indexed[0]().slice(0, n).filter(Above[.int16](0)).map[divide_into](Int32(60))
        var selected = job.bind(resident(src))
        data.enqueue_fill(1)
        enqueue(ctx, selected, Count(), work)
        ctx.synchronize()
        with work.count().map_to_host() as out:
            assert_equal(out.as_span()[0], Int64(n))
        data.enqueue_fill(0)
        enqueue(ctx, selected, Count(), work)
        ctx.synchronize()
        with work.count().map_to_host() as out:
            assert_equal(out.as_span()[0], Int64(0))
    # The count contract never invokes the projection, even on matches.
    var same = indexed[0]().slice(0, capacity).filter(Above[.int16](-1)).map[forbidden]()
    enqueue(ctx, same.bind(resident(src)), Count(), work)
    ctx.synchronize()
    with work.count().map_to_host() as out:
        assert_equal(out.as_span()[0], Int64(capacity))
    work.count().enqueue_fill(-71)
    var rejected = False
    try:
        var bigger = indexed[0]().filter(Above[.int16](0)).map[forbidden]()
        enqueue(ctx, bigger.bind(resident(src)), Count(), work)
    except:
        rejected = True
    assert_true(rejected)
    ctx.synchronize()
    with work.count().map_to_host() as out:
        assert_equal(out.as_span()[0], Int64(-71))
