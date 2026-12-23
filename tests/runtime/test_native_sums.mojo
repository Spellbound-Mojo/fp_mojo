"""Compare native whole-value matching with Choice constructor matching."""
import fp
from fp.adt import Cases, Choice, Data, SumView, Value
from fp.data import Err, Ok, Result
from std.memory import ArcPointer
from std.testing import assert_equal


enum Signal:
    case red
    case green


@fieldwise_init
struct Tick(Movable):
    pass


@fieldwise_init
struct Outage(Movable):
    var code: Int
    var drops: ArcPointer[Int]

    def __deinit__(deinit self):
        self.drops[] += 1


union Event:
    case tick()
    case outage(Outage)


struct Events(Data):
    comptime Layer[R: Value] = Cases[Tick, Outage]


comptime Stored = Choice[Events]


def publish(var event: Stored) -> Event:
    """Transfer a move-only payload to its native case."""
    if event.isa[Outage]():
        return .outage(event^.unwrap[Outage]())
    return .tick()


def code(event: Event) -> Int:
    match event:
        case .tick():
            return 0
        case .outage(failure):
            return failure.code


def dispatch(pair: Tuple[Signal, Stored]) -> Int:
    # The native enum is a whole subject. Choice exposes its constructors.
    return fp.match(pair,
        fp.when[lambda (s: Signal, t: Tick): s == .green,
                lambda (s: Signal, t: Tick) -> Int: 1],
        lambda (s: Signal, t: Tick) -> Int: 0,
        lambda (s: Signal, e: Outage) -> Int: e.code)


def main() raises:
    comptime assert not conforms_to(Event, SumView)
    comptime assert not conforms_to(Event, Copyable)
    comptime assert not conforms_to(Stored, Copyable)
    assert_equal(dispatch((Signal.red, Stored(Tick()))), 0)
    assert_equal(dispatch((Signal.green, Stored(Tick()))), 1)
    assert_equal(code(publish(Tick())), 0)

    var drops = ArcPointer(0)
    var pair = (Signal.red, Stored(Outage(7, drops.copy())))
    assert_equal(dispatch(pair), 7)
    var (_, stored) = pair^
    var event = publish(stored^)
    assert_equal(fp.match(event, code), 7)
    assert_equal(drops[], 0)
    var result: Result[Event, Int] = Ok(event^)
    assert_equal(fp.match(result,
        lambda (ok: Ok[Event]) -> Int: code(ok.value),
        lambda (err: Err[Int]) -> Int: -1), 7)
    assert_equal(drops[], 0)
    _ = result^
    assert_equal(drops[], 1)
