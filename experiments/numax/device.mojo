"""Compute power spectra with a single explicit NuMax FFT boundary."""

from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from numax.core.tensor import zeros
from numax.fft import rfft
from fp.arrays import multiply, slot
from fp_gpu import Backend, Executor, resident, tensor
from jobs import statistics


def power(re: Float32, im: Float32) -> Float32:
    return re * re + im * im


def spectrum(ctx: DeviceContext[]) raises:
    var ex = Executor(ctx, force=Backend.device)
    var raw: List[Float32] = [0.5, 0.5, 0, 0, 0, 0, 0, 0]
    var samples = ex.upload(raw)
    var signal = zeros[DType.float32, 8](ctx)
    var scale = slot().map(multiply(Float32(2)))
    ex.submit_into(scale, signal.tile(), resident(samples))
    ex.finish()

    # rfft takes the signal by move and synchronizes internally. Keep both
    # returned owners alive until the FP consumer has finished reading them.
    var (real, imag) = rfft[gpu=True](signal^)
    assert_true(not real.on_host() and not imag.on_host())
    var energy = slot().zip_with[power](slot[1]())
    var bins = ex.submit(energy, tensor(real.tile().as_imm()), tensor(imag.tile().as_imm()))
    var values = ex.read(bins)
    _ = (real^, imag^)

    # |1 + exp(-2 pi i k / 8)|^2 = 2 + 2 cos(2 pi k / 8).
    var expected: List[Float32] = [4, 3.41421356, 2, 0.58578644, 0]
    assert_equal(len(values), len(expected))
    for i in range(len(values)):
        assert_true(abs(values[i] - expected[i]) < 1e-5)


def main() raises:
    var ctx = DeviceContext()
    var ex = Executor(ctx, force=Backend.device)
    statistics(ex)
    spectrum(ctx)
