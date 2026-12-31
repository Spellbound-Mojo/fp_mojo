"""Compose FP jobs with native NuMax softmax and FFT operations."""

from layout import TileTensor, row_major
from numax.special import ndtr, softmax, xlogy
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from numax.core.tensor import full, zeros
from numax.fft import rfft
from fp.arrays import multiply
from fp_numax import indexed
from fp_gpu import Executor
from jobs import tensors


def power(re: Float32, im: Float32) -> Float32:
    return re * re + im * im


def spectrum(ctx: DeviceContext[]) raises:
    var ex = Executor(ctx)
    var raw: List[Float32] = [0.5, 0.5, 0, 0, 0, 0, 0, 0]
    var samples = ex.upload(raw)
    var signal = zeros[DType.float32, 8](ctx)
    var scale = indexed().map(multiply(Float32(2)))
    ex.submit_into(scale, signal.tile(), samples)
    ex.finish()

    # rfft takes the signal by move and synchronizes internally. Keep both
    # returned owners alive until the FP consumer has finished reading them.
    var (real, imag) = rfft[gpu=True](signal^)
    assert_true(not real.on_host() and not imag.on_host())
    var energy = indexed().zip_with[power](indexed[1]())
    var bins = ex.submit(energy, real.tile(), imag.tile())
    var values = ex.read(bins)
    _ = (real^, imag^)

    # |1 + exp(-2 pi i k / 8)|^2 = 2 + 2 cos(2 pi k / 8).
    var expected: List[Float32] = [4, 3.41421356, 2, 0.58578644, 0]
    assert_equal(len(values), len(expected))
    for i in range(len(values)):
        assert_true(abs(values[i] - expected[i]) < 1e-5)


def probabilities(ctx: DeviceContext[]) raises:
    """Apply MAX's row-wise softmax between two flat FP jobs on the same stream."""
    var ex = Executor(ctx)
    var raw: List[Float32] = [500, 500, 500, 500, -500, -500, -500, -501]
    var x = ex.upload(raw)
    var logits = ctx.enqueue_create_buffer[DType.float32](len(raw))
    var probs = ctx.enqueue_create_buffer[DType.float32](len(raw))
    ex.submit_into(indexed().map(multiply(Float32(2))), logits, x)
    comptime rows = row_major[2, 4]()
    softmax[DType.float32, type_of(rows), "gpu"](
        TileTensor(logits, rows).as_imm(), TileTensor(probs, rows), ctx=ctx
    )
    var percent = ex.submit(indexed().map(multiply(Float32(100))), probs)
    var values = ex.read(percent)
    _ = (x^, logits^, probs^)
    # The first row is uniform. The last logit in row two is two below its peers.
    var expected: List[Float32] = [25, 25, 25, 25, 31.894516, 31.894516, 31.894516, 4.316453]
    assert_equal(len(values), len(expected))
    for i in range(len(values)):
        assert_true(abs(values[i] - expected[i]) < 1e-4)


def check_residency(ctx: DeviceContext[]) raises:
    var host = zeros[DType.float32, 17]()
    var device = zeros[DType.float32, 17](ctx)
    var output = full[DType.float32, 17](-1, ctx)
    var untouched = List[Float32](length=17, fill=-1)
    var job = indexed().map[ndtr]()
    var on_cpu = job.run(host)
    assert_true(on_cpu.on_host())
    var failed = False
    try:
        job.run_into(host, device)
    except error:
        failed = "context" in String(error)
    assert_true(failed)
    assert_equal(host[0], Float32(0))
    failed = False
    try:
        indexed().zip_with[xlogy](indexed[1]()).run_into(output, device, host)
    except error:
        failed = "context" in String(error)
    assert_true(failed)
    assert_equal(output.to_host(), untouched)
    # Neither the order of the inputs nor the destination can authorize
    # a transfer. Check the other direction with a host source.
    failed = False
    try:
        indexed().map[xlogy](Float32(1)).run_into(output, host)
    except error:
        failed = "context" in String(error)
    assert_true(failed)
    assert_equal(output.to_host(), untouched)


def main() raises:
    var ctx = DeviceContext()
    tensors(ctx)
    check_residency(ctx)
    probabilities(ctx)
    spectrum(ctx)
