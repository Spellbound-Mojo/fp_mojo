# error: cannot implicitly convert
# error: origin_of(local["element"])
from fp.functions import pipeline, flow

def wrong[o: ImmOrigin](ref[o] outer: List[Int]) -> List[Span[Int, o]]:
    var local: List[Int] = [1]
    comptime View = type_of(Span(local).as_imm())
    def keep(var value: View) -> View: return value
    var chain = flow(keep, keep)
    var view: View = Span(local)
    return pipeline(List[View]([view])).map(chain).get()
def main(): pass
