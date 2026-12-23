"""Run the same traffic light with native patterns and with Choice and fp.match."""
import fp
from fp.adt import Cases, Choice, Data, Value
from std.testing import assert_equal, assert_true


enum Signal:
    case red
    case green
    case amber


union Change(ImplicitlyCopyable):
    case tick()
    case outage(Int)


def native_step(light: Signal, event: Change) -> Signal:
    match (light, event):
        case (.red, .tick()):
            return .green
        case (.green, .tick()):
            return .amber
        case (.amber, .tick()):
            return .red
        case (_, .outage(_)):
            return .red


def name(light: Signal) -> String:
    match light:
        case .red:
            return "red"
        case .green:
            return "green"
        case .amber:
            return "amber"


def native_report(light: Signal, event: Change, waiting: Int) -> String:
    match (light, event, waiting):
        case (.red, .tick(), n) if n > 3:
            return "red with a queue of " + String(n)
        case (_, .outage(code), _):
            return "outage " + String(code)
        case _:
            return "normal"


@fieldwise_init
struct Red(ImplicitlyCopyable):
    pass


@fieldwise_init
struct Green(ImplicitlyCopyable):
    pass


@fieldwise_init
struct Amber(ImplicitlyCopyable):
    pass


struct Lights(Data):
    comptime Layer[R: Value] = Cases[Red, Green, Amber]


@fieldwise_init
struct Tick(ImplicitlyCopyable):
    pass


@fieldwise_init
struct Outage(ImplicitlyCopyable):
    var code: Int


struct Events(Data):
    comptime Layer[R: Value] = Cases[Tick, Outage]


comptime Light = Choice[Lights]
comptime Event = Choice[Events]


def step(light: Light, event: Event) -> Light:
    return fp.match((light, event),
        lambda (s: Red, e: Tick) -> Light: Green(),
        lambda (s: Green, e: Tick) -> Light: Amber(),
        lambda (s: Amber, e: Tick) -> Light: Red(),
        lambda (s: Light, e: Outage) -> Light: Red())


def signal(light: Light) -> Signal:
    return fp.match(light,
        lambda (r: Red) -> Signal: .red,
        lambda (g: Green) -> Signal: .green,
        lambda (a: Amber) -> Signal: .amber)


def report(light: Light, event: Event, waiting: Int) -> String:
    """A plain third value takes part in guards like the others."""
    return fp.match((light, event, waiting),
        fp.when[lambda (s: Red, e: Tick, n: Int): n > 3,
                lambda (s: Red, e: Tick, n: Int) -> String: "red with a queue of " + String(n)],
        lambda (s: Light, e: Outage, n: Int) -> String: "outage " + String(e.code),
        lambda (s: Light, e: Event, n: Int) -> String: "normal")


def main() raises:
    var light: Light = Red()
    var tick: Event = Tick()
    var outage: Event = Outage(7)
    for _ in range(4):
        var current = signal(light)
        assert_true(signal(step(light, outage)) == native_step(current, .outage(7)))
        for waiting in range(3, 5):
            assert_equal(report(light, tick, waiting), native_report(current, .tick(), waiting))
            assert_equal(report(light, outage, waiting), native_report(current, .outage(7), waiting))

        light = step(light, tick)
        assert_true(signal(light) == native_step(current, .tick()))
        print(name(signal(light)))

    print(name(signal(step(light, outage))))
    print(report(Red(), tick, 5), "|", report(light, outage, 0), "|", report(light, tick, 0))
