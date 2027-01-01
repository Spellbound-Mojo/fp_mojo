"""Compose FP jobs with native NuMax softmax and FFT operations."""

from numax.core import FloatLike
from numax.special import ndtr, softmax, xlogy
from max.gpu.host import DeviceContext
from std.testing import assert_equal, assert_true
from numax.core.tensor import Static, empty_like, full, zeros
from numax.fft import rfft
from fp.numax import indexed
from jobs import tensors, twice
from ordered import advance, check as check_ordered
from selection import check as check_selection
from producers import check as check_producers
from local_values import check as check_local
from composition import check as check_composition
from parameters import check as check_parameters
from destinations import check as check_destinations
from shapes import check as check_shapes


def power[T: FloatLike](re: T, im: T) -> T:
    return re * re + im * im


def spectrum(ctx: DeviceContext[]) raises:
    var raw: List[Float32] = [0.5, 0.5, 0, 0, 0, 0, 0, 0]
    var samples = Static[DType.float32, 8](raw^, ctx)
    var signal = indexed().map[twice]().run(samples)

    # rfft takes the signal by move and synchronizes internally. Keep both
    # returned owners alive until the FP consumer has finished reading them.
    var (real, imag) = rfft[gpu=True](signal^)
    assert_true(not real.on_host() and not imag.on_host())
    var energy = indexed().zip_with[power](indexed[1]())
    var bins = empty_like(real)
    energy.run_into(bins, real, imag)
    var values = bins.to_host()
    _ = samples^

    # |1 + exp(-2 pi i k / 8)|^2 = 2 + 2 cos(2 pi k / 8).
    var expected: List[Float32] = [4, 3.41421356, 2, 0.58578644, 0]
    assert_equal(len(values), len(expected))
    for i in range(len(values)):
        assert_true(abs(values[i] - expected[i]) < 1e-5)


def scale[T: FloatLike](x: T, factor: T) -> T:
    return x * factor


def probabilities(ctx: DeviceContext[]) raises:
    """Keep the two input rows intact through a NuMax softmax and two maps."""
    var raw: List[Float32] = [500, 500, 500, 500, -500, -500, -500, -501]
    var x = Static[DType.float32, 2, 4](raw^, ctx)
    var logits = indexed().map[twice]().run(x)
    var probs = softmax[gpu=True](logits)
    var percentages = empty_like(probs)
    indexed().map[scale](Float32(100)).run_into(percentages, probs)
    var values = percentages.to_host()
    _ = (x^, probs^)
    # The first row is uniform. The last logit in row two is two below its peers.
    var expected: List[Float32] = [25, 25, 25, 25, 31.894516, 31.894516, 31.894516, 4.316453]
    assert_equal(len(values), len(expected))
    for i in range(len(values)):
        assert_true(abs(values[i] - expected[i]) < 1e-4)


def typed_power(var a: Float32, var b: Float32) -> Float32:
    return power(a, b)


def check_residency(ctx: DeviceContext[]) raises:
    var host = zeros[DType.float32, 17]()
    var device = zeros[DType.float32, 17](ctx)
    check_ordered(device.context())
    check_selection(device.context())
    check_producers(device.context())
    check_local(device.context())
    check_composition(device.context())
    check_parameters(device.context())
    check_destinations(device.context())
    check_shapes(device.context())
    var seeds = Static[.int32, 2]([1, 2])
    var items = Static[.int16, 2]([3, 4], ctx)
    var mixed = False
    try:
        _ = indexed().scan[advance](2).run(seeds, items)
    except e:
        mixed = "context" in String(e)
    assert_true(mixed)
    var mixed_zip = False
    try:
        _ = indexed().zip_with[typed_power](indexed[1]()).run(host, device)
    except e:
        mixed_zip = "context" in String(e)
    assert_true(mixed_zip)
    mixed_zip = False
    try:
        _ = indexed().zip_with[power](indexed[1]()).sum().run(host, device)
    except e:
        mixed_zip = "context" in String(e)
    assert_true(mixed_zip)
    var output = full[DType.float32, 17](-1, ctx)
    var untouched = List[Float32](length=17, fill=-1)
    var job = indexed().map[ndtr]()
    var misplaced = False
    try:
        indexed().map[twice[Float32]]().run_into(output, host)
    except e:
        misplaced = "context" in String(e)
    assert_true(misplaced)
    assert_equal(output.to_host(), untouched)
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
