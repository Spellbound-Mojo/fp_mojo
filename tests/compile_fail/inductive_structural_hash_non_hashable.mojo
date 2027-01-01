# error: structural_hash: every non-child constructor field must conform to Hashable
"""`structural_hash` rejects `InductiveUnion` types with non-`Hashable` payload fields."""
from fp.adt import Cases, Data, Node, Value, structural_hash


struct UnhashablePayload(Movable, Deinitable):
    var x: Int

    def __init__(out self, x: Int):
        self.x = x


@fieldwise_init
struct UnhashableLeaf(Movable):
    var payload: UnhashablePayload


struct UnhashableData(Data):
    comptime Layer[R: Value] = Cases[UnhashableLeaf]


def main():
    var a: Node[UnhashableData] = UnhashableLeaf(UnhashablePayload(1))
    _ = structural_hash(a)
