# error: indexed sum requires an integral result
from fp.numax import indexed
from numax.core.tensor import Static


def main() raises:
    var x = Static[.float32, 3]()
    _ = indexed().sum().run(x)
