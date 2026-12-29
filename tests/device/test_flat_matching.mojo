"""Compare guarded flat dispatch with native union matching at the same boundary."""

import fp
from fp.data import Err, Ok, Result
from layout import TileTensor, ImmTileTensor, MutTileTensor, row_major
from max.gpu import global_idx
from max.gpu.host import DeviceContext
from std.testing import assert_equal


union Alternative:
    case success(Int32)
    case failure(Int32)


def native(item: Alternative) -> Int64:
    match item:
        case .success(x):
            if x > 10:
                return 100 + Int64(x)
            if x > 0:
                return 10 + Int64(x)
            return Int64(x)
        case .failure(code):
            return -1000 - Int64(code)


def shared(item: Result[Int32, Int32]) -> Int64:
    return fp.match(item,
        fp.when[lambda (x: Ok[Int32]): x.value > 10,
                lambda (x: Ok[Int32]) -> Int64: 100 + Int64(x.value)],
        fp.when[lambda (x: Ok[Int32]): x.value > 0,
                lambda (x: Ok[Int32]) -> Int64: 10 + Int64(x.value)],
        lambda (x: Ok[Int32]) -> Int64: Int64(x.value),
        lambda (e: Err[Int32]) -> Int64: -1000 - Int64(e.value))


comptime count = 131
comptime Input = type_of(row_major[3 * count]())
comptime Output = type_of(row_major[2 * count]())


# Keep the payload access at the use site. In a separate function O0
# Metal returned zeros for both the native and FP payloads on M2 Max.
@inline(.always)
def read(
    src: ImmTileTensor[.int32, Input, _], i: Int, field: Int, mut trace: Int64,
) -> Int32:
    # Record every logical payload read, including repeated reads.
    trace = trace * 10 + Int64(field)
    return src[field * count + i]


def evaluate[use_fp: Bool](
    src: ImmTileTensor[.int32, Input, _], i: Int, mut trace: Int64,
) -> Int64:
    var tag = src[i]
    if tag == 0:
        var value = read(src, i, 1, trace)
        comptime if use_fp:
            return shared(Ok(value))
        else:
            return native(.success(value))
    if tag == 1:
        var error = read(src, i, 2, trace)
        comptime if use_fp:
            return shared(Err(error))
        else:
            return native(.failure(error))
    # Reject malformed external tags without constructing either variant.
    # This signal lies outside both admitted Int32 result ranges.
    return Int64.min


def kernel[use_fp: Bool, origin: ImmOrigin](
    src: ImmTileTensor[.int32, Input, origin],
    dst: MutTileTensor[.int64, Output, MutUnsafeUntrackedOrigin],
):
    var i = global_idx.x
    if i < count:
        var trace = Int64(0)
        dst[i] = evaluate[use_fp](src, i, trace)
        dst[count + i] = trace


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("flat matching requires an accelerator")
    var data = ctx.enqueue_create_host_buffer[.int32](3 * count)
    var host = TileTensor(data, row_major[3 * count]())
    for i in range(count):
        var tag = Int32(i % 5 - 1)
        host[i] = tag
        host[count + i] = Int32(i - 8) if tag == 0 else Int32.min
        host[2 * count + i] = Int32(i + 1) if tag == 1 else Int32.max
    var src = ctx.enqueue_create_buffer[.int32](3 * count)
    var dst = ctx.enqueue_create_buffer[.int64](2 * count)
    ctx.enqueue_copy(src, data)
    var inputs = TileTensor(src, row_major[3 * count]()).as_imm()
    var outputs = TileTensor(dst, row_major[2 * count]())
    comptime for use_fp in range(2):
        dst.enqueue_fill(777)
        ctx.enqueue_function[kernel[Bool(use_fp), type_of(inputs).device_type.origin]](inputs, outputs, grid_dim=2, block_dim=128)
        ctx.synchronize()
        with dst.map_to_host() as result:
            var actual = TileTensor(result, row_major[2 * count]())
            for i in range(count):
                var trace = Int64(0)
                var expected = evaluate[False](host.as_imm(), i, trace)
                var tag = host[i]
                assert_equal(trace, Int64(1 if tag == 0 else 2 if tag == 1 else 0))
                if trace == 0:
                    assert_equal(expected, Int64.min)
                var other = Int64(0)
                assert_equal(evaluate[True](host.as_imm(), i, other), expected)
                assert_equal(other, trace)
                assert_equal(actual[i], expected)
                assert_equal(actual[count + i], trace)
