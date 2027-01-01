# error: to_owned: every non-child constructor field must conform to Copyable
"""`to_owned` rejects `Node[F]` whose constructors contain a move-only (non-Copyable) payload field."""
from fp.adt import Cases, Data, Node, Value, to_owned


@fieldwise_init
struct MoveOnlyPayload(Movable):
    var id: Int


@fieldwise_init
struct NonCopyLeaf(Movable):
    var payload: MoveOnlyPayload


@fieldwise_init
struct NonCopyWrap[R: Value](Movable):
    var inner: Self.R


struct NonCopyData(Data):
    comptime Layer[R: Value] = Cases[NonCopyLeaf, NonCopyWrap[R]]


def main():
    var x: Node[NonCopyData] = NonCopyLeaf(MoveOnlyPayload(1))
    _ = to_owned(x)
