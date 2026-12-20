# error: @12 invalid call to 'run': lacking evidence to prove correctness
# error: identical(Produce[origin_of(first), origin_of(second)].Error,
from context_state_run_support import Produce, Length, Continue
from fp.effects import State, run

def main():
    var first = 1
    var second = 2
    comptime I = State[Int]
    var pending = I.collect(Produce(Pointer(to=first), Pointer(to=second)), List[Int]([1]))
    try:
        _ = run[I](I.flat_map(Continue(), pending^), 8)
    except error:
        pass
