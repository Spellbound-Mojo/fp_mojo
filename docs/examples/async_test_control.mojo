"""Run a program on virtual time: a timeout completes without real waiting."""
from fp.effects import EffectFailure, fold_outcome
from fp.effects.async_runtime import IO, Duration, TestControl


def success(value: Int) -> Int:
    return value


def failure(var errors: EffectFailure[Int]) -> Int:
    return -1


def canceled() -> Int:
    return 0


def main() raises:
    var slow = IO[NoneType, Int].sleep(Duration.seconds(60)).map(lambda (unit) -> Int: 42)
    var program = slow^.timeout_to(Duration.seconds(5), IO[Int, Int].pure(7))
    var control = TestControl(program^)
    control.tick()
    var deadline = control.next_interval()
    control.tick_all()
    var outcome = control^.results()

    guard case .some(interval) = deadline else:
        raise Error("expected a pending timeout")
    print("next deadline in ms:", interval.to_nanoseconds() // 1_000_000)
    print("result:", fold_outcome(outcome^, success, failure, canceled))
