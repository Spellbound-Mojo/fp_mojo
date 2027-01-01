# error: seed dtype must match the carry
from fp.numax import indexed
from numax.core.tensor import Static


def advance(var state: Tuple[Int32, Int64], var x: Int32) -> Tuple[Tuple[Int32, Int64], Int32]:
    return (state^, x)


def main() raises:
    var x = Static[.int32, 2]()
    var seeds = (Static[.int32, 1](), Static[.int32, 1]())
    _ = indexed().scan[advance](1).run(seeds, x)
