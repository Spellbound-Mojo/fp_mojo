# error: structural_eq: every non-child constructor field must conform to Equatable
"""`structural_eq` rejects `InductiveUnion` types with non-`Equatable` payload fields."""
from fp.adt import Cases, Data, Node, Value, structural_eq


struct OpaquePayload(Movable, Deinitable):
    var x: Int

    def __init__(out self, x: Int):
        self.x = x


@fieldwise_init
struct OpaqueLeaf(Movable):
    var payload: OpaquePayload


struct OpaqueData(Data):
    comptime Layer[R: Value] = Cases[OpaqueLeaf]


def main():
    var a: Node[OpaqueData] = OpaqueLeaf(OpaquePayload(1))
    var b: Node[OpaqueData] = OpaqueLeaf(OpaquePayload(1))
    _ = structural_eq(a, b)
