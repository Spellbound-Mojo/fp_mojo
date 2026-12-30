"""Apply ordinary binary and loop bodies across typed batch axes."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.control import fori_loop
from fp_gpu import Batch, resident


def combine(var a: Int32, var b: Int32) -> Int32:
    return a * 100 + b


def add(var x: Int32, var n: Int32) -> Int32:
    def increment(var i: Int, var current: Int32) -> Int32:
        return current + 1
    return fori_loop(0, Int(n), increment, x)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("vmap requires an accelerator")
    var host = ctx.enqueue_create_host_buffer[.int32](100)
    var items = TileTensor(host, row_major(100))
    for i in range(100):
        items[i] = Int32(i+1)
    var src = ctx.enqueue_create_buffer[.int32](100)
    ctx.enqueue_copy(src, host)
    var data = TileTensor(src, row_major(100)).as_imm()
    var dst = ctx.enqueue_create_buffer[.int32](100)
    for width in [0, 1, 31, 32, 33]:
        var batch = Batch(3, width)
        var x = resident(data).slice(1, 7, 2)
        var y = resident(data).slice(0, width)
        var grid = batch.vmap[.sequence, .position, Int32, combine](x^, y^)
        var projection = batch.vmap[.item, .constant, Int32, add](
            grid^, resident(data).slice(2, 3),
        )
        assert_equal(len(projection), width * 3)
        dst.enqueue_fill(-1)
        projection.enqueue_into(ctx, TileTensor(dst, row_major(100)))
        ctx.synchronize()
        with dst.map_to_host() as values:
            var result = TileTensor(values, row_major(100))
            for i in range(3):
                for j in range(width):
                    assert_equal(result[i*width+j], Int32(200*(i+1) + j + 4))
            assert_equal(result[width*3], Int32(-1))
    for mode in range(5):
        var failed = False
        try:
            var batch = Batch(0 if mode == 0 else 3, Int.max if mode == 1 else 5)
            if mode == 2:
                _ = batch.axis[.position](resident(data).slice(0, 3))
            elif mode == 3:
                _ = batch.axis[.constant](resident(data))
            else:
                _ = batch.axis[.sequence](resident(data).slice(0, 5))
        except:
            failed = True
        assert_true(failed)
