# error: multidimensional jobs must preserve positions
from fp.numax import indexed
from numax.core.tensor import Static
from ordered import Add


def main() raises:
    var x = Static[.int32, 2, 3]()
    _ = indexed().drop(1).prefix[Add]().run(x)
