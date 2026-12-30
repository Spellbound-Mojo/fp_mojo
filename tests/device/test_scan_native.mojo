"""Compare every native batched output and final carry with host scan."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.control import scan
from support.recurrence import advance, enqueue


def check[dtype: DType, reverse: Bool](ctx: DeviceContext, batches: Int, n: Int) raises:
    comptime T = Scalar[dtype]
    var count = n * batches
    var source = ctx.enqueue_create_buffer[dtype](count + 1)
    var first = ctx.enqueue_create_buffer[dtype](batches)
    var second = ctx.enqueue_create_buffer[dtype](batches)
    var final = ctx.enqueue_create_buffer[dtype](2 * batches + 1)
    var output = ctx.enqueue_create_buffer[dtype](count + 1)
    var host = ctx.enqueue_create_host_buffer[dtype](count + 1)
    var values = TileTensor(host, row_major(count + 1))
    for j in range(count + 1):
        values[j] = T(j % 37 - 8)
    ctx.enqueue_copy(source, host)
    var seeds = ctx.enqueue_create_host_buffer[dtype](batches)
    var initial = TileTensor(seeds, row_major(batches))
    for batch in range(batches):
        initial[batch] = T(5 + batch)
    ctx.enqueue_copy(first, seeds)
    second.enqueue_fill(T(2))
    final.enqueue_fill(T(-999))
    output.enqueue_fill(T(-999))
    var src = TileTensor(source, row_major(count + 1)).as_imm()
    var a = TileTensor(first, row_major(batches)).as_imm()
    var b = TileTensor(second, row_major(batches)).as_imm()
    var dst = TileTensor(output, row_major(count + 1))
    var states = TileTensor(final, row_major(2 * batches + 1))
    enqueue[reverse](ctx, src, a, b, states, dst, n, batches)
    ctx.synchronize()
    with final.map_to_host() as ends:
        with output.map_to_host() as items:
            var last = TileTensor(ends, row_major(2 * batches + 1))
            var results = TileTensor(items, row_major(count + 1))
            for batch in range(batches):
                var xs = List[T]()
                for i in range(n):
                    xs.append(values[batch * n + i])
                var (carry, emitted) = scan(advance[dtype], (T(5 + batch), T(2)), xs^, reverse=reverse)
                assert_equal(last[2 * batch], carry[0])
                assert_equal(last[2 * batch + 1], carry[1])
                for i in range(n):
                    assert_equal(results[batch * n + i], emitted[i])
            assert_equal(last[2 * batches], T(-999))
            assert_equal(results[count], T(-999))
    if n == 33:
        final.enqueue_fill(T(-997))
        output.enqueue_fill(T(-998))
        for mode in range(5):
            var failed = False
            try:
                var short = TileTensor(output, row_major(count - 1 if mode == 0 else count))
                var end = TileTensor(final, row_major(2 * batches - Int(mode == 1)))
                enqueue[reverse](ctx, src, a, b, end, short,
                                 -1 if mode == 2 else n + Int(mode == 3), batches + Int(mode == 4))
            except:
                failed = True
            assert_true(failed)
        ctx.synchronize()
        with final.map_to_host() as ends:
            var last = TileTensor(ends, row_major(2 * batches + 1))
            for i in range(2 * batches + 1):
                assert_equal(last[i], T(-997))
        with output.map_to_host() as items:
            var results = TileTensor(items, row_major(count + 1))
            for i in range(count + 1):
                assert_equal(results[i], T(-998))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("batched scan requires an accelerator")
    for width in [0, 1, 31, 32, 33, 1025]:
        check[.int16, False](ctx, 3, width)
        check[.int32, True](ctx, 129 if width == 33 else 4, width)
