# error: column dtypes must match the logical value
from fp.numax import indexed
from fp.data import Result
from numax.core.tensor import Static


def advance(var state: Result[Int64, Int32], var x: Int32) -> Tuple[Result[Int64, Int32], Int32]:
    return (state^, x)


def main() raises:
    var x = Static[.int32, 2]()
    var seeds = (Static[.int32, 1](), Static[.int64, 1](), Static[.int64, 1]())
    _ = indexed().scan[advance](1).run(seeds, x)
