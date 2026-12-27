"""Compare a composed tensor program with the same operations on host spans."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.arrays import indexed
from fp.functions import as_binary
from fp_gpu._expression import tensor
from fp_gpu import CompactWorkspace
from test_public_arrays import Above, Transform, guarded, shift


def difference(var a: Int32, var b: Int16) -> Int16:
    return Int16(a - Int32(b))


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
        var left = tensor(src).slice(1, 70, 2).map[Int32, Transform[False], shift](Int32(2))
        var expr = left^.zip_with[Int16, difference](tensor(src).slice(0, length))
        var reference = indexed(Span(xs)).slice(1, 70, 2).map(shift(2)).zip_with(
            indexed(Span(xs)).slice(0, length), as_binary(difference)
        )
        assert_equal(len(expr), len(reference))
        dst.enqueue_fill(-77)
        expr.enqueue_into(ctx, TileTensor(dst, row_major(35)))
        if length:
            expr.enqueue_compact[Int32, Above, Transform[True], guarded](ctx, Int32(60), work)
        ctx.synchronize()
        var count = 0
        with dst.map_to_host() as values:
            with work.output().map_to_host() as packed:
                var written = TileTensor(values, row_major(35))
                var kept = TileTensor(packed, row_major(35))
                for i in range(length):
                    var want = reference.at(i).value()
                    assert_equal(written[i], want)
                    if want > 0:
                        assert_equal(kept[count], Int32(60) // Int32(want))
                        count += 1
                assert_equal(written[length], Int16(-77))
        if length:
            with work.count().map_to_host() as size:
                assert_equal(TileTensor(size, row_major(1))[0], Int64(count))
    var rejected = False
    try:
        _ = tensor(src).slice(0, 71)
    except:
        rejected = True
    assert_true(rejected)
