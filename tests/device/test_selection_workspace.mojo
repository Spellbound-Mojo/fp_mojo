"""Run with the optional device package and no benchmark include paths."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext
from std.builtin.rebind import rebind_var
from std.testing import assert_equal, assert_true
from fp.iteration._selection_plan import _SelectionOutput as Operation
from fp.iteration._lanes import AtLeast, Above, _Keep
from support.lanes import _Minimum, _Then, _matching
from fp.iteration._selection import _Rule
from _fp_gpu.selection import Workspace
from fp_gpu import resident


comptime Rule[dtype: DType] = _Rule[AtLeast[dtype], _Keep[dtype]]
comptime Capped = _Rule[_Then[_Minimum[.uint32], Above[.uint32]], _Keep[.uint32]]


def capped(cap: UInt32) -> Capped:
    return _matching(_Then(_Minimum(cap), Above(UInt32(7))))


def qualify[dtype: DType, operand: DType = dtype](lower: Scalar[operand]) -> Rule[dtype]:
    return _matching(AtLeast(lower.cast[dtype]()))


def reading[dtype: DType](i: Int) -> Scalar[dtype]:
    # Alternate low and high bit patterns, including zero and negative signed values.
    return UInt32(i if i % 2 == 0 else 4294967295 - i).cast[dtype]()


def reuse[op: Operation, dtype: DType, operand: DType = dtype](
    ctx: DeviceContext, capacity: Int
) raises:
    comptime Work = Workspace[op, dtype]
    var work = Work.allocate(ctx, capacity)
    assert_equal(len(work.answer), 1)
    assert_equal(len(work.scratch), max(1, Work.schedule(capacity).rows))
    comptime if Work.Plan.HasVector:
        assert_equal(len(work.output), capacity)
    else:
        comptime assert type_of(work.output) == type_of(None)

    var source = ctx.enqueue_create_host_buffer[dtype](capacity)
    var inputs = ctx.enqueue_create_buffer[dtype](capacity)
    var values = TileTensor(source, row_major(capacity))
    for i in range(capacity):
        values[i] = reading[dtype](i)
    ctx.enqueue_copy(inputs, source)
    # Shrink and grow the active domain. Reuse the allocation and vary the
    # predicate operand independently of the allocation and the launch plan.
    for n in [capacity, 1, 31, 32, 33, 127, 128, 129, capacity]:
        if n > capacity:
            continue
        for bits in [0, 0x80000000, 0x80808080, 0xFFFFFFFF]:
            var cutoff = UInt32(bits).cast[dtype]()
            var expected = Int64(0)
            var written = 0
            var output = List[Int64](length=capacity, fill=91)
            for i in range(n):
                var x = Int64(reading[dtype](i))
                if x >= Int64(cutoff):
                    comptime if Work.Plan.Rank:
                        output[written] = x
                        written += 1
                        expected += 1
                    else:
                        expected += x
                comptime if op == .scan:
                    output[i] = expected
            comptime if Work.Plan.HasVector:
                work.output.enqueue_fill(Scalar[Work.Written](91))
            var source_view = resident(inputs)
            work._enqueue_bound[type_of(source_view).B, Scalar[operand], Rule[dtype], qualify[dtype, operand]](
                ctx, source_view^._take(), UInt32(bits).cast[operand](), n
            )
            ctx.synchronize()
            with work.answer.map_to_host() as mapped:
                var answer = TileTensor(mapped, row_major[1]())
                assert_equal(answer[0], expected)
            comptime if Work.Plan.HasVector:
                with work.output.map_to_host() as mapped:
                    var result = TileTensor(mapped, row_major(capacity))
                    for i in range(capacity):
                        assert_equal(Int64(result[i]), output[i])


def decisions[op: Operation](ctx: DeviceContext, capacity: Int, answers: Int) raises:
    # Use the same buffers for a proof, a miss requiring traversal and a hit.
    # A 33-position traversal writes intermediate rows for every operation.
    comptime Work = Workspace[op, .uint32]
    var work = Work.allocate(ctx, capacity, min_answer=answers)
    var inputs = ctx.enqueue_create_buffer[DType.uint32](capacity)
    for pair in [(7, 8), (8, 5), (8, 9), (7, 9)]:
        var proven = pair[0] == 7
        var hit = not proven and pair[1] > 7
        inputs.enqueue_fill(UInt32(pair[1]))
        work.answer.enqueue_fill(Int64(91))
        work.scratch.enqueue_fill(Int64(91))
        comptime if Work.Plan.HasVector:
            work.output.enqueue_fill(Scalar[Work.Written](91))
        var source_view = resident(inputs)
        work._enqueue_bound[type_of(source_view).B, UInt32, Capped, capped](ctx, source_view^._take(), UInt32(pair[0]), 33)
        ctx.synchronize()
        with work.answer.map_to_host() as mapped:
            var answer = TileTensor(mapped, row_major(answers))
            var unit = 1 if Work.Plan.Rank else pair[1]
            assert_equal(answer[0], Int64(33 * unit if hit else 0))
            for i in range(1, answers):
                assert_equal(answer[i], Int64(91))
        if proven:
            untouched(work.scratch)
        else:
            with work.scratch.map_to_host() as mapped:
                var rows = TileTensor(mapped, row_major(len(work.scratch)))
                assert_true(rows[0] != 91)
        comptime if Work.Plan.HasVector:
            with work.output.map_to_host() as mapped:
                var values = TileTensor(mapped, row_major(capacity))
                for i in range(capacity):
                    var expected = 91
                    if i < 33:
                        comptime if op == .scan:
                            expected = (i + 1) * pair[1] if hit else 0
                        else:
                            if hit:
                                expected = pair[1]
                    assert_equal(Int(values[i]), expected)


def rejected(
    ctx: DeviceContext, n: Int, capacity: Int, available: Int, rows: Int, space: Int
) raises:
    # Deliberately supply one short buffer at a time. A rejected scan must
    # leave the result and all intermediate rows untouched.
    var inputs = ctx.enqueue_create_buffer[DType.uint32](available)
    var scratch = ctx.enqueue_create_buffer[DType.int64](rows)
    var answer = ctx.enqueue_create_buffer[DType.int64](1)
    var output = ctx.enqueue_create_buffer[DType.int64](space)
    inputs.enqueue_fill(UInt32(1))
    scratch.enqueue_fill(Int64(91))
    answer.enqueue_fill(Int64(91))
    output.enqueue_fill(Int64(91))
    # Mojo 1.3 needs the conditional output type restated at a concrete use.
    comptime Work = Workspace[.scan, .uint32]
    var work = Work(capacity, scratch^, answer^, rebind_var[Work.Vector](output^))
    var failed = False
    try:
        var source_view = resident(inputs)
        work._enqueue_bound[type_of(source_view).B, UInt32, Rule[.uint32], qualify[.uint32]](ctx, source_view^._take(), UInt32(0), n)
    except:
        failed = True
    assert_true(failed)
    # The identical invalid request with a guaranteed empty selection must
    # fail before even the zero answer can be queued.
    failed = False
    try:
        var source_view = resident(inputs)
        work._enqueue_bound[type_of(source_view).B, UInt32, Capped, capped](ctx, source_view^._take(), UInt32(7), n)
    except:
        failed = True
    assert_true(failed)
    ctx.synchronize()
    untouched(work.scratch)
    untouched(work.answer)
    untouched(rebind[DeviceBuffer[DType.int64]](work.output))


def untouched(buffer: DeviceBuffer[DType.int64]) raises:
    with buffer.map_to_host() as mapped:
        var values = TileTensor(mapped, row_major(len(buffer)))
        for i in range(len(buffer)):
            assert_equal(values[i], Int64(91))


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("workspace tests require a GPU")
    comptime types = (DType.int8, DType.uint8, DType.int16, DType.uint16, DType.int32, DType.uint32)
    comptime for i in range(6):
        for capacity in [1, 32, 33, 1025]:
            reuse[.compact, types[i]](ctx, capacity)
            reuse[.total, types[i]](ctx, capacity)
            reuse[.scan, types[i]](ctx, capacity)
    # Compaction requires a lane predicate, without an integer proof
    # or widened value addition. Exercise the same workspace and guards.
    reuse[.compact, .float32](ctx, 1025)
    reuse[.compact, .uint64](ctx, 1025)
    # Native Int cannot cross the kernel argument boundary by value.
    # The original cutoff bits are fixed-width and lossless here.
    reuse[.compact, .int, .uint32](ctx, 1025)
    # A 33-element scan uses 33 leaf rows and two parent rows.
    rejected(ctx, 33, 32, 33, 35, 33)
    rejected(ctx, 33, 33, 32, 35, 33)
    rejected(ctx, 33, 33, 33, 34, 33)
    rejected(ctx, 33, 33, 33, 35, 32)
    for n in [-1, 0, (1 << 30) + 1]:
        rejected(ctx, n, 33, 33, 35, 33)
    # Full-buffer fills and bounded writes into larger allocations.
    for sizes in [(33, 1), (65, 3)]:
        decisions[.total](ctx, sizes[0], sizes[1])
        decisions[.count](ctx, sizes[0], sizes[1])
        decisions[.compact](ctx, sizes[0], sizes[1])
        decisions[.scan](ctx, sizes[0], sizes[1])
    print("device workspace: ok")
