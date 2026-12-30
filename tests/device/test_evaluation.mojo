"""Only a shared expensive operation writes temporary storage."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp_gpu import resident
from test_expression_host import shift, Transform


def check[uses: Int, costly: Bool](ctx: DeviceContext, n: Int) raises:
    var inputs = ctx.enqueue_create_buffer[.int16](66)
    var temp = ctx.enqueue_create_buffer[.int32](34)
    var out1 = ctx.enqueue_create_buffer[.int32](34)
    var out2 = ctx.enqueue_create_buffer[.int32](34)
    inputs.enqueue_fill(4)
    temp.enqueue_fill(-1)
    out1.enqueue_fill(-2)
    out2.enqueue_fill(-3)
    var src = TileTensor(inputs, row_major(66)).as_imm()
    var expr = resident(src).slice(0, 2*n, 2).map[Int32, Transform[False], shift](Int32(5))
    var ready = expr^.prepare[uses, costly](ctx, TileTensor(temp, row_major(34)))
    assert_equal(len(ready), n)
    ready.enqueue_into(ctx, TileTensor(out1, row_major(34)))
    comptime if uses > 1:
        ready.enqueue_into(ctx, TileTensor(out2, row_major(34)))
    ctx.synchronize()
    with temp.map_to_host() as mem:
        with out1.map_to_host() as a:
            with out2.map_to_host() as b:
                for i in range(34):
                    var active = i < n
                    assert_equal(TileTensor(a, row_major(34))[i], Int32(9 if active else -2))
                    assert_equal(TileTensor(b, row_major(34))[i], Int32(9 if active and uses > 1 else -3))
                    assert_equal(TileTensor(mem, row_major(34))[i], Int32(9 if active and uses > 1 and costly else -1))
    if n > 0:
        var failed = False
        try:
            _ = resident(src).slice(0, n).map[Int32, Transform[False], shift](Int32(5)).prepare[
                2, True
            ](ctx, TileTensor(temp, row_major(n-1)))
        except:
            failed = True
        assert_true(failed)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("evaluation requires an accelerator")
    for n in [0, 1, 33]:
        check[1, True](ctx, n)
        check[2, False](ctx, n)
        check[2, True](ctx, n)
    from fp.arrays import indexed, add, convert, multiply
    from fp_gpu import Executor
    var xs: List[Int16] = [0, 1, 2, 3, 4, 5, 6]
    comptime for index in range(2):
        comptime costly = index == 1
        var ex = Executor(ctx)
        var job = indexed[0]().slice(2, 7, 2).map(multiply(Int16(3))).fork[costly](
            add(Int16(1)), convert[.int16, .int32]()
        )
        var data = ex.upload(xs)
        var (left, right) = ex.submit(job, data)
        assert_equal(ex._store.traffic.waits, 0)
        var a = ex.read(left)
        var b = ex.read(right)
        assert_equal(a[0], 7)
        assert_equal(b[2], 18)
        assert_equal(ex._store.traffic.allocations, 4 if costly else 3)
        assert_equal(ex._store.traffic.pinned, 3)
        assert_equal(ex._store.traffic.waits, 2)
        assert_equal(ex._store.traffic.uploaded, 14)
