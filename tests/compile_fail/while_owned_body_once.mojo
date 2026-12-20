# error: @10 function instantiation failed
from fp.control import while_loop
from while_predicate_support import Predicate,Body,Bare,Once,Both
from fp.callables import UnaryContract,MutableUnary,OnceUnary,mut_ref
@fieldwise_init
struct Invalid(OnceUnary):
    comptime Arg=Int
    comptime Out=Int
    def call_once(deinit self,var value:Self.Arg)->Self.Out: return value
def main() raises:
    _ = while_loop(Predicate(False,0),Invalid(),0)
# error: while loop: the body must repeatedly take and return the carry
