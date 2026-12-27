"""Use native MAX tensors through public FP Mojo imports only."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from fp.callables import Unary
from fp_gpu import CompactWorkspace, enqueue_compact, enqueue_into


@fieldwise_init
struct Above(Unary, Copyable):
    comptime Arg = Int16
    comptime Out = Bool
    var cutoff: Int16

    def call(self, var arg: Int16) -> Bool:
        return arg > self.cutoff


@fieldwise_init
struct Transform[divide: Bool](Unary, Copyable):
    comptime Arg = Int16
    comptime Out = Int32
    var value: Int32

    def call(self, var arg: Int16) -> Int32:
        comptime if Self.divide:
            return self.value // Int32(arg)
        else:
            return self.value + Int32(arg)


def shift(x: Int32) -> Transform[False]:
    return Transform[False](x)


def guarded(x: Int32) -> Tuple[Above, Transform[True]]:
    return (Above(0), Transform[True](x))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("public array submission requires a GPU")
    comptime n = 129
    var host = ctx.enqueue_create_host_buffer[.int16](n)
    var input = ctx.enqueue_create_buffer[.int16](n)
    var output = ctx.enqueue_create_buffer[.int32](n + 1)
    var work = CompactWorkspace[.int16, .int32].allocate(ctx, n)
    var items = TileTensor(host, row_major[n]())
    for i in range(n):
        items[i] = Int16(i % 5 - 2)
    ctx.enqueue_copy(input, host)
    for size in [1, 31, 32, 33, n]:
        var src = TileTensor(input, row_major(size)).as_imm()
        var arg = Int32(size + 30)
        output.enqueue_fill(Int32(-1))
        work.output().enqueue_fill(Int32(-2))
        enqueue_into[Int32, Transform[False], shift](
            ctx, src, arg, TileTensor(output, row_major(n + 1))
        )
        enqueue_compact[Int32, Above, Transform[True], guarded](ctx, src, arg, work)
        ctx.synchronize()
        var written = 0
        with output.map_to_host() as data:
            var got = TileTensor(data, row_major(n + 1))
            for i in range(size):
                assert_equal(got[i], arg + Int32(items[i]))
            assert_equal(got[size], Int32(-1))
        with work.output().map_to_host() as data:
            var got = TileTensor(data, row_major(n))
            for i in range(size):
                if items[i] > 0:
                    assert_equal(got[written], arg // Int32(items[i]))
                    written += 1
            assert_equal(got[written], Int32(-2))
        with work.count().map_to_host() as data:
            assert_equal(TileTensor(data, row_major[1]())[0], Int64(written))
    var failed = False
    output.enqueue_fill(Int32(-1))
    try:
        enqueue_into[Int32, Transform[False], shift](
            ctx, TileTensor(input, row_major[n]()).as_imm(), Int32(5),
            TileTensor(output, row_major[n - 1]())
        )
    except:
        failed = True
    assert_true(failed)
    ctx.synchronize()
    with output.map_to_host() as data:
        var got = TileTensor(data, row_major(n + 1))
        for i in range(n + 1):
            assert_equal(got[i], Int32(-1))
