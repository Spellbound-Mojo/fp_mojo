# error: Next continues with a smaller Node, and requires Node[F]
"""`Next` continuation in `fp.match` requires `Node[F]` and is rejected on custom `LayeredInductive`."""
import fp
from fp.adt import Cases, Data, Indirect, LayeredInductive, ReclaimQueue, Reclaimable, Value
from fp.matching import Next


@fieldwise_init
struct LNextLit(Copyable):
    var v: Int


@fieldwise_init
struct LNextWrap[R: Value](Movable):
    var inner: Self.R


struct LNextData(Data):
    comptime Layer[R: Value] = Cases[LNextLit, LNextWrap[R]]


struct LNextLayered(LayeredInductive, Reclaimable, ImplicitlyCopyable, Movable):
    comptime Of = LNextData
    comptime Cases = LNextData.Layer[Indirect[LNextLayered]]
    comptime Child = Indirect[LNextLayered]
    var _value: Indirect[Self.Cases.Subject]

    @implicit
    def __init__[C: Value](out self, var value: C):
        self._value = Indirect(Self.Cases.Subject(value^))

    def tag(self) -> Int:
        return Self.Cases.tag(self._value.deref())

    def get[o: ImmOrigin, //, i: Int](ref[o] self) -> ref[o] Self.Cases.Case[i]:
        return Self.Cases.borrow[i](self._value.deref())

    def reclaim_children(mut self, mut queue: ReclaimQueue):
        queue.reclaim(self._value)


def main():
    var x = LNextLayered(LNextLit(1))
    _ = fp.match(
        x,
        lambda (l: LNextLit) -> Int: l.v,
        lambda (w: LNextWrap[Indirect[LNextLayered]]) -> Next[LNextLayered]: Next(w.inner.deref()),
    )
