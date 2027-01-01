"""Use pure `fp` pipelines, `Result`, and `Choice`/`fp.match` inside a MAX `elementwise` GPU kernel."""
from std.testing import assert_equal
from std.utils.coord import Coord
from layout import TileTensor, row_major
from max.algorithm import elementwise
from max.gpu.host import DeviceContext
import fp
from fp.adt import Cases, Choice, Data, Value
from fp.data import Err, Ok, Result
from fp.functions import flow, pipeline


@fieldwise_init
struct Positive(Copyable):
    var value: Int32


@fieldwise_init
struct NonPositive(Copyable):
    var value: Int32


struct Sign(Data):
    comptime Layer[R: Value] = Cases[Positive, NonPositive]


def classify(var x: Int32) -> Choice[Sign]:
    if x > 0:
        return Positive(x)
    return NonPositive(x)


def score_pos(p: Positive) -> Int32:
    return p.value * 2 + 1


def score_nonpos(n: NonPositive) -> Int32:
    return -n.value


def safe_step(var x: Int32) -> Result[Int32, Int32]:
    if x == 0:
        return Err(Int32(-1))
    return Ok(x + 10)


def triple(var x: Int32) -> Int32:
    return x * 3


def bump(var x: Int32) -> Int32:
    return x + 1


def apply_fp(x: Int32) -> Int32:
    """Pure, allocation-free calculation shared by CPU reference and GPU kernel."""
    var matched = fp.match(classify(x), score_pos, score_nonpos)
    return pipeline(safe_step(matched)).map(flow(triple, bump)).get_or(Int32(0))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("A GPU context is required; run on an accelerator")

    comptime N = 16
    var host_in = ctx.enqueue_create_host_buffer[DType.int32](N)
    var dev_in = ctx.enqueue_create_buffer[DType.int32](N)
    var dev_out = ctx.enqueue_create_buffer[DType.int32](N)

    var host_view = TileTensor(host_in, row_major[N]())
    for i in range(N):
        host_view[i] = Int32(i - 4)
    ctx.enqueue_copy(dev_in, host_in)

    var src = TileTensor(dev_in, row_major[N]()).as_imm()
    var dst = TileTensor(dev_out, row_major[N]())

    def kernel[width: Int, alignment: Int = 1](pos: Coord) {var src, var dst}:
        var i = Int(pos[0])
        dst[i] = apply_fp(src[i])

    elementwise[1](kernel, Coord(N), ctx)
    ctx.synchronize()

    with dev_out.map_to_host() as mapped:
        var actual = TileTensor(mapped, row_major[N]())
        for i in range(N):
            assert_equal(actual[i], apply_fp(Int32(i - 4)))
    print("elementwise GPU kernel: ok")
