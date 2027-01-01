# error: monoid value must match the tensor dtype
from fp.numax import indexed
from numax.core.tensor import Static
from ordered import Add


def main() raises:
    var x = Static[.int64, 2]()
    _ = indexed().reduce[Add]().run(x)
