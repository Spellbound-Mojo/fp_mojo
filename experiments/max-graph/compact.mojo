"""Queue a masked reduction and a length-aware consumer of the same selection."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext
from std.memory import ImmPointer
from std.testing import assert_equal
from fp.iteration._sources import _IndexedView
from _fp_gpu._binding import _DeviceBinding, _LaunchPair, _MappedBinding, _TensorBinding
from _fp_gpu._materialize import _enqueue_into
from _fp_gpu.selection import Workspace
from guarded import Guarded, operation


@fieldwise_init
struct _PrefixItems[V: _IndexedView](_IndexedView):
    """Capacity positions, with no source access beyond the live prefix."""
    comptime Element = Optional[Self.V.Element]
    var source: Self.V
    var valid: Int

    def __len__(self) -> Int:
        return len(self.source)

    def _read(self, index: Int) -> Self.Element:
        if index < self.valid:
            return Optional(self.source._read(index))
        return None


struct _ValidPrefix[B: _DeviceBinding, L: _DeviceBinding](_DeviceBinding):
    """Consume a capacity-sized result and its device-resident valid length.

    The producer must establish 0 <= length <= capacity on the same stream
    before this read. The count and storage must belong to the same result
    and remain unmodified through completion. Validation checks descriptors
    only and never synchronizes to inspect the count.
    """
    comptime Direct = Self.B.Direct and Self.L.Direct
    comptime Args = _LaunchPair[Self.B.Args, Self.L.Args]
    comptime DeviceArgs = _LaunchPair[Self.B.DeviceArgs, Self.L.DeviceArgs]
    comptime View = _PrefixItems[Self.B.View]

    @staticmethod
    def validate(args: Self.Args, n: Int) raises:
        Self.B.validate(args.first, n)
        Self.L.validate(args.second, 1)

    @staticmethod
    def bind(args: Self.DeviceArgs, n: Int32) -> Self.View:
        comptime assert Self.L.View.Element == Int64
        var length = Self.L.bind(args.second, 1)
        return Self.View(Self.B.bind(args.first, n), Int(rebind[Int64](length._read(0))))


comptime Rule = Guarded[.int32].R


def qualify(numerator: Int32) -> Rule:
    return operation[.int32](numerator).rule.copy()


def capture(x: Int32) -> Int32:
    # Launch captures borrow their scalar, whereas fp.functions.identity consumes it.
    return x


def project(extra: Int32, var item: Optional[Int32]) -> Int32:
    if item:
        return item.unsafe_take() + extra
    return -1


def consume(
    ctx: DeviceContext, packed: DeviceBuffer[.int32], valid: DeviceBuffer[.int64],
    mut output: DeviceBuffer[.int32], n: Int, extra: Int32,
) raises:
    var dst = TileTensor(output, row_major(n))
    var values = TileTensor(packed, row_major(n)).as_imm()
    var length = TileTensor(valid, row_major[1]()).as_imm()
    comptime Live = _ValidPrefix[
        _TensorBinding[.int32, type_of(row_major(n)), type_of(values).origin],
        _TensorBinding[.int64, type_of(row_major[1]()), type_of(length).origin],
    ]
    var live = Live.Args(values, length)
    var parameter = extra
    comptime Next = _MappedBinding[
        Live, Int32, Int32, Int32, capture, project, origin_of(live), origin_of(parameter),
    ]
    var args = Next.operands(ImmPointer(to=live), ImmPointer(to=parameter))
    _enqueue_into[Next](ctx, args, dst, n)


def main() raises:
    comptime capacity = 1025
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("device-length test requires a GPU")
    var compact = Workspace[.compact, .int32].allocate(ctx, capacity)
    var total = Workspace[.total, .int32].allocate(ctx, capacity)
    var host = ctx.enqueue_create_host_buffer[.int32](capacity)
    var input = ctx.enqueue_create_buffer[.int32](capacity)
    var output = ctx.enqueue_create_buffer[.int32](capacity)
    var data = TileTensor(host, row_major[capacity]())
    var extra = Int32(7)
    for n in [1, 31, 32, 33, 129, capacity]:
        for mode in range(4):
            var expected = List[Int32]()
            var sum = Int64(0)
            for i in range(n):
                var hit = mode == 1 or (mode == 2 and i % 2 == 0) or (mode == 3 and i % 37 < 9)
                var x = Int32(1 + i % 17) if hit else Int32(0)
                data[i] = x
                if hit:
                    expected.append(Int32(120) // x)
                    sum += Int64(expected[len(expected) - 1])
            ctx.enqueue_copy(input, host)
            rebind[DeviceBuffer[.int32]](compact.output).enqueue_fill(Int32(999))
            output.enqueue_fill(Int32(998))
            total.enqueue[Int32, Rule, qualify](ctx, input, Int32(120), n)
            compact.enqueue[Int32, Rule, qualify](ctx, input, Int32(120), n)
            # The prefix binding reads the count on the device. The host
            # neither waits for the scatter nor reads length between calls.
            consume(ctx, rebind[DeviceBuffer[.int32]](compact.output), compact.answer, output, n, extra)
            ctx.synchronize()
            with total.answer.map_to_host() as mapped:
                assert_equal(TileTensor(mapped, row_major[1]())[0], sum)
            with compact.answer.map_to_host() as mapped:
                assert_equal(TileTensor(mapped, row_major[1]())[0], Int64(len(expected)))
            with rebind[DeviceBuffer[.int32]](compact.output).map_to_host() as mapped:
                var packed = TileTensor(mapped, row_major[capacity]())
                for i in range(capacity):
                    assert_equal(packed[i], expected[i] if i < len(expected) else Int32(999))
            with output.map_to_host() as mapped:
                var got = TileTensor(mapped, row_major[capacity]())
                for i in range(capacity):
                    var want = Int32(-1) if i < n else Int32(998)
                    if i < len(expected):
                        want = expected[i] + extra
                    assert_equal(got[i], want)
