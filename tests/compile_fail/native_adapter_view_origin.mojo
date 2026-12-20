# error: origin_of(local["element"])
from fp.functions import pipeline, as_unary

def projected[v: ImmOrigin](view: Span[Int, v]) -> Span[Int, v]:
    comptime View = type_of(view)
    def keep(var value: Int) {view} -> View: return view
    var callback = as_unary(keep)
    return pipeline(1).then(callback).get()

def wrong[o: ImmOrigin](ref[o] outer: List[Int]) -> Span[Int, o]:
    var local: List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
