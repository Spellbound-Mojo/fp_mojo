# error: cannot implicitly convert
# error: origin_of(local["element"])
from fp.functions import as_unary
from fp.iteration import iterated
from fp.data import Ior
def projected[v: ImmOrigin](view: Span[Int, v]) -> List[Span[Int, v]]:
    comptime View = type_of(view)
    def project(var value: Ior[Int, Int]) {view} -> View:
        _ = value^
        return view
    var callback = as_unary(project)
    return iterated(range(2)).align_with(range(3), callback).collect_list()

def wrong[o: ImmOrigin](ref[o] outer: List[Int]) -> List[Span[Int, o]]:
    var local: List[Int] = [1]
    return projected(Span(local).as_imm())

def main(): pass
