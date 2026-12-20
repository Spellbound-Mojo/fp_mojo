# error: @5 function instantiation failed
from fp.control import while_loop
from while_predicate_support import Predicate,Body,Bare,Once,Both
from fp.callables import UnaryContract,MutableUnary,OnceUnary,mut_ref
def main() raises:
    _ = while_loop(Once(),Body(0),0)
# error: while loop: the predicate must have a repeatable receiver
