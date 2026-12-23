# error: fp.match: clause 0 takes match_native_union_payload.Outage for the subject
# error: it takes the subject's type
import fp


@fieldwise_init
struct Outage(Movable):
    var code: Int


union Event:
    case outage(Outage)
    case tick()


def main():
    var event = Event.outage(Outage(7))
    _ = fp.match(event,
        lambda (failure: Outage) -> Int: failure.code,
        lambda (other: Event) -> Int: 0)
