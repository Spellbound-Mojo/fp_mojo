"""Compose `fp.numax` plans with NuMax `softmax` and `rfft` on CPU or GPU."""
from std.testing import assert_equal, assert_true
from max.gpu.host import DeviceContext
from numax.core import FloatLike
from numax.core.tensor import Static, empty_like
from numax.fft import rfft
from numax.special import softmax
from fp.numax import indexed


def twice[T: FloatLike](x: T) -> T:
    return x + x


def scale[T: FloatLike](x: T, factor: T) -> T:
    return x * factor


def power[T: FloatLike](re: T, im: T) -> T:
    return re * re + im * im


def run_pipeline[gpu: Bool](ctx: DeviceContext.Optional = DeviceContext.NoneValue) raises:
    # 1. Scale logits -> softmax -> percentage broadcast.
    var raw: List[Float32] = [500, 500, 500, 500, -500, -500, -500, -501]
    var x = Static[DType.float32, 2, 4](raw^, ctx)
    var logits = indexed().map[twice]().run(x)
    var probs = softmax[gpu=gpu](logits)
    var percentages = empty_like(probs)
    indexed().map[scale](Float32(100.0)).run_into(percentages, probs)
    var pct = percentages.to_host()
    # Keep queued inputs alive until downstream consumers synchronize.
    _ = (x^, probs^)
    assert_true(abs(pct[0] - 25.0) < 1e-4)
    assert_true(abs(pct[7] - 4.316453) < 1e-4)

    # 2. Scale signal -> real FFT -> fused complex power spectrum |re^2 + im^2|.
    var samples = Static[DType.float32, 8]([0.5, 0.5, 0, 0, 0, 0, 0, 0], ctx)
    var signal = indexed().map[twice]().run(samples)
    var (real, imag) = rfft[gpu=gpu](signal^)
    var bins = empty_like(real)
    indexed().zip_with[power](indexed[1]()).run_into(bins, real, imag)
    var spectrum = bins.to_host()
    _ = samples^
    assert_equal(len(spectrum), 5)
    assert_true(abs(spectrum[0] - 4.0) < 1e-5)
    assert_true(abs(spectrum[4] - 0.0) < 1e-5)

    print("row0[0]:", pct[0], "row1[3]:", pct[7], "spectrum[0]:", spectrum[0])


def main() raises:
    # Run on CPU by default; pass a GPU DeviceContext with `run_pipeline[gpu=True](ctx)`.
    run_pipeline[gpu=False]()
