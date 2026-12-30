"""One generic job. Its host client needs neither MAX nor a GPU."""

from std.builtin.device_passable import DevicePassable, DeviceTypeEncoder
from std.memory import MutOpaquePointer
from std.testing import assert_equal, assert_true
from fp.arrays import Above as Greater, ArrayBinding, Expression, indexed, slot, stage
from fp.callables import Binary, Unary
from fp.arrays import ArrayJob, ArraySource, Execution, Executor, Dense, Count, Compact, Backend, source, convert, add, subtract


trait Fields(DevicePassable, Copyable):
    """These test stages have only native scalar fields."""
    comptime device_type = Self

    def _to_device_type(self, mut encoder: Some[DeviceTypeEncoder], target: MutOpaquePointer[_]):
        encoder.encode_fields[Self](self, target)


def offset_by(var x: Int16, var n: Int32) -> Int32:
    return n + Int32(x)


def divide_into(var x: Int16, var n: Int32) -> Int32:
    return n // Int32(x)


def difference(var a: Int32, var b: Int16) -> Int16:
    return Int16(a - Int32(b))


@fieldwise_init
struct Difference(Binary, Fields):
    comptime First = Int32
    comptime Second = Int16
    comptime Out = Int16

    def call(self, var a: Int32, var b: Int16) -> Int16:
        return difference(a, b)


comptime Above = Greater[.int16]


@fieldwise_init
struct Transform[divide: Bool](Unary, Fields):
    comptime Arg = Int16
    comptime Out = Int32
    var value: Int32

    def call(self, var arg: Int16) -> Int32:
        comptime if Self.divide:
            return divide_into(arg, self.value)
        else:
            return offset_by(arg, self.value)


def shift(x: Int32) -> Transform[False]:
    return Transform[False](x)


def job[L: ArrayBinding, R: ArrayBinding](
    var left: Expression[L], var right: Expression[R], offset: Int32, numerator: Int32,
) raises -> L.Sliced.Mapped[Transform[False]].Zipped[R, Difference].Selected[Above, Transform[True]]:
    var stop = len(left)
    return left^.slice(1, stop, 2).map(shift(offset)).zip_with(
        right^, Difference()
    ).select(Above(0), Transform[True](numerator))


@fieldwise_init
struct HostOffset(Unary, Copyable):
    comptime Arg = Int16
    comptime Out = Int32
    var offsets: List[Int32]

    def call(self, var x: Int16) -> Int32:
        return Int32(x) + self.offsets[0]


def guarded_divide(var x: Int32, var numerator: Int32) -> Int32:
    return numerator // x


def evaluate[E: Execution, J: ArrayJob, *Xs: Sized & Movable & Deinitable](
    mut ex: E, job: J, *inputs: *Xs,
) raises -> type_of(ex.run(job, *inputs)):
    return ex.run(job, *inputs)


def shared_job[E: Execution, Y: ArraySource](
    mut ex: E, rhs: Y, backend: Backend, shift_by: Int32,
) raises -> Int:
    # The shorter right slot occurs twice. A mirror changes only the
    # binding, never the expression or the result requested by the caller.
    var xs = List[Int16](length=len(rhs)+3, fill=0)
    for i in range(len(xs)):
        xs[i] = Int16(i % 7)
    var left = source(xs)
    var producer = slot[0]().map(convert[.int16, .int32]()).map(add(shift_by)).zip_with(
        slot[1](), subtract[.int32]()
    ).zip_with(slot[1](), subtract[.int32]())
    var plan = ex.explain(producer, left, rhs)
    assert_true(plan.decision.backend == backend)
    var dense = evaluate(ex, producer, left, rhs)
    assert_equal(len(dense), len(rhs))
    var query = producer^.select(Greater(Int32(0)), stage[guarded_divide](Int32(60)))
    var count = ex.explain(query, Count(), left, rhs)
    var compact = ex.explain(query, left, rhs)
    assert_true(count.decision.backend == backend and compact.decision.backend == backend)
    var hits = ex.run(query, Count(), left, rhs)
    var values = evaluate(ex, query, left, rhs)
    assert_equal(len(values), hits)
    var j = 0
    for i in range(len(dense)):
        var expected = Int32(xs[i]) + shift_by - 2
        assert_equal(dense[i], expected)
        if expected > 0:
            assert_equal(values[j], Int32(60) // expected)
            j += 1
    assert_equal(hits, j)
    return hits


def check_width[E: Execution, //, d: DType](mut ex: E, backend: Backend, width: Int) raises:
    # Independent expected sizes exercise both signs, tails and a nonzero
    # input offset. Every instantiation submits the same logical operations.
    comptime T = Scalar[d]
    var xs = List[T](length=260, fill=0)
    for i in range(257):
        xs[i+2] = T(i % 5)
    var job = slot[0]().slice(2, 259).map(add(T(1))).select(Greater(T(3)), add(T(2)))
    var detail = ex.explain(job, Compact(), source(xs))
    assert_true(detail.decision.backend == backend)
    assert_equal(detail.upload_bytes, 257 * width)
    assert_equal(detail.download_bytes, 8 + 257 * width)
    var values = ex.run(job, Compact(), source(xs))
    assert_equal(len(values), 102)
    for i in range(len(values)):
        assert_equal(values[i], T(6 + i % 2))


def keep_divisor(var x: Int16) -> Bool:
    return divide_into(x, 60) != 30


def check_guards[E: Execution](mut ex: E, backend: Backend) raises:
    # A zero at the front and in the tail must never reach either division.
    var xs = List[Int16](length=257, fill=0)
    for i in range(len(xs)):
        xs[i] = Int16(i % 8)
    var split = slot().fork(add(Int16(1)), convert[.int16, .int32]())
    var (shifted, widened) = evaluate(ex, split, xs)
    comptime assert type_of(shifted) == List[Int16] and type_of(widened) == List[Int32]
    assert_equal(shifted[3], 4)
    assert_equal(widened[3], 3)
    var job = slot().filter(Greater(Int16(0))).filter[keep_divisor]().map[divide_into](
        Int32(60)
    ).filter(Greater(Int32(16))).map(add(Int32(1)))
    assert_true(ex.explain(job, xs).decision.backend == backend)
    assert_equal(ex.run(job, Count(), xs), 64)
    var values = evaluate(ex, job, xs)
    var counter = job^.count()
    assert_equal(evaluate(ex, counter, xs), 64)
    assert_true(ex.explain(counter, xs).decision.backend == backend)
    assert_equal(len(values), 64)
    for i in range(len(values)):
        assert_equal(values[i], Int32(61 if i % 2 == 0 else 21))


def check_widths[E: Execution](mut ex: E, backend: Backend) raises:
    check_width[.int8](ex, backend, 1)
    check_width[.uint8](ex, backend, 1)
    check_width[.int16](ex, backend, 2)
    check_width[.uint16](ex, backend, 2)
    check_width[.int32](ex, backend, 4)
    check_width[.uint32](ex, backend, 4)


def main() raises:
    var inputs = List[Int32](length=1031, fill=1)
    for target in [Backend.scalar, Backend.simd]:
        var ex = Executor(force=target)
        _ = shared_job(ex, source(inputs), target, 1)
        check_widths(ex, target)
        check_guards(ex, target)
    var none = List[Int32]()
    var auto = Executor()
    assert_equal(shared_job(auto, source(none), Backend.scalar, 1), 0)
    var xs: List[Int16] = [99, 4, 99, 2, 99, 1, 99, 6, 99, 7]
    var ys: List[Int16] = [3, 4, 5, 3]
    var numerator = Int32(60)
    var query = job(Expression(indexed(Span(xs))), Expression(indexed(Span(ys))), 2, numerator)
    var plan = slot[0]().slice(1, 10, 2).map(stage[offset_by](Int32(2))).zip_with(
        slot[1](), stage[difference]()
    ).select(Above(0), stage[divide_into](numerator))
    assert_equal(plan.bind(indexed(Span(xs)), indexed(Span(ys))).count(), 2)
    var short: List[Int16] = [3]
    assert_equal(plan.bind(indexed(Span(xs)), indexed(Span(short))).count(), 1)
    var failed = False
    try:
        _ = plan.bind(indexed(Span(short)), indexed(Span(xs)))
    except:
        failed = True
    assert_true(failed)
    var dense = slot[1]().zip_with(slot[0](), Difference())
    var offsets: List[Int32] = [5, 2]
    var bound = dense.bind(indexed(Span(short)), indexed(Span(offsets)))
    assert_equal(len(bound), 1)
    assert_equal(bound^.into_binding().at(0).value(), 2)
    numerator = 1
    # Only [3, 0, -2, 5] survive the shorter zip. Guard the zero and
    # negative denominators and keep the captured numerator across uses.
    assert_equal(query.count(), 2)
    var output = List[Int32](length=4, fill=-1)
    var expected: List[Int32] = [20, 12, -1, -1]
    assert_equal(query.compact(output), 2)
    assert_equal(output, expected)
    assert_equal(query.count(), 2)
    var empty = job(Expression(indexed(Span(xs))), Expression(indexed(Span(ys)).slice(0, 0)), 2, numerator)
    assert_equal(empty.count(), 0)
    assert_equal(empty.compact(output), 0)
    assert_equal(output, expected)
    var rejected = False
    try:
        _ = Expression(indexed(Span(xs))).slice(0, len(xs), 0)
    except:
        rejected = True
    assert_true(rejected)
