"""Generic `[T: FloatLike]` maps, fused `.sum().run(x)`, zips, broadcasts, and `Dual` AD with `fp.numax`."""
from std.testing import assert_equal, assert_true
from numax.core import Dual, FloatLike
from numax.core.tensor import Static, asarray
from numax.special import log_expit, ndtr
from fp.numax import indexed


def twice[T: FloatLike](x: T) -> T:
    return x + x


def combine[T: FloatLike](x: T, y: T) -> T:
    return x * x + y


def main() raises:
    # 1. Fused unary map and scalar sum (no intermediate vector allocated for `.sum`).
    var values: List[Float32] = [-1.0, 0.0, 1.0, 2.0]
    var xs = asarray(values^)
    var score = indexed().map[ndtr]().map[log_expit]()
    var probs = score.run(xs)
    var total = score.sum().run(xs)
    var host_probs = probs.to_host()
    assert_true(abs(host_probs[1] - log_expit(Float32(0.5))) < 1e-6)
    assert_true(abs(total - (host_probs[0] + host_probs[1] + host_probs[2] + host_probs[3])) < 1e-5)

    # 2. Allocate the zip result, then reuse it for a scalar broadcast.
    var left = Static[DType.float32, 4]([1.0, 2.0, 3.0, 4.0])
    var right = Static[DType.float32, 4]([5.0, 6.0, 7.0, 8.0])

    var zipped = indexed().map[twice]().zip_with[combine](indexed[1]())
    var out = zipped.run(left, right)
    assert_equal(out.to_host(), [Float32(9.0), 22.0, 43.0, 72.0])
    var scalar = Static[.float32, 1](left.context())
    zipped.sum().run_into(scalar, left, right)
    assert_equal(scalar.to_host(), [Float32(146)])

    var broadcast = indexed().map[combine](Float32(0.5))
    broadcast.run_into(out, left)
    assert_equal(out.to_host(), [Float32(1.5), 4.5, 9.5, 16.5])
    assert_equal(broadcast.sum().run(left), Float32(32))

    # 3. Drop back to `fp.arrays` with `.specialize` for forward-mode Dual AD.
    comptime D = Dual[Float64]
    var dx = [D(Float64(3.0), Float64(1.0))]  # x = 3, dx/dx = 1
    var dy = [D.constant(Float64(4.0))]        # y = 4, dy/dx = 0
    # f(x, y) = (2x)^2 + y = 4x^2 + y  =>  f(3, 4) = 40, df/dx = 8x = 24
    var ad_view = zipped.specialize[D]().bind(indexed(dx), indexed(dy)).into_binding()
    guard case .some(val) = ad_view.at(0) else:
        raise Error("missing Dual result")
    assert_equal(val.value, Float64(40.0))
    assert_equal(val.deriv, Float64(24.0))

    var host_a: List[Float32] = [1, 2, 3, 4]
    var host_b: List[Float32] = [5, 6, 7, 8]
    print("sum:", total)
    print("zipped[0]:", zipped.run(host_a, host_b)[0])
    print("dual value:", val.value, "deriv:", val.deriv)
