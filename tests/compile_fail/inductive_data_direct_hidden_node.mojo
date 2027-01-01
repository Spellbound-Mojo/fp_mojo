# error: hides fp.adt.data.Node
"""`Data` constructor hiding direct `Node[Self]` inside a `Dict` (bypassing `R`) is rejected at construction time."""
from fp.adt import Cases, Data, Node, Value


@fieldwise_init
struct DirectLeaf(Copyable):
    var n: Int


@fieldwise_init
struct DirectBadMap(Movable):
    var table: Dict[Int, Node[DirectBadData]]


struct DirectBadData(Data):
    comptime Layer[R: Value] = Cases[DirectLeaf, DirectBadMap]


def main():
    var x = Node[DirectBadData](DirectBadMap(Dict[Int, Node[DirectBadData]]()))
    _ = x
