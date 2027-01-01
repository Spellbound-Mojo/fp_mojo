# error: mapped pairs require native scalar leaves
from fp.numax import indexed
from numax.core.tensor import Static


def split(var x: Int32) -> Tuple[Int32, String]:
    return (x, String(x))


def main() raises:
    var x = Static[.int32, 2]([1, 2])
    var (a, b) = indexed().map[split]().run(x)
    print(a.size(), b.size())
