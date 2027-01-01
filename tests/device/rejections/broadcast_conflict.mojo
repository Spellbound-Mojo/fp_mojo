# error: an axis vector cannot also supply matrix positions
from fp.numax import indexed
from numax.core.tensor import Static


def plus(var x: Int32, var y: Int32) -> Int32:
    return x + y


def main() raises:
    var plan = indexed().zip_with[plus](indexed[1]().broadcast(axis=1))
    _ = plan^.zip_with[plus](indexed[1]()).run(Static[.int32, 2, 3](), Static[.int32, 2]())
