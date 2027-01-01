# error: names Node[
"""`Data` constructor naming `Node[Self]` directly (bypassing `R`) is rejected at construction time."""
from fp.adt import Cases, Data, Node, Value


@fieldwise_init
struct WLit(Copyable):
    var n: Int


@fieldwise_init
struct Weird[R: Value](Movable):
    var rec: Self.R
    var pinned: Node[WeirdData]


struct WeirdData(Data):
    comptime Layer[R: Value] = Cases[WLit, Weird[R]]


def main():
    var x = Node[WeirdData](WLit(1))
    _ = x
