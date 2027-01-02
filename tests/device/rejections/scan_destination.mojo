# error: destinations must match scan state and emission
from fp.numax import indexed
from numax.core.tensor import Static
from coordinate_jobs import advance


def main() raises:
    var seed = Static[.int32, 1]()
    var x = Static[.int32, 3]()
    var out = (Static[.int32, 1](), Static[.float32, 3]())
    indexed().scan[advance](1).run_into(out, seed, x)
