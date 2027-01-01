"""Ordinary FP jobs using numerical functions supplied by NuMax."""

from std.sys.compile import optimization_level
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true
from numax.special import log_expit, ndtr, xlogy
from max.gpu.host import DeviceContext
from numax.core import FloatLike, TensorView
from numax.core.functional import add_op, max_op
from numax.core.tensor import Static, asarray, zeros
from fp.arrays import Above, AtLeast, Count, Executor
from fp.numax import indexed


def statistics(mut ex: Executor) raises:
    var xs = List[Float32](length=67, fill=-1)
    xs[0] = 0
    xs[1] = 1
    xs[66] = 2
    var normal = indexed().map[ndtr]().specialize[Float32]()
    var cdf = ex.run(normal, xs)
    assert_equal(cdf[0], Float32(0.5))
    assert_true(abs(cdf[1] - 0.84134475) < 1e-6)
    var high = normal^.filter(AtLeast(Float32(0.95)))
    assert_equal(ex.run(high, Count(), xs), 1)

    var scores = indexed().filter(Above(Float32(0))).map[log_expit[Float32]]()
    var logs = ex.run(scores, xs)
    assert_equal(len(logs), 2)
    assert_true(abs(logs[0] + 0.31326169) < 1e-6)
    assert_true(abs(logs[1] + 0.12692801) < 1e-6)

    var weighted = indexed().zip_with[xlogy[Float32]](indexed[1]())
    var values = ex.run(weighted, xs, cdf)
    assert_equal(values[0], Float32(0))
    assert_true(abs(values[1] + 0.17275378) < 1e-6)
    assert_true(abs(values[66] + 0.04602582) < 1e-6)


def twice[T: FloatLike](x: T) -> T:
    return x + x


def combine[T: FloatLike](x: T, y: T) -> T:
    return x * x + y


def host_binary[d: DType]() raises:
    comptime T = Scalar[d]
    var first: List[T] = [1, 2, 3, 4]
    var second: List[T] = [5, 6]
    var zipped = indexed().zip_with[combine](indexed[1]()).map[twice]()
    var bound = indexed().map[combine](T(0.5)).map[twice]()
    var expected: List[T] = [12, 20]
    assert_equal(zipped.run(first, second), expected)
    assert_equal(zipped.run(Span(first), second), expected)
    assert_equal(zipped.run(first, Span(second)), expected)
    assert_equal(zipped.run(Span(second), Span(first)), [T(52), 76])
    assert_equal(zipped.specialize[T]().run(first, second), expected)
    assert_equal(bound.run(Span(first)[1:3]), [T(9), 19])
    assert_equal(bound.specialize[T]().run(second), [T(51), 73])
    assert_equal(len(zipped.run(first, Span(second)[:0])), 0)
    assert_equal(len(bound.run(Span(first)[:0])), 0)
    var out = List[T](length=4, fill=-1)
    var rejected = False
    try:
        zipped.run_into(Span(out)[1:2], first, second)
    except error:
        rejected = String(error) == "array terminal output is too short"
    assert_true(rejected)
    assert_equal(out, [T(-1), -1, -1, -1])
    zipped.run_into(out, Span(first), second)
    assert_equal(out, [T(12), 20, -1, -1])
    bound.run_into(Span(out)[1:], second)
    assert_equal(out, [T(12), 51, 73, -1])
    indexed().map[twice]().run_into(out, second)
    assert_equal(out, [T(10), 12, 73, -1])
    var lhs = indexed().map[twice]().zip_with[combine](indexed[1]())
    var rhs = indexed().zip_with[combine](indexed[1]().map[twice]())
    assert_equal(lhs.run(first, second), [T(9), 22])
    assert_equal(rhs.run(first, second), [T(11), 16])


def tensors(ctx: DeviceContext.Optional = DeviceContext.NoneValue) raises:
    """The same numerical job accepts native owners and their borrowed tiles."""
    _totals(ctx)
    var values: List[Float32] = [-1, 0, 1, 2]
    var owner = asarray(values^, ctx)
    var view = TensorView(owner.tile(), owner.context())
    var job = indexed().map[ndtr]()
    var custom = indexed().map[twice]()
    var original: List[Float32] = [-1, 0, 1, 2]
    var on_input = custom.run(view)
    assert_true(on_input.on_host() == owner.on_host())
    assert_equal(on_input.to_host(), custom.run(original))
    assert_equal(custom.run(Span(original)[1:]), [Float32(0), 2, 4])
    var selected = custom^.filter(Above(Float32(0)))
    assert_equal(selected.run(view).to_host(), [Float32(2), 4])
    var first = job.run(owner)
    var combined = job.map[log_expit]()
    var second = combined.run(view)
    assert_true(first.on_host() == owner.on_host())
    assert_true(second.on_host() == owner.on_host())
    assert_equal(first.size(), owner.size())
    assert_equal(second.size(), owner.size())
    var a = first.to_host()
    var b = second.to_host()
    for i in range(len(a)):
        assert_true(abs(b[i] - log_expit(a[i])) < 1e-6)
    assert_equal(a[1], Float32(0.5))
    assert_true(abs(a[2] - 0.84134475) < 1e-6)
    var can_sum = True
    comptime if CompilationTarget.is_macos() and Int(optimization_level) < 2:
        can_sum = owner.on_host()
    if can_sum:
        assert_true(abs(job.sum(view) - (a[0] + a[1] + a[2] + a[3])) < 1e-6)
    else:
        var rejected = False
        try:
            _ = job.sum(view)
        except error:
            rejected = "-O2" in String(error)
        assert_true(rejected)
    _ = owner^

    # Exercise a scalar remainder and both sides of NuMax's threading
    # threshold. A single map_kernel must see the entire composed function.
    for n in [0, 1, 67, 65537]:
        var samples = List[Float32](length=n, fill=0)
        for i in range(n):
            samples[i] = Float32(i % 19 - 9) / 3
        var input = asarray(Span(samples), ctx)
        var output = combined.run(input)
        assert_true(output.on_host() == input.on_host())
        var scores = output.to_host()
        assert_equal(len(scores), n)
        var expected = Float64(0)
        for i in range(n):
            var score = log_expit(ndtr(samples[i]))
            assert_true(abs(scores[i] - score) < 2e-6)
            expected += Float64(score)
        if n == 0:
            assert_equal(combined.sum(input), Float32(0))
        elif can_sum:
            var actual = combined.sum(input)
            assert_true(abs(Float64(actual) - expected) < 2e-5 * abs(expected))
        _ = input^

    var matrix = zeros[DType.float32, 3, 5](ctx)
    var transformed = combined.run(matrix)
    comptime assert type_of(transformed) == type_of(matrix)
    var flat = transformed.to_host()
    assert_equal(len(flat), 15)
    assert_true(abs(flat[14] - log_expit(Float32(0.5))) < 1e-6)
    _ = matrix^

    var data = List[Float32](length=17, fill=0)
    for i in range(len(data)):
        data[i] = Float32(i - 8) / 8
    var left = Static[DType.float32, 17](data.copy(), ctx)
    var right = zeros[DType.float32, 17](ctx)
    var result = zeros[DType.float32, 17](ctx)
    if can_sum:
        assert_equal(job.sum(right), Float32(8.5))
        assert_equal(job.sum().run(right), Float32(8.5))
    job.run_into(right, left)
    combined.run_into(left, right)
    var paired = indexed().zip_with[xlogy](indexed[1]())
    paired.run_into(result, left, right)
    var pairs = result.to_host()
    var bound = indexed().map[xlogy](Float32(0.5))
    bound.run_into(result, left)
    var weighted = result.to_host()
    for i in range(len(data)):
        var prob = ndtr(data[i])
        var score = log_expit(ndtr(prob))
        assert_true(abs(pairs[i] - xlogy(score, prob)) < 2e-6)
        assert_true(abs(weighted[i] - xlogy(score, Float32(0.5))) < 2e-6)

    # One user-defined binary operation, either two arrays or a scalar.
    # The same unary continuation also runs on the width-one remainder.
    var both = indexed().zip_with[combine](indexed[1]()).map[twice]()
    both.run_into(result, left, right)
    var fused = result.to_host()
    var fixed = indexed().map[combine](Float32(0.5)).map[twice]()
    fixed.run_into(result, left)
    var broadcast = result.to_host()
    var allocated = both.run(left, right)
    var scaled = fixed.run(left)
    assert_true(allocated.context() == left.context() and scaled.context() == left.context())
    assert_equal(allocated.to_host(), fused)
    assert_equal(scaled.to_host(), broadcast)
    # The concrete FP job is the reference for numerical composition.
    # Use the same stored inputs so device math rounding is immaterial.
    var a_values = left.to_host()
    var b_values = right.to_host()
    # NuMax's own generic operations use the same path as user functions.
    var added = indexed().zip_with[add_op](indexed[1]())
    var clamped = indexed().map[max_op](Float32(0.5))
    added.run_into(result, left, right)
    assert_equal(result.to_host(), added.run(a_values, b_values))
    clamped.run_into(result, right)
    assert_equal(result.to_host(), clamped.run(b_values))
    var zip_reference = indexed().zip_with[combine[Float32]](indexed[1]()).map[twice[Float32]]()
    var scalar_reference = indexed().map[combine[Float32]](Float32(0.5)).map[twice[Float32]]()
    var expected_zip = zip_reference.run(a_values, b_values)
    var expected_scalar = scalar_reference.run(a_values)
    for i in range(len(data)):
        assert_true(abs(fused[i] - expected_zip[i]) < 3e-6)
        assert_true(abs(broadcast[i] - expected_scalar[i]) < 3e-6)

    # Distinct transforms expose swapped operands and lost continuations.
    var transformed_zip = indexed().map[twice]().zip_with[combine](
        indexed[1]().map[twice]().map[twice]()
    ).map[twice]()
    transformed_zip.run_into(result, left, right)
    var actual_zip = result.to_host()
    var host_zip = transformed_zip.run(a_values, b_values)
    var before_scalar = indexed().map[twice]().map[combine](Float32(0.5))
    before_scalar.run_into(result, left)
    var actual_scalar = result.to_host()
    for i in range(len(data)):
        var x = twice(a_values[i])
        var y = twice(twice(b_values[i]))
        var value = twice(combine(x, y))
        assert_true(abs(host_zip[i] - value) < 3e-6)
        assert_true(abs(actual_zip[i] - value) < 3e-6)
        assert_true(abs(actual_scalar[i] - combine(x, Float32(0.5))) < 3e-6)


def _totals(ctx: DeviceContext.Optional) raises:
    var zipped = indexed().map[twice]().zip_with[combine](indexed[1]()).map[twice]()
    var paired = zipped.sum()
    var fixed = indexed().map[combine](Float32(-3)).map[twice]()
    var bound = fixed.sum()
    for n in [0, 1, 31, 65535, 65536, 65539]:
        var a = List[Float32](length=n, fill=0)
        var b = List[Float32](length=n, fill=0)
        var pairs = Float32(0)
        var single = Float32(0)
        for i in range(n):
            a[i] = Float32(i % 5)
            b[i] = Float32(i % 13 - 3)
            pairs += 2 * (4 * a[i] * a[i] + b[i])
            single += 2 * (a[i] * a[i] - 3)
        var x = asarray(Span(a), ctx)
        var owner = asarray(Span(b), ctx)
        var y = TensorView(owner.tile(), owner.context())
        assert_equal(zipped.run(x, y).to_host(), zipped.run(a, b))
        assert_equal(fixed.run(x).to_host(), fixed.run(a))
        if n and x.context().api() == "metal" and Int(optimization_level) < 2:
            var rejected = False
            try:
                _ = paired.run(x, y)
            except e:
                rejected = "-O2" in String(e)
            assert_true(rejected)
        else:
            assert_equal(paired.run(x, y), pairs)
            assert_equal(bound.run(x), single)
        if n == 31:
            var shorter = asarray(Span(b)[:30], ctx)
            var mismatch = False
            try:
                _ = paired.run(x, shorter)
            except e:
                mismatch = "equal lengths" in String(e)
            assert_true(mismatch)
