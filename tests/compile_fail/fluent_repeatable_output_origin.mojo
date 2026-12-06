# error: identical(o, origin_of(local)) and identical(origin_of(o), origin_of(local))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.functions import pipeline
from fp.data import ControlFlow, Continue
from fluent_fold_support import Step, Once, Bare
def wrong[o: ImmOrigin](ref[o] owner: List[Int]) -> Span[Int,o]:
    var local: List[Int] = [1]
    var view = Span[Int,ImmOrigin(origin_of(local))](local)
    return pipeline[List[Int]]([1]).fold_left(Step[type_of(view),Never,type_of(view)](view),view).get()
def main(): pass
