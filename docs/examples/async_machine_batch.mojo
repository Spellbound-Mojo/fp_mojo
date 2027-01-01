"""Custom cooperative `Machine`s: chunked yielding, `Signal` gates, and `Wait.until` timers."""
from std.atomic import Atomic
from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from fp.callables import OnceUnary
from fp.data import Ok, Result
from fp.effects import EffectFailure, Outcome
from fp.effects.async_runtime import Duration, IO, Instant, TestControl, run
from fp.effects.async_runtime.protocols import Context, Machine, Signal, Step, Wait


def ok_step[T: Movable & Deinitable](var value: T) -> Step[T, String]:
    var res = Result[T, EffectFailure[String]](Ok(value^))
    return Step[T, String].ready(Optional(res^))


def unwrap[T: Movable & Deinitable](var outcome: Outcome[T, String]) -> T:
    var ok = outcome.take().to_optional()
    return ok.take()


@fieldwise_init
struct ChunkedSum(Machine):
    """Sum a list in small chunks, yielding with `Wait()` between slices."""
    var items: List[Int]
    var chunk_size: Int
    var index: Int
    var total: Int
    var yields: Int
    comptime Value = Tuple[Int, Int]
    comptime Error = String

    def poll(mut self, context: Context[String]) -> Step[Tuple[Int, Int], String]:
        if context.canceled():
            return Step[Tuple[Int, Int], String].ready(None)
        var end = self.index + self.chunk_size
        if end > len(self.items):
            end = len(self.items)
        while self.index < end:
            self.total += self.items[self.index]
            self.index += 1
        if self.index < len(self.items):
            self.yields += 1
            return Step[Tuple[Int, Int], String].pending(Wait())
        return ok_step((self.total, self.yields))


@fieldwise_init
struct SignalGate(Machine):
    """Suspend on a `Signal` revision until an atomic value is published, without losing wakes."""
    var ready_signal: Signal
    var published: ArcPointer[Int64]
    comptime Value = Int
    comptime Error = String

    def poll(mut self, context: Context[String]) -> Step[Int, String]:
        if context.canceled():
            return Step[Int, String].ready(None)
        # Capture the revision BEFORE reading shared state so a concurrent notify is never missed.
        var rev = self.ready_signal.revision()
        var current = Int(Atomic[Int64].load(Pointer(to=self.published[])))
        if current != 0:
            return ok_step(current)
        return Step[Int, String].pending(Wait.changed(self.ready_signal, rev))


@fieldwise_init
struct PublishValue(OnceUnary):
    var ready_signal: Signal
    var published: ArcPointer[Int64]
    var value: Int
    comptime Arg = NoneType
    comptime Out = NoneType

    def call_once(deinit self, var unit: NoneType) -> NoneType:
        Atomic[Int64].store(Pointer(to=self.published[]), Int64(self.value))
        self.ready_signal.notify()
        return NoneType()


@fieldwise_init
struct VirtualPause(Machine):
    """Wait using `context.now()` and `Wait.until(deadline)` so `TestControl` advances it."""
    var span: Duration
    var target: Optional[Instant]
    comptime Value = Int
    comptime Error = String

    def poll(mut self, context: Context[String]) -> Step[Int, String]:
        if context.canceled():
            return Step[Int, String].ready(None)
        var now = context.now()
        if not self.target:
            self.target = Optional(now.after(self.span))
        var deadline = self.target.value().copy()
        if now >= deadline:
            return ok_step(7)
        return Step[Int, String].pending(Wait.until(deadline))


def main() raises:
    # 1. Cooperative chunked sum yields between 3-item chunks without per-step closures.
    var nums: List[Int] = [1, 2, 3, 4, 5, 6, 7, 8]
    var (total, yields) = unwrap(
        run(IO[Tuple[Int, Int], String].lift(ChunkedSum(nums^, 3, 0, 0, 0)))
    )
    assert_equal(total, 36)
    assert_equal(yields, 2)  # chunks: [1,2,3], [4,5,6], [7,8]

    # 2. Wake-on-signal gate paired with a fiber that writes an atomic value and notifies `Signal`.
    var sig = Signal()
    var published = ArcPointer(Int64(0))
    var waiter = IO[Int, String].lift(SignalGate(sig.copy(), published))
    var producer = IO[NoneType, String].cede().map(PublishValue(sig^, published, 99))
    var (gate_val, _) = unwrap(run(waiter^.both(producer^)))
    assert_equal(gate_val, 99)

    # 3. Custom `Wait.until` machine runs instantaneously under `TestControl`.
    var pause = IO[Int, String].lift(VirtualPause(Duration.seconds(10), None))
    var control = TestControl(pause^)
    control.tick()
    var next_wait = control.next_interval()
    control.tick_all()
    var paused_val = unwrap(control^.results())
    assert_true(Bool(next_wait))
    var waited_s = next_wait.value().to_nanoseconds() // 1_000_000_000
    assert_equal(waited_s, 10)
    assert_equal(paused_val, 7)

    print("chunked sum:", total, "yields:", yields)
    print("signal gate:", gate_val)
    print("virtual pause:", paused_val, "waited_s:", waited_s)
