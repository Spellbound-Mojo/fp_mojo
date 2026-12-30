"""Write nested pure results through the public dense terminal."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import Dense, Expression
from fp_gpu import ProductWords, ScalarWords, enqueue, resident
from test_pure_host import Local, inputs, n, reference


comptime PairWords = ProductWords[ScalarWords[.int32], ScalarWords[.int32]]
comptime Words = ProductWords[PairWords, PairWords]
comptime size = Words.Size * n


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("pure array checks require a GPU")
    var host = ctx.enqueue_create_host_buffer[.int32](n)
    var data = ctx.enqueue_create_buffer[.int32](n)
    var result = ctx.enqueue_create_buffer[.int32](size + 1)
    var values = TileTensor(host, row_major(n))
    var xs = inputs()
    for i in range(n):
        values[i] = xs[i]
    ctx.enqueue_copy(data, host)
    var input = TileTensor(data, row_major(n)).as_imm()
    for delta in [Int32(-4), 0, 3]:
        var cpu = reference(xs, delta)
        var job = Expression(resident(input)).map(Local(delta))
        result.enqueue_fill(-91)
        var failed = False
        try:
            enqueue[Words](ctx, job, Dense(), TileTensor(result, row_major(size - 1)))
        except:
            failed = True
        assert_true(failed)
        ctx.synchronize()
        with result.map_to_host() as untouched:
            for i in range(size + 1):
                assert_equal(TileTensor(untouched, row_major(size + 1))[i], Int32(-91))
        enqueue[Words](ctx, job, Dense(), TileTensor(result, row_major(size + 1)))
        ctx.synchronize()
        with result.map_to_host() as mapped:
            var actual = TileTensor(mapped, row_major(size + 1))
            for i in range(n):
                comptime for j in range(Words.Size):
                    assert_equal(actual[Words.Size * i + j], cpu[i][j//2][j%2])
            assert_equal(actual[size], Int32(-91))
