"""One axis can distribute both a pointwise projection and a recurrence."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal, assert_true
from _fp_gpu._batch import _Axis, _OnAxis, _ZipBinding
from test_record_fields import _Columns
from _fp_gpu._binding import _TensorBinding, _MappedBinding
from _fp_gpu._materialize import _enqueue_into
from test_loop_mapping import expected, recurrence, lower_bound


def calculate[loop: Bool](var start: Int16, var bound: Int32) -> Int32:
    comptime if loop:
        return recurrence[.int32, True](Int(start), bound)
    else:
        return bound - Int32(start)


def check[loop: Bool, columns: Bool = False](ctx: DeviceContext) raises:
    comptime size = 400
    var left = ctx.enqueue_create_buffer[.int16](size)
    var right = ctx.enqueue_create_buffer[.int32](size)
    var output = ctx.enqueue_create_buffer[.int32](size)
    var starts = ctx.enqueue_create_host_buffer[.int16](size)
    var bounds = ctx.enqueue_create_host_buffer[.int32](size)
    var a = TileTensor(starts, row_major[size]())
    var b = TileTensor(bounds, row_major[size]())
    for i in range(size):
        a[i] = Int16(i % 7 - 3)
        b[i] = Int32(i % 53 - 4)
    ctx.enqueue_copy(left, starts)
    ctx.enqueue_copy(right, bounds)
    var x = TileTensor(left, row_major[size]()).as_imm()
    var y = TileTensor(right, row_major[size]()).as_imm()
    var dst = TileTensor(output, row_major[size]())
    comptime L = _TensorBinding[.int16, type_of(row_major[size]()), type_of(x).origin]
    comptime R = _TensorBinding[.int32, type_of(row_major[size]()), type_of(y).origin]
    comptime Pair = _ZipBinding[_OnAxis[L], _OnAxis[R], Int32, calculate[loop]]
    comptime sentinel = Int32(-999)
    for n in [0, 1, 31, 32, 33, 129]:
        var args: Pair.Args
        comptime if columns:
            args = _Columns[L, R].fields((x, y), n, 1)
        else:
            var first = _OnAxis[L].Args(x.copy(), _Axis(1, Int32(1 + n * 2), 2))
            var second = _OnAxis[R].Args(y.copy(), _Axis(2, Int32(2 + n * 3), 3))
            args = Pair.Args(first^, second^)
        output.enqueue_fill(sentinel)
        _enqueue_into[Pair, step=2](ctx, args, dst, n)
        ctx.synchronize()
        with output.map_to_host() as data:
            var got = TileTensor(data, row_major[size]())
            for i in range(size):
                var want = sentinel
                if i % 2 == 0 and i // 2 < n:
                    var start = Int(a[1 + (i // 2 if columns else i)])
                    var upper = Int(b[1 + i // 2 if columns else 2 + (i // 2) * 3])
                    want = Int32(expected(start, upper, True) if loop else upper - start)
                assert_equal(got[i], want)
        comptime if loop:
            var shared = Int32(3)
            comptime Mapped = _MappedBinding[
                _OnAxis[R], Int32, Int, Int32, lower_bound[.int32], recurrence[.int32, True],
                origin_of(args), origin_of(shared),
            ]
            var params = Mapped.operands(ImmPointer(to=args.second), ImmPointer(to=shared))
            output.enqueue_fill(sentinel)
            _enqueue_into[Mapped](ctx, params, dst, n)
            ctx.synchronize()
            with output.map_to_host() as data:
                var got = TileTensor(data, row_major[size]())
                for i in range(n):
                    assert_equal(got[i], Int32(expected(3, Int(b[1 + i if columns else 2 + i * 3]), True)))
                assert_equal(got[n], sentinel)

    output.enqueue_fill(sentinel)
    for bad in [_Axis(0, 32, 1), _Axis(0, 34, 1), _Axis(0, 33, 0), _Axis(369, 402, 1)]:
        var args = Pair.Args(
            _OnAxis[L].Args(x.copy(), _Axis(0, 33, 1)), _OnAxis[R].Args(y.copy(), bad),
        )
        var failed = False
        try:
            _enqueue_into[Pair](ctx, args, dst, 33)
        except:
            failed = True
        assert_true(failed)
    # Even when the underlying allocation is large enough, the destination
    # view must cover the last written position, here 2 * (33 - 1).
    var valid = Pair.Args(
        _OnAxis[L].Args(x.copy(), _Axis(0, 33, 1)), _OnAxis[R].Args(y.copy(), _Axis(0, 33, 1)),
    )
    var short = TileTensor(output, row_major[64]())
    var rejected = False
    try:
        _enqueue_into[Pair, step=2](ctx, valid, short, 33)
    except:
        rejected = True
    assert_true(rejected)
    ctx.synchronize()
    with output.map_to_host() as data:
        var got = TileTensor(data, row_major[size]())
        for i in range(size):
            assert_equal(got[i], sentinel)


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("batch test requires a GPU")
    check[False](ctx)
    check[True](ctx)
    check[False, True](ctx)
    check[True, True](ctx)
