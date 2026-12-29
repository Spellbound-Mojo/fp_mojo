"""Compare a composed tensor program with the same operations on host spans."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Above, AtLeast, Compact, Count, Dense, Expression, indexed, run, slot, stage
from fp.functions import flow
from fp_gpu import CompactWorkspace, enqueue, tensor
from test_expression_host import Transform, difference, shift, offset_by, divide_into


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("expression test requires a GPU")
    var data = ctx.enqueue_create_buffer[.int16](70)
    var host = ctx.enqueue_create_host_buffer[.int16](70)
    var xs = List[Int16]()
    var h = TileTensor(host, row_major(70))
    for i in range(70):
        xs.append(Int16(i % 11))
        h[i] = xs[i]
    ctx.enqueue_copy(data, host)
    var src = TileTensor(data, row_major(70)).as_imm()
    var dst = ctx.enqueue_create_buffer[.int16](35)
    var work = CompactWorkspace[.int16, .int32].allocate(ctx, 35)
    for length in [0, 1, 31, 32, 33]:
        var plan = slot[0]().slice(1, 70).slice(0, 69, 2).map(flow[Int16]()).map(stage[offset_by](Int32(2))).zip_with(
            slot[1]().slice(0, length), stage[difference]()
        ).select(Above[.int16](0), stage[divide_into](Int32(60)))
        var host_job = plan.bind(indexed(Span(xs)), indexed(Span(xs)))
        var device_job = plan.bind(tensor(src), tensor(src))
        var expected = List[Int32](length=35, fill=-11)
        var matches = run(host_job, Compact(), expected)
        assert_equal(run(host_job, Count()), matches)

        # Keep coverage of explicit launch builders and the original dense
        # zip. Check both forms against independent scalar arithmetic below.
        var left = tensor(src).slice(1, 70, 2).map[Int32, Transform[False], shift](Int32(2))
        var expr = left^.zip_with[Int16, difference](tensor(src).slice(0, length))
        assert_equal(len(expr), length)
        dst.enqueue_fill(-77)
        work.output().enqueue_fill(-11)
        enqueue(ctx, Expression(expr^), Dense(), TileTensor(dst, row_major(35)))
        work.count().enqueue_fill(-1)
        enqueue(ctx, device_job, Count(), work)
        ctx.synchronize()
        with work.count().map_to_host() as size:
            assert_equal(TileTensor(size, row_major(1))[0], Int64(matches))
        with work.output().map_to_host() as unused:
            for i in range(35):
                assert_equal(TileTensor(unused, row_major(35))[i], Int32(-11))
        work.count().enqueue_fill(-1)
        enqueue(ctx, device_job, Compact(), work)
        ctx.synchronize()
        var count = 0
        with dst.map_to_host() as values:
            with work.output().map_to_host() as packed:
                var written = TileTensor(values, row_major(35))
                var kept = TileTensor(packed, row_major(35))
                for i in range(length):
                    var want = xs[2 * i + 1] + 2 - xs[i]
                    assert_equal(written[i], want)
                    if want > 0:
                        assert_equal(kept[count], Int32(60) // Int32(want))
                        assert_equal(kept[count], expected[count])
                        count += 1
                assert_equal(matches, count)
                for i in range(count, 35):
                    assert_equal(kept[i], Int32(-11))
                assert_equal(written[length], Int16(-77))
        with work.count().map_to_host() as size:
            assert_equal(TileTensor(size, row_major(1))[0], Int64(count))
        if not length:
            var failed = False
            try:
                device_job.enqueue_compact(ctx, work)
            except:
                failed = True
            assert_true(failed)
    # The source can change between submissions. Only type bounds are
    # permanent. Full/empty counts should never touch reduction scratch.
    work._storage.scratch.enqueue_fill(91)
    work.output().enqueue_fill(-11)
    for n in [1, 33]:
        var all_items = Expression(tensor(src)).slice(0, n).select(
            AtLeast(Int16.min), Transform[True](60)
        )
        enqueue(ctx, all_items, Count(), work)
        ctx.synchronize()
        with work.count().map_to_host() as size:
            assert_equal(TileTensor(size, row_major(1))[0], Int64(n))
        var none = Expression(tensor(src)).slice(0, n).select(
            Above(Int16.max), Transform[True](60)
        )
        enqueue(ctx, none, Compact(), work)
        ctx.synchronize()
        with work.count().map_to_host() as size:
            assert_equal(TileTensor(size, row_major(1))[0], Int64(0))
        with work._storage.scratch.map_to_host() as scratch:
            for i in range(len(scratch)):
                assert_equal(TileTensor(scratch, row_major(len(scratch)))[i], Int64(91))
        with work.output().map_to_host() as out:
            for i in range(35):
                assert_equal(TileTensor(out, row_major(35))[i], Int32(-11))
    var bad = slot[0]().slice(0, 1, Int.max).slice(0, 0)
    var invalid = False
    try:
        _ = bad.bind(tensor(src))
    except:
        invalid = True
    assert_true(invalid)
    var rejected = False
    try:
        _ = Expression(tensor(src)).slice(0, 71)
    except:
        rejected = True
    assert_true(rejected)
