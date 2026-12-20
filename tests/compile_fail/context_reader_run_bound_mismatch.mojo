# error: @13 invalid call to 'run': lacking evidence to prove correctness
# error: identical(Produce[origin_of(first)].Error, Pointer[Int, origin_of(second)])
from context_reader_run_support import Produce, Continue
from fp.effects import Reader, run

def main():
    var first = 1
    var second = 2
    comptime I = Reader[Int]
    var pending = I.collect(Produce(Pointer(to=first)), List[Int]([1]))
    var bound = I.flat_map(Continue(), pending^)
    try:
        _ = run[I](bound^, second)
    except _:
        pass
