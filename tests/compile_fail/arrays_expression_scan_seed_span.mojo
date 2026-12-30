# error: scan seed span must match the carry type
from fp.arrays import Executor, slot


def advance(var carry: Int32, var x: Int32) -> Tuple[Int32, Int32]:
    return (carry + x, carry)


def main() raises:
    var ex = Executor()
    var seeds: List[Int16] = [1]
    var xs: List[Int32] = [2, 3]
    _ = ex.run(slot().scan[advance](1), Span(seeds), xs)
