# error: invalid call to '__init__': lacking evidence to prove correctness
# error: origin_of(local["element"])
from fp.functions import pipeline, partial

def wrong[o: ImmOrigin](ref[o] outer: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    comptime View = type_of(Span(local).as_imm())
    def keep(var prefix: View, value: Int) -> View: return prefix
    var view: View = Span(local)
    var callback = partial(keep, view)
    return pipeline(1).then(callback).get()
def main(): pass
