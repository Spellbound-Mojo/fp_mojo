"""Yield once, then borrow a resource and observe its release."""
from fp.data import Ok, Result
from fp.effects import EffectFailure, ExitCase
from fp.effects.async_runtime import IO, Resource, run
from fp.effects.async_runtime.protocols import (
    CleanupMachine, Context, Machine, ScopedMachine, Signal, Step, Wait,
)
from std.testing import assert_equal, assert_true


def ready[T: Movable & Deinitable](var value: T) -> Step[T, Int]:
    var result = Result[T, EffectFailure[Int]](Ok(value^))
    return Step[T, Int].ready(Optional(result^))


@fieldwise_init
struct YieldOnce(Machine):
    comptime Value = Int
    comptime Error = Int
    var yielded: Bool

    def poll(mut self, context: Context[Int]) -> Step[Int, Int]:
        if context.canceled():
            return Step[Int, Int].ready(None)
        if not self.yielded:
            self.yielded = True
            return Step[Int, Int].pending(Wait())
        return ready(21)


@fieldwise_init
struct Double(ScopedMachine):
    comptime Input = Int
    comptime Value = Int
    comptime Error = Int

    def poll[p: ImmOrigin](mut self, ref[p] value: Int, context: Context[Int]) -> Step[Int, Int]:
        return ready(value * 2)


@fieldwise_init
struct Release(CleanupMachine):
    comptime Input = Int
    comptime Error = Int
    var released: Signal

    def poll[p: ImmOrigin](
        mut self, ref[p] value: Int, exit: ExitCase[Int], context: Context[Int]
    ) -> Step[NoneType, Int]:
        self.released.notify()
        return ready(NoneType())


def main() raises:
    var released = Signal()
    var before = released.revision()
    var acquire = IO[Int, Int].lift(YieldOnce(False))
    var resource = Resource[Int, Int].make_case(acquire^, Release(released.copy()))
    var result = run(resource^.use_scoped(Double()))
    var success = result.take().to_optional()
    var answer = success.take()
    assert_equal(answer, 42)
    assert_true(released.revision() != before)
    print(answer)
