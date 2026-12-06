# error: identical(o, origin_of(local)) and identical(origin_of(o), origin_of(local))
# error: invalid call to '__init__': lacking evidence to prove correctness
from fp.control import fori_loop
from fluent_fold_support import Step, Once, Bare
def wrong[o: ImmOrigin](ref[o] owner: String) raises Pointer[String,o] -> Int:
    var local = String("local")
    return fori_loop(0,1,Step[Int,Pointer[String,ImmOrigin(origin_of(local))]](1),0)
def main(): pass
