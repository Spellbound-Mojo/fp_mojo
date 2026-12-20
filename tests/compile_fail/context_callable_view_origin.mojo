# error: origin_of(local["element"])
from fp.functions import pipeline, kleisli
from fp.algebra import OptionalFamily

def projected[v: ImmOrigin](view: Span[Int, v]) -> List[Span[Int, v]]:
    comptime View = type_of(view)
    def wrap(value: View) -> Optional[View]: return Optional(value)
    var chain = kleisli[OptionalFamily](wrap)
    return pipeline(List[View]([view])).filter_map(chain).get()

def bad[o: ImmOrigin](ref[o] outer: List[Int]) -> List[Span[Int, o]]:
    var local: List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
