"""Retain an explicit stream owner across a real multi-launch prefix operation."""

from layout import TileTensor, row_major
from max.gpu.host import DeviceBuffer, DeviceContext
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from fp.effects import CancellationToken
from _fp_gpu._binding import _TensorBinding, _require_extent
from _fp_gpu._prefix import _PrefixSchedule, _enqueue_prefix
from _fp_gpu._reduction import _SumCodec
from fp_gpu import Submission, submit_and_wait


comptime count = 1025


@fieldwise_init
struct Prefix(Submission, Movable):
    var ctx: type_of(DeviceContext())
    var items: DeviceBuffer[.int64]
    var scratch: DeviceBuffer[.int64]
    var answer: DeviceBuffer[.int64]
    var output: DeviceBuffer[.int64]
    var token: CancellationToken
    var waits: ArcPointer[Int]
    var mode: Int
    comptime Failure = Error

    def validate(self) raises:
        _require_extent(count, len(self.items))

    def submit(self) raises:
        # Submission borrows its owner immutably. This native executor accepts
        # interior-mutable DeviceBuffer owners. The public prefix API requires
        # mutable buffer borrows, so this fixture uses the same lower executor
        # without weakening either signature or copying its launch logic.
        var src = TileTensor(self.items, row_major(count)).as_imm()
        comptime B = _TensorBinding[.int64, type_of(row_major(count)), type_of(src).origin]
        _enqueue_prefix[_SumCodec, B, False, False](
            self.ctx, src, self.scratch, self.answer, self.output, count,
        )
        if self.mode == 1:
            self.token.cancel()
        if self.mode == 2:
            # A second operation rejects the input after the first was queued.
            _enqueue_prefix[_SumCodec, B, False, False](
                self.ctx, src, self.scratch, self.answer, self.output, count + 1,
            )

    def complete(self) raises:
        self.ctx.synchronize()
        self.waits[] += 1


def main() raises:
    var ctx = DeviceContext()
    if ctx.api() == "cpu":
        raise Error("submission test requires an accelerator")
    var items = ctx.enqueue_create_buffer[.int64](count)
    var scratch = ctx.enqueue_create_buffer[.int64](_PrefixSchedule(count).rows)
    var answer = ctx.enqueue_create_buffer[.int64](1)
    var output = ctx.enqueue_create_buffer[.int64](count)
    var waits = ArcPointer(0)
    var job = Prefix(ctx^, items^, scratch^, answer^, output^, CancellationToken(), waits.copy(), 0)
    for mode in [0, 1, 2, 0]:
        job.mode = mode
        job.token = CancellationToken()
        var prior = waits[]
        job.items.enqueue_fill(Int64(prior + 1))
        var report = submit_and_wait(job, job.token)
        assert_true(report.state == .completed)
        assert_true(report.quiescent())
        var outcome = report^.into_outcome()
        assert_equal(waits[], prior + 1)
        if mode == 1:
            assert_true(not outcome)
        elif mode == 2:
            var error = outcome.take()
            assert_true(error.is_err())
            assert_equal(String(error._err().value.errors.first()),
                         "device selection exceeds input or workspace capacity")
        else:
            assert_true(outcome.take().is_ok())
        with job.output.map_to_host() as data:
            var actual = TileTensor(data, row_major(count))
            for i in range(count):
                assert_equal(actual[i], Int64((prior + 1) * (i + 1)))
