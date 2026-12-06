# error: identical(o, origin_of(local)) and identical(origin_of(o), origin_of(local))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.control import fori_loop
from fluent_fold_support import Step, Once, Bare
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int,o]:
    var local: List[Int] = [1]
    var view = Span[Int,ImmOrigin(origin_of(local))](local)
    return fori_loop(0,1,Step[type_of(view),Never,Int,type_of(view)](view),view)
def main(): pass
