# error: identical(o, origin_of(local["element"])) and identical(origin_of(o), origin_of(local["element"]))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.control import fori_loop
from fluent_fold_support import Step, Once, Bare
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int,o]:
    var local: List[Int] = [1]
    var view = Span(local).as_imm()
    return fori_loop(0,1,Step[type_of(view),Never,Int,type_of(view)](view),view)
def main(): pass
