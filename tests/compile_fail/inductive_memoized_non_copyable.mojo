# error: bottom_up_fold_memoized: FoldHandler.Result must be Copyable
"""`bottom_up_fold_memoized` rejects non-`Copyable` fold results at compile time."""
from fp.adt import Cases, Data, FoldHandler, Node, Value, bottom_up_fold_memoized


struct MoveOnlyRes(Movable, Deinitable):
    var x: Int

    def __init__(out self, x: Int):
        self.x = x


@fieldwise_init
struct MemLeaf(Copyable):
    var v: Int


struct MemData(Data):
    comptime Layer[R: Value] = Cases[MemLeaf]


struct MoveOnlyFold(FoldHandler):
    comptime Result = MoveOnlyRes

    def __init__(out self):
        pass

    def fold[C: Value](mut self, ref payload: C, children: Span[Self.Result, _]) -> Self.Result:
        return MoveOnlyRes(0)


def main():
    var n: Node[MemData] = MemLeaf(1)
    _ = bottom_up_fold_memoized(n, MoveOnlyFold())
